import Foundation

/// Слой клипа. `plain` - простой ровный бит из звуков этого же клипа, `pad` - тихая подложка из его мелодии,
/// `solo` - отдельно записанное соло, оно лежит в своих клипах.
public enum Layer: Int, CaseIterable, Sendable, Decodable { case drums, bass, band, plain, pad, solo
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
        public let name: String
        /// Первый такт от нуля и длина в тактах.
        public let first: Int, bars: Int
        /// Плотность вместе с громкостью: примерно 1...6.
        public let energy: Double
        /// Слои, которые здесь слышны.
        public let layers: Set<Layer>
        /// Рисунок барабанов: у кусков с одинаковым именем бит на слух один и тот же.
        public let groove: String
        /// Насколько ярко здесь звучит каждый из слоёв, 0...1. По этому числу выбирается соло.
        public let shine: [String: Double]
        /// Кто здесь ведёт мелодию, если не тот, кто в остальном клипе.
        public let lead: String?
        /// Чей ещё бас подходит к этой мелодии: `клип:кусок`. Пары отбирает измерением `prepare.py`.
        public let basses: [String]?
        public init(name: String, first: Int, bars: Int, energy: Double = 3, layers: Set<Layer> = [.drums, .bass, .band], groove: String = "", shine: [String: Double] = [:], lead: String? = nil, basses: [String]? = nil) {
            self.lead = lead; self.basses = basses; self.name = name; self.first = first; self.bars = bars; self.energy = energy; self.layers = layers; self.groove = groove; self.shine = shine
        }
        var end: Int { first + bars }
        func shine(_ l: Layer) -> Double { layers.contains(l) ? shine["\(l)"] ?? 0.5 : -1 }
    }
    public let id: String, genre: Genre, bpm: Double
    /// Секунда первой доли каждого такта и конца последнего. Музыканты играют живо, поэтому такты разной длины.
    public let bars: [Double]
    public let parts: [Part]
    /// Инструмент, который ведёт мелодию, а в клипе с соло - солирует.
    public let lead: String
    /// Сколько тактов в круге подложки.
    public let loop: Int
    /// Тональность. Соло и подложка звучат только с темами в своей.
    public let key: String
    public init(id: String, genre: Genre, bpm: Double, bars: [Double], parts: [Part], lead: String = "Guitar", loop: Int? = nil, key: String = "") {
        self.key = key
        self.id = id; self.genre = genre; self.bpm = bpm; self.bars = bars; self.parts = parts; self.lead = lead; self.loop = loop ?? bars.count - 1
    }
    /// В клипе только соло, без группы.
    var isSolo: Bool { parts.allSatisfy { $0.layers == [.solo] } }
    /// Есть ли у клипа файл этого слоя.
    public func holds(_ l: Layer) -> Bool { isSolo == (l == .solo) }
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

