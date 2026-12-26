import Foundation

/// Место в составе. На каждое одна партия, поэтому трек не превращается в кашу.
enum Role: Int, CaseIterable, Sendable { case kick, hats, claps, bass, chords, arpeggio, melody
    var isDrum: Bool { rawValue <= Self.claps.rawValue }
    /// `nil` у «Полного газа»: он обновляет самую старую партию.
    init?(_ i: Instrument) {
        switch i { case .pulse, .kick: self = .kick; case .clicks: self = .hats; case .claps: self = .claps; case .bass, .rave: self = .bass; case .chords: self = .chords; case .arp: self = .arpeggio; case .lead: self = .melody; case .full: return nil }
    }
}

/// Одна нота партии: что сыграть и как. Чем это звучит, решает `Synth.sound`.
struct Note: Equatable, Sendable {
    var role: Role, genre: Genre
    /// Высота в MIDI. У ударных 0.
    var pitch = 0
    /// Сила 0...1. Длина и опоздание в шестнадцатых.
    var velocity = 1.0, length = 1.0, late = 0.0, pan = 0.0
    /// Партию бегун играет прямо сейчас.
    var live = false
}

/// Композитор: ворота дают инструмент, темп бега пишет его партию, партия закрепляется в луп.
/// Здесь решается, какие ноты и когда звучат. Одинаковые ворота и бег дают одинаковый трек.
struct Composer: Sendable {
    static let bars = 4

    /// Бег в одну шестнадцатую: из этого и состоит запись.
    struct Moment: Equatable, Sendable {
        /// 0...9: звучат все доли партии, чей порог не выше.
        var density = 3
        /// Сколько шестнадцатых длится ускорение, 0 - его нет.
        var climb = 0
        var falling = false
    }
    /// Заготовка партии: порог каждой доли (`nil` - не звучит) и рисунок высот.
    struct Sheet: Sendable { var steps: [Int?], motif: [Int], octave: Int }
    struct Loop: Sendable { let instrument: Instrument, role: Role, genre: Genre, sheet: Sheet; var take: [Moment] }

    private(set) var pace: Pace
    /// Сыгранные партии. На инструмент одна: повтор заменяет старую.
    private(set) var loops: [Loop] = []
    /// Партия, которую бегун играет сейчас, и сколько метров он с ней пробежал.
    private(set) var live: Loop?, metres = 0.0, zone = Jam.zone
    /// Жанр первых ворот: в нём звучит фон.
    private(set) var home: Genre?
    /// Сколько ворот вступило.
    var opened: Int { taken.count }
    var isPlaying: Bool { live != nil || !loops.isEmpty }
    /// Звучащие партии вместе с той, что пишется.
    var parts: [Loop] { loops + (live.map { [$0] } ?? []) }

    private var pending: (Instrument, Genre, zone: Double)?, taken: [Role] = [], prog: [[Int]] = [], quarter = -1, climb = 0
    private let seed: UInt64, key: Int
    private var out: [Note] = []

    /// `key` - тоника в MIDI.
    init(seed: UInt64, key: Int, usual: Double = beginnerPace) { self.seed = seed; self.key = key; pace = Pace(usual: usual); out.reserveCapacity(48) }

    // MARK: бег

    /// Партия вступит с ближайшей доли.
    /// Каждая четверть `zone` метров пишет свой такт лупа.
    mutating func gate(_ i: Instrument, _ g: Genre, zone: Double = Jam.zone) { pending = (i, g, max(1, zone)) }

    mutating func run(speed: Double, cadence: Double, dt: Double) {
        pace.update(speed: speed, cadence: cadence, dt: dt)
        // Стоим: запись ждёт.
        if live != nil, pace.stride != .still { metres += speed * dt }
    }

    private var moment: Moment {
        let d = [1, 3, 5, 7, 9][pace.stride.rawValue]
        return Moment(density: pace.trend == .falling ? max(1, d - 2) : d, climb: climb, falling: pace.trend == .falling)
    }

    /// Ступень лада, на которой стоит аккорд такта.
    func chord(_ bar: Int) -> Int { prog.isEmpty ? 0 : prog[(bar / 4) % prog.count][bar % 4] }

