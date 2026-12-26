import Foundation

/// Музыка, которая растёт вместе со счётом. Весь звук синтезируется, аудиофайлов нет.
/// `render` вызывается из аудиопотока, остальные методы можно звать откуда угодно.
public final class Synth: @unchecked Sendable {
    public struct Control: Sendable {
        public var level = 0, fraction = 0.0, lift = 0
        /// Каденс, шагов в минуту. Один шаг - одна доля.
        public var bpm = 160.0
        /// Голоса собранных редких нот, звучат до конца пробежки.
        public var rares: Set<RareSound> = []
        /// 0 - стоишь, звук глухой. 0,5 - идёшь, ударные мягче. 1 - бежишь.
        public var effort = 1.0
        public var volume = 1.0
    }
    private enum Kind { case kick, snare, clap, hat, sub, bass, stab, pad, pluck, lead, bell, crash, riser }
    private struct Voice {
        var kind = Kind.kick, on = false, t = 0.0, dur = 0.0, f = 0.0, amp = 0.0, pan = 0.0, bright = 0.0
        var p1 = 0.0, p2 = 0.0, p3 = 0.0, l1 = 0.0, l2 = 0.0, delay = 0
    }
    private struct Hit { let kind: Kind, f: Double, amp: Double, pan: Double, dur: Double, delay: Int, bright: Double }

    private let sr: Double, lock = NSLock()
    private var shared = Control(), queue: [Hit] = [], wantBar = false
    private var beatOut = 0.0, stageOut = 0

    private var c = Control(), voices = [Voice](repeating: Voice(), count: 72 + 24), nextVoice = 0, nextRare = 0
    private var bpm = 160.0, step = -1, left = 0.0, active = 0, seed: SeededRandom, noise: UInt32 = 0x1234_5678
    private var duck = 1.0, cutoff = 300.0, lp = [Double](repeating: 0, count: 8), amount = 0.0
    private let root: Double, prog: [[Int]], arp: [Int], tune: [[Int?]], bassLine: [Int]
    // Дилей и реверб
    private var dl: [Double], dr: [Double], di = 0
    private var combs: [[Double]], ci: [Int], cf: [Double], aps: [[Double]], ai: [Int]

    private static let minor = [0, 2, 3, 5, 7, 8, 10]

    public init(sampleRate: Double, seed s: UInt64) {
        sr = sampleRate
        var r = SeededRandom(s)
        root = 32.703 * pow(2, Double(Int(r.unit() * 8)) / 12)
        let all = [[0, 5, 2, 6], [0, 3, 5, 4], [5, 6, 0, 0], [0, 2, 5, 6], [0, 5, 3, 4]]
        let a = Int(r.unit() * 5); prog = [all[a], all[(a + 1 + Int(r.unit() * 3)) % 5]]
        arp = (0..<16).map { $0 % 4 == 0 ? 0 : [0, 2, 4, 7, 9][Int(r.unit() * 5)] }
        // Мотив на два такта, во второй раз с другим концом: так мелодия запоминается.
        let motif: [Int?] = (0..<16).map { i in i == 0 || (i % 2 == 0 && r.unit() < 0.5) || (i % 4 == 3 && r.unit() < 0.35) ? [4, 7, 6, 4, 2, 8, 9][Int(r.unit() * 7)] : nil }
        let end: [Int?] = (0..<16).map { i in i < 8 ? motif[i] : (i % 2 == 0 && r.unit() < 0.6 ? [7, 9, 11, 6][Int(r.unit() * 4)] : nil) }
        tune = [motif, end]
        bassLine = (0..<16).map { $0 % 4 == 0 ? -1 : (r.unit() < 0.18 ? 7 : 0) }
        seed = r
        dl = .init(repeating: 0, count: Int(sampleRate)); dr = dl
        combs = [1557, 1617, 1491, 1422, 1580, 1640, 1514, 1445].map { .init(repeating: 0, count: Int(Double($0) * sampleRate / 44100)) }
        ci = .init(repeating: 0, count: 8); cf = .init(repeating: 0, count: 8)
        aps = [556, 441, 579, 464].map { .init(repeating: 0, count: Int(Double($0) * sampleRate / 44100)) }; ai = .init(repeating: 0, count: 4)
    }

    // MARK: управление