/// Решает, что звучит на каждой доле: плеер берёт доли по одной через `next`.
/// Тело решает «сколько»: чем быстрее человек, тем больше слоёв, ярче звук и плотнее бит.
/// Арка решает «что»: своего жанра - соло на 8 тактов и потом другая тема, чужого - смена жанра.
/// Барабаны идут отдельно от темы: их рисунок меняется, даже если тем мало. Бас на втором круге тоже бывает чужой.
public struct Arranger: Sendable {
    /// Обработка поверх слоёв. Обычное значение звук не меняет.
    public struct Tone: Sendable, Equatable {
        /// Открыт ли фильтр: 1 - весь звук, 0 - только низ. Солиста фильтр не трогает.
        public var bright = 1.0
        /// Тарелки и верх барабанов, 0...1.
        public var tops = 1.0
        /// Перегруз баса и мелодии, 0...1.
        public var drive = 0.0
        /// Нарастающий шум перед приходом, 0...1.
        public var rise = 0.0
        /// Эхо солиста, 0...1.
        public var echo = 0.0
        public init(bright: Double = 1, tops: Double = 1, drive: Double = 0, rise: Double = 0, echo: Double = 0) { self.bright = bright; self.tops = tops; self.drive = drive; self.rise = rise; self.echo = echo }
    }
    /// Место, откуда слой играет эту долю. `fresh` - он сюда перескочил.
    public struct Spot: Sendable, Equatable { public let track: Int, beat: Int, fresh: Bool }
    public struct Beat: Sendable {
        /// Тема: клип, доля в нём и кусок.
        public let track: Int, beat: Int, part: Int
        /// По одному на `Layer`.
        public let spots: [Spot]
        /// Громкость каждого слоя и обработка в конце доли. Внутри доли меняются плавно.
        public let levels: [Double], tone: Tone
        /// С каким темпом играть долю. От темпа темы отличается не больше чем на `Arranger.stretch`.
        public let bpm: Double
        /// Кто солирует и его имя для экрана.
        public let lead: Layer?, leadName: String?
        /// Ступень плотности, 0...7, и рисунок барабанов.
        public let stage: Int, groove: String
        public var heat: Double { Double(stage) / 7 }
        /// Тема сменилась на этой доле.
        public var join: Bool { spots[Layer.band.rawValue].fresh }
    }
    /// Дальше этого растяжение слышно.
    public static let stretch = 0.08
    static let perBar = 4
    /// Длина соло и длинного соло в тактах. Один рисунок барабанов звучит не дольше `sameGroove`.
    static let solo = 8, longSolo = 16, sameGroove = 16
    /// Сколько тактов бит и бас играют одни, когда темы жанра пошли по новому кругу.
    static let rest = 4

    /// Ступени от стоянки до быстрого бега: каждые 15 шагов в минуту слышно новое.
    private struct Stage { let drums, bass, band, plain, pad, bright, tops, drive: Double }
    private static let stages = [
        Stage(drums: 0, bass: 0, band: 0, plain: 0, pad: 1, bright: 1, tops: 1, drive: 0),              // стоим: только подложка
        Stage(drums: 0, bass: 0.25, band: 0, plain: 0.6, pad: 0.7, bright: 0.6, tops: 0.35, drive: 0),    // медленный шаг: бочка с малым и подложка
        Stage(drums: 0, bass: 0.65, band: 0.2, plain: 0.75, pad: 0.45, bright: 0.65, tops: 0.8, drive: 0), // шаг: лёгкий грув с басом
        Stage(drums: 0.7, bass: 0.8, band: 0.3, plain: 0, pad: 0.25, bright: 0.72, tops: 0.35, drive: 0),  // быстрый шаг: живой бит без тарелок
        Stage(drums: 0.9, bass: 1, band: 0.5, plain: 0, pad: 0, bright: 0.82, tops: 0.75, drive: 0),       // трусца: бит и бас впереди
        Stage(drums: 1, bass: 1, band: 0.8, plain: 0, pad: 0, bright: 0.92, tops: 1, drive: 0),            // бег: вся группа
        Stage(drums: 1, bass: 1, band: 1, plain: 0, pad: 0, bright: 1, tops: 1, drive: 0.3),               // быстрый бег: звук открыт
        Stage(drums: 1.05, bass: 1.05, band: 1.1, plain: 0.35, pad: 0, bright: 1, tops: 1, drive: 0.7),    // на пределе: двойной бит и перегруз
    ]
    /// С какой `Movement.energy` начинается ступень: 101, 116, 131, 145, 160 и 173 шага в минуту.
    private static let doors = [0, 0.01, 0.24, 0.37, 0.505, 0.64, 0.77, 0.89]

    public let tracks: [StemTrack]
    public private(set) var stage = 0, bpm: Double
    public var genre: Genre { tracks[theme.track].genre }

