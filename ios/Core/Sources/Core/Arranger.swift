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
        /// Чей ещё бас подходит к этой мелодии, а у соло - чей вообще: `клип:кусок`. Пары отбирает измерением `prepare.py`.
        public let basses: [String]?
        public init(name: String, first: Int, bars: Int, energy: Double = 3, layers: Set<Layer> = [.drums, .bass, .band], groove: String = "", basses: [String]? = nil) {
            self.basses = basses; self.name = name; self.first = first; self.bars = bars; self.energy = energy; self.layers = layers; self.groove = groove
        }
        var end: Int { first + bars }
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
/// Тело решает «сколько»: стоит, идёт, трусит или бежит - четыре состояния, которые слышно сразу. Арка их не меняет.
/// Арка даёт событие: перед ней музыка нарастает, в ней дроп и новая тема, а у чужой арки и новый жанр.
/// Барабаны идут отдельно от темы: их рисунок меняется, даже если тем мало. Бас на втором круге тоже бывает чужой.
public struct Arranger: Sendable {
    /// Обработка поверх слоёв. Обычное значение звук не меняет.
    public struct Tone: Sendable, Equatable {
        /// Открыт ли фильтр: 1 - весь звук, 0 - только низ. Солиста фильтр не трогает.
        public var bright = 1.0
        /// Тарелки и верх барабанов: 1 - как в записи.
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
        /// Состояние и рисунок барабанов.
        public let state: State, groove: String
        public var heat: Double { Double(state.rawValue) / 3 }
        /// Сколько раз ударить ровным битом за долю: перед аркой барабаны учащаются.
        public let roll: Int
        /// Дроп: всё вступает на этой доле сразу, без плавного входа. Число - сила удара, 0...1.
        public let drop: Double?
        /// Тема сменилась на этой доле.
        public var join: Bool { spots[Layer.band.rawValue].fresh }
    }
    /// Дальше этого растяжение слышно.
    public static let stretch = 0.08
    static let perBar = 4
    /// Длина соло в тактах. Один рисунок барабанов звучит не дольше `sameGroove`.
    static let solo = 8, sameGroove = 16
    /// Сколько тактов бит и бас играют одни, когда темы жанра пошли по новому кругу.
    static let rest = 4
    /// За сколько секунд до арки музыка начинает нарастать, сколько ждёт на пике и сколько тактов после дропа звучит ярче обычного.
    static let build = 12.0, patience = 6.0, glow = 8
    /// Полный дроп звучит не чаще, чем раз в столько секунд: 8 ярких тактов и хотя бы короткое нарастание. Арка раньше просто меняет тему с такта.
    static let apart = 17.0
    /// Соло-арка уступает арке с дропом: столько секунд остаётся нарастанию. В самом дропе соло звучит только в каждом четвёртом.
    static let least = 3.5, soloEvery = 4
    /// Тихая смена жанра ждёт границы фразы: столько тактов.
    static let phrase = 4

    /// Что делает человек и как это слышно.
    public enum State: Int, CaseIterable, Sendable, Comparable { case stand, walk, jog, run
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }
    /// `lead` - громкость солиста: темп главнее арки, поэтому на ходьбе соло тише, но его слышно.
    private struct Sound { let drums, bass, band, plain, pad, bright, tops, drive, lead: Double }
    private static let sounds = [
        Sound(drums: 0, bass: 0, band: 0, plain: 0, pad: 0.55, bright: 1, tops: 1, drive: 0, lead: 0),            // одна подложка
        Sound(drums: 0, bass: 0.48, band: 0, plain: 0.68, pad: 0.15, bright: 0.55, tops: 0.5, drive: 0, lead: 0.6),   // простой бит и бас вполголоса
        Sound(drums: 1, bass: 0.95, band: 0.5, plain: 0, pad: 0, bright: 0.85, tops: 0.8, drive: 0, lead: 1.1),   // живой бит, мелодия сзади
        Sound(drums: 1.1, bass: 1.05, band: 1.15, plain: 0.3, pad: 0, bright: 1, tops: 1.25, drive: 0.6, lead: 2), // вся группа, верх открыт
    ]
    /// С какой `Movement.energy` музыка переходит на трусцу и на бег и ниже какой возвращается: 130 и 158 шагов в минуту вверх, 123 и 152 вниз.
    private static let up = [0.5, 0.755], down = [0.44, 0.7]