    public func update(_ change: (inout Control) -> Void) { lock.lock(); change(&shared); lock.unlock() }
    /// Подобранная нота звучит в тональности текущего аккорда и с той стороны, где лежала.
    public func collect(index: Int, pan: Double, record: Bool) {
        lock.lock(); defer { lock.unlock() }
        let ch = chord, up = [0, 2, 4, 7, 9, 11][index % 6]
        if record { for (k, d) in [0, 2, 4, 7, 9, 11, 14].enumerated() { queue.append(Hit(kind: .bell, f: hz(ch + d, 4), amp: 0.2, pan: pan * (1 - Double(k) / 7), dur: 1.4, delay: Int(Double(k) * 0.055 * sr), bright: 1)) } }
        else { queue.append(Hit(kind: .bell, f: hz(ch + up, 4), amp: 0.2, pan: pan, dur: 0.9, delay: 0, bright: 0.6)) }
    }
    /// Редкая нота: взлёт, удар и аккорд нового голоса.
    public func collect(rare: RareSound) {
        lock.lock(); defer { lock.unlock() }
        queue.append(Hit(kind: .crash, f: 0, amp: 0.4, pan: 0, dur: 2.6, delay: 0, bright: 1))
        queue.append(Hit(kind: .sub, f: hz(chord, 1), amp: 0.7, pan: 0, dur: 1.4, delay: 0, bright: 1))
        for (k, d) in [0, 2, 4, 7, 9, 11, 14, 16, 18, 21].enumerated() {
            let kind: Kind = rare == .bells ? .bell : rare == .strings ? .pluck : .lead
            queue.append(Hit(kind: kind, f: hz(chord + d, rare == .horn ? 3 : 4), amp: 0.26, pan: Double(k % 3 - 1) * 0.6, dur: 1.2, delay: Int(Double(k) * 0.07 * sr), bright: 1))
        }
    }
    /// Звуковой маяк ближайшей ноты.
    public func ping(pan: Double, near: Double) { lock.lock(); queue.append(Hit(kind: .bell, f: hz(chord + 14, 4), amp: 0.03 + 0.05 * near, pan: pan, dur: 0.35, delay: 0, bright: 0.2)); lock.unlock() }
    /// Доля внутри шага 0...1 и ступень, которая реально звучит: для анимации.
    public var beat: (phase: Double, level: Int) { lock.lock(); defer { lock.unlock() }; return (beatOut, stageOut) }

    // MARK: секвенсор

    private func hz(_ deg: Int, _ oct: Int) -> Double {
        let o = Int(floor(Double(deg) / 7)), semi = Self.minor[deg - o * 7] + 12 * (o + oct) + min(6, c.lift * 2)
        return root * pow(2, Double(semi) / 12)
    }
    private var bar: Int { max(0, step) / 16 }
    private var chord: Int { prog[(bar / 8) % 2][bar % 4] }

    private func play(_ k: Kind, _ f: Double = 0, _ amp: Double, _ dur: Double, pan: Double = 0, delay: Int = 0, bright: Double = 0.5) {
        for _ in 0..<72 { nextVoice = (nextVoice + 1) % 72; if !voices[nextVoice].on { break } }
        voices[nextVoice] = Voice(kind: k, on: true, dur: dur, f: f, amp: amp, pan: pan, bright: bright, p1: seed.unit(), p2: seed.unit(), p3: seed.unit(), delay: delay)
    }

    /// Голоса редких нот живут отдельно: плотный трек их не вытесняет. Чем громче трек, тем громче и они.
    private func playRare(_ k: Kind, _ f: Double, _ amp: Double, _ dur: Double, pan: Double, bright: Double) {
        nextRare = (nextRare + 1) % 24
        voices[72 + nextRare] = Voice(kind: k, on: true, dur: dur, f: f, amp: amp * (1 + 0.11 * Double(active)), pan: pan, bright: bright, p1: 0.1, p2: 0.4, p3: 0.7)
    }