    /// Кусок и доля от его начала.
    private struct Place: Equatable { var track: Int, part: Int, beat = 0; var key: Int { track * 1000 + part } }
    private var theme: Place, groove: Place, low: Place, pad: (track: Int, beat: Int), solo: Place?
    private var movement = Movement(), random: SeededRandom
    private var count = 0, levels: [Double], goals: [Double], fades: [Int], tone = Tone()
    /// Что уже сыграно в этом круге по жанрам: тема возвращается, только когда сыграны остальные.
    private var played: [Genre: Set<Int>] = [:], lastPart: [Genre: Int] = [:], soloed: [Genre: Set<Int>] = [:]
    /// Какие барабаны уже звучали с этой темой: на втором круге пара другая.
    private var pairs: Set<Int> = []
    private var grooveBars = 0, breather = 0, restBars = 0
    /// Подходящий чужой бас для каждой темы и пары, которые уже звучали.
    private let basses: [Int: [Place]]
    private var lows: Set<Int> = []
    private var lead: Layer?, leadName: String?, leadBars = 0, longLead = false, leads: [Layer] = []
    private struct Arch { let id: Int, rare: Bool }
    private var arch: Arch?, nextGenre: Genre?
    private var plain = false, arc: (rising: Bool, left: Int, whole: Int)?, answered = Movement.Trend.even

    /// В `tracks` есть хотя бы один клип с группой. Нет клипов нужного жанра - звучит первый попавшийся.
    public init(tracks: [StemTrack], genre: Genre, seed: UInt64) {
        self.tracks = tracks; random = SeededRandom(seed)
        var names: [String: Place] = [:], fits: [Int: [Place]] = [:]
        for (t, x) in tracks.enumerated() { for p in x.parts.indices { names["\(x.id):\(p)"] = Place(track: t, part: p) } }
        for (t, x) in tracks.enumerated() { for (p, y) in x.parts.enumerated() { fits[Place(track: t, part: p).key] = (y.basses ?? []).compactMap { names[$0] } } }
        basses = fits
        let n = Layer.allCases.count, band = tracks.indices.filter { !tracks[$0].isSolo }, own = band.filter { tracks[$0].genre == genre }, t = (own.isEmpty ? band : own)[0]
        levels = .init(repeating: 0, count: n); goals = levels; fades = .init(repeating: 0, count: n)
        theme = Place(track: t, part: 0); groove = theme; low = theme; pad = (t, 0); bpm = tracks[t].bpm
        move(to: pickTheme(tracks[t].genre, bright: false)); groove = pickGroove(); low = pickLow(); pad = (theme.track, 0); bpm = tracks[theme.track].bpm
    }

    // MARK: игра

