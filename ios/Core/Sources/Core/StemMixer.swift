import Accelerate
import Foundation

/// Откуда берётся звук слоя. За краями файла тишина.
public protocol StemSource: AnyObject {
    func read(track: Int, layer: Layer, from: Int, count: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>)
}

/// Сводит слои по указаниям `Arranger`. Зовётся не из звукового потока: читает файлы и выделяет память.
/// Доля начинается за `lead` кадров до удара, поэтому все стыки приходятся перед атакой, а не на неё.
public final class StemMixer {
    public var arranger: Arranger
    /// Что зазвучало и с какого кадра выхода.
    public private(set) var beats: [(frame: Int, length: Double, beat: Arranger.Beat)] = []
    /// Сколько кадров сведено.
    public private(set) var frame = 0

    private let source: StemSource, rate: Double, lead: Double
    private var deck: Deck?, tail: Deck?, clock = 0.0, end = 0, begin = 0, levels = [Double](repeating: 0, count: Layer.allCases.count), goal = [Double](repeating: 0, count: Layer.allCases.count)
    private var tone = Arranger.Tone(), shade = Arranger.Tone(), effects: Effects
    private var limiter = Limiter()
    private static let block = 256
    private var l = [Float](repeating: 0, count: block), r = [Float](repeating: 0, count: block)
    /// Шины по два канала: ударные, бас с мелодией, пэд.
    private let buses = (0..<6).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
    deinit { buses.forEach { $0.deallocate() } }

    public init(_ arranger: Arranger, source: StemSource, rate: Double) { self.arranger = arranger; self.source = source; self.rate = rate; effects = Effects(rate: rate); lead = (rate * 0.025).rounded() }

    /// Трек в эфире: слои одного файла идут вместе, у каждого своё место чтения.
    private struct Deck {
        let track: Int
        var stems: [Stretcher]
        /// Место в файле, где должна быть голова чтения, и сколько кадров файла приходится на кадр выхода.
        var place: Double, pace = 1.0, spb = 0.0
        /// Кадр выхода, с которого колода вступает или уходит, и длина ухода по слоям.
        let entered: Int
        var left: (at: Int, length: [Double])?
    }

    public func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        var done = 0
        while done < frames {
            if frame == end { step() }
            let n = min(frames - done, end - frame, Self.block)
            vDSP_vclr(left + done, 1, vDSP_Length(n)); vDSP_vclr(right + done, 1, vDSP_Length(n))
            for b in buses { vDSP_vclr(b, 1, vDSP_Length(n)) }
            if tail != nil { mix(&tail!, n) }
            mix(&deck!, n)
            let a = Double(frame - begin) / Double(end - begin), z = Double(frame + n - begin) / Double(end - begin)
            effects.process(buses, left + done, right + done, n, from: tone.toward(shade, a), to: tone.toward(shade, z))
            limiter.process(left + done, right + done, n)
            frame += n; done += n
            if let t = tail, let out = t.left, Double(frame - out.at) > out.length.max()! { tail = nil }
        }
    }

    private func step() {
        let b = arranger.next(), t = arranger.tracks[b.track], spb = t.length(of: b.beat) * rate, length = 60 / b.bpm * rate
        clock += length; begin = frame; end = Int(clock.rounded()); levels = goal; goal = b.levels; tone = shade; shade = b.tone
        let place = t.place(of: b.beat) * rate - lead
        if deck == nil || b.join != .flow {
            if var old = deck {
                // Ударные и бас меняются за миг до первой доли, остальное доигрывает поверх новой части.
                let ring = b.join == .part ? 0.5 : 2.0
                old.left = (frame, [0.010 * rate, 0.022 * rate, ring * length, 0.010 * rate, 2 * length]); tail = old
            }
            deck = Deck(track: b.track, stems: Layer.allCases.map { Stretcher($0, at: Int(place.rounded()), rate: rate) }, place: place, entered: deck == nil ? -1 << 40 : frame)
        }
        deck!.place = place; deck!.spb = spb; deck!.pace = spb / Double(end - begin)
        if var t = tail { t.pace = t.spb / Double(end - begin); tail = t }
        beats.append((begin + Int(lead), length, b)); if beats.count > 4096 { beats.removeFirst(2048) }
    }

    private func mix(_ d: inout Deck, _ n: Int) {
        for layer in Layer.allCases {
            let i = layer.rawValue, bus = layer == .pad ? 4 : layer == .bass || layer == .band ? 2 : 0, left = buses[bus], right = buses[bus + 1]
            // Молчащий слой не читаем с диска, только держим место.
            guard levels[i] > 0 || goal[i] > 0 else { d.stems[i].skip(to: d.place + d.pace * Double(n)); continue }
            d.stems[i].render(source, track: d.track, place: d.place, pace: d.pace, &l, &r, n)
            func gain(_ f: Int) -> Float {
                let x = Double(f - begin) / Double(end - begin), level = levels[i] + (goal[i] - levels[i]) * x
                // Слой в 3 мс появляется из тишины, чтобы стык не щёлкал.
                let rise = min(1, Double(f - d.entered) / ([0.003, 0.010, 0.020, 0.003, 0.2][i] * rate))
                let fall = d.left.map { max(0, 1 - Double(f - $0.at) / $0.length[i]) } ?? 1
                return Float(level * sin(rise * .pi / 2) * sin(fall * .pi / 2))
            }
            var a = gain(frame), k = (gain(frame + n) - a) / Float(n)
            if n > 48, d.left != nil || frame - d.entered < Int(0.03 * rate) {
                for f in 0..<n { let g = gain(frame + f); left[f] += l[f] * g; right[f] += r[f] * g }
            } else {
                guard a != 0 || k != 0 else { continue }
                var b = a
                vDSP_vrampmuladd(l, 1, &a, &k, left, 1, vDSP_Length(n)); vDSP_vrampmuladd(r, 1, &b, &k, right, 1, vDSP_Length(n))
            }
        }
        d.place += d.pace * Double(n)
    }
}