    private func tick() {
        step += 1
        let i = step % 16, s16 = 15 / bpm
        if i == 0, c.level != active {
            // Новая ступень вступает с первой доли такта.
            if c.level > active { play(.crash, 0, 0.16 + 0.02 * Double(c.level), 1.6 + 0.1 * Double(c.level)); play(.sub, hz(0, 1), 0.5, 0.7) }
            active = c.level
        }
        let L = active, ch = chord, fill = bar % 8 == 7 && i >= 12, br = Double(L) / 10
        let hush = c.effort < 0.75 ? 0.5 : 1.0
        // 0 Воздух
        if i == 0 { for (k, d) in [0, 4, 9, 11].enumerated() { play(.pad, hz(ch + d, k == 0 ? 2 : 3), 0.07 - 0.002 * Double(L), s16 * 17, pan: Double(k) * 0.4 - 0.6, bright: br) } }
        // 1 Пульс: сначала вполсилы и вдвое медленнее, с 6-й ступени прямая бочка на каждый шаг
        if L >= 1, L < 6, i == 0 || (i == 8 && L < 4) || (L >= 4 && i == 10) { play(.kick, 0, (0.5 + 0.07 * Double(L)) * (0.4 + 0.6 * hush), 0.3, bright: br) }
        if L >= 6, i % 4 == 0, !(fill && L < 10) { play(.kick, 0, 0.95 * (0.4 + 0.6 * hush), 0.32, bright: br) }
        // 2 Щелчки
        if L >= 2 {
            if i % 2 == 0 { play(.hat, 0, (i % 4 == 2 ? 0.11 + 0.05 * br : 0.05) * hush, i % 4 == 2 && L >= 6 ? 0.14 : 0.035, pan: 0.2) }
            else if L >= 5 { play(.hat, 0, (0.035 + 0.03 * br) * hush, 0.025, pan: -0.25) }
        }
        // 3 Бас, 8 Рейв-бас
        if L >= 3, L < 8 { if i == 0 || i == 6 || i == 10 || (L >= 6 && i == 14) { play(.sub, hz(ch, 1), 0.42, s16 * (i == 0 ? 5 : 3), bright: br) } }
        if L >= 8, i % 4 != 0 { play(.bass, hz(ch + max(0, bassLine[i]), 1), 0.46, s16 * 0.95, bright: 0.4 + 0.6 * br) }
        if L >= 8, i % 4 == 2 { play(.sub, hz(ch, 1), 0.5, s16 * 2.4) }
        // 4 Хлопки
        if L >= 4, L < 6, i == 8 { play(.clap, 0, 0.36 * hush, 0.2) }
        if L >= 6, i == 4 || i == 12 { play(.clap, 0, 0.36 * hush, 0.2); if L >= 8 { play(.snare, 0, 0.25 * hush, 0.14) } }
        if L >= 4, fill { play(.snare, 0, 0.1 + 0.06 * Double(i - 12), 0.1) }
        // 5 Аккорды
        if L >= 5, L < 8 ? (i == 0 || i == 6 || i == 11) : (i % 4 == 2 || i == 7 || i == 15) {
            for (k, d) in [0, 2, 4, 6].enumerated() { play(.stab, hz(ch + d, 3), 0.075, s16 * (L < 8 ? 3.2 : 2), pan: [-0.5, 0.3, -0.2, 0.5][k], bright: br) }
        }
        // 7 Арпеджио
        if L >= 7, L >= 9 || i % 2 == 0 || i % 8 == 3 { play(.pluck, hz(ch + arp[i], 4), 0.085, 0.16, pan: i % 4 < 2 ? -0.6 : 0.6, bright: br) }
        // 9 Мелодия, 10 Полный газ: терция сверху, райд, октава
        if L >= 9, let n = tune[bar % 2][i] {
            play(.lead, hz(n + (bar % 4 == 2 ? 1 : 0), 4), 0.15, s16 * 2.6, pan: -0.1, bright: br)
            if L >= 10 { play(.lead, hz(n + 2 + (bar % 4 == 2 ? 1 : 0), 4), 0.085, s16 * 2.6, pan: 0.5, bright: 1); play(.lead, hz(n, 5), 0.05, s16 * 1.5, pan: -0.6, bright: 1) }
        }
        if L >= 10 { play(.hat, 0, (i % 4 == 2 ? 0.1 : 0.06) * hush, 0.06, pan: -0.4); if bar % (c.lift > 2 ? 4 : 8) == (c.lift > 2 ? 3 : 7), i == 0 { play(.riser, 0, 0.16, s16 * 16) } }
        // Редкие ноты: каждая ведёт свою партию на любой ступени.
        if c.rares.contains(.bells), [0, 3, 6, 10, 12].contains(i) { playRare(.bell, hz(ch + [0, 4, 7, 9, 11][i % 5], 4), 0.2, 0.9, pan: i % 4 == 0 ? 0.5 : -0.5, bright: 0.9) }
        if c.rares.contains(.strings) {
            if i == 0 { for (k, d) in [7, 11, 16].enumerated() { playRare(.pad, hz(ch + d, 3), 0.075, s16 * 16, pan: Double(k) * 0.6 - 0.6, bright: 2) } }
            if i % 2 == 0 { playRare(.stab, hz(ch + (i % 8 < 4 ? 7 : 11), 4), 0.07, s16 * 1.4, pan: 0.4, bright: 0.8) }
        }
        if c.rares.contains(.horn), i == 0 || i == 6 || (i == 12 && bar % 2 == 1) { for d in [0, 4] { playRare(.lead, hz(ch + d + (i == 12 ? 2 : 0), 3), 0.15, s16 * (i == 6 ? 8 : 4.5), pan: d == 0 ? -0.3 : 0.3, bright: 0.1) } }
    }

