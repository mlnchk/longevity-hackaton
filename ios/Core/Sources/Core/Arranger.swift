import Foundation

/// Слой клипа. Первые три открывают ворота. `plain` - простой ровный бит из звуков этого же клипа, `pad` - тихая подложка из его мелодии.
public enum Layer: Int, CaseIterable, Sendable, Decodable { case drums, bass, band, plain, pad
    /// Слои в порядке, в котором их открывают ворота.
    static let gated: [Layer] = [.drums, .bass, .band]
    public init(from d: Decoder) throws { self = try named(d) }
}
extension Genre: Decodable { public init(from d: Decoder) throws { self = try named(d) } }
private func named<T: CaseIterable>(_ d: Decoder) throws -> T {
    let name = try d.singleValueContainer().decode(String.self)
    guard let x = T.allCases.first(where: { "\($0)" == name }) else { throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "Неизвестное имя: \(name)")) }
    return x
}

/// Клип: кусок песни, разложенный на слои одинаковой длины. Описание пишет `tools/stems/prepare.py`.
public struct StemTrack: Decodable, Sendable {
    /// Кусок клипа, в который можно прыгнуть. Начинается с первой доли такта.
    public struct Part: Decodable, Sendable {
        public enum Kind: String, Decodable, Sendable { case intro, verse, chorus, solo }
        /// Первый такт от нуля и длина в тактах.
        public let name: String, kind: Kind, first: Int, bars: Int
        /// Плотность вместе с громкостью: примерно 1...6.
        public let energy: Double
        /// Слои, которые здесь слышны. Бывает, что баса нет, а низ держит бочка: тогда `low` истинно.
        public let layers: Set<Layer>, low: Bool
        public init(name: String, kind: Kind = .verse, first: Int, bars: Int, energy: Double = 3, layers: Set<Layer> = Set(Layer.allCases), low: Bool = true) {
            self.name = name; self.kind = kind; self.first = first; self.bars = bars; self.energy = energy; self.layers = layers; self.low = low
        }
        var end: Int { first + bars }
        /// Насколько кусок годится в награду за редкие ворота.
        var brightness: Double { energy + (kind == .chorus || kind == .solo ? 1 : 0) }
        /// Слышно ли здесь всё, что открыто.
        func holds(_ open: Int) -> Bool {
            if open == Layer.gated.count { return layers.contains(.band) && layers.contains(.drums) && (layers.contains(.bass) || low) }
            return Layer.gated.prefix(open).allSatisfy(layers.contains)
        }
    }
    public let id: String, genre: Genre, bpm: Double
    /// Секунда первой доли каждого такта и конца последнего. Музыканты играют живо, поэтому такты разной длины.
    public let bars: [Double]
    public let parts: [Part]
    public init(id: String, genre: Genre, bpm: Double, bars: [Double], parts: [Part]) { self.id = id; self.genre = genre; self.bpm = bpm; self.bars = bars; self.parts = parts }
    /// Длина доли в секундах. За последним тактом счёт идёт как в нём.
    func length(of beat: Int) -> Double { let b = min(max(0, beat / 4), bars.count - 2); return (bars[b + 1] - bars[b]) / 4 }
    /// Секунда файла, на которой стоит доля.
    func place(of beat: Int) -> Double { let b = min(max(0, beat / 4), bars.count - 2); return bars[b] + Double(beat - b * 4) * length(of: beat) }
}

public struct StemLibrary: Decodable, Sendable {
    public let rate: Double, tracks: [StemTrack]
    public init(rate: Double, tracks: [StemTrack]) { self.rate = rate; self.tracks = tracks }
    public init(json: Data) throws { self = try JSONDecoder().decode(Self.self, from: json) }
}