    /// Ноты одной шестнадцатой. Зовётся по порядку на каждую долю.
    mutating func step(_ i: Int, bar: Int) -> [Note] {
        climb = pace.trend == .rising ? climb + 1 : 0
        if i % 4 == 0, let p = pending { pending = nil; lock(); zone = p.zone; open(p.0, p.1) }
        if metres >= zone { lock() }
        let now = moment
        if live != nil {
            let q = min(Self.bars - 1, Int(metres / zone * Double(Self.bars)))
            if q != quarter {
                // До конца зоны ещё не дошли: оставшиеся такты пока такие же.
                quarter = q; let plain = Moment(density: now.density, falling: now.falling)
                for k in q * 16 ..< Self.bars * 16 { live!.take[k] = plain }
            }
            if pace.stride != .still { live!.take[q * 16 + i] = now }
        }
        out.removeAll(keepingCapacity: true)
        // Закреплённый луп играет записанное. На шаге и при замедлении он дышит: мелкие доли уходят.
        let cap = now.falling ? now.density : now.density + 2
        for l in loops { var m = l.take[(bar % Self.bars) * 16 + i]; m.density = min(m.density, cap); if m.density < 7 { m.climb = 0 }; write(l, m, i, bar, live: false) }
        if let l = live { write(l, now, i, bar, live: true) }
        else if now.climb > 0, let d = loops.last(where: { $0.role.isDrum }) {
            // Запись не идёт, но рывок всё равно слышен: последние ударные дают сбивку.
            if !out.contains(where: { $0.role == d.role }) { write(d, now, i, bar, live: false) }
        }
        return out
    }

    private mutating func lock() {
        if let l = live { loops.append(l) }
        live = nil; metres = 0; quarter = -1
    }

    private mutating func open(_ instrument: Instrument, _ genre: Genre) {
        let role = Role(instrument) ?? loops.first?.role ?? .melody, instrument = Role(instrument) == nil ? loops.first?.instrument ?? .lead : instrument
        if taken.isEmpty { home = genre }
        // Первые ворота выбирают гармонию, вторые - её продолжение.
        if prog.count < 2 {
            let all = [[0, 5, 2, 6], [0, 3, 5, 4], [5, 6, 0, 0], [0, 2, 5, 6], [0, 5, 3, 4]]
            var k = (Int(seed % 5) + role.rawValue * 2 + genre.rawValue) % 5
            if let a = prog.first, all[k] == a { k = (k + 1) % 5 }
            prog.append(all[k])
        }
        loops.removeAll { $0.role == role }
        let sheet = sheet(role, genre, again: taken.count { $0 == role })
        taken.append(role)
        live = Loop(instrument: instrument, role: role, genre: genre, sheet: sheet, take: Array(repeating: Moment(), count: Self.bars * 16))
    }

    // MARK: партия

    /// Порог доли: 0-3 звучит и на шаге, до 5 - в лёгком беге, до 7 - в обычном, 8-9 - в быстром.
    private static func groove(_ i: Role, _ g: Genre) -> String {
        switch (i, g) {
        case (.kick, .funk), (.kick, .garageRock): "0.6...8...3..9.."
        case (.kick, .hyperpop): "0.7......92..8.."
        case (.kick, .industrialRock), (.kick, .orchestral): "0...4...1...4.8."
        case (.hats, .funk), (.hats, .garageRock): "0.5.2.5.0.5.2.47"
        case (.hats, .hyperpop): "0846284708462847"
        case (.hats, .industrialRock), (.hats, .orchestral): "6817684768176847"
        case (.claps, .funk), (.claps, .garageRock): "........0....8.6"
        case (.claps, .hyperpop): "....2..6.7..0..8"
        case (.claps, .industrialRock), (.claps, .orchestral): "....4......80.7."
        case (.bass, .funk), (.bass, .garageRock): "0.....4..82...6."
        case (.bass, .hyperpop): "0.....7...1..5.8"
        case (.bass, .industrialRock), (.bass, .orchestral): "..1.8.48..178.47"
        case (.chords, .funk), (.chords, .garageRock): "0.....4...8.6..."
        case (.chords, .hyperpop): "0..4.....5.8..7."
        case (.chords, .industrialRock), (.chords, .orchestral): "..1....5..4.8..7"
        case (.arpeggio, .funk), (.arpeggio, .garageRock): "0...2.4.7.3.5.68"
        case (.arpeggio, .hyperpop): "0.4817530.481753"
        case (.arpeggio, .industrialRock), (.arpeggio, .orchestral): "0852736408527364"
        case (.melody, .funk), (.melody, .garageRock): "0...4.2...3.6.8."
        case (.melody, .hyperpop): "0..4..5.2..6.8.7"
        case (.melody, .industrialRock), (.melody, .orchestral): "0..5..2.8.3.7.6."
        }
    }