    // MARK: звук

    @inline(__always) private func rnd() -> Double { noise ^= noise << 13; noise ^= noise >> 17; noise ^= noise << 5; return Double(Int32(bitPattern: noise)) / 2_147_483_648 }
    @inline(__always) private func saw(_ p: inout Double, _ f: Double) -> Double {
        let dt = f / sr; p += dt; if p >= 1 { p -= 1 }
        var v = 2 * p - 1
        if p < dt { let x = p / dt; v -= x + x - x * x - 1 } else if p > 1 - dt { let x = (p - 1) / dt; v -= x * x + x + x + 1 }
        return v
    }
    @inline(__always) private func sine(_ p: inout Double, _ f: Double) -> Double { p += f / sr; if p >= 1 { p -= 1 }; return sin(p * 2 * .pi) }
    @inline(__always) private func low(_ v: inout Voice, _ x: Double, _ fc: Double) -> Double {
        let k = 1 - exp(-2 * .pi * min(fc, sr * 0.4) / sr); v.l1 += (x - v.l1) * k; v.l2 += (v.l1 - v.l2) * k; return v.l2
    }

    public func render(left L: UnsafeMutablePointer<Float>, right R: UnsafeMutablePointer<Float>, frames: Int) {
        if lock.try() {
            c = shared
            for h in queue { play(h.kind, h.f, h.amp, h.dur, pan: h.pan, delay: h.delay, bright: h.bright) }
            queue.removeAll(keepingCapacity: true)
            let len = 60 / bpm * sr
            beatOut = (Double(max(0, step) % 4) + 1 - self.left / (len / 4)) / 4; stageOut = active
            lock.unlock()
        }
        let growth = Double(active) / 10
        // Фильтр всего трека открывается со ступенями и внутри ступени, а стоя закрывается.
        let open = 1100 * pow(17, min(1, growth + c.fraction * 0.1))
        let target = c.effort < 0.05 ? 260 : open * (0.4 + 0.6 * c.effort)
        for n in 0..<frames {
            if left <= 0 { bpm += (min(192, max(80, c.bpm)) - bpm) * 0.05; tick(); left += 15 / bpm * sr }
            left -= 1
            var wl = 0.0, wr = 0.0, kick = 0.0, send = 0.0, echo = 0.0
            for i in voices.indices where voices[i].on {
                if voices[i].delay > 0 { voices[i].delay -= 1; continue }
                let t = voices[i].t; voices[i].t += 1 / sr
                if t > voices[i].dur * 1.2 + 0.02 { voices[i].on = false; continue }
                let d = voices[i].dur, b = voices[i].bright, f = voices[i].f, a = voices[i].amp
                var x = 0.0, s = 0.0, e = 0.0, ducked = true
                switch voices[i].kind {
                case .kick:
                    let env = exp(-t / (d * 0.45)); x = sine(&voices[i].p1, 46 + 130 * exp(-t / 0.022)) * env + (t < 0.004 ? rnd() * 0.5 * b : 0)
                    kick += x * a; duck = min(duck, 1 - 0.65 * a * exp(-t / 0.03)); continue
                case .snare: x = low(&voices[i], rnd(), 7000) * exp(-t / 0.06) + sine(&voices[i].p1, 190) * exp(-t / 0.03) * 0.7; s = 0.15; ducked = false
                case .clap:
                    let burst = t < 0.03 ? abs(sin(t * 314)) : exp(-(t - 0.03) / 0.07), w = rnd(); x = (w - low(&voices[i], w, 900)) * burst; s = 0.35; ducked = false
                case .hat: let w = rnd(); x = (w - low(&voices[i], w, 7500)) * exp(-t / d); ducked = false
                case .sub: x = sine(&voices[i].p1, f) * min(1, t / 0.008) * max(0, 1 - pow(t / (d * 1.1), 3)); x += tanh(x * 2) * 0.3 * b
                case .bass:
                    let env = min(1, t / 0.004) * max(0, 1 - t / (d * 1.15)); let q = saw(&voices[i].p1, f * 0.996) + saw(&voices[i].p2, f * 1.004) + saw(&voices[i].p3, f * 2)
                    x = tanh(low(&voices[i], q, 180 + 2600 * b * exp(-t / 0.07)) * 1.2) * env
                case .stab:
                    let q = saw(&voices[i].p1, f * 0.994) + saw(&voices[i].p2, f) + saw(&voices[i].p3, f * 1.006); x = low(&voices[i], q, 500 + 6500 * b * exp(-t / (d * 0.5))) * min(1, t / 0.004) * exp(-t / (d * 0.5)); s = 0.4
                case .pad:
                    let env = min(1, t / (d * 0.25)) * min(1, max(0, d * 1.2 - t) / (d * 0.3)); let q = saw(&voices[i].p1, f * 0.997) + saw(&voices[i].p2, f * 1.003); x = low(&voices[i], q, 500 + 1800 * b) * env; s = 0.6
                case .pluck: x = low(&voices[i], saw(&voices[i].p1, f) + (voices[i].p1 > 0.5 ? 0.6 : -0.6), 900 + 7000 * b * exp(-t / 0.05)) * exp(-t / 0.09); s = 0.25; e = 0.5
                case .lead:
                    let vib = 1 + 0.005 * sin(t * 34) * min(1, t / 0.2), env = min(1, t / 0.008) * min(1, max(0, d * 1.15 - t) / (d * 0.4))
                    x = low(&voices[i], saw(&voices[i].p1, f * vib * 0.997) + saw(&voices[i].p2, f * vib * 1.003), 2200 + 4500 * b) * env; s = 0.35; e = 0.4
                case .bell: x = sin(voices[i].p1 * 2 * .pi + 1.6 * b * exp(-t / 0.12) * sine(&voices[i].p2, f * 3)) * exp(-t / (d * 0.3)) * min(1, t / 0.002); voices[i].p1 += f / sr; s = 0.5; e = 0.3; ducked = false
                case .crash: let w = rnd(); x = (w - low(&voices[i], w, 4500)) * exp(-t / (d * 0.35)); s = 0.3; ducked = false
                case .riser: let w = rnd(), u = t / d; x = u < 1 ? (low(&voices[i], w, 300 + 9000 * u * u)) * u * u : 0; ducked = false
                }
                x *= a; if ducked { x *= duck }
                let pan = voices[i].pan
                wl += x * (pan > 0 ? 1 - pan * 0.8 : 1); wr += x * (pan < 0 ? 1 + pan * 0.8 : 1); send += x * s; echo += x * e
            }
            duck += (1 - duck) / (0.09 * sr)
            // Дилей: пинг-понг на три шестнадцатых
            let len = min(dl.count - 1, Int(45 / bpm * sr)), rd = (di - len + dl.count) % dl.count
            let el = dl[rd], er = dr[rd]; dl[di] = echo + er * 0.42; dr[di] = el * 0.9; di = (di + 1) % dl.count
            // Реверб
            var rl = 0.0, rr = 0.0; let inp = (send + (el + er) * 0.15) * 0.2
            for k in 0..<8 { let y = combs[k][ci[k]]; cf[k] += (y - cf[k]) * 0.65; combs[k][ci[k]] = inp + cf[k] * 0.84; ci[k] = (ci[k] + 1) % combs[k].count; if k < 4 { rl += y } else { rr += y } }
            for k in 0..<4 { let y = aps[k][ai[k]], x = k < 2 ? rl : rr, o = y - x * 0.5; aps[k][ai[k]] = x + y * 0.5; ai[k] = (ai[k] + 1) % aps[k].count; if k < 2 { rl = o } else { rr = o } }
            wl += el * 0.6 + rl * 0.7; wr += er * 0.6 + rr * 0.7
            // Общий фильтр (бочку оставляем снаружи, пока бежишь: её должно быть слышно ногами)
            cutoff += (target - cutoff) / (0.25 * sr); amount += (c.effort - amount) / (0.2 * sr)
            let k = 1 - exp(-2 * .pi * min(cutoff, sr * 0.45) / sr)
            lp[0] += (wl - lp[0]) * k; lp[1] += (lp[0] - lp[1]) * k; lp[2] += (wr - lp[2]) * k; lp[3] += (lp[2] - lp[3]) * k
            let g = (0.95 + 0.5 * growth) * c.volume, kk = kick * min(1, amount * 2)
            L[n] = Float(tanh((lp[1] + kk) * g) * 0.9); R[n] = Float(tanh((lp[3] + kk) * g) * 0.9)
        }
    }
}
