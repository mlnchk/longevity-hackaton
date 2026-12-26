import Foundation

/// Музыка, которая растёт вместе со счётом. Весь звук синтезируется, аудиофайлов нет.
/// `render` вызывается из аудиопотока, остальные методы можно звать откуда угодно.
public final class Synth: @unchecked Sendable {
    public struct Control: Sendable {
        public var level = 0, fraction = 0.0, lift = 0
        /// Жанр каждой ступени, индекс равен уровню. Где жанра нет, играет техно. Меняется с начала такта.
        public var genres: [Genre] = []
        /// Каденс, шагов в минуту. Один шаг - одна доля.
        public var bpm = 160.0
        /// Голоса собранных редких нот, звучат до конца пробежки.
        public var rares: Set<RareSound> = []
        /// 0 - стоишь, звук глухой. 0,5 - идёшь, ударные мягче. 1 - бежишь.
        public var effort = 1.0
        public var volume = 1.0
    }
    private enum Kind { case kick, snare, clap, hat, sub, bass, stab, pad, pluck, lead, bell, crash, riser
        case tick, keys, flute  // лоу-фай
        case reese              // драм-н-бейс
        case acid               // техно
    }
    private struct Voice {
        var kind = Kind.kick, on = false, t = 0.0, dur = 0.0, f = 0.0, amp = 0.0, pan = 0.0, bright = 0.0
        /// Своё у каждого инструмента: глубина удара бочки, срез шума у снейра, тарелки и щелчка, качание подклада.
        var shape = 0.0
        var room = 1.0, echo = 1.0
        var p1 = 0.0, p2 = 0.0, p3 = 0.0, l1 = 0.0, l2 = 0.0, h1 = 0.0, h2 = 0.0, delay = 0
    }
    private struct Hit { let kind: Kind, f: Double, amp: Double, pan: Double, dur: Double, delay: Int, bright: Double }

    private let sr: Double, lock = NSLock()
    private var shared = Control(), queue: [Hit] = [], wantBar = false
    private var beatOut = 0.0, stageOut = 0

    private var c = Control(), nextVoice = 0, nextRare = 0
    private var bpm = 160.0, step = -1, left = 0.0, active = 0, seed: SeededRandom, noise: UInt32 = 0x1234_5678
    private var duck = 1.0, cutoff = 300.0, lp = [Double](repeating: 0, count: 8), amount = 0.0
    /// 72 голоса трека и 24 голоса редких нот. Голая память: звуковой поток не тратит время на проверки массива.
    private let voices = UnsafeMutablePointer<Voice>.allocate(capacity: 96)
    private var genres: [Genre] = [], swing = 0.0, pump = 1.0, tape = 0.0, wow = 1.0
    private let root: Double, prog: [[Int]], arp: [Int], tune: [[Int?]], bassLine: [Int]
    // Дилей и реверб
    private var dl: [Double], dr: [Double], di = 0
    private var combs: [[Double]], ci: [Int], cf: [Double], aps: [[Double]], ai: [Int]

    private static let minor = [0, 2, 3, 5, 7, 8, 10]

