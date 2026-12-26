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
    private static let count = Layer.allCases.count, block = 256
    /// У каждого слоя свой голос: барабаны могут идти из одного клипа, а мелодия из другого.
    private var live = [Voice?](repeating: nil, count: count), tails: [Voice] = []
    private var clock = 0.0, end = 0, begin = 0, levels = [Double](repeating: 0, count: count), goal = [Double](repeating: 0, count: count)
    /// Доля слоя, которая идёт в шину солиста.
    private var ahead = [Double](repeating: 0, count: count), aheadGoal = [Double](repeating: 0, count: count)
    private var tone = Arranger.Tone(), shade = Arranger.Tone(), effects: Effects
    private var limiter = Limiter()
    private var l = [Float](repeating: 0, count: block), r = [Float](repeating: 0, count: block)
    /// Шины по два канала: ударные, бас с мелодией, подложка, солист.
    private let buses = (0..<8).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
    deinit { buses.forEach { $0.deallocate() } }

    public init(_ arranger: Arranger, source: StemSource, rate: Double) { self.arranger = arranger; self.source = source; self.rate = rate; effects = Effects(rate: rate); lead = (rate * 0.025).rounded() }

    private struct Voice {
        let layer: Layer, track: Int
        var stem: Stretcher
        /// Место в файле, где должна быть голова чтения, сколько кадров файла приходится на кадр выхода и на долю.
        var place: Double, pace = 1.0, spb = 0.0
        /// Кадр выхода, с которого голос вступает или уходит, и длина ухода.
        let entered: Int
        var left: (at: Int, length: Double)?
        /// Громкость, с которой голос застал дроп: уходит с ней, а не с новой.
        var held: Double?
    }
    /// Кадры внутри доли, на которых ровный бит бьёт ещё раз.
    private var hits: [Int] = []

    public func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        var done = 0
        while done < frames {
            if frame == end { step() }
            if frame == hits.first { hits.removeFirst(); strike() }
            let n = min(frames - done, end - frame, Self.block, (hits.first ?? .max) - frame)
            for b in buses { vDSP_vclr(b, 1, vDSP_Length(n)) }
            for i in tails.indices { mix(&tails[i], n) }
            for i in live.indices where live[i] != nil { mix(&live[i]!, n) }
            let a = Double(frame - begin) / Double(end - begin), z = Double(frame + n - begin) / Double(end - begin)
            effects.process(buses, left + done, right + done, n, from: tone.toward(shade, a), to: tone.toward(shade, z))
            limiter.process(left + done, right + done, n)
            frame += n; done += n
            tails.removeAll { Double(frame - $0.left!.at) > $0.left!.length }
        }
    }

    private func step() {
        let b = arranger.next(), length = 60 / b.bpm * rate
        clock += length; begin = frame; end = Int(clock.rounded()); levels = goal; goal = b.levels; ahead = aheadGoal
        for l in Layer.allCases { aheadGoal[l.rawValue] = l == b.lead ? 1 : 0 }
        // Разгон обрывается на первой доле, а не тает.
        tone = shade; shade = b.tone; if tone.rise > 0.9, shade.rise == 0 { tone = shade }
        let before = levels; if b.drop != nil { levels = goal; tone = shade }
        hits = b.roll > 1 ? (1..<b.roll).map { begin + (end - begin) * $0 / b.roll } : []
        if let d = b.drop, d > 0 { effects.boom(d) }
        if shade.echo > 0, tone.echo == 0 { effects.echo(every: length * 0.75) }
        let out = Double(end - begin)
        for i in tails.indices { tails[i].pace = tails[i].spb / out }
        for layer in Layer.allCases {
            let i = layer.rawValue, s = b.spots[i], t = arranger.tracks[s.track], spb = t.length(of: s.beat) * rate, place = t.place(of: s.beat) * rate - lead
            if live[i] == nil || s.fresh || live[i]!.track != s.track {
                var stem = Stretcher(layer, at: Int(place.rounded()), rate: rate)
                if layer == .bass, let old = live[i], before[i] > 0 { stem.follow(old.stem, source, from: old.track, to: s.track) }
                if var old = live[i], before[i] > 0 {
                    // Ударные и бас меняются за миг до первой доли, остальное доигрывает поверх нового куска.
                    let ring: Double = switch layer { case .drums, .plain: 0.010 * rate; case .bass: 0.022 * rate; case .band: (old.track == s.track ? 0.5 : 1.5) * length; case .solo: length; case .pad: 2 * length }
                    if b.drop != nil { old.held = before[i] }
                    old.left = (frame, b.drop == nil ? ring : min(ring, 0.03 * rate)); old.pace = old.spb / out; tails.append(old)
                }
                live[i] = Voice(layer: layer, track: s.track, stem: stem, place: place, entered: live[i] == nil ? -1 << 40 : frame)
            }
            live[i]!.place = place; live[i]!.spb = spb; live[i]!.pace = spb / out
        }
        beats.append((begin + Int(lead), length, b)); if beats.count > 4096 { beats.removeFirst(2048) }
    }

    /// Ещё один удар ровного бита внутри доли: голос начинает долю сначала.
    private func strike() {
        let i = Layer.plain.rawValue
        guard var old = live[i] else { return }
        let start = beats.last!.beat.spots[i], t = arranger.tracks[start.track], place = t.place(of: start.beat) * rate - lead
        old.left = (frame, 0.010 * rate); if levels[i] > 0 || goal[i] > 0 { tails.append(old) }
        live[i] = Voice(layer: .plain, track: start.track, stem: Stretcher(.plain, at: Int(place.rounded()), rate: rate), place: place, pace: old.pace, spb: old.spb, entered: frame)
    }

    private func mix(_ v: inout Voice, _ n: Int) {
        let i = v.layer.rawValue, bus = switch v.layer { case .drums, .plain: 0; case .bass, .band: 2; case .pad: 4; case .solo: 6 }
        defer { v.place += v.pace * Double(n) }
        // Молчащий слой не читаем с диска, только держим место.
        guard levels[i] > 0 || goal[i] > 0 || v.held != nil else { v.stem.skip(to: v.place + v.pace * Double(n)); return }
        v.stem.render(source, track: v.track, place: v.place, pace: v.pace, &l, &r, n)
        let soft: Double = switch v.layer { case .drums, .plain: 0.003; case .bass: 0.010; case .band, .solo: 0.020; case .pad: 0.2 }
        let rise = soft * rate
        func gain(_ f: Int) -> (all: Float, front: Float) {
            let x = Double(f - begin) / Double(end - begin), level = v.held ?? levels[i] + (goal[i] - levels[i]) * x
            let up = min(1, Double(f - v.entered) / rise), down = v.left.map { max(0, 1 - Double(f - $0.at) / $0.length) } ?? 1
            return (Float(level * sin(up * .pi / 2) * sin(down * .pi / 2)), Float(ahead[i] + (aheadGoal[i] - ahead[i]) * x))
        }
        // На вступлении и уходе громкость считается для каждого кадра, в остальное время она меняется по прямой.
        let hop = v.left != nil || Double(frame - v.entered) < rise + Double(n) ? 1 : n, back = (buses[bus], buses[bus + 1]), fore = (buses[6], buses[7])
        var f = 0
        while f < n {
            let a = gain(frame + f), z = hop == 1 ? a : gain(frame + n), g = (z.all - a.all) / Float(hop), h = (z.front - a.front) / Float(hop)
            for q in 0..<hop {
                let all = a.all + g * Float(q), front = (a.front + h * Float(q)) * all, rest = all - front
                back.0[f + q] += l[f + q] * rest; back.1[f + q] += r[f + q] * rest
                if front != 0 { fore.0[f + q] += l[f + q] * front; fore.1[f + q] += r[f + q] * front }
            }
            f += hop
        }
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
        case .band, .pad, .solo: (fade, search, slack, limit) = (Int(rate * 0.018), Int(rate * 0.010), rate * 0.008, rate * 0.008)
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

    /// Вступает вместо другого голоса: сдвигается на несколько миллисекунд, чтобы волны совпали и бас на стыке не провалился.
    mutating func follow(_ old: Self, _ s: StemSource, from: Int, to: Int) {
        func mono(_ track: Int, _ at: Int, _ n: Int) -> [Float] {
            var a = [Float](repeating: 0, count: n), b = a
            s.read(track: track, layer: layer, from: at, count: n, &a, &b); return vDSP.add(a, b)
        }
        let here = mono(from, old.head, fade), there = mono(to, head - search / 2, fade + search)
        var score = [Float](repeating: 0, count: search + 1)
        vDSP_conv(there, 1, here, 1, &score, 1, vDSP_Length(score.count), vDSP_Length(fade))
        if let k = score.indices.max(by: { score[$0] < score[$1] }), score[k] > 0 { head += k - search / 2 }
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
    func toward(_ b: Self, _ k: Double) -> Self {
        .init(bright: bright + (b.bright - bright) * k, tops: tops + (b.tops - tops) * k, drive: drive + (b.drive - drive) * k, rise: rise + (b.rise - rise) * k, echo: echo + (b.echo - echo) * k)
    }
}

/// Фильтр, верх барабанов, перегруз, нарастающий шум и эхо солиста. С обычным `Tone` слои просто складываются без изменений.
struct Effects {
    private let rate: Double
    private var low = [Float](repeating: 0, count: 8), noise: UInt32 = 0x2545_F491, hiss = [Float](repeating: 0, count: 4), wet: Float = 0
    /// Линия задержки солиста, по кругу. `tail` - сколько кадров эхо ещё слышно.
    private var line = [SIMD2<Float>](repeating: .zero, count: 1 << 15), at = 0, gap = 0, tail = 0, damp = SIMD2<Float>.zero
    /// Удар дропа: сколько кадров прошло, сила и фаза низкого тона.
    private var boomed = Int.max, force: Float = 0, phase = 0.0, crash = SIMD2<Float>.zero
    init(rate: Double) { self.rate = rate }
    /// Низкий удар со спадающим тоном и тарелка из шума. Высоты у него нет, поэтому с тональностью не спорит.
    mutating func boom(_ power: Double) { boomed = 0; force = Float(power); phase = 0 }
    /// Эхо попадает в ритм: повтор через три четверти доли.
    mutating func echo(every frames: Double) { gap = min(line.count - 1, max(1, Int(frames.rounded()))) }

    mutating func process(_ b: [UnsafeMutablePointer<Float>], _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, from a: Arranger.Tone, to z: Arranger.Tone) {
        let drive = Float((a.drive + z.drive) / 2), rise = (a.rise + z.rise) / 2, bright = (a.bright + z.bright) / 2, tops = Float((a.tops + z.tops) / 2), send = Float((a.echo + z.echo) / 2) * 0.3
        // От 250 Гц до 18 кГц. Полностью открытый фильтр выключен.
        let cut = 250 * pow(72, bright), k = Float(1 - exp(-2 * .pi * cut / rate)), goal: Float = bright > 0.995 ? 0 : 1
        let tk = Float(1 - exp(-2 * .pi * 1600 / rate))
        // Шум поднимается от глухого к яркому.
        let hk = Float(1 - exp(-2 * .pi * (500 + 7500 * rise * rise) / rate)), h0 = Float(a.rise * a.rise * 0.16), h1 = Float(z.rise * z.rise * 0.16)
        if send > 0 { tail = Int(rate * 3) }
        for i in 0..<n {
            var x = SIMD2(b[2][i], b[3][i]), hit = SIMD2(b[0][i], b[1][i])
            // Перегруз добавляет обертоны, громкость почти та же.
            if drive > 0 { let g = 1 + 3 * drive; x = x + (SIMD2(tanh(x.x * g), tanh(x.y * g)) / (1 + 1.2 * drive) - x) * min(1, drive * 2) }
            low[4] += (hit.x - low[4]) * tk; low[5] += (low[4] - low[5]) * tk; low[6] += (hit.y - low[6]) * tk; low[7] += (low[6] - low[7]) * tk
            if abs(tops - 1) > 0.001 { let deep = SIMD2(low[5], low[7]); hit = deep + (hit - deep) * tops }
            x += hit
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
            var front = SIMD2(b[6][i], b[7][i])
            if tail > 0, gap > 0 {
                // Повторы меняют сторону и глохнут.
                let old = line[(at - gap) & (line.count - 1)]; damp += (old - damp) * 0.35
                line[at] = SIMD2(front.y, front.x) * send + SIMD2(damp.y, damp.x) * 0.4; at = (at + 1) & (line.count - 1); front += damp
                tail -= 1; if tail == 0 { for q in line.indices { line[q] = .zero }; damp = .zero }
            }
            if boomed < Int(rate * 1.6) {
                let t = Double(boomed) / rate; boomed += 1
                phase += (42 + 70 * exp(-t * 14)) / rate; noise = noise &* 1_664_525 &+ 1_013_904_223
                let low = Float(sin(2 * .pi * phase) * exp(-t * 5) * min(1, t / 0.004)) * 0.42, p = Float(Int32(bitPattern: noise)) / 2_147_483_648
                noise = noise &* 1_664_525 &+ 1_013_904_223; let q = Float(Int32(bitPattern: noise)) / 2_147_483_648
                crash += (SIMD2(p, q) - crash) * 0.35; let air = (SIMD2(p, q) - crash) * Float(exp(-t * 3.5)) * 0.10
                y += (SIMD2(low, low) + air) * force
            }
            l[i] = y.x + b[4][i] + front.x; r[i] = y.y + b[5][i] + front.y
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