/// Держит слой в темпе без смены высоты: голова читает файл с обычной скоростью и, когда отстаёт или спешит,
/// перескакивает на похожее место рядом. Темп как у трека - скачков нет, звук точно из файла.
struct Stretcher {
    private let layer: Layer, fade: Int, search: Int, slack: Double, limit: Double
    private var head: Int, from: Int?, faded = 0, loud: Float = 0
    /// Сколько раз пришлось перескочить.
    private(set) var jumps = 0

    init(_ layer: Layer, at head: Int, rate: Double) {
        self.layer = layer; self.head = head
        // Удар короткий, басовая волна длинная. Предел: дальше слой разошёлся бы с остальными на слух.
        switch layer {
        case .drums, .plain: (fade, search, slack, limit) = (Int(rate * 0.004), Int(rate * 0.004), rate * 0.004, rate * 0.012)
        case .bass: (fade, search, slack, limit) = (Int(rate * 0.018), Int(rate * 0.012), rate * 0.008, rate * 0.008)
        case .band, .pad: (fade, search, slack, limit) = (Int(rate * 0.018), Int(rate * 0.010), rate * 0.008, rate * 0.008)
        }
    }

    /// `place` - где голова должна быть сейчас, `pace` - сколько кадров файла на кадр выхода.
    mutating func render(_ s: StemSource, track: Int, place: Double, pace: Double, _ left: inout [Float], _ right: inout [Float], _ n: Int) {
        if from == nil { let miss = place - Double(head); if abs(miss) > slack { jump(s, track, Int(miss.rounded()), forced: abs(miss) > limit) } }
        s.read(track: track, layer: layer, from: head, count: n, &left, &right); head += n
        if layer == .drums || layer == .plain { var p: Float = 0; vDSP_maxmgv(left, 1, &p, vDSP_Length(n)); loud = max(p, loud * 0.995) }
        guard let old = from else { return }
        var a = [Float](repeating: 0, count: n), b = a
        s.read(track: track, layer: layer, from: old, count: n, &a, &b)
        for i in 0..<n { let k = min(1, Float(faded + i) / Float(fade)); left[i] = a[i] + (left[i] - a[i]) * k; right[i] = b[i] + (right[i] - b[i]) * k }
        faded += n; from = faded >= fade ? nil : old + n
    }

    /// Слой молчит: голова просто встаёт туда, где должна быть.
    mutating func skip(to place: Double) { head = Int(place.rounded()); from = nil }