    /// Новая партия слышит те, что уже звучат: занимает свободные доли и другой регистр. Поэтому порядок ворот меняет трек.
    private func sheet(_ role: Role, _ genre: Genre, again: Int) -> Sheet {
        var steps = Self.groove(role, genre).map { $0.wholeNumberValue }
        var r = SeededRandom(taken.reduce(seed &* 31 &+ UInt64(role.rawValue * 3 + genre.rawValue)) { $0 &* 31 &+ UInt64($1.rawValue + 1) })
        func busy(_ of: (Loop) -> Bool) -> [Int] { (0..<16).map { i in loops.filter(of).count { l in l.sheet.steps[i].map { $0 <= 5 } ?? false } } }
        let tones = busy { !$0.role.isDrum }
        switch role {
        case .chords, .arpeggio, .melody:
            let cost = { (shift: Int) in (0..<16).reduce(shift == 0 ? 0.0 : 0.5) { $0 + (steps[($1 + shift) % 16].map { $0 <= 5 } ?? false ? Double(tones[$1]) : 0) } }
            let shift = stride(from: 0, to: 16, by: 2).min { cost($0) < cost($1) }!
            steps = (0..<16).map { steps[($0 + shift) % 16] }
        case .bass:
            // Бас отвечает бочке, которая уже есть.
            let kick = busy { $0.role == .kick }
            for i in 0..<16 where kick[i] > 0 { let k = (i + 3) % 16; steps[k] = min(steps[k] ?? 9, 5) }
        case .kick:
            // Бочка подхватывает бас, который уже есть.
            let bass = busy { $0.role == .bass }
            for i in 0..<16 where bass[i] > 0 { steps[i] = min(steps[i] ?? 9, 6) }
        case .hats, .claps:
            // Тарелки подчёркивают уже сыгранную мелодию, хлопки отвечают ей в пустотах.
            for i in 0..<16 { if role == .hats, tones[i] > 0 { steps[i] = max(0, (steps[i] ?? 9) - 3) } else if role == .claps, tones[i] == 0, i % 4 == 3, !loops.isEmpty { steps[i] = min(steps[i] ?? 9, 7) } }
        }
        // Повторный инструмент: опора та же, мелкие доли другие.
        if again > 0 {
            let spots = steps.indices.filter { (steps[$0] ?? 0) >= 3 }
            var mixed = spots.map { steps[$0] }; for k in mixed.indices.dropFirst().reversed() { mixed.swapAt(k, Int(r.unit() * Double(k + 1))) }
            for (s, v) in zip(spots, mixed) { steps[s] = v }
        }
        var at = Int(r.unit() * 4)
        let motif = (0..<16).map { _ in at = min(5, max(0, at + [-2, -1, -1, 1, 1, 2][Int(r.unit() * 6)])); return at }
        var octave = switch (role, genre) { case (.bass, _): 1; case (.chords, _), (.arpeggio, .industrialRock), (.arpeggio, .orchestral), (.melody, .funk), (.melody, .garageRock): 3; default: 4 }
        // Арпеджио и мелодия не толкаются в одной октаве: вторая уступает.
        if loops.contains(where: { ($0.role == .arpeggio && role == .melody || $0.role == .melody && role == .arpeggio) && $0.sheet.octave == octave }) { octave = octave == 3 ? 4 : 3 }
        return Sheet(steps: steps, motif: motif, octave: octave)
    }

    private static let minor = [0, 2, 3, 5, 7, 8, 10], ladder = [0, 2, 4, 7, 9, 11, 14, 16]
    private func pitch(_ degree: Int, _ octave: Int) -> Int { let o = Int(floor(Double(degree) / 7)); return key + Self.minor[degree - o * 7] + 12 * (o + octave) }