/// Решает, какие слои слышны и какой кусок звучит. Музыка расписана по долям: плеер берёт их по одной через `next`.
/// Ворота только добавляют: бит и бас не прерываются, куски, жанры и режимы меняются на первой доле такта.
public struct Arranger: Sendable {
    /// Как доля стыкуется с предыдущей.
    public enum Join: Sendable, Equatable { case flow, part, track }
    /// Обработка поверх слоёв. Обычное значение звук не меняет.
    public struct Tone: Sendable, Equatable {
        /// Открыт ли фильтр: 1 - весь звук, 0 - только низ.
        public var bright = 1.0
        /// Перегруз баса и мелодии, 0...1.
        public var drive = 0.0
        /// Нарастающий шум перед приходом, 0...1.
        public var rise = 0.0
        public init(bright: Double = 1, drive: Double = 0, rise: Double = 0) { self.bright = bright; self.drive = drive; self.rise = rise }
    }
    public struct Beat: Sendable {
        /// Номер клипа в библиотеке и доля в нём.
        public let track: Int, beat: Int, part: Int, join: Join
        /// Громкость каждого слоя и обработка в конце доли. Внутри доли меняются плавно.
        public let levels: [Double], tone: Tone
        /// С каким темпом играть долю. От темпа клипа отличается не больше чем на `Arranger.stretch`.
        public let bpm: Double
        public let mode: MusicMode
    }
    /// Дальше этого растяжение слышно.
    public static let stretch = 0.08
    static let perBar = 4
    /// Столько тактов кусок звучит, прежде чем ворота его сменят. Награду редких ворот слышно дольше.
    static let hold = 2, rareHold = 8
    /// Разгон и спад в режиме движения длятся столько тактов. Между ними столько же покоя.
    static let build = 2, rest = 4

    public let tracks: [StemTrack]
    public private(set) var mode: MusicMode
    /// Сколько слоёв открыли ворота.
    public private(set) var open = 1
    /// Бежать или идти сейчас велит программа «идём и бежим». `nil` - решает сам бегун.
    public var program: Drive.Gait?
    public private(set) var track: Int, part: Int, bpm: Double
    public var genre: Genre { tracks[track].genre }

    private var beat: Int, started = false, played = 0, gates = 0, movement = Movement(gait: .walking)
    private var levels = [Double](repeating: 0, count: Layer.allCases.count), goals = [Double](repeating: 0, count: Layer.allCases.count), fades = [Int](repeating: 0, count: Layer.allCases.count)
    private enum Wish { case part, bright, calm }
    private var wish: Wish?, nextGenre: Genre?, nextMode: MusicMode?, holdBars = Arranger.hold, random: SeededRandom
    /// Что звучало, от старого к новому.
    private var heard: [SIMD2<Int>] = []
    // Режим движения.
    private var tone = Tone(), heat = 0.0, plain = false, arc: (rising: Bool, left: Int)?, quiet = 0, answered = Movement.Trend.even

    /// `tracks` не пуст, и в каждом есть хотя бы один кусок. Нет клипов нужного жанра - звучит первый попавшийся.
    public init(tracks: [StemTrack], genre: Genre, mode: MusicMode = .gates, seed: UInt64) {
        self.tracks = tracks; self.mode = mode; random = SeededRandom(seed)
        let own = tracks.indices.filter { tracks[$0].genre == genre }, all = own.isEmpty ? Array(tracks.indices) : own
        track = all[min(all.count - 1, Int(random.unit() * Double(all.count)))]; part = 0
        beat = tracks[track].parts[0].first * Self.perBar; bpm = tracks[track].bpm
    }

    // MARK: игра