    private mutating func jump(_ s: StemSource, _ track: Int, _ miss: Int, forced: Bool) {
        func mono(_ at: Int, _ n: Int) -> [Float] {
            var a = [Float](repeating: 0, count: n), b = a
            s.read(track: track, layer: layer, from: at, count: n, &a, &b); vDSP.add(a, b, result: &a); return a
        }
        let here = mono(head, fade), first = head + miss - search, there = mono(first, fade + 2 * search)
        // Удар не режем: ждём тишины между ударами, пока слой не разошёлся с остальными.
        if layer == .drums || layer == .plain, !forced, max(vDSP.maximumMagnitude(here), vDSP.maximumMagnitude(there)) > loud * 0.12 { return }
        var score = [Float](repeating: 0, count: 2 * search + 1)
        vDSP_conv(there, 1, here, 1, &score, 1, vDSP_Length(score.count), vDSP_Length(fade))
        var power = vDSP.sumOfSquares(there[0..<fade]), best = search, top = -Float.infinity
        for k in score.indices {
            let v = score[k] / (max(power, 0) + 1e-6).squareRoot()
            if v > top { top = v; best = k }
            if k + fade < there.count { power += there[k + fade] * there[k + fade] - there[k] * there[k] }
        }
        guard first + best != head else { return }
        from = head; faded = 0; head = first + best; jumps += 1
    }
}

extension Arranger.Tone {
    func toward(_ b: Self, _ k: Double) -> Self { .init(bright: bright + (b.bright - bright) * k, drive: drive + (b.drive - drive) * k, rise: rise + (b.rise - rise) * k) }
}

/// Фильтр, перегруз и нарастающий шум. С обычным `Tone` слои просто складываются без изменений.
struct Effects {
    private let rate: Double
    private var low = [Float](repeating: 0, count: 8), noise: UInt32 = 0x2545_F491, hiss = [Float](repeating: 0, count: 4), wet: Float = 0
    init(rate: Double) { self.rate = rate }

    mutating func process(_ b: [UnsafeMutablePointer<Float>], _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, from a: Arranger.Tone, to z: Arranger.Tone) {
        let drive = Float((a.drive + z.drive) / 2), rise = (a.rise + z.rise) / 2, bright = (a.bright + z.bright) / 2
        // От 250 Гц до 18 кГц. Полностью открытый фильтр выключен.
        let cut = 250 * pow(72, bright), k = Float(1 - exp(-2 * .pi * cut / rate)), goal: Float = bright > 0.995 ? 0 : 1
        // Шум поднимается от глухого к яркому.
        let hk = Float(1 - exp(-2 * .pi * (500 + 7500 * rise * rise) / rate)), h0 = Float(a.rise * a.rise * 0.16), h1 = Float(z.rise * z.rise * 0.16)
        for i in 0..<n {
            var x = SIMD2(b[2][i], b[3][i])
            // Перегруз добавляет обертоны, громкость почти та же.
            if drive > 0 { let g = 1 + 3 * drive; x = x + (SIMD2(tanh(x.x * g), tanh(x.y * g)) / (1 + 1.2 * drive) - x) * min(1, drive * 2) }
            x += SIMD2(b[0][i], b[1][i])
            wet += (goal - wet) * 0.002
            var y = x
            // Два звена по 6 дБ на канал. Состояние считается всегда, чтобы включение не щёлкало.
            low[0] += (y.x - low[0]) * k; low[1] += (low[0] - low[1]) * k; low[2] += (y.y - low[2]) * k; low[3] += (low[2] - low[3]) * k
            if wet > 0.0005 { y += (SIMD2(low[1], low[3]) - y) * wet }
            if h0 > 0 || h1 > 0 {
                noise = noise &* 1_664_525 &+ 1_013_904_223; let p = Float(Int32(bitPattern: noise)) / 2_147_483_648
                noise = noise &* 1_664_525 &+ 1_013_904_223; let q = Float(Int32(bitPattern: noise)) / 2_147_483_648
                hiss[0] += (p - hiss[0]) * hk; hiss[1] += (q - hiss[1]) * hk; hiss[2] += (hiss[0] - hiss[2]) * 0.02; hiss[3] += (hiss[1] - hiss[3]) * 0.02
                y += SIMD2(hiss[0] - hiss[2], hiss[1] - hiss[3]) * (h0 + (h1 - h0) * Float(i) / Float(n))
            }
            l[i] = y.x + b[4][i]; r[i] = y.y + b[5][i]
        }
    }
}

/// Мягко прижимает пики выше 0,97: на стыках слои двух частей складываются.
struct Limiter {
    private var gain: Float = 1
    mutating func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        for i in 0..<n {
            let peak = max(abs(l[i]), abs(r[i])) * gain
            // Колено с 0,8: выше него пик сжимается, но до единицы не доходит.
            gain += peak > 0.97 ? (0.97 / peak * gain - gain) * 0.2 : (1 - gain) * 0.0002
            for p in [l, r] { let x = p[i] * gain, a = abs(x); p[i] = a > 0.8 ? (0.8 + 0.2 * tanh((a - 0.8) / 0.2)) * (x < 0 ? -1 : 1) : x }
        }
    }
}