    public let tracks: [StemTrack]
    public private(set) var state = State.stand, bpm: Double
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
    private var lead: Layer?, leadName: String?, leadBars = 0
    private var nextGenre: Genre?, ahead: (seconds: Double, genre: Genre)?
    /// Шаг сбился. Подъём к следующему состоянию: сколько долей до него и сколько было.
    private var plain = false, lift: (left: Int, whole: Int)?
    /// Нарастание перед аркой: 0...1 и сколько долей уже ждём на пике. `spent` - не дождались, второй раз к той же арке не нарастаем.
    private var build: (k: Double, peak: Int)?, spent = false
    /// Пройденная арка ждёт своей доли. `glowBars` - сколько ещё тактов после дропа звучим ярко, `soloDrop` - после какого дропа играло последнее соло, `soloist` - из какого клипа.
    private var asked = false, passed: Genre?, drifting: Genre?, sinceDrop = Double.infinity, glowBars = 0, drops = 0, soloDrop = 0, soloist = -1
    /// Доля внутри такта: дроп начинает такт заново.
    private var pulse = 0, rolled = false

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
    /// До арки столько секунд, и она такого жанра. nil - рядом арки нет или человек свернул.
    public mutating func approach(_ seconds: Double?, genre g: Genre?) { ahead = seconds.map { (max(0, $0), g ?? genre) } }
    /// Арка пройдена: дроп на ближайшей доле. Шагом и стоя - та же смена темы без удара.
    public mutating func arch(id: Int, genre g: Genre) {
        random = SeededRandom(UInt64(bitPattern: Int64(id)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(random.unit() * 0x1p52))
        passed = has(g) ? g : genre; ahead = nil
    }
    /// Пройдена соло-арка: с ближайшего такта 8 тактов соло поверх того, что играет, без нарастания и удара.
    public mutating func solo(id: Int) {
        random = SeededRandom(UInt64(bitPattern: Int64(id)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(random.unit() * 0x1p52)); asked = true
    }
    /// Человек оказался в зоне другого жанра мимо арки: жанр меняется на границе фразы, без нарастания и дропа.
    public mutating func drift(to g: Genre) { drifting = g != genre && has(g) ? g : nil }
    /// Жанр выбрал человек.
    public mutating func choose(_ g: Genre) { nextGenre = g != genre && has(g) ? g : nil }
    private func has(_ g: Genre) -> Bool { tracks.contains { $0.genre == g && !$0.isSolo } }

    /// Темп под шаг, если до него дотянуться в один, половинный или двойной счёт. Иначе песня просто быстрее на бегу и медленнее на ходьбе.
    static func tempo(_ native: Double, cadence: Double, _ state: State) -> Double {
        [cadence, cadence * 2, cadence / 2].filter { abs($0 / native - 1) <= stretch }.min { abs($0 - native) < abs($1 - native) }
            ?? native * (state == .run ? 1 + stretch : state == .walk ? 1 - stretch : 1)
    }

    // MARK: музыка

    /// Следующая доля. Плеер зовёт это чуть раньше, чем доля зазвучит.
    public mutating func next() -> Beat {
        let first = count == 0; var fresh = Set<Layer>(), hit: Double?; sinceDrop += 60 / bpm
        pulse = first ? 0 : (pulse + 1) % Self.perBar
        if !first {
            theme.beat += 1; groove.beat += 1; low.beat += 1; pad.beat = (pad.beat + 1) % (tracks[pad.track].loop * Self.perBar); solo?.beat += 1
            // Ровный бит ходьбы дроп не сбивает: ждём бочку. На бегу его прячет удар.
            // Арка сразу после дропа второго удара не даёт: тема меняется с начала такта.
            let close = state > .walk && build == nil && sinceDrop < Self.apart
            if let g = passed, !close, state != .walk || pulse % 2 == 0 { fresh = drop(g); hit = [0, 0, 0.6, 1][state.rawValue] } else if pulse == 0 { fresh = turn() }
        }
        let inBar = pulse
        feel(inBar); grow()
        let goal = target, shade = shade
        if let h = hit, h > 0, state > .walk { goals = goal; levels = goal; fades = .init(repeating: 0, count: goals.count); tone = shade } else { hit = nil }
        if first { goals = goal; levels = goal; tone = shade }
        steer(goal, shade, inBar)
        let t = tracks[theme.track], at = place(theme)
        // Темп меняется незаметно: за 4 секунды проходит две трети пути.
        let own = 60 / t.length(of: at), want = state == .stand ? own : Self.tempo(own, cadence: movement.cadence, state)
        bpm += (want - bpm) * (1 - exp(-60 / bpm / 4)); if abs(want - bpm) < 0.05 { bpm = want }
        if hit != nil { bpm = want }
        bpm = min(own * (1 + Self.stretch), max(own * (1 - Self.stretch), bpm))
        let roll = roll
        let spots = Layer.allCases.map { l -> Spot in
            let new = first || fresh.contains(l)
            // Учащение играет малым: в ровном бите он на второй доле.
            if l == .plain, roll > 0 { return Spot(track: groove.track, beat: part(groove).first * Self.perBar + 1, fresh: true) }
            if l == .plain, rolled { return Spot(track: groove.track, beat: place(groove), fresh: true) }
            return switch l {
            case .bass: Spot(track: low.track, beat: place(low), fresh: new)
            case .band: Spot(track: theme.track, beat: at, fresh: new)
            case .drums, .plain: Spot(track: groove.track, beat: place(groove), fresh: new)
            case .pad: Spot(track: pad.track, beat: pad.beat, fresh: new)
            case .solo: solo.map { Spot(track: $0.track, beat: place($0), fresh: new) } ?? Spot(track: theme.track, beat: at, fresh: false)
            }
        }
        count += 1; rolled = roll > 0
        return Beat(track: theme.track, beat: at, part: theme.part, spots: spots, levels: levels, tone: tone, bpm: bpm, lead: lead, leadName: leadName, state: state,
                    groove: plain || breather > 0 || state < .jog ? "plain" : tracks[groove.track].parts[groove.part].groove, roll: max(1, roll), drop: hit)
    }
    private func part(_ p: Place) -> StemTrack.Part { tracks[p.track].parts[p.part] }
    private func place(_ p: Place) -> Int { part(p).first * Self.perBar + p.beat }

    /// Арка пройдена: новая тема, бас, барабаны и подложка с первой доли, такт начинается заново.
    private mutating func drop(_ g: Genre) -> Set<Layer> {
        passed = nil; nextGenre = nil; drifting = nil; asked = false; endSolo(); if state > .walk { sinceDrop = 0 }; restBars = 0; breather = 0; build = nil; spent = false; pulse = 0; drops += 1
        let was = genre, beat = part(groove).groove; move(to: pickTheme(g, bright: true)); groove = pickGroove(); groove.beat = 0; if part(groove).groove != beat { grooveBars = 0 }; low = pickLow(); if g != was || tracks[pad.track].key != tracks[theme.track].key || state > .walk { pad = (theme.track, 0) }
        guard state > .stand else { return [.drums, .bass, .band, .plain, .pad] }
        glowBars = Self.glow
        // Записанное соло в дропе - редкость: новая тема важнее, а соло звучит в своих арках. Нет соло под этот бас - дождётся следующего дропа.
        if state == .run, drops >= soloDrop + Self.soloEvery, let s = phrase(jump: false) { soloDrop = drops; perform(s) }
        return Set(Layer.allCases)
    }
    /// Нарастание перед аркой: растёт по секундам до неё, на пике ждёт, без арки отпускает за такт.
    private mutating func grow() {
        // Свернул или впереди уже другая арка: к ней нарастаем заново.
        if (ahead?.seconds ?? .infinity) > Self.build + 3 { spent = false }
        guard state > .stand else { build = nil; return }
        // Пока звучит дроп или соло, новое нарастание не начинается. Не начинается и то, которому до дропа не дорасти.
        if let a = ahead, !spent, build != nil || glowBars == 0 && lead == nil && sinceDrop + a.seconds >= Self.apart, a.seconds <= (build == nil ? Self.build : Self.build + 3) {
            let k = build?.k ?? 0, now = max(k, min(1 - a.seconds / Self.build, k + 0.15)), top = now > 0.97
            build = (top ? 1 : now, top ? (build?.peak ?? 0) + 1 : 0)
            if Double(build!.peak) * 60 / bpm > Self.patience { spent = true }
        } else if let b = build { build = b.k > 0.25 ? (b.k - 0.25, 0) : nil }
    }
    /// Удары малого на долю: чем ближе арка, тем чаще. На пике рисунок повторяется по тактам, чтобы ждать было не странно.
    private var roll: Int {
        guard let b = build, state > .walk, ahead != nil, !spent else { return 0 }
        return b.k < 0.35 ? 0 : b.k < 0.6 ? 1 : b.k < 0.85 || b.peak > 4 && pulse < 2 ? 2 : 4
    }

    /// Начало такта: пора ли сменить жанр, тему, солиста или барабаны. Возвращает слои, которые перескочили.
    private mutating func turn() -> Set<Layer> {
        var fresh = Set<Layer>()
        grooveBars += 1; if breather > 0 { breather -= 1; if breather == 0 { grooveBars = 0 } }
        if leadBars > 0 { leadBars -= 1 }; if glowBars > 0 { glowBars -= 1 }
        let was = theme, resting = restBars > 0; if resting { restBars -= 1 }
        // Новая тема с этого такта: выбор человека, арка вплотную за дропом или тихая смена на границе фразы.
        let calm = theme.beat % (Self.phrase * Self.perBar) == 0 && (lead == nil || leadBars == 0) ? drifting : nil
        let new = passed ?? nextGenre ?? calm, changed = new != nil, themeOver = theme.beat >= part(theme).bars * Self.perBar
        if let g = new { let arch = passed != nil; passed = nil; nextGenre = nil; drifting = nil; restBars = 0; endSolo(); move(to: pickTheme(g, bright: arch)); fresh = [.bass, .band, .pad]; pad = (theme.track, 0) }
        // До арки с дропом: сколько останется, если соло доиграет ещё один такт.
        let room = (ahead?.seconds ?? .infinity) - Self.least, bar = 240 / bpm
        if asked, !changed {
            asked = false
            // Две доли секунды до дропа соло не нужны: там уже нарастание.
            if state > .stand, room > 2 * bar { build = nil; restBars = 0; fresh.formUnion(startSolo()) }
        }
        if lead != nil, glowBars == 0, room < bar / 2 { leadBars = 0 }
        if lead == .band, leadBars == 0 { endSolo() }
        if lead != nil, leadBars == 0 {
            // Соло кончилось: тема, которая под ним молчала, вступает со своего начала.
            endSolo(); theme.beat = 0; low.beat = 0; fresh.formUnion([.bass, .band])
        } else if resting, !changed, lead == nil {
            // Отбивка кончилась: тема вступает со своего начала.
            if restBars == 0 { theme.beat = 0; low.beat = 0; fresh.formUnion([.bass, .band]) }
        } else if themeOver, lead == .solo {
            // Мелодия темы под соло молчит: тема ждёт и не считается сыгранной.
            theme.beat = 0
        } else if themeOver, !changed, state == .stand || !spent && (ahead?.seconds ?? .infinity) < Self.build / 2 {
            // Пока человек стоит, тему не слышно: она ждёт его. А перед самой аркой новая тема бережётся для неё.
            theme.beat = 0; fresh.formUnion([.bass, .band])
        } else if themeOver, !changed {
            // Следующий по клипу кусок звучит без стыка, если его ещё не было.
            let t = tracks[theme.track]
            if let n = t.parts.firstIndex(where: { $0.first == part(theme).end }), !(played[genre] ?? []).contains(theme.track * 1000 + n) { move(to: Place(track: theme.track, part: n)) }
            else {
                if state == .jog, glowBars == 0, build == nil, pairs.count > 1, exhausted(genre) { restBars = Self.rest }
                move(to: pickTheme(genre, bright: false)); fresh.formUnion([.bass, .band]) }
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
    private var dense: Double { [1.5, 2.5, 3.5, 5][state.rawValue] }
    private mutating func pickTheme(_ g: Genre, bright: Bool) -> Place {
        let left = unheard(g)
        // Чем быстрее бежим, тем плотнее тема. Клип по возможности другой, чем только что. В арке - другой и чем звучал в этом жанре до неё.
        let want = bright ? 6 : dense, before = bright ? lastPart[g].map { $0 / 1000 } : nil
        return best(left.map { ($0, abs(part($0).energy - want) * 0.4 + ($0.track == theme.track ? 0.5 : 0) + ($0.track == before ? 3 : 0) + (tracks[$0.track].key == tracks[theme.track].key ? 0 : solo == nil ? 0.8 : 10)) })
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
            (p, (part(p).groove == was ? 10 : 0) + (pairs.contains(theme.key * 1_000_000 + p.key) ? 2 : 0) + (p.track == theme.track ? 0 : 0.4) + abs(part(p).energy - dense) * 0.2)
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

    /// Соло-арка: записанное соло вместо мелодии темы. Нет ни одного подходящего - вперёд выходит сама мелодия, чтобы проход было слышно.
    private mutating func startSolo() -> Set<Layer> {
        endSolo(); soloDrop = drops
        guard let s = phrase(jump: true) else { lead = .band; leadName = tracks[theme.track].lead; leadBars = Self.solo; return [] }
        perform(s)
        guard !agrees(s, low) else { return [.solo] }
        // Мелодия темы молчит, поэтому бас можно взять тот, с которым согласно соло: лучше из той же песни.
        let song = low.track; low = best(basses[s.key]!.map { ($0, $0.track == song ? 0 : 1) }); return [.solo, .bass]
    }
    private mutating func perform(_ s: Place) { solo = s; soloist = s.track; soloed[genre, default: []].insert(s.key); lead = .solo; leadName = tracks[s.track].lead; leadBars = Self.solo }
    private func agrees(_ s: Place, _ l: Place) -> Bool { part(s).basses == nil || basses[s.key]?.contains { $0.key == l.key } == true }
    /// Фраза записанного соло, которой ещё не было: в тональности темы и согласна с басом, который звучит. С `jump` бас можно сменить,
    /// но только под соло, которому подходят хотя бы пять: одно-два совпадения случайны.
    private mutating func phrase(jump: Bool) -> Place? {
        let key = tracks[theme.track].key, clips = tracks.indices.filter { tracks[$0].genre == genre && tracks[$0].isSolo && tracks[$0].key == key }.flatMap { t in tracks[t].parts.indices.map { Place(track: t, part: $0) } }
            .filter { agrees($0, low) || jump && (basses[$0.key]?.count ?? 0) >= 5 }
        if clips.isEmpty { return nil }
        var left = clips.filter { !(soloed[genre] ?? []).contains($0.key) }
        if left.isEmpty { soloed[genre] = []; left = clips.filter { $0.key != solo?.key }; if left.isEmpty { left = clips } }
        return best(left.map { ($0, (agrees($0, low) ? 0 : 0.4) + ($0.track == soloist ? 1 : 0)) })
    }
    private mutating func endSolo() { lead = nil; leadName = nil; leadBars = 0; solo = nil }

    // MARK: плотность

    /// Каждую долю решает, в каком состоянии музыка. Вниз слои уходят сразу, вверх ведёт короткий подъём к сильной доле.
    private mutating func feel(_ inBar: Int) {
        if movement.steadiness < 0.5 { plain = true } else if movement.steadiness > 0.75 { plain = false }
        if movement.gait == .standing { state = .stand; lift = nil; return }
        if state == .stand { state = .walk; return }
        let goal = wanted
        if goal <= state { state = goal; lift = nil; return }
        guard let l = lift else { let n = inBar % 2 == 0 ? 2 : 1; lift = (n, n); return }
        if l.left > 1 { lift = (l.left - 1, l.whole) } else { state = goal; lift = nil }
    }
    /// Состояние по телу, с запасом в обе стороны: на границе музыка не мигает.
    private var wanted: State {
        let e = movement.energy, s = state.rawValue
        func past(_ i: Int) -> Bool { e >= (s > i + 1 ? Self.down[i] : Self.up[i]) }
        return past(1) ? .run : past(0) ? .jog : .walk
    }

    /// Какими слои должны быть к концу этой доли. Последняя доля подъёма приводит группу к сильной доле уже целой.
    private var target: [Double] {
        let now = lift?.left == 1 ? wanted : state, s = Self.sounds[now.rawValue]; var all = [Double](repeating: 0, count: Layer.allCases.count)
        func set(_ l: Layer, _ v: Double) { all[l.rawValue] = v }
        set(.drums, s.drums); set(.bass, s.bass); set(.band, s.band); set(.plain, s.plain); set(.pad, s.pad)
        // После дропа 8 тактов ярче обычного: на бегу всё до предела, на ходьбе слышна мелодия.
        if glowBars > 0 { switch now {
            case .run: set(.drums, 1.15); set(.band, 1.3); set(.plain, 0.45); set(.pad, 0.25)
            case .jog: set(.band, 0.85); set(.plain, 0.2)
            default: set(.band, 0.3)
        } }
        // Сбитый шаг и передышка: тот же бит, но ровный и простой.
        if plain || breather > 0, s.drums > 0 { set(.plain, max(s.drums, s.plain)); set(.drums, 0) }
        // Отбивка между кругами тем: мелодия молчит, бит и бас идут.
        if restBars > 0 { set(.band, 0); set(.pad, max(s.pad, 0.3)) }
        // Соло занимает место мелодии темы: две сразу не звучат. Под ним подложка.
        if lead == .solo, now > .stand {
            set(.band, 0); set(.solo, s.lead); set(.pad, now == .walk ? 0.2 : 0.5)
            // Солирует бас: второй бас уходит вниз, а ровный бит заполняет место мелодии.
            if leadName?.lowercased().contains("bass") == true { set(.bass, s.bass * 0.45); set(.plain, max(all[Layer.plain.rawValue], 0.5)) }
        }
        if lead == .band, now > .stand { set(.band, s.lead * 0.8); set(.pad, 0.3) }
        // К арке мелодия уступает учащению, на последнем такте уходит бас. Живые барабаны идут до конца.
        if let k = build?.k, now > .stand {
            if now == .walk { set(.pad, s.pad + 0.4 * k); set(.bass, s.bass * (1 - 0.4 * k)) }
            else { for l in [Layer.band, .solo] { all[l.rawValue] *= 1 - 0.45 * k }; set(.drums, s.drums); set(.plain, roll > 0 ? 0.3 + 0.55 * k : s.plain); if k > 0.86 { set(.bass, 0) } }
        }
        return all
    }
    private var shade: Tone {
        let s = Self.sounds[state.rawValue]; var t = Tone(bright: s.bright, tops: s.tops, drive: s.drive, echo: lead == nil ? 0 : 1)
        if glowBars > 0, state > .stand { t.bright = max(t.bright, state == .walk ? 0.75 : 1); t.tops = state == .walk ? 0.7 : state == .jog ? 1.05 : 1.35; if state == .run { t.drive = 0.75 } }
        if lead != nil, state > .stand { t.bright = max(t.bright, state == .walk ? 0.8 : 1) }
        // К арке фильтр сначала прикрывается, потом раскрывается целиком, шум растёт. На пике он дышит по тактам.
        if let b = build, state > .stand {
            let k = b.k, power = [0, 0.45, 0.85, 1][state.rawValue], low = min(t.bright, 0.6)
            t.bright = k < 0.25 ? t.bright + (low - t.bright) * k * 4 : low + ((state == .walk ? 0.75 : 1) - low) * (k - 0.25) / 0.75
            t.drive *= 1 - k * 0.5; t.rise = (b.peak > 4 ? 0.7 + 0.1 * Double(pulse) : pow(k, 1.3)) * power
        }
        // К сильной доле фильтр открывается, а шум обрывается на ней.
        if let lift { let k = 1 - Double(lift.left - 1) / Double(lift.whole); t.bright += (1 - t.bright) * k * 0.7; t.rise = max(t.rise, k) }
        return t
    }
    /// Ведёт громкость слоёв: слои уходят и приходят за две доли, остановка и конец подъёма занимают одну.
    private mutating func steer(_ goal: [Double], _ s: Tone, _ inBar: Int) {
        for i in goals.indices {
            if goal[i] != goals[i] { goals[i] = goal[i]; fades[i] = state == .stand && goal[i] < levels[i] || lift?.left == 1 ? 1 : 2 }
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