    public mutating func move(_ m: Movement) { movement = m }
    /// Пройдена арка. Своего жанра - соло с ближайшего такта, во время соло инструмент сменяется другим.
    /// Чужого - смена жанра. Редкая - соло вдвое длиннее на самой яркой теме.
    public mutating func arch(id: Int, genre g: Genre, rare: Bool = false) {
        random = SeededRandom(UInt64(bitPattern: Int64(id)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(random.unit() * 0x1p52))
        let known = g != (nextGenre ?? genre) && has(g)
        if known { nextGenre = g; if !rare { arch = nil } }
        if !known || rare { arch = Arch(id: id, rare: rare) }
    }
    /// Жанр выбрал человек.
    public mutating func choose(_ g: Genre) { nextGenre = g != genre && has(g) ? g : nil }
    private func has(_ g: Genre) -> Bool { tracks.contains { $0.genre == g && !$0.isSolo } }

    /// Темп под шаг. Не дотянуться ни в один, ни в половинный, ни в двойной счёт - музыка идёт в своём темпе.
    static func tempo(_ native: Double, cadence: Double) -> Double {
        [cadence, cadence * 2, cadence / 2].filter { abs($0 / native - 1) <= stretch }.min { abs($0 - native) < abs($1 - native) } ?? native
    }

    // MARK: музыка

    /// Следующая доля. Плеер зовёт это чуть раньше, чем доля зазвучит.
    public mutating func next() -> Beat {
        let inBar = count % Self.perBar, first = count == 0
        var fresh = Set<Layer>()
        if !first {
            theme.beat += 1; groove.beat += 1; low.beat += 1; pad.beat = (pad.beat + 1) % (tracks[pad.track].loop * Self.perBar); solo?.beat += 1
            if inBar == 0 { fresh = turn() }
        }
        feel(inBar)
        let goal = target, shade = shade
        if first { goals = goal; levels = goal; tone = shade }
        steer(goal, shade, inBar)
        let t = tracks[theme.track], at = place(theme)
        // Темп меняется незаметно: за 4 секунды проходит две трети пути.
        let own = 60 / t.length(of: at), want = stage == 0 ? own : Self.tempo(own, cadence: movement.cadence)
        bpm += (want - bpm) * (1 - exp(-60 / bpm / 4)); if abs(want - bpm) < 0.05 { bpm = want }
        bpm = min(own * (1 + Self.stretch), max(own * (1 - Self.stretch), bpm))
        let spots = Layer.allCases.map { l -> Spot in
            let new = first || fresh.contains(l)
            return switch l {
            case .bass: Spot(track: low.track, beat: place(low), fresh: new)
            case .band: Spot(track: theme.track, beat: at, fresh: new)
            case .drums, .plain: Spot(track: groove.track, beat: place(groove), fresh: new)
            case .pad: Spot(track: pad.track, beat: pad.beat, fresh: new)
            case .solo: solo.map { Spot(track: $0.track, beat: place($0), fresh: new) } ?? Spot(track: theme.track, beat: at, fresh: false)
            }
        }
        count += 1
        return Beat(track: theme.track, beat: at, part: theme.part, spots: spots, levels: levels, tone: tone, bpm: bpm, lead: lead, leadName: leadName, stage: stage,
                    groove: plain || breather > 0 || stage < 3 ? "plain" : tracks[groove.track].parts[groove.part].groove)
    }
    private func part(_ p: Place) -> StemTrack.Part { tracks[p.track].parts[p.part] }
    private func place(_ p: Place) -> Int { part(p).first * Self.perBar + p.beat }

    /// Начало такта: пора ли сменить жанр, тему, солиста или барабаны. Возвращает слои, которые перескочили.
    private mutating func turn() -> Set<Layer> {
        var fresh = Set<Layer>()
        grooveBars += 1; if breather > 0 { breather -= 1; if breather == 0 { grooveBars = 0 } }
        if leadBars > 0 { leadBars -= 1 }
        let was = theme, resting = restBars > 0; if resting { restBars -= 1 }
        let changed = nextGenre != nil, themeOver = theme.beat >= part(theme).bars * Self.perBar
        if let g = nextGenre { nextGenre = nil; restBars = 0; endSolo(); move(to: pickTheme(g, bright: arch != nil)); fresh = [.bass, .band, .pad]; pad = (theme.track, 0) }
        if let a = arch { arch = nil; fresh.formUnion(startSolo(a, sameTheme: changed)) }
        else if lead != nil, leadBars == 0 {
            // Соло кончилось: группа возвращается с другой темой, после длинного - с самой яркой.
            let bright = longLead; endSolo(); if !changed { move(to: pickTheme(genre, bright: bright)); fresh.formUnion([.bass, .band]) }
        } else if resting, !changed, lead == nil {
            // Отбивка кончилась: тема вступает со своего начала.
            if restBars == 0 { theme.beat = 0; low.beat = 0; fresh.formUnion([.bass, .band]) }
        } else if themeOver, lead == .solo {
            // Мелодия темы под соло молчит: тема ждёт и не считается сыгранной.
            theme.beat = 0
        } else if themeOver, !changed, stage == 0, lead == nil {
            // Пока человек стоит, тему не слышно: она ждёт его и не считается сыгранной.
            theme.beat = 0; fresh.formUnion([.bass, .band])
        } else if themeOver, !changed {
            // Следующий по клипу кусок звучит без стыка, если его ещё не было.
            let t = tracks[theme.track]
            if lead == nil, let n = t.parts.firstIndex(where: { $0.first == part(theme).end }), !(played[genre] ?? []).contains(theme.track * 1000 + n) { move(to: Place(track: theme.track, part: n)) }
            else {
                if lead == nil, stage > 1, pairs.count > 1, exhausted(genre) { restBars = Self.rest }
                move(to: lead == .band || lead == .bass || lead == .drums ? pickSolo(lead!, long: false) : pickTheme(genre, bright: false)); fresh.formUnion([.bass, .band]) }
        }
        // Вторая фраза соло продолжает первую без стыка.
        if let s = solo, s.beat >= part(s).bars * Self.perBar {
            if let n = next(after: s) { solo = n; soloed[genre, default: []].insert(n.key) } else { solo?.beat = 0; fresh.insert(.solo) }
        }
        // Подложка держится своей тональности и меняется вместе с темой.
        if tracks[pad.track].key != tracks[theme.track].key { pad = (theme.track, 0); fresh.insert(.pad) }
        // Во время записанного соло тема чужой тональности не вступает.
        if let s = solo, tracks[s.track].key != tracks[theme.track].key { endSolo() }
        // Бас: с новой темой свой или подходящий чужой, внутри темы без стыка.
        if fresh.contains(.band), !(resting && theme.key == was.key) { low = pickLow(); fresh.insert(.bass) }
        else if theme != was, theme.beat == 0 {
            if low.track == was.track, low.part == was.part { low = theme }
            else if !fits(low) { low = theme; fresh.insert(.bass) }
        }
        if low.beat >= part(low).bars * Self.perBar { low.beat = 0; fresh.insert(.bass) }
        // Барабаны: свой счёт. Новый рисунок с новой темой, если прежний уже наигрался.
        let over = groove.beat >= part(groove).bars * Self.perBar
        if changed || grooveBars >= Self.sameGroove && breather == 0 || (breather == 0 && fresh.contains(.band) && grooveBars >= Self.sameGroove / 2) {
            let old = part(groove).groove, from = groove; groove = pickGroove(); fresh.formUnion([.drums, .plain])
            if changed || part(groove).groove != old { grooveBars = 0; breather = 0 }
            else if grooveBars >= Self.sameGroove { breather = 4; if from == groove { groove.beat = 0 } }
        } else if over { groove = nextGroove(); fresh.formUnion([.drums, .plain]) }
        return fresh
    }
    private mutating func move(to p: Place) {
        let g = tracks[p.track].genre; theme = p
        played[g, default: []].insert(p.key); lastPart[g] = p.key
    }

    // MARK: выбор

    private func parts(_ g: Genre) -> [Place] { tracks.indices.filter { tracks[$0].genre == g && !tracks[$0].isSolo }.flatMap { t in tracks[t].parts.indices.map { Place(track: t, part: $0) } } }
    private func exhausted(_ g: Genre) -> Bool { parts(g).allSatisfy { !part($0).layers.contains(.band) || (played[g] ?? []).contains($0.key) } }
    /// Кусок, который в клипе идёт сразу за этим.
    private func next(after p: Place) -> Place? { tracks[p.track].parts.firstIndex { $0.first == part(p).end }.map { Place(track: p.track, part: $0) } }
    private func fits(_ l: Place) -> Bool { l.key == theme.key || basses[theme.key]?.contains { $0.key == l.key } == true }
    /// Бас к теме: в первый раз её собственный, потом пары, которых ещё не было.
    private mutating func pickLow() -> Place {
        var own = theme; own.beat = 0
        if lead == .bass { return own }
        let all = [own] + (basses[theme.key] ?? []); var left = all.filter { !lows.contains(theme.key * 1_000_000 + $0.key) }
        if left.isEmpty { lows.subtract(all.map { theme.key * 1_000_000 + $0.key }); left = all }
        let new = left[0] == own ? own : best(left.map { ($0, 0) })
        lows.insert(theme.key * 1_000_000 + new.key); return new
    }
    /// Темы, которых ещё не было в этом круге. Когда сыграны все, круг начинается заново, но не с той же самой.
    private mutating func unheard(_ g: Genre) -> [Place] {
        let all = parts(g).filter { part($0).layers.contains(.band) }, pool = all.isEmpty ? parts(g) : all
        var left = pool.filter { !(played[g] ?? []).contains($0.key) }
        if left.isEmpty { played[g] = []; left = pool.filter { $0.key != lastPart[g] }; if left.isEmpty { left = pool } }
        return left
    }
    private mutating func pickTheme(_ g: Genre, bright: Bool) -> Place {
        let left = unheard(g)
        // Чем быстрее бежим, тем плотнее тема. Клип по возможности другой, чем только что.
        let want = bright ? 6 : 1.5 + Double(stage) / 2
        return best(left.map { ($0, abs(part($0).energy - want) * 0.4 + ($0.track == theme.track ? 0.5 : 0) + (tracks[$0.track].key == tracks[theme.track].key ? 0 : solo == nil ? 0.8 : 10)) })
    }
    /// Самый дешёвый вариант. Немного случайности, чтобы пробежки отличались.
    private mutating func best(_ from: [(place: Place, cost: Double)]) -> Place {
        var top = from[0].place, low = Double.infinity
        for x in from { let c = x.cost + random.unit() * 0.6; if c < low { low = c; top = x.place } }
        return top
    }
    /// Барабаны к теме: другой рисунок, чем звучал, и пара, которой ещё не было.
    private mutating func pickGroove() -> Place {
        let g = genre, old = groove, was = tracks[old.track].genre == g && count > 0 ? part(old).groove : nil
        let all = parts(g).filter { part($0).layers.contains(.drums) }, pool = all.isEmpty ? [theme] : all
        let new = best(pool.map { p in
            (p, (part(p).groove == was ? 10 : 0) + (pairs.contains(theme.key * 1_000_000 + p.key) ? 2 : 0) + (p.track == theme.track ? 0 : 0.4) + abs(part(p).energy - 1.5 - Double(stage) / 2) * 0.2)
        })
        pairs.insert(theme.key * 1_000_000 + new.key); return new
    }
    /// Кусок барабанов кончился раньше смены рисунка: следующий с тем же рисунком, иначе сначала.
    private func nextGroove() -> Place {
        let t = tracks[groove.track], p = part(groove)
        if let n = t.parts.firstIndex(where: { $0.first == p.end }), t.parts[n].groove == p.groove, t.parts[n].layers.contains(.drums) { return Place(track: groove.track, part: n) }
        return Place(track: groove.track, part: t.parts.firstIndex { $0.groove == p.groove && $0.layers.contains(.drums) } ?? groove.part)
    }

    // MARK: соло

    private mutating func startSolo(_ a: Arch, sameTheme: Bool) -> Set<Layer> {
        leadBars = a.rare ? Self.longSolo : Self.solo; longLead = a.rare; restBars = 0
        // Записанное соло, если оно есть у жанра, звучит вместо мелодии темы. Обычной арке - фраза, редкой - соло целиком.
        let key = tracks[theme.track].key, clips = tracks.indices.filter { tracks[$0].genre == genre && tracks[$0].isSolo && tracks[$0].key == key }.flatMap { t in tracks[t].parts.indices.map { Place(track: t, part: $0) } }
        if !clips.isEmpty {
            var left = clips.filter { !(soloed[genre] ?? []).contains($0.key) }
            if left.isEmpty { soloed[genre] = []; left = clips.filter { $0.key != solo?.key }; if left.isEmpty { left = clips } }
            let done = soloed[genre] ?? [], whole = clips.filter { next(after: $0) != nil && part($0).first == 0 }
            let s = a.rare && !whole.isEmpty ? best(whole.map { ($0, (done.contains($0.key) ? 2 : 0) + (done.contains(next(after: $0)!.key) ? 1 : 0)) }) : best(left.map { ($0, 0) })
            soloed[genre, default: []].insert(s.key); solo = s; set(.solo, tracks[s.track].lead)
            return [.solo]
        }
        // Иначе выходит вперёд один из слоёв: тот, что ярче всего звучит в этом жанре и давно не солировал.
        solo = nil
        let here = parts(genre), beats = here.filter { part($0).layers.contains(.drums) && part($0).groove != part(groove).groove }
        // Соло барабанов - другой рисунок, иначе его не отличить.
        let options: [Layer] = beats.isEmpty ? [.band, .bass] : [.band, .bass, .drums]
        let l = options.max { x, y in
            func score(_ l: Layer) -> Double {
                let ago = leads.lastIndex(of: l).map { leads.count - $0 } ?? 4
                return (here.map { part($0).shine(l) }.max() ?? 0) + (l == .band ? 0.6 : 0) + Double(min(ago, 3)) * 0.4 - (l == lead ? 9 : 0) - (l == .drums && stage < 3 ? 1 : 0)
            }
            return score(x) < score(y)
        }!
        set(l, l == .band ? nil : l == .bass ? "Bass" : "Drums")
        if !sameTheme { move(to: pickSolo(l, long: a.rare)) }
        if l == .band { leadName = part(theme).lead ?? tracks[theme.track].lead }
        if l == .drums, let p = beats.max(by: { part($0).shine(.drums) < part($1).shine(.drums) }) { groove = p; grooveBars = 0; breather = 0; return [.bass, .band, .drums, .plain] }
        return sameTheme ? [] : [.bass, .band]
    }
    private mutating func set(_ l: Layer, _ name: String?) { lead = l; leadName = name; leads.append(l); if leads.count > 8 { leads.removeFirst() } }
    /// Кусок, где слой звучит ярче всего, из ещё не сыгранных в этом круге.
    private mutating func pickSolo(_ l: Layer, long: Bool) -> Place {
        let left = unheard(genre)
        return best(left.map { ($0, -part($0).shine(l) * 2 - (long ? part($0).energy * 0.4 : 0)) })
    }
    private mutating func endSolo() { lead = nil; leadName = nil; leadBars = 0; longLead = false; solo = nil }

    // MARK: плотность

    /// Каждые две доли решает, на какой ступени музыка. Остановку слышно с ближайшей доли.
    private mutating func feel(_ inBar: Int) {
        if movement.steadiness < 0.5 { plain = true } else if movement.steadiness > 0.75 { plain = false }
        if movement.gait == .standing { stage = 0; arc = nil; answered = .even; return }
        if let a = arc { arc = a.left > 1 ? (a.rising, a.left - 1, a.whole) : nil }
        // На одно ускорение или замедление музыка отвечает один раз, сколько бы оно ни длилось.
        // Пошёл с места - ещё не разгон.
        let early = movement.trend == .rising && movement.energy < 0.42
        if arc == nil, stage > 0, movement.trend != .even, movement.trend != answered, !early {
            // Разгон приходит на первую долю такта, до которой хотя бы четыре доли.
            let left = Self.perBar - inBar, n = left < Self.perBar ? left + Self.perBar : left
            arc = (movement.trend == .rising, n, n)
        }
        if !early { answered = movement.trend }
        guard inBar % 2 == 0 || stage == 0 else { return }
        // Вверх по ступеням пускает разгон, когда закончится. Чуть быстрее или медленнее - ещё не новая ступень.
        if let arc, arc.rising { return }
        let e = movement.energy
        while stage < 7, e > Self.doors[stage + 1] + (stage == 0 ? 0 : 0.02) { stage += 1 }
        while stage > 1, e < Self.doors[stage] - 0.03 { stage -= 1 }
        stage = max(1, stage)
    }

    /// Какими слои должны быть сейчас.
    private var target: [Double] {
        let s = Self.stages[stage]; var all = [Double](repeating: 0, count: Layer.allCases.count)
        func set(_ l: Layer, _ v: Double) { all[l.rawValue] = v }
        set(.drums, s.drums); set(.bass, s.bass); set(.band, s.band); set(.plain, s.plain); set(.pad, s.pad)
        // Сбитый шаг и передышка: тот же бит, но ровный и простой.
        if plain || breather > 0, s.drums > 0 { set(.plain, max(s.drums, s.plain)); set(.drums, 0) }
        if let arc, !arc.rising { all[Layer.drums.rawValue] *= 0.6; all[Layer.bass.rawValue] *= 0.8; all[Layer.band.rawValue] *= 0.75; set(.pad, max(s.pad, 0.5)) }
        // Отбивка между кругами тем: мелодия молчит, бит и бас идут.
        if restBars > 0 { set(.band, 0); set(.pad, max(s.pad, 0.3)) }
        guard let lead else { return all }
        // Солист впереди на любой ступени, но на ходьбе не громче бега. Остальные отступают, но бит и бас идут.
        for l in [Layer.bass, .band, .pad] where l != lead { all[l.rawValue] *= l == .bass ? 0.75 : 0.5 }
        for l in [Layer.drums, .plain] where lead != .drums { all[l.rawValue] *= 0.8 }
        // Две мелодии сразу не звучат: под записанным соло вместо группы подложка.
        if lead == .solo { set(.band, 0); set(.pad, max(all[Layer.pad.rawValue], 0.5)) }
        if lead == .drums { if plain { set(.plain, 1.2) } else { set(.drums, 1.3); set(.plain, 0) } } else { set(lead, 0.85 + 0.07 * Double(stage)) }
        return all
    }
    private var shade: Tone {
        let s = Self.stages[stage]; var t = Tone(bright: s.bright, tops: lead == .drums ? 1 : s.tops, drive: s.drive, echo: lead == .band || lead == .solo ? 1 : 0)
        guard let arc else { return t }
        // К первой доле после разгона фильтр открыт, а шум обрывается на ней.
        let k = 1 - Double(arc.left - 1) / Double(arc.whole)
        if arc.rising { t.bright = 0.5 + 0.5 * k; t.rise = k } else { t.bright = min(t.bright, 0.72 - 0.25 * k) }
        return t
    }
    /// Ведёт громкость слоёв: новая ступень входит за две доли, остановка за одну, солист к первой доле такта.
    private mutating func steer(_ goal: [Double], _ s: Tone, _ inBar: Int) {
        for i in goals.indices {
            if goal[i] != goals[i] { goals[i] = goal[i]; fades[i] = stage == 0 && goal[i] < levels[i] ? 1 : 2 }
            guard fades[i] > 0 else { continue }
            levels[i] += (goals[i] - levels[i]) / Double(fades[i]); fades[i] -= 1
        }
        // Разгон закончился: шум и фильтр отпускает сразу, на первой доле.
        if tone.rise > 0.9, s.rise == 0 { tone = s; return }
        tone.bright += (s.bright - tone.bright) * 0.6; tone.tops += (s.tops - tone.tops) * 0.6; tone.drive += (s.drive - tone.drive) * 0.6; tone.echo = s.echo
        tone.rise = s.rise
        if abs(tone.bright - s.bright) < 0.01 { tone.bright = s.bright }; if abs(tone.tops - s.tops) < 0.01 { tone.tops = s.tops }; if abs(tone.drive - s.drive) < 0.01 { tone.drive = s.drive }
    }
}