    public init(sampleRate: Double, seed s: UInt64) {
        sr = sampleRate; voices.initialize(repeating: Voice(), count: 96)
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

    deinit { voices.deallocate() }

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

    private func genre(_ stage: Int) -> Genre { stage < genres.count ? genres[stage] : .techno }

    /// `g` задаёт пространство: лоу-фай сухой и близкий, драм-н-бейс в большом зале, техно с дилеем.
    private func play(_ k: Kind, _ f: Double = 0, _ amp: Double, _ dur: Double, pan: Double = 0, delay: Int = 0, bright: Double = 0.5, shape: Double = 0, g: Genre? = nil) {
        for _ in 0..<72 { nextVoice = (nextVoice + 1) % 72; if !voices[nextVoice].on { break } }
        var v = Voice(kind: k, on: true, dur: dur, f: f, amp: amp, pan: pan, bright: bright, shape: shape, p1: seed.unit(), p2: seed.unit(), p3: seed.unit(), delay: delay)
        // Низ всегда начинается с нуля: ровный удар, без щелчка.
        if k == .kick || k == .sub { v.p1 = 0 }
        switch g { case .lofi: v.room = 0.55; v.echo = 0.3; case .dnb: v.room = 1.6; v.echo = 0.9; case .techno: v.room = 0.7; v.echo = 1.3; case nil: break }
        voices[nextVoice] = v
    }

    /// Голоса редких нот живут отдельно: плотный трек их не вытесняет. Чем громче трек, тем громче и они.
    private func playRare(_ k: Kind, _ f: Double, _ amp: Double, _ dur: Double, pan: Double, bright: Double) {
        nextRare = (nextRare + 1) % 24
        voices[72 + nextRare] = Voice(kind: k, on: true, dur: dur, f: f, amp: amp * (1 + 0.11 * Double(active)), pan: pan, bright: bright, p1: 0.1, p2: 0.4, p3: 0.7)
    }

    private func tick() {
        step += 1
        let i = step % 16, s16 = 15 / bpm
        if i == 0 {
            // Новая ступень и новые жанры вступают с первой доли такта.
            let up = c.level > active; active = c.level; genres = c.genres
            // Сетка на всех одна: свинга тем больше, чем больше в треке лоу-фая. Шаги бегуна остаются ровными.
            swing = 0.24 * Double((0...active).reduce(0) { $0 + (genre($1) == .lofi ? 1 : 0) }) / Double(active + 1)
            if up { play(.crash, 0, (0.16 + 0.02 * Double(active)) * (genre(active) == .lofi ? 0.5 : 1), 1.6 + 0.1 * Double(active)); play(.sub, hz(chord, 1), 0.35, 0.7) }
        }
        let L = active, ch = chord, fill = bar % 8 == 7 && i >= 12, br = Double(L) / 10, odd = bar % 2 == 1
        let hush = c.effort < 0.75 ? 0.5 : 1.0
        air(i, L, ch, br, s16)
        if L >= 1 { kick(i, L, odd, fill, br, hush) }
        if L >= 2 { hats(i, L, odd, br, hush) }
        if L >= 3 { sub(i, L, ch, odd, br, s16) }
        if L >= 4 { claps(i, L, odd, fill, hush) }
        if L >= 5 { chords(i, L, ch, br, s16) }
        if L >= 7 { arpeggio(i, L, ch, br, s16) }
        if L >= 8 { rave(i, ch, br, s16) }
        if L >= 9, let n = tune[bar % 2][i].map({ $0 + (bar % 4 == 2 ? 1 : 0) }) {
            melody(genre(9), n, 4, 0.15, s16, pan: -0.1, bright: br)
            if L >= 10 { melody(genre(10), n + 2, 4, 0.085, s16, pan: 0.5, bright: 1); melody(genre(10), n, 5, 0.05, s16 * 0.6, pan: -0.6, bright: 1) }
        }
        if L >= 10 { fullThrottle(i, hush, s16) }
        // Редкие ноты: каждая ведёт свою партию на любой ступени.
        if c.rares.contains(.bells), [0, 3, 6, 10, 12].contains(i) { playRare(.bell, hz(ch + [0, 4, 7, 9, 11][i % 5], 4), 0.2, 0.9, pan: i % 4 == 0 ? 0.5 : -0.5, bright: 0.9) }
        if c.rares.contains(.strings) {
            if i == 0 { for (k, d) in [7, 11, 16].enumerated() { playRare(.pad, hz(ch + d, 3), 0.075, s16 * 16, pan: Double(k) * 0.6 - 0.6, bright: 2) } }
            if i % 2 == 0 { playRare(.stab, hz(ch + (i % 8 < 4 ? 7 : 11), 4), 0.07, s16 * 1.4, pan: 0.4, bright: 0.8) }
        }
        if c.rares.contains(.horn), i == 0 || i == 6 || (i == 12 && bar % 2 == 1) { for d in [0, 4] { playRare(.lead, hz(ch + d + (i == 12 ? 2 : 0), 3), 0.15, s16 * (i == 6 ? 8 : 4.5), pan: d == 0 ? -0.3 : 0.3, bright: 0.1) } }
    }

    // MARK: инструменты по ступеням

    /// 0 Воздух
    private func air(_ i: Int, _ L: Int, _ ch: Int, _ br: Double, _ s16: Double) {
        let amp = 0.07 - 0.002 * Double(L)
        switch genre(0) {
        case .lofi:
            // Электропиано вразбивку и треск пластинки
            if i == 0 { for (k, d) in [0, 4, 6, 9].enumerated() { play(.keys, hz(ch + d, k == 0 ? 2 : 3), amp, s16 * 13, pan: Double(k) * 0.3 - 0.45, delay: Int(Double(k) * 0.018 * sr), bright: 0.3 + 0.5 * br, g: .lofi) } }
            if i == 10 { for (k, d) in [6, 9].enumerated() { play(.keys, hz(ch + d, 3), amp * 0.55, s16 * 5, pan: 0.3 - Double(k) * 0.6, bright: 0.2 + 0.5 * br, g: .lofi) } }
            if seed.unit() < 0.45 { play(.tick, 0, 0.05 + 0.12 * seed.unit(), 0.003, pan: seed.unit() * 1.6 - 0.8, delay: Int(seed.unit() * s16 * sr), shape: 2600, g: .lofi) }
        case .dnb:
            // Высокий широкий подклад и капли с эхом
            if i == 0 { for (k, d) in [4, 8, 11, 14].enumerated() { play(.pad, hz(ch + d, 3), amp * 0.8, s16 * 17, pan: Double(k) * 0.6 - 0.9, bright: 0.5 + br, g: .dnb) } }
            if i == 3 || i == 14 { play(.bell, hz(ch + arp[i] + 7, 4), 0.022, 0.5, pan: i == 3 ? 0.7 : -0.7, bright: 0.3, g: .dnb) }
        case .techno:
            // Тёмный гул, который качает на каждый шаг
            if i == 0 { for (k, d) in [0, 4, 7, 9].enumerated() { play(.pad, hz(ch + d, k == 3 ? 3 : 2), amp, s16 * 17, pan: Double(k) * 0.4 - 0.6, bright: br, shape: 1, g: .techno) } }
        }
    }
    /// 1 Пульс вполсилы, 6 полная бочка. Бочка всегда одна: с 6-й ступени от узора «Пульса» остаётся сухой стук.
    private func kick(_ i: Int, _ L: Int, _ odd: Bool, _ fill: Bool, _ br: Double, _ hush: Double) {
        let full = L >= 6, push = 0.4 + 0.6 * hush
        func hits(_ g: Genre, full: Bool) -> Bool {
            switch g {
            case .lofi: i == 0 || i == 10 || (full && odd && i == 2)
            case .dnb: i == 0 || i == 10 || (full && odd && (i == 2 || i == 11))
            case .techno: i % 4 == 0 && !(full && fill && L < 10)
            }
        }
        let g = genre(full ? 6 : 1)
        if hits(g, full: full) {
            let soft = i == 2 || i == 11 ? 0.7 : 1
            switch g {
            case .lofi: play(.kick, 52, (full ? 0.92 : 0.5 + 0.07 * Double(L)) * push * soft, 0.3, bright: full ? 0.35 : 0.1, shape: 60)
            case .dnb: play(.kick, 54, (full ? 0.95 : 0.48 + 0.07 * Double(L)) * push * soft, 0.21, bright: 0.25 + 0.6 * br, shape: 190)
            case .techno: play(.kick, 46, (full ? 0.95 : 0.4 + 0.06 * Double(L)) * push, full ? 0.32 : 0.26, bright: br, shape: 130)
            }
        }
        if full, hits(genre(1), full: false) { play(.tick, 0, 0.24 * hush, 0.03, pan: 0.35, shape: 2200, g: genre(1)) }
    }
    /// 2 Щелчки
    private func hats(_ i: Int, _ L: Int, _ odd: Bool, _ br: Double, _ hush: Double) {
        switch genre(2) {
        case .lofi:
            if i % 2 == 0 { play(.tick, 0, (i % 4 == 0 ? 0.3 : 0.2) * (0.7 + 0.5 * br) * hush, odd && i == 14 ? 0.12 : 0.03, pan: 0.2, shape: 5200, g: .lofi) }
            else if L >= 5, i == 7 || i == 15 { play(.tick, 0, 0.12 * hush, 0.02, pan: -0.25, shape: 5200, g: .lofi) }
        case .dnb:
            if i % 2 == 0 { play(.hat, 0, (i % 4 == 2 ? 0.12 : 0.08) * (0.7 + 0.5 * br) * hush, 0.03, pan: 0.25, shape: 8500) }
            else if L >= 5 || i % 8 == 7 { play(.hat, 0, (0.04 + 0.04 * br) * hush, 0.02, pan: -0.35, shape: 8500) }
            if L >= 6, i % 4 == 0 { play(.hat, 0, 0.055 * hush, 0.12, pan: -0.2, shape: 5500, g: .dnb) }
        case .techno:
            if i % 2 == 0 { play(.hat, 0, (i % 4 == 2 ? 0.11 + 0.05 * br : 0.05) * hush, i % 4 == 2 ? (L >= 6 ? 0.14 : 0.08) : 0.03, pan: 0.2, shape: 7500) }
            else if L >= 5 { play(.hat, 0, (0.035 + 0.03 * br) * hush, 0.025, pan: -0.25, shape: 7500) }
        }
    }
    /// 3 Бас. Самый низ в треке ведёт только он, остальные басы играют выше.
    private func sub(_ i: Int, _ L: Int, _ ch: Int, _ odd: Bool, _ br: Double, _ s16: Double) {
        switch genre(3) {
        case .lofi:
            let line: [(at: Int, deg: Int, len: Double)] = [(0, 0, 5), (6, 0, 2), (10, odd ? 4 : 0, 3.4), (14, 2, 1.6)]
            if let n = line.first(where: { $0.at == i }), i != 14 || L >= 6 { play(.sub, hz(ch + n.deg, 1), 0.42, s16 * n.len, bright: 0.7) }
        case .dnb:
            if i == 0 { play(.sub, hz(ch, 1), 0.46, s16 * 8.5, bright: 0.2 + 0.3 * br) }
            if i == 10 { play(.sub, hz(ch, 1), 0.46, s16 * (L >= 6 ? 3 : 5), bright: 0.2 + 0.3 * br) }
            if i == 14, L >= 6 { play(.sub, hz(ch + (odd ? 4 : 2), 1), 0.4, s16 * 1.6, bright: 0.3) }
        case .techno:
            if i % 4 == 2 { play(.sub, hz(ch, 1), 0.42 + (L >= 8 ? 0.06 : 0), s16 * 2, bright: br) }
        }
    }
    /// 4 Хлопки
    private func claps(_ i: Int, _ L: Int, _ odd: Bool, _ fill: Bool, _ hush: Double) {
        let g = genre(4)
        switch g {
        case .lofi:
            if i == 8 { play(.snare, 165, 0.5 * hush, 0.22, shape: 2600, g: g); play(.tick, 0, 0.3 * hush, 0.05, shape: 1600, g: g) }
            if L >= 6, i == 15 || (odd && i == 5) { play(.snare, 165, 0.12 * hush, 0.1, shape: 2200, g: g) }
        case .dnb:
            if i == 4 || i == 12 { play(.snare, 205, 0.42 * hush, 0.17, shape: 9500, g: g) }
            if i == 7 || i == 9 || (L >= 6 && i == 15) || (L >= 8 && odd && i == 14) { play(.snare, 225, (L >= 6 ? 0.15 : 0.1) * hush, 0.07, pan: 0.15, shape: 7000, g: g) }
        case .techno:
            if i == 4 || i == 12 { play(.clap, 0, (L >= 6 ? 0.36 : 0.28) * hush, 0.2); if L >= 8 { play(.snare, 190, 0.25 * hush, 0.14, shape: 7000) } }
        }
        if fill { play(.snare, 190, (0.1 + 0.06 * Double(i - 12)) * (g == .lofi ? 0.5 : 1), 0.1, shape: g == .lofi ? 2600 : 7000) }
    }
    /// 5 Аккорды
    private func chords(_ i: Int, _ L: Int, _ ch: Int, _ br: Double, _ s16: Double) {
        let pans = [-0.5, 0.3, -0.2, 0.5]
        switch genre(5) {
        case .lofi:
            if i == 0 || i == 6 || (L >= 8 && i == 12) { for (k, d) in [2, 4, 6, 8].enumerated() { play(.keys, hz(ch + d, 3), 0.085, s16 * (i == 0 ? 5 : 7), pan: pans[k], delay: Int(Double(k) * 0.012 * sr), bright: 0.5 + br, g: .lofi) } }
        case .dnb:
            if i == 3 || i == 9 || (L >= 8 && i == 14) { for (k, d) in [4, 6, 8, 11].enumerated() { play(.stab, hz(ch + d, 3), 0.07, s16 * 5, pan: pans[k] * 1.6, bright: 0.25 + 0.6 * br, g: .dnb) } }
        case .techno:
            if L < 8 ? (i == 2 || i == 7 || i == 10) : (i % 4 == 2 || i == 7 || i == 15) { for (k, d) in [0, 2, 4, 7].enumerated() { play(.stab, hz(ch + d, 3), 0.075, s16 * 2, pan: pans[k], bright: br, g: .techno) } }
        }
    }
    /// 7 Арпеджио
    private func arpeggio(_ i: Int, _ L: Int, _ ch: Int, _ br: Double, _ s16: Double) {
        let side = i % 4 < 2 ? -0.6 : 0.6
        switch genre(7) {
        case .lofi: if i % 4 == 2 || i % 8 == 4 || (L >= 9 && i % 2 == 0) { play(.keys, hz(ch + arp[i], 4), 0.1, s16 * 4, pan: side, bright: 1, g: .lofi) }
        case .dnb: if L >= 9 || i % 8 > 2 { play(.pluck, hz(ch + arp[(i * 3) % 16] + (i >= 8 ? 7 : 0), 4), 0.075, 0.14, pan: side * 1.4, bright: br, g: .dnb) }
        case .techno: if L >= 9 || i % 2 == 0 || i % 8 == 3 { play(.acid, hz(ch + arp[i], 2), i % 4 == 3 ? 0.17 : 0.12, s16 * (i % 8 == 6 ? 1.8 : 0.9), pan: side * 0.4, bright: i % 4 == 3 ? 1 : 0.55, g: .techno) }
        }
    }
    /// 8 Рейв-бас: рычит в середине, низ оставляет ступени 3.
    private func rave(_ i: Int, _ ch: Int, _ br: Double, _ s16: Double) {
        switch genre(8) {
        case .lofi: if [0, 3, 6, 10, 13].contains(i) { play(.bass, hz(ch + (i == 13 ? 4 : 0), 1), 0.55, s16 * 2.6, bright: 0.3) }
        case .dnb: if i == 0 || i == 10 { play(.reese, hz(ch, 1), 0.5, s16 * (i == 0 ? 8.5 : 5), bright: br) }
        case .techno: if i % 4 != 0 { play(.bass, hz(ch + max(0, bassLine[i]), 1), 0.5, s16 * 0.95, bright: 0.4 + 0.6 * br) }
        }
    }
    /// 9 Мелодия
    private func melody(_ g: Genre, _ n: Int, _ oct: Int, _ amp: Double, _ s16: Double, pan: Double, bright: Double) {
        switch g {
        case .lofi: play(.flute, hz(n, oct - 1), amp * 1.3, s16 * 3.4, pan: pan, bright: bright, g: g)
        case .dnb: play(.lead, hz(n, oct), amp * 0.65, s16 * 3.6, pan: pan, bright: bright * 0.6, g: g); play(.bell, hz(n + 7, oct), amp * 0.45, 0.9, pan: -pan, bright: 0.4, g: g)
        case .techno: play(.lead, hz(n, oct), amp, s16 * 2.6, pan: pan, bright: bright)
        }
    }
    /// 10 Полный газ: терция и октава в мелодии, райд, разгон
    private func fullThrottle(_ i: Int, _ hush: Double, _ s16: Double) {
        let g = genre(10)
        switch g {
        case .lofi: play(.tick, 0, (i % 4 == 2 ? 0.34 : 0.2) * hush, 0.05, pan: -0.4, shape: 7500, g: g)
        case .dnb: play(.hat, 0, (i % 4 == 0 ? 0.1 : 0.06) * hush, i % 4 == 0 ? 0.14 : 0.03, pan: -0.4, shape: 6500, g: g)
        case .techno: play(.hat, 0, (i % 4 == 2 ? 0.1 : 0.06) * hush, 0.06, pan: -0.4, shape: 7500)
        }
        if i == 0, bar % (c.lift > 2 ? 4 : 8) == (c.lift > 2 ? 3 : 7) { play(.riser, 0, g == .lofi ? 0.09 : 0.16, s16 * 16) }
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

    @inline(__always) private func high(_ v: inout Voice, _ x: Double, _ fc: Double) -> Double {
        let k = 1 - exp(-2 * .pi * fc / sr); v.h1 += (x - v.h1) * k; let y = x - v.h1; v.h2 += (y - v.h2) * k; return y - v.h2
    }
    /// Длина шестнадцатой в сэмплах. Свинг сдвигает только слабые доли, шаг начинается ровно.
    private func length(_ i: Int) -> Double { 15 / bpm * sr * (i % 4 < 2 ? 1 + swing : 1 - swing) }

    private var phase: Double {
        let k = Double(max(0, step) % 4), at = k < 2 ? k * (1 + swing) : 2 + 2 * swing + (k - 2) * (1 - swing)
        return min(1, max(0, (at + (length(max(0, step)) - left) / (15 / bpm * sr)) / 4))
    }

    public func render(left L: UnsafeMutablePointer<Float>, right R: UnsafeMutablePointer<Float>, frames: Int) {
        if lock.try() {
            c = shared
            for h in queue { play(h.kind, h.f, h.amp, h.dur, pan: h.pan, delay: h.delay, bright: h.bright) }
            queue.removeAll(keepingCapacity: true)
            beatOut = phase; stageOut = active
            lock.unlock()
        }
        let growth = Double(active) / 10
        // Фильтр всего трека открывается со ступенями и внутри ступени, а стоя закрывается.
        let open = 1100 * pow(17, min(1, growth + c.fraction * 0.1))
        let target = c.effort < 0.05 ? 260 : open * (0.4 + 0.6 * c.effort)
        for n in 0..<frames {
            if left <= 0 { bpm += (min(192, max(80, c.bpm)) - bpm) * 0.05; tick(); left += length(step) }
            left -= 1
            // Гул техно приседает на каждый шаг, плёнка лоу-фая плывёт.
            pump += (0.2 + 0.8 * min(1, phase * 1.5) - pump) / (0.006 * sr)
            tape += 1 / sr; if n & 31 == 0 { wow = 1 + 0.0028 * sin(tape * 3.3) + 0.0012 * sin(tape * 8.9) }
            var wl = 0.0, wr = 0.0, kick = 0.0, send = 0.0, echo = 0.0
            for i in 0..<96 where voices[i].on {
                if voices[i].delay > 0 { voices[i].delay -= 1; continue }
                let t = voices[i].t; voices[i].t += 1 / sr
                let end = voices[i].dur * 1.2 + 0.02 - t
                if end < 0 { voices[i].on = false; continue }
                let d = voices[i].dur, b = voices[i].bright, f = voices[i].f, a = voices[i].amp * min(1, end / 0.012), shape = voices[i].shape
                var x = 0.0, s = 0.0, e = 0.0, ducked = true
                switch voices[i].kind {
                case .kick:
                    let env = exp(-t / (d * 0.45)); x = sine(&voices[i].p1, f + shape * exp(-t / 0.022)) * env + (t < 0.004 ? rnd() * 0.5 * b : 0)
                    kick += x * a; duck = min(duck, 1 - 0.65 * a * exp(-t / 0.03)); continue
                case .snare: x = low(&voices[i], rnd(), shape) * exp(-t / (d * 0.43)) + sine(&voices[i].p1, f) * exp(-t / 0.03) * 0.7; s = 0.15; ducked = false
                case .clap:
                    let burst = t < 0.03 ? abs(sin(t * 314)) : exp(-(t - 0.03) / 0.07), w = rnd(); x = (w - low(&voices[i], w, 900)) * burst; s = 0.35; ducked = false
                case .hat: let w = rnd(); x = (w - low(&voices[i], w, shape)) * exp(-t / d); s = 0.05; ducked = false
                case .sub: x = sine(&voices[i].p1, f) * min(1, t / 0.008) * max(0, 1 - pow(t / (d * 1.1), 3)); x += tanh(x * 2) * 0.3 * b
                case .bass:
                    let env = min(1, t / 0.004) * max(0, 1 - t / (d * 1.15)); let q = saw(&voices[i].p1, f * 0.996) + saw(&voices[i].p2, f * 1.004) + saw(&voices[i].p3, f * 2)
                    x = tanh(low(&voices[i], q, 180 + 2600 * b * exp(-t / 0.07)) * 1.2) * env; x = high(&voices[i], x, 150)
                case .stab:
                    let q = saw(&voices[i].p1, f * 0.994) + saw(&voices[i].p2, f) + saw(&voices[i].p3, f * 1.006); x = low(&voices[i], q, 500 + 6500 * b * exp(-t / (d * 0.5))) * min(1, t / 0.004) * exp(-t / (d * 0.5)); s = 0.4
                case .pad:
                    let env = min(1, t / (d * 0.25)) * min(1, max(0, d * 1.2 - t) / (d * 0.3)); let q = saw(&voices[i].p1, f * 0.997) + saw(&voices[i].p2, f * 1.003); x = low(&voices[i], q, 500 + 1800 * b) * env * (1 - shape + shape * pump); s = 0.6
                case .pluck: x = low(&voices[i], saw(&voices[i].p1, f) + (voices[i].p1 > 0.5 ? 0.6 : -0.6), 900 + 7000 * b * exp(-t / 0.05)) * exp(-t / 0.09); s = 0.25; e = 0.5
                case .lead:
                    let vib = 1 + 0.005 * sin(t * 34) * min(1, t / 0.2), env = min(1, t / 0.008) * min(1, max(0, d * 1.15 - t) / (d * 0.4))
                    x = low(&voices[i], saw(&voices[i].p1, f * vib * 0.997) + saw(&voices[i].p2, f * vib * 1.003), 2200 + 4500 * b) * env; s = 0.35; e = 0.4
                case .bell: x = sin(voices[i].p1 * 2 * .pi + 1.6 * b * exp(-t / 0.12) * sine(&voices[i].p2, f * 3)) * exp(-t / (d * 0.3)) * min(1, t / 0.002); voices[i].p1 += f / sr; s = 0.5; e = 0.3; ducked = false
                case .tick: _ = low(&voices[i], rnd(), shape); x = (voices[i].l1 - voices[i].l2) * 2 * exp(-t / d); s = 0.15; ducked = false
                case .keys:
                    let q = f * wow, m = sine(&voices[i].p2, q) * (0.25 + 1.1 * b * exp(-t / 0.18)) + sine(&voices[i].p3, q * 4) * 0.35 * b * exp(-t / 0.03)
                    voices[i].p1 += q / sr; if voices[i].p1 >= 1 { voices[i].p1 -= 1 }
                    x = sin(voices[i].p1 * 2 * .pi + m) * exp(-t / (d * 0.6)) * min(1, t / 0.004) * (1 + 0.22 * sin(tape * 26)); s = 0.4; e = 0.3
                case .flute:
                    let env = min(1, t / 0.035) * min(1, max(0, d * 1.15 - t) / (d * 0.35)), q = f * wow * (1 + 0.006 * sin(t * 32) * min(1, t / 0.25))
                    let y = sine(&voices[i].p1, q); x = (y + 0.35 * y * y * y + low(&voices[i], rnd(), 3000) * 0.25 * b) * env; s = 0.5; e = 0.4
                case .reese:
                    let env = min(1, t / 0.012) * min(1, max(0, d * 1.1 - t) / (d * 0.15)), q = saw(&voices[i].p1, f * 0.991) + saw(&voices[i].p2, f * 1.009) + saw(&voices[i].p3, f * 2.004)
                    x = high(&voices[i], tanh(low(&voices[i], q, 420 + 2600 * b * (0.5 - 0.5 * cos(phase * 2 * .pi))) * 1.6), 150) * env; s = 0.1
                case .acid:
                    // Резонансный фильтр: пила с «кваканьем»
                    let env = min(1, t / 0.003) * min(1, max(0, d * 1.15 - t) / (d * 0.3)), w = 2 * sin(.pi * min(sr / 7, 320 + 3800 * b * exp(-t / 0.075)) / sr)
                    voices[i].l2 += w * voices[i].l1; voices[i].l1 += w * (saw(&voices[i].p1, f) - voices[i].l2 - 0.22 * voices[i].l1)
                    x = high(&voices[i], tanh(voices[i].l2 * 0.9), 170) * env; s = 0.2; e = 0.35
                case .crash: let w = rnd(); x = (w - low(&voices[i], w, 4500)) * exp(-t / (d * 0.35)); s = 0.3; ducked = false
                case .riser: let w = rnd(), u = t / d; x = u < 1 ? (low(&voices[i], w, 300 + 9000 * u * u)) * u * u : 0; ducked = false
                }
                x *= a; if ducked { x *= duck }
                let pan = voices[i].pan
                wl += x * (pan > 0 ? 1 - pan * 0.8 : 1); wr += x * (pan < 0 ? 1 + pan * 0.8 : 1); send += x * s * voices[i].room; echo += x * e * voices[i].echo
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