    /// Режим меняется на границе такта.
    public mutating func setMode(_ m: MusicMode) { nextMode = m == mode ? nil : m }
    public mutating func move(_ m: Movement) { movement = m }
    /// Пройдены ворота. Закрытый слой открывается, а когда открыты все, музыка переходит в другой кусок. `id` ворот делает порядок своим у каждого маршрута.
    /// В режиме движения ворота музыку не трогают.
    public mutating func gate(id: Int, genre g: Genre, rare: Bool = false) {
        guard (nextMode ?? mode) != .motion else { return }
        gates += 1; random = SeededRandom(UInt64(bitPattern: Int64(id)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(random.unit() * 0x1p52))
        if rare { open = Layer.gated.count; wish = .bright }
        else if open < Layer.gated.count { open += 1 }
        else if wish == nil { wish = .part }
        turn(to: g)
    }
    /// Бегун свернул на дорогу другого жанра. Открытые слои остаются. В режиме движения жанр не меняется.
    public mutating func fork(genre g: Genre) { if (nextMode ?? mode) != .motion { turn(to: g) } }
    /// Жанр, выбранный человеком: действует в любом режиме.
    public mutating func choose(_ g: Genre) { turn(to: g) }
    private mutating func turn(to g: Genre) { nextGenre = g != genre && tracks.contains { $0.genre == g } ? g : nil }

    /// Темп под каденс. Не дотянуться ни в один, ни в половинный, ни в двойной счёт - музыка идёт в своём темпе.
    static func tempo(_ native: Double, cadence: Double) -> Double {
        [cadence, cadence * 2, cadence / 2].filter { abs($0 / native - 1) <= stretch }.min { abs($0 - native) < abs($1 - native) } ?? native
    }

    // MARK: музыка

    /// В режиме движения музыка слушает только тело, что бы ни велела программа.
    private var gait: Drive.Gait { mode == .motion ? movement.gait : program ?? movement.gait }
    /// Сколько слоёв должен держать кусок.
    private var needed: Int { mode == .motion ? Layer.gated.count : open }

    /// Следующая доля. Плеер зовёт это чуть раньше, чем доля зазвучит.
    public mutating func next() -> Beat {
        var join = Join.flow
        if beat % Self.perBar == 0 {
            if let m = nextMode { nextMode = nil; if mode == .motion { open = max(open, 2) }; mode = m; arc = nil; quiet = 0; wish = nil }
            if mode == .motion { feel() }
            if started { join = turn() }
        }
        let goal = target
        if !started { started = true; heard.append([track, part]); goals = goal; levels = goal; tone = shade }
        steer(goal, inBar: beat % Self.perBar)
        // Темп меняется незаметно: за 3 секунды проходит две трети пути, в режиме движения ещё плавнее.
        let own = 60 / tracks[track].length(of: beat), want = mode == .route || gait == .standing ? own : Self.tempo(own, cadence: movement.cadence)
        bpm += (want - bpm) * (1 - exp(-60 / bpm / (mode == .motion ? 5 : 3))); if abs(want - bpm) < 0.05 { bpm = want }
        bpm = min(own * (1 + Self.stretch), max(own * (1 - Self.stretch), bpm))
        defer { beat += 1; if beat % Self.perBar == 0 { played += 1 } }
        return Beat(track: track, beat: beat, part: part, join: join, levels: levels, tone: tone, bpm: bpm, mode: mode)
    }

    /// Начало такта: пора ли в другой кусок, клип или жанр.
    private mutating func turn() -> Join {
        let now = tracks[track].parts[part], bar = beat / Self.perBar
        if let g = nextGenre { let w = wish; nextGenre = nil; wish = nil; return jump(in: g, w ?? .part) }
        // Награда не ждёт, обычная перемена даёт куску прозвучать.
        if let w = wish, w != .part || played >= holdBars { wish = nil; return jump(in: genre, w) }
        // Открылся слой, которого в этом куске нет: уходим туда, где он звучит.
        if !now.holds(needed), bar < now.end, choice(in: genre, .part).holds { return jump(in: genre, .part) }
        guard bar >= now.end else { return .flow }
        // Кусок кончился сам: следующий по клипу звучит без стыка, если его давно не было.
        if let n = tracks[track].parts.firstIndex(where: { $0.first == now.end }), tracks[track].parts[n].holds(needed), !heard.suffix(3).contains([track, n]) { enter(track, n); return .flow }
        return jump(in: genre, .part)
    }
    private mutating func enter(_ t: Int, _ p: Int) { track = t; part = p; heard.append([t, p]); if heard.count > 64 { heard.removeFirst() } }

    private mutating func jump(in g: Genre, _ w: Wish) -> Join {
        let to = choice(in: g, w), join: Join = to.t == track ? .part : .track
        enter(to.t, to.p); played = 0; holdBars = w == .bright ? Self.rareHold : Self.hold
        beat = tracks[to.t].parts[to.p].first * Self.perBar
        return join
    }
    /// Куда прыгнуть: туда, где слышно всё открытое, где давно не были и где плотность подходит бегу.
    private mutating func choice(in g: Genre, _ w: Wish) -> (t: Int, p: Int, holds: Bool) {
        var best: (t: Int, p: Int, cost: Double)?
        let want = switch mode {
        // Чем дальше бежим, тем плотнее музыка. На шаге спокойнее.
        case .gates: 2.8 + min(2.2, Double(gates) * 0.12) - (gait == .running ? 0 : 1)
        case .route: 2.8 + min(2.2, Double(gates) * 0.12)
        case .motion: 2 + heat * 3
        }
        for t in tracks.indices where tracks[t].genre == g {
            let turns = heard.lastIndex { $0.x == t }.map { heard.count - $0 } ?? 12
            for (p, x) in tracks[t].parts.enumerated() {
                let ago = heard.lastIndex(of: [t, p]).map { heard.count - $0 } ?? 24
                var cost = random.unit() * 0.8 + 6 / Double(ago) - Double(min(turns, 4)) * 0.15
                switch w {
                case .bright: cost -= x.brightness * 1.5
                case .calm: cost += x.brightness
                case .part: cost += abs(x.energy - want) * 0.4 + (x.kind == .intro ? 0.6 : 0)
                }
                // Тот же кусок подряд, только если больше некуда. Дыра в бите или басе ещё хуже.
                if [t, p] == [track, part] { cost += 100 }
                if !x.holds(needed) { cost += 1000 }
                if cost < best?.cost ?? .infinity { best = (t, p, cost) }
            }
        }
        guard let best else { return (track, part, false) }
        return (best.t, best.p, best.cost < 500)
    }

    /// Режим движения раз в такт решает, насколько музыка горячая, и начинает разгон или спад.
    private mutating func feel() {
        let goal = switch gait { case .standing: 0.0; case .walking: 0.2 + 0.25 * movement.energy; case .running: 0.55 + 0.45 * movement.energy }
        // Мелкие колебания резкости не слышны.
        if abs(goal - heat) > 0.06 || goal == 0 { heat += max(-0.25, min(0.3, goal - heat)) }
        if movement.steadiness < 0.5 { plain = true } else if movement.steadiness > 0.75 { plain = false }
        quiet = max(0, quiet - 1)
        if let a = arc { arc = a.left > 1 ? (a.rising, a.left - 1) : nil; if arc == nil { quiet = Self.rest; wish = a.rising ? .bright : .calm } }
        if gait == .standing { arc = nil } else if arc == nil, quiet == 0 {
            // На одно ускорение или замедление музыка отвечает один раз, сколько бы оно ни длилось.
            if movement.trend != .even, movement.trend != answered { arc = (movement.trend == .rising, Self.build) }
            answered = movement.trend
        }
    }

    /// Какими слои должны быть сейчас.
    private var target: [Double] {
        var all = [Double](repeating: 0, count: Layer.allCases.count)
        func set(_ l: Layer, _ v: Double) { all[l.rawValue] = v }
        switch mode {
        case .route: for l in Layer.gated.prefix(open) { set(l, 1) }
        case .gates:
            let full: [Double] = switch gait { case .running: [1, 1, 1]; case .walking: [0.8, 0.8, 0.85]; case .standing: [0, 0, 0.6] }
            // На стоянке мелодия тихо звучит, даже если её слой ещё закрыт.
            for l in Layer.gated where l.rawValue < open || (gait == .standing && l == .band) { set(l, full[l.rawValue]) }
        case .motion:
            func up(_ a: Double, _ b: Double) -> Double { min(1, max(0, (heat - a) / (b - a))) }
            guard gait != .standing else { set(.pad, 1); return all }
            let beat = 0.5 + 0.5 * up(0.2, 0.7)
            set(plain ? .plain : .drums, beat); set(.bass, 0.25 + 0.75 * up(0.25, 0.65)); set(.band, 0.15 + 0.85 * up(0.3, 0.75)); set(.pad, 0.6 * (1 - up(0.25, 0.6)))
            if let arc, !arc.rising { set(.bass, 0.4); set(.band, 0.35); set(.pad, 0.5) }
        }
        return all
    }
    /// Обработка к концу текущего такта.
    private var shade: Tone {
        guard mode == .motion, gait != .standing else { return Tone() }
        if let arc {
            // К первой доле после разгона фильтр открыт, а шум обрывается на ней.
            let k = 1 - Double(arc.left - 1) / Double(Self.build)
            return arc.rising ? Tone(bright: 0.55 + 0.45 * k, rise: k) : Tone(bright: 0.75 - 0.3 * k)
        }
        return Tone(bright: min(1, 0.55 + heat * 0.65), drive: max(0, (heat - 0.7) / 0.3) * 0.6)
    }
    /// Ведёт громкость слоёв. Новый слой входит целиком к первой доле такта, до которой хотя бы две доли.
    private mutating func steer(_ goal: [Double], inBar: Int) {
        let left = Self.perBar - inBar
        for i in goals.indices {
            // В режиме движения перемены начинаются только с такта. Остановку слышно сразу.
            if goal[i] != goals[i], mode != .motion || inBar == 0 || gait == .standing { goals[i] = goal[i]; fades[i] = left >= 2 ? left : left + Self.perBar }
            guard fades[i] > 0 else { continue }
            levels[i] += (goals[i] - levels[i]) / Double(fades[i]); fades[i] -= 1
        }
        let s = shade, k = 1 / Double(left)
        // Разгон закончился: шум и фильтр отпускает сразу, на первой доле.
        if inBar == 0, tone.rise > 0.9, s.rise == 0 { tone = s; return }
        tone.bright += (s.bright - tone.bright) * k; tone.drive += (s.drive - tone.drive) * k; tone.rise += (s.rise - tone.rise) * k
    }
}
