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
        /// Громкость партий 0...1 по порядку `Instrument.band`. Решает `Mix`, синтезатор только исполняет.
        public var layers = SIMD8<Double>(repeating: 1)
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
    private enum Event { case gate(Instrument, Genre, zone: Double), run(speed: Double, cadence: Double, dt: Double) }
    private struct Hit { let kind: Kind, f: Double, amp: Double, pan: Double, dur: Double, delay: Int, bright: Double }

    private let sr: Double, lock = NSLock()
    private var shared = Control(), queue: [Hit] = [], inbox: [Event] = []
    private var beatOut = 0.0, stageOut = 0, chordOut = 0, jamOut: Jam

    private var c = Control(), nextVoice = 0, nextRare = 0
    private var bpm = 160.0, step = -1, left = 0.0, active = 0, seed: SeededRandom, noise: UInt32 = 0x1234_5678
    private var duck = 1.0, cutoff = 300.0, lp = [Double](repeating: 0, count: 8), amount = 0.0
    /// 72 голоса трека и 24 голоса редких нот. Голая память: звуковой поток не тратит время на проверки массива.
    private let voices = UnsafeMutablePointer<Voice>.allocate(capacity: 96)
    /// Живёт в звуковом потоке, снаружи к нему ведут `gate`, `run` и `jam`.
    private var composer: Composer
    /// Яркость тембра 0...1, мягкость ударных и длина шестнадцатой в секундах на текущей доле.
    private var tone = 0.0, hush = 1.0, s16 = 0.1
    private var genres: [Genre] = [], swing = 0.0, pump = 1.0, tape = 0.0, wow = 1.0
    private let key: Int, prog: [[Int]], arp: [Int], tune: [[Int?]], bassLine: [Int]
    // Дилей и реверб
    private var dl: [Double], dr: [Double], di = 0
    private var combs: [[Double]], ci: [Int], cf: [Double], aps: [[Double]], ai: [Int]

    private static let minor = [0, 2, 3, 5, 7, 8, 10]

    /// `usual` - обычная скорость бега этого человека, если известна с прошлых пробежек.
    public init(sampleRate: Double, seed s: UInt64, usual: Double = beginnerPace) {
        sr = sampleRate; voices.initialize(repeating: Voice(), count: 96)
        var r = SeededRandom(s)
        key = 24 + Int(r.unit() * 8)
        let all = [[0, 5, 2, 6], [0, 3, 5, 4], [5, 6, 0, 0], [0, 2, 5, 6], [0, 5, 3, 4]]
        let a = Int(r.unit() * 5); prog = [all[a], all[(a + 1 + Int(r.unit() * 3)) % 5]]
        arp = (0..<16).map { $0 % 4 == 0 ? 0 : [0, 2, 4, 7, 9][Int(r.unit() * 5)] }
        // Мотив на два такта, во второй раз с другим концом: так мелодия запоминается.
        let motif: [Int?] = (0..<16).map { i in i == 0 || (i % 2 == 0 && r.unit() < 0.5) || (i % 4 == 3 && r.unit() < 0.35) ? [4, 7, 6, 4, 2, 8, 9][Int(r.unit() * 7)] : nil }
        let end: [Int?] = (0..<16).map { i in i < 8 ? motif[i] : (i % 2 == 0 && r.unit() < 0.6 ? [7, 9, 11, 6][Int(r.unit() * 4)] : nil) }
        tune = [motif, end]
        bassLine = (0..<16).map { $0 % 4 == 0 ? -1 : (r.unit() < 0.18 ? 7 : 0) }
        seed = r
        composer = Composer(seed: s, key: key, usual: usual); jamOut = Jam(composer)
        dl = .init(repeating: 0, count: Int(sampleRate)); dr = dl
        combs = [1557, 1617, 1491, 1422, 1580, 1640, 1514, 1445].map { .init(repeating: 0, count: Int(Double($0) * sampleRate / 44100)) }
        ci = .init(repeating: 0, count: 8); cf = .init(repeating: 0, count: 8)
        aps = [556, 441, 579, 464].map { .init(repeating: 0, count: Int(Double($0) * sampleRate / 44100)) }; ai = .init(repeating: 0, count: 4)
    }

    deinit { voices.deallocate() }

    // MARK: управление

    public func update(_ change: (inout Control) -> Void) { lock.lock(); change(&shared); lock.unlock() }
    /// Бегун прошёл ворота: партия инструмента вступает с ближайшей доли, и следующие `zone` метров её пишет темп бега.
    /// `zone` не длиннее пути до следующих ворот: новые ворота закрепляют партию раньше.
    /// С первых ворот состав трека задают только они, а `level` остаётся общей энергией.
    public func gate(_ instrument: Instrument, _ genre: Genre, zone: Double = Jam.zone) { lock.lock(); inbox.append(.gate(instrument, genre, zone: zone)); lock.unlock() }
    /// Скорость бегуна, м/с, и каденс, шагов в минуту (0, если нет данных). Звать на каждом шаге игры.
    public func run(speed: Double, cadence: Double = 0, dt: Double) {
        guard dt > 0 else { return }
        lock.lock(); defer { lock.unlock() }
        // Звук на паузе: копим в одно событие, метры не теряются.
        if case .run(let v, let c, let t)? = inbox.last { inbox[inbox.count - 1] = .run(speed: (v * t + speed * dt) / (t + dt), cadence: (c * t + cadence * dt) / (t + dt), dt: t + dt) }
        else { inbox.append(.run(speed: speed, cadence: cadence, dt: dt)) }
    }
    /// Пробежка кончилась, бегун слушает трек: партии звучат целиком, как на обычном беге, незаконченная закрепляется.
    public func replay() { run(speed: jam.usual, dt: 30) }
    /// Что бегун играет сейчас: для экрана.
    public var jam: Jam { lock.lock(); defer { lock.unlock() }; return jamOut }
    /// Подобранная нота звучит в тональности текущего аккорда и с той стороны, где лежала.
    public func collect(index: Int, pan: Double, record: Bool) {
        lock.lock(); defer { lock.unlock() }
        let ch = chordOut, up = [0, 2, 4, 7, 9, 11][index % 6]
        if record { for (k, d) in [0, 2, 4, 7, 9, 11, 14].enumerated() { queue.append(Hit(kind: .bell, f: hz(ch + d, 4), amp: 0.2, pan: pan * (1 - Double(k) / 7), dur: 1.4, delay: Int(Double(k) * 0.055 * sr), bright: 1)) } }
        else { queue.append(Hit(kind: .bell, f: hz(ch + up, 4), amp: 0.2, pan: pan, dur: 0.9, delay: 0, bright: 0.6)) }
    }
    /// Редкая нота: взлёт, удар и аккорд нового голоса.
    public func collect(rare: RareSound) {
        lock.lock(); defer { lock.unlock() }
        queue.append(Hit(kind: .crash, f: 0, amp: 0.4, pan: 0, dur: 2.6, delay: 0, bright: 1))
        queue.append(Hit(kind: .sub, f: hz(chordOut, 1), amp: 0.7, pan: 0, dur: 1.4, delay: 0, bright: 1))
        for (k, d) in [0, 2, 4, 7, 9, 11, 14, 16, 18, 21].enumerated() {
            let kind: Kind = rare == .bells ? .bell : rare == .strings ? .pluck : .lead
            queue.append(Hit(kind: kind, f: hz(chordOut + d, rare == .horn ? 3 : 4), amp: 0.26, pan: Double(k % 3 - 1) * 0.6, dur: 1.2, delay: Int(Double(k) * 0.07 * sr), bright: 1))
        }
    }
    /// Звуковой маяк ближайшей ноты.
    public func ping(pan: Double, near: Double) { lock.lock(); queue.append(Hit(kind: .bell, f: hz(chordOut + 14, 4), amp: 0.03 + 0.05 * near, pan: pan, dur: 0.35, delay: 0, bright: 0.2)); lock.unlock() }
    /// Доля внутри шага 0...1 и ступень, которая реально звучит: для анимации.
    public var beat: (phase: Double, level: Int) { lock.lock(); defer { lock.unlock() }; return (beatOut, stageOut) }

    // MARK: секвенсор

    private func hz(_ deg: Int, _ oct: Int) -> Double {
        let o = Int(floor(Double(deg) / 7)), semi = Self.minor[deg - o * 7] + 12 * (o + oct) + min(6, c.lift * 2)
        return Self.frequency(key + semi)
    }
    private static func frequency(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }
    private var bar: Int { max(0, step) / 16 }
    private var chord: Int { composer.isPlaying ? composer.chord(bar) : prog[(bar / 8) % 2][bar % 4] }

    private func genre(_ stage: Int) -> Genre { stage < genres.count ? genres[stage] : .industrialRock }

    /// `g` задаёт пространство: лоу-фай сухой и близкий, драм-н-бейс в большом зале, техно с дилеем.
    private func play(_ k: Kind, _ f: Double = 0, _ amp: Double, _ dur: Double, pan: Double = 0, delay: Int = 0, bright: Double = 0.5, shape: Double = 0, g: Genre? = nil) {
        for _ in 0..<72 { nextVoice = (nextVoice + 1) % 72; if !voices[nextVoice].on { break } }
        var v = Voice(kind: k, on: true, dur: dur, f: f, amp: amp, pan: pan, bright: bright, shape: shape, p1: seed.unit(), p2: seed.unit(), p3: seed.unit(), delay: delay)
        // Низ всегда начинается с нуля: ровный удар, без щелчка.
        if k == .kick || k == .sub { v.p1 = 0 }
        switch g { case .funk, .garageRock: v.room = 0.55; v.echo = 0.3; case .hyperpop: v.room = 1.6; v.echo = 0.9; case .industrialRock, .orchestral: v.room = 0.7; v.echo = 1.3; case nil: break }
        voices[nextVoice] = v
    }

    /// Голоса редких нот живут отдельно: плотный трек их не вытесняет. Чем громче трек, тем громче и они.
    private func playRare(_ k: Kind, _ f: Double, _ amp: Double, _ dur: Double, pan: Double, bright: Double) {
        nextRare = (nextRare + 1) % 24
        voices[72 + nextRare] = Voice(kind: k, on: true, dur: dur, f: f, amp: amp * (1 + 0.11 * Double(active)), pan: pan, bright: bright, p1: 0.1, p2: 0.4, p3: 0.7)
    }

    private func tick() {
        step += 1
        let i = step % 16
        if i == 0 {
            // Новая ступень и новые жанры вступают с первой доли такта.
            let up = c.level > active; active = c.level; genres = c.genres
            // Сетка на всех одна: свинга тем больше, чем больше в треке лоу-фая. Шаги бегуна остаются ровными.
            let mix = composer.isPlaying ? composer.parts.map(\.genre) : (0...active).map(genre)
            swing = 0.24 * Double(mix.count { $0 == .funk }) / Double(mix.count)
            if up { play(.crash, 0, (0.16 + 0.02 * Double(active)) * (genre(active) == .funk ? 0.5 : 1), 1.6 + 0.1 * Double(active)); play(.sub, hz(chord, 1), 0.35, 0.7) }
        }
        let L = active
        s16 = 15 / bpm; hush = c.effort < 0.75 ? 0.5 : 1
        let opened = composer.opened, writing = composer.live != nil, notes = composer.step(i, bar: bar), ch = chord
        if composer.isPlaying {
            tone = 0.3 + 0.07 * Double(L)
            // Ворота открылись - удар, партия закрепилась - тихий всплеск.
            if composer.opened > opened { play(.crash, 0, 0.2, 1.8) } else if writing, composer.live == nil { play(.crash, 0, 0.09, 1.8) }
            air(composer.home ?? .industrialRock, i, L, ch)
            for n in notes where c.layers[n.role.rawValue] > 0.02 { sound(n, gain: (composer.live == nil ? 1 : n.live ? 1.25 : 0.85) * c.layers[n.role.rawValue]) }
        } else {
            tone = Double(L) / 10
            stages(i, L, ch)
        }
        // Редкие ноты: каждая ведёт свою партию на любой ступени.
        if c.rares.contains(.bells), [0, 3, 6, 10, 12].contains(i) { playRare(.bell, hz(ch + [0, 4, 7, 9, 11][i % 5], 4), 0.2, 0.9, pan: i % 4 == 0 ? 0.5 : -0.5, bright: 0.9) }
        if c.rares.contains(.strings) {
            if i == 0 { for (k, d) in [7, 11, 16].enumerated() { playRare(.pad, hz(ch + d, 3), 0.075, s16 * 16, pan: Double(k) * 0.6 - 0.6, bright: 2) } }
            if i % 2 == 0 { playRare(.stab, hz(ch + (i % 8 < 4 ? 7 : 11), 4), 0.07, s16 * 1.4, pan: 0.4, bright: 0.8) }
        }
        if c.rares.contains(.horn), i == 0 || i == 6 || (i == 12 && bar % 2 == 1) { for d in [0, 4] { playRare(.lead, hz(ch + d + (i == 12 ? 2 : 0), 3), 0.15, s16 * (i == 6 ? 8 : 4.5), pan: d == 0 ? -0.3 : 0.3, bright: 0.1) } }
    }

    // MARK: чем это звучит

    /// Единственное место, где ноты превращаются в звук. Банк сэмплов заменит эту функцию.
    private func sound(_ n: Note, gain: Double = 1) {
        let g = n.genre, f = Self.frequency(n.pitch + min(6, c.lift * 2)), v = n.velocity * gain, d = n.length * s16, late = Int(n.late * s16 * sr)
        switch n.role {
        case .kick:
            let full = tone >= 0.6, push = (0.4 + 0.6 * hush) * v
            switch g {
            case .funk, .garageRock: play(.kick, 52, (full ? 0.92 : 0.5 + 0.7 * tone) * push, 0.3, bright: full ? 0.35 : 0.1, shape: 60)
            case .hyperpop: play(.kick, 54, (full ? 0.95 : 0.48 + 0.7 * tone) * push, 0.21, bright: 0.25 + 0.6 * tone, shape: 190)
            case .industrialRock, .orchestral: play(.kick, 46, (full ? 0.95 : 0.4 + 0.6 * tone) * push, full ? 0.32 : 0.26, bright: tone, shape: 130)
            }
        case .hats:
            let open = n.length >= 2
            switch g {
            case .funk, .garageRock: play(.tick, 0, 0.3 * (0.7 + 0.5 * tone) * hush * v, open ? 0.12 : 0.03, pan: n.pan, shape: 5200, g: g)
            case .hyperpop: play(.hat, 0, 0.12 * (0.7 + 0.5 * tone) * hush * v, open ? 0.12 : 0.03, pan: n.pan, shape: open ? 5500 : 8500, g: open ? g : nil)
            case .industrialRock, .orchestral: play(.hat, 0, (0.11 + 0.05 * tone) * hush * v, open ? (tone >= 0.6 ? 0.14 : 0.08) : 0.03, pan: n.pan, shape: 7500)
            }
        case .claps:
            // Тихие удары - призраки и сбивки, у них короткий снейр.
            let main = n.velocity >= 0.75
            switch g {
            case .funk, .garageRock: play(.snare, 165, (main ? 0.5 : 0.3) * hush * v, main ? 0.22 : 0.1, shape: main ? 2600 : 2200, g: g); if main { play(.tick, 0, 0.3 * hush * v, 0.05, shape: 1600, g: g) }
            case .hyperpop: play(.snare, main ? 205 : 225, (main ? 0.42 : 0.33) * hush * v, main ? 0.17 : 0.07, pan: main ? 0 : 0.15, shape: main ? 9500 : 7000, g: g)
            case .industrialRock, .orchestral: if main { play(.clap, 0, (tone >= 0.6 ? 0.36 : 0.28) * hush * v, 0.2) }; if !main || tone >= 0.8 { play(.snare, 190, (main ? 0.25 : 0.33) * hush * v, main ? 0.14 : 0.1, shape: 7000) }
            }
        case .bass: low(n, gain: gain); growl(n, gain: gain * (0.4 + 0.6 * tone))
        case .chords:
            switch g {
            case .funk, .garageRock: play(.keys, f, 0.085 * v, d, pan: n.pan, delay: late, bright: 0.5 + tone, g: g)
            case .hyperpop: play(.stab, f, 0.07 * v, d, pan: n.pan * 1.6, delay: late, bright: 0.25 + 0.6 * tone, g: g)
            case .industrialRock, .orchestral: play(.stab, f, 0.075 * v, d, pan: n.pan, delay: late, bright: tone, g: g)
            }
        case .arpeggio:
            switch g {
            case .funk, .garageRock: play(.keys, f, 0.1 * v, max(d, s16 * 3), pan: n.pan, bright: 1, g: g)
            case .hyperpop: play(.pluck, f, 0.075 * v, 0.14, pan: n.pan * 1.4, bright: tone, g: g)
            case .industrialRock, .orchestral: play(.acid, f, 0.16 * v, d, pan: n.pan * 0.4, bright: n.velocity > 0.85 ? 1 : 0.55, g: g)
            }
        case .melody:
            switch g {
            case .funk, .garageRock: play(.flute, f, 0.19 * v, d, pan: n.pan, bright: tone, g: g)
            case .hyperpop: play(.lead, f, 0.1 * v, d, pan: n.pan, bright: tone * 0.6, g: g); play(.bell, f * 2, 0.065 * v, 0.9, pan: -n.pan, bright: 0.4, g: g)
            case .industrialRock, .orchestral: play(.lead, f, 0.15 * v, d, pan: n.pan, bright: tone)
            }
        }
    }
    /// Самый низ в треке ведёт только он.
    private func low(_ n: Note, gain: Double = 1) {
        let f = Self.frequency(n.pitch + min(6, c.lift * 2)), v = n.velocity * gain
        play(.sub, f, (n.genre == .hyperpop ? 0.46 : 0.44) * v, s16 * n.length, bright: n.genre == .hyperpop ? 0.2 + 0.3 * tone : n.genre == .funk || n.genre == .garageRock ? 0.7 : tone)
    }
    /// Середина баса: рычит, а низ оставляет `low`.
    private func growl(_ n: Note, gain: Double = 1) {
        let f = Self.frequency(n.pitch + min(6, c.lift * 2)), v = n.velocity * gain, d = s16 * n.length
        switch n.genre {
        case .funk, .garageRock: play(.bass, f, 0.55 * v, d, bright: 0.3)
        case .hyperpop: play(.reese, f, 0.5 * v, d, bright: tone)
        case .industrialRock, .orchestral: play(.bass, f, 0.5 * v, d, bright: 0.4 + 0.6 * tone)
        }
    }
    /// Фон: звучит всегда, ворот не ждёт.
    private func air(_ g: Genre, _ i: Int, _ L: Int, _ ch: Int) {
        let amp = 0.07 - 0.002 * Double(L)
        switch g {
        case .funk, .garageRock:
            // Электропиано вразбивку и треск пластинки
            if i == 0 { for (k, d) in [0, 4, 6, 9].enumerated() { play(.keys, hz(ch + d, k == 0 ? 2 : 3), amp, s16 * 13, pan: Double(k) * 0.3 - 0.45, delay: Int(Double(k) * 0.018 * sr), bright: 0.3 + 0.5 * tone, g: g) } }
            if i == 10 { for (k, d) in [6, 9].enumerated() { play(.keys, hz(ch + d, 3), amp * 0.55, s16 * 5, pan: 0.3 - Double(k) * 0.6, bright: 0.2 + 0.5 * tone, g: g) } }
            if seed.unit() < 0.45 { play(.tick, 0, 0.05 + 0.12 * seed.unit(), 0.003, pan: seed.unit() * 1.6 - 0.8, delay: Int(seed.unit() * s16 * sr), shape: 2600, g: g) }
        case .hyperpop:
            // Высокий широкий подклад и капли с эхом
            if i == 0 { for (k, d) in [4, 8, 11, 14].enumerated() { play(.pad, hz(ch + d, 3), amp * 0.8, s16 * 17, pan: Double(k) * 0.6 - 0.9, bright: 0.5 + tone, g: g) } }
            if i == 3 || i == 14 { play(.bell, hz(ch + arp[i] + 7, 4), 0.022, 0.5, pan: i == 3 ? 0.7 : -0.7, bright: 0.3, g: g) }
        case .industrialRock, .orchestral:
            // Тёмный гул, который качает на каждый шаг
            if i == 0 { for (k, d) in [0, 4, 7, 9].enumerated() { play(.pad, hz(ch + d, k == 3 ? 3 : 2), amp, s16 * 17, pan: Double(k) * 0.4 - 0.6, bright: tone, shape: 1, g: g) } }
        }
    }

    // MARK: трек по ступеням, пока ворот не было

    private func hit(_ stage: Int, _ i: Role, _ velocity: Double, _ length: Double = 1, pan: Double = 0) -> Note { Note(role: i, genre: genre(stage), velocity: velocity, length: length, pan: pan) }
    private func note(_ stage: Int, _ i: Role, _ deg: Int, _ oct: Int, _ velocity: Double, _ length: Double = 1, late: Double = 0, pan: Double = 0) -> Note {
        let o = Int(floor(Double(deg) / 7))
        return Note(role: i, genre: genre(stage), pitch: key + Self.minor[deg - o * 7] + 12 * (o + oct), velocity: velocity, length: length, late: late, pan: pan)
    }
    private func stages(_ i: Int, _ L: Int, _ ch: Int) {
        let fill = bar % 8 == 7 && i >= 12, odd = bar % 2 == 1
        air(genre(0), i, L, ch)
        if L >= 1 { kick(i, L, odd, fill) }
        if L >= 2 { hats(i, L, odd) }
        if L >= 3 { sub(i, L, ch, odd) }
        if L >= 4 { claps(i, L, odd, fill) }
        if L >= 5 { chords(i, L, ch) }
        if L >= 7 { arpeggio(i, L, ch) }
        if L >= 8 { rave(i, ch) }
        if L >= 9, let n = tune[bar % 2][i].map({ $0 + (bar % 4 == 2 ? 1 : 0) }) {
            func oct(_ s: Int) -> Int { genre(s) == .funk ? 3 : 4 }
            sound(note(9, .melody, n, oct(9), 1, 2.6, pan: -0.1))
            if L >= 10 { sound(note(10, .melody, n + 2, oct(10), 0.57, 2.6, pan: 0.5)); sound(note(10, .melody, n, oct(10) + 1, 0.33, 1.6, pan: -0.6)) }
        }
        if L >= 10 { fullThrottle(i) }
    }
    /// 1 Пульс вполсилы, 6 полная бочка. Бочка всегда одна: с 6-й ступени от узора «Пульса» остаётся сухой стук.
    private func kick(_ i: Int, _ L: Int, _ odd: Bool, _ fill: Bool) {
        let full = L >= 6
        func hits(_ g: Genre, full: Bool) -> Bool {
            switch g {
            case .funk, .garageRock: i == 0 || i == 10 || (full && odd && i == 2)
            case .hyperpop: i == 0 || i == 10 || (full && odd && (i == 2 || i == 11))
            case .industrialRock, .orchestral: i % 4 == 0 && !(full && fill && L < 10)
            }
        }
        if hits(genre(full ? 6 : 1), full: full) { sound(hit(full ? 6 : 1, .kick, i == 2 || i == 11 ? 0.7 : 1)) }
        if full, hits(genre(1), full: false) { play(.tick, 0, 0.24 * hush, 0.03, pan: 0.35, shape: 2200, g: genre(1)) }
    }
    /// 2 Щелчки
    private func hats(_ i: Int, _ L: Int, _ odd: Bool) {
        let ghost = L >= 5
        switch genre(2) {
        case .funk, .garageRock:
            if i % 2 == 0 { sound(hit(2, .hats, i % 4 == 0 ? 1 : 0.67, odd && i == 14 ? 2 : 1, pan: 0.2)) }
            else if ghost, i == 7 || i == 15 { sound(hit(2, .hats, 0.4, pan: -0.25)) }
        case .hyperpop:
            if i % 2 == 0 { sound(hit(2, .hats, i % 4 == 2 ? 1 : 0.67, pan: 0.25)) } else if ghost || i % 8 == 7 { sound(hit(2, .hats, 0.45, pan: -0.35)) }
            if L >= 6, i % 4 == 0 { sound(hit(2, .hats, 0.42, 2, pan: -0.2)) }
        case .industrialRock, .orchestral:
            if i % 2 == 0 { sound(hit(2, .hats, i % 4 == 2 ? 1 : 0.4, i % 4 == 2 ? 2 : 1, pan: 0.2)) } else if ghost { sound(hit(2, .hats, 0.38, pan: -0.25)) }
        }
    }
    /// 3 Бас
    private func sub(_ i: Int, _ L: Int, _ ch: Int, _ odd: Bool) {
        switch genre(3) {
        case .funk, .garageRock:
            let line: [(at: Int, deg: Int, len: Double)] = [(0, 0, 5), (6, 0, 2), (10, odd ? 4 : 0, 3.4), (14, 2, 1.6)]
            if let n = line.first(where: { $0.at == i }), i != 14 || L >= 6 { low(note(3, .bass, ch + n.deg, 1, 0.95, n.len)) }
        case .hyperpop:
            if i == 0 { low(note(3, .bass, ch, 1, 1, 8.5)) }
            if i == 10 { low(note(3, .bass, ch, 1, 1, L >= 6 ? 3 : 5)) }
            if i == 14, L >= 6 { low(note(3, .bass, ch + (odd ? 4 : 2), 1, 0.87, 1.6)) }
        case .industrialRock, .orchestral:
            if i % 4 == 2 { low(note(3, .bass, ch, 1, L >= 8 ? 1.08 : 0.95, 2)) }
        }
    }
    /// 4 Хлопки
    private func claps(_ i: Int, _ L: Int, _ odd: Bool, _ fill: Bool) {
        switch genre(4) {
        case .funk, .garageRock: if i == 8 { sound(hit(4, .claps, 1)) }; if L >= 6, i == 15 || (odd && i == 5) { sound(hit(4, .claps, 0.4)) }
        case .hyperpop:
            if i == 4 || i == 12 { sound(hit(4, .claps, 1)) }
            if i == 7 || i == 9 || (L >= 6 && i == 15) || (L >= 8 && odd && i == 14) { sound(hit(4, .claps, L >= 6 ? 0.45 : 0.3)) }
        case .industrialRock, .orchestral: if i == 4 || i == 12 { sound(hit(4, .claps, 1)) }
        }
        if fill { sound(hit(4, .claps, 0.3 + 0.14 * Double(i - 12))) }
    }
    /// 5 Аккорды
    private func chords(_ i: Int, _ L: Int, _ ch: Int) {
        let (hit, tones, len): (Bool, [Int], Double) = switch genre(5) {
        case .funk, .garageRock: (i == 0 || i == 6 || (L >= 8 && i == 12), [2, 4, 6, 8], i == 0 ? 5 : 7)
        case .hyperpop: (i == 3 || i == 9 || (L >= 8 && i == 14), [4, 6, 8, 11], 5)
        case .industrialRock, .orchestral: (L < 8 ? (i == 2 || i == 7 || i == 10) : (i % 4 == 2 || i == 7 || i == 15), [0, 2, 4, 7], 2)
        }
        if hit { for (k, d) in tones.enumerated() { sound(note(5, .chords, ch + d, 3, 1, len, late: genre(5) == .funk ? Double(k) * 0.13 : 0, pan: [-0.5, 0.3, -0.2, 0.5][k])) } }
    }
    /// 7 Арпеджио
    private func arpeggio(_ i: Int, _ L: Int, _ ch: Int) {
        let side = i % 4 < 2 ? -0.6 : 0.6
        switch genre(7) {
        case .funk, .garageRock: if i % 4 == 2 || i % 8 == 4 || (L >= 9 && i % 2 == 0) { sound(note(7, .arpeggio, ch + arp[i], 4, 1, 4, pan: side)) }
        case .hyperpop: if L >= 9 || i % 8 > 2 { sound(note(7, .arpeggio, ch + arp[(i * 3) % 16] + (i >= 8 ? 7 : 0), 4, 1, pan: side)) }
        case .industrialRock, .orchestral: if L >= 9 || i % 2 == 0 || i % 8 == 3 { sound(note(7, .arpeggio, ch + arp[i], 2, i % 4 == 3 ? 1 : 0.75, i % 8 == 6 ? 1.8 : 0.9, pan: side)) }
        }
    }
    /// 8 Рейв-бас
    private func rave(_ i: Int, _ ch: Int) {
        switch genre(8) {
        case .funk, .garageRock: if [0, 3, 6, 10, 13].contains(i) { growl(note(8, .bass, ch + (i == 13 ? 4 : 0), 1, 1, 2.6)) }
        case .hyperpop: if i == 0 || i == 10 { growl(note(8, .bass, ch, 1, 1, i == 0 ? 8.5 : 5)) }
        case .industrialRock, .orchestral: if i % 4 != 0 { growl(note(8, .bass, ch + max(0, bassLine[i]), 1, 1, 0.95)) }
        }
    }
    /// 10 Полный газ: райд и разгон
    private func fullThrottle(_ i: Int) {
        let g = genre(10), strong = g == .hyperpop ? i % 4 == 0 : i % 4 == 2
        sound(hit(10, .hats, strong ? 0.8 : 0.45, pan: -0.4))
        if i == 0, bar % (c.lift > 2 ? 4 : 8) == (c.lift > 2 ? 3 : 7) { play(.riser, 0, g == .funk ? 0.09 : 0.16, s16 * 16) }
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
            for e in inbox { switch e { case .gate(let i, let g, let z): composer.gate(i, g, zone: z); case .run(let v, let c, let t): composer.run(speed: v, cadence: c, dt: t) } }
            inbox.removeAll(keepingCapacity: true)
            beatOut = phase; stageOut = active; chordOut = chord; jamOut = Jam(composer)
            lock.unlock()
        }
        let growth = Double(active) / 10
        // Фильтр всего трека открывается со ступенями и внутри ступени, а стоя закрывается.
        // С воротами его ещё ведёт темп бега: это слышно раньше, чем сменится такт.
        let open = 1100 * pow(17, min(1, composer.isPlaying ? 0.4 + 0.5 * growth + 0.12 * Double(composer.pace.stride.rawValue - 2) + (composer.pace.trend == .rising ? 0.12 : 0) : growth + c.fraction * 0.1))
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