    private mutating func write(_ l: Loop, _ m: Moment, _ i: Int, _ bar: Int, live: Bool) {
        // Последний такт круга чуть гуще: слышно, где луп замыкается.
        let turn = bar % Self.bars == Self.bars - 1 && i >= 12 && m.density >= 5 ? 2 : 0
        func sounds(_ i: Int) -> Bool { l.sheet.steps[i].map { $0 <= m.density + turn } ?? false }
        // Ускорение добавляет ровный бег поверх партии: сбивку у ударных, подъём у остальных.
        let every = switch l.role { case .kick: m.climb > 16 ? 2 : 4; case .hats, .arpeggio: 1; case .claps, .bass, .melody: 2; case .chords: 4 }
        let rush = m.climb > 0 && i % every == 0
        guard sounds(i) || rush else { return }
        let build = min(1, Double(m.climb) / 32), weight = Double(l.sheet.steps[i] ?? 9) / 9
        var n = Note(role: l.role, genre: l.genre, velocity: (1 - 0.5 * weight) * (rush ? 0.7 + 0.3 * build : 1), live: live)
        // Нота тянется до следующей: на шаге связно, в быстром беге отрывисто.
        var gap = 1; while gap < 16, !sounds((i + gap) % 16) { gap += 1 }
        n.length = rush ? Double(every) * 0.8 : min(m.density <= 3 ? 10 : 6, Double(gap)) * (m.falling ? 1.15 : m.density <= 3 ? 1 : m.density >= 9 ? 0.65 : 0.85)
        let ch = chord(bar), rise = min(6, m.climb / 6)
        // Высота идёт за темпом: быстрее - выше, медленнее - ниже.
        let height = rush || m.climb > 0 ? rise : m.falling ? -1 : [3: 0, 5: 0, 7: 1, 9: 2][m.density] ?? 0
        switch l.role {
        case .kick, .claps: out.append(n)
        case .hats: n.pan = i % 4 == 2 ? 0.2 : -0.25; n.length = i % 4 == 2 && !rush ? n.length : 1; out.append(n)
        case .bass:
            let d = rise > 0 ? Self.ladder[min(3, rise / 2)] : (l.sheet.steps[i] ?? 0) >= 5 ? [2, 4, 4, 7, 7, 4][l.sheet.motif[i]] : 0
            // Длинный бас копит громкость: на шаге он короче и тише, чтобы шаг не гудел сильнее бега.
            if m.density <= 3 { n.length = min(n.length, 5); n.velocity *= 0.7 }
            n.pitch = pitch(ch + d, l.sheet.octave); out.append(n)
        case .chords:
            let tones = switch l.genre { case .funk, .garageRock: [2, 4, 6, 8]; case .hyperpop: [4, 6, 8, 11]; case .industrialRock, .orchestral: [0, 2, 4, 7] }
            // На шаге аккорд прозрачнее, с разгоном обращение ползёт вверх.
            for (k, t) in tones.enumerated() where m.density > 3 || k != 1 {
                n.pitch = pitch(ch + t + (k < rise ? 7 : 0), l.sheet.octave); n.pan = [-0.5, 0.3, -0.2, 0.5][k]
                n.late = l.genre == .funk ? Double(k) * 0.13 : 0; out.append(n)
            }
        case .arpeggio, .melody:
            n.pitch = pitch(ch + Self.ladder[min(7, max(0, l.sheet.motif[i] + height))], l.sheet.octave)
            n.pan = l.role == .melody ? -0.1 : i % 4 < 2 ? -0.6 : 0.6; out.append(n)
        }
    }
}

/// Снимок для экрана: что бегун играет и что уже сыграл.
public struct Jam: Sendable {
    /// Обычно темп бега пишет партию столько метров после ворот.
    public static let zone = 40.0
    public struct Part: Equatable, Sendable {
        public let instrument: Instrument, genre: Genre
        public init(instrument: Instrument, genre: Genre) { self.instrument = instrument; self.genre = genre }
    }
    public struct Take: Sendable {
        public let part: Part
        /// Метров до конца записи.
        public let left: Double
        /// 0...1
        public let progress: Double
    }
    /// `nil` - сейчас ничего не пишется.
    public let take: Take?
    /// Закреплённые партии в порядке ворот.
    public let loops: [Part]
    /// Как бегун бежит относительно своего обычного темпа и меняет ли его прямо сейчас.
    public let stride: Pace.Stride, trend: Pace.Trend
    /// Его обычная скорость, м/с. Сохрани и передай в `Synth(usual:)` на следующей пробежке.
    public let usual: Double

    init(_ c: Composer) {
        take = c.live.map { Take(part: Part(instrument: $0.instrument, genre: $0.genre), left: max(0, c.zone - c.metres), progress: min(1, c.metres / c.zone)) }
        loops = c.loops.map { Part(instrument: $0.instrument, genre: $0.genre) }
        stride = c.pace.stride; trend = c.pace.trend; usual = c.pace.usual
    }
}
