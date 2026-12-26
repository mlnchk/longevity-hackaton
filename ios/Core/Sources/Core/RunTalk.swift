import Foundation

/// Что Саманта говорит на бегу и когда. Без звука и экрана: на вход события пробежки, на выход реплика.
/// Важность: ответ после вопроса, развилка, дистанция, разговорный темп, остальное.
/// Очереди нет: реплика, которой не нашлось места вовремя, выбрасывается.
public struct RunTalk: Sendable {
    public enum Kind: String, Sendable { case fork, distance, ask, answer, start, walk, back, joke, finish }
    /// Одна или две записи подряд: «Left, funk.» «Right, garage rock.»
    public struct Line: Sendable, Equatable { public let kind: Kind, remarks: [Remark]; public var ids: [String] { remarks.map(\.id) } }
    public enum Act: Sendable, Equatable {
        case say(Line)
        /// Пора спросить про дыхание, а доступа к микрофону ещё нет.
        case requestMicrophone
    }
    public enum Microphone: Sendable { case unknown, allowed, denied }
    /// Как человек говорил: легко, задыхаясь или не разобрать.
    public enum Breath: String, Sendable { case easy, hard, none }

    /// Что происходит на пробежке прямо сейчас.
    public struct Moment: Sendable {
        /// Секунды и метры от старта, скорость в м/с.
        public var time: Double, distance: Double, speed: Double
        public var gait: Drive.Gait, cadence: Double
        /// Не разгоняется и не тормозит.
        public var even: Bool
        /// Жанр, который звучит.
        public var genre: Genre
        /// Идёт соло или меняется жанр.
        public var busy: Bool
        /// Саманта сейчас говорит или слушает.
        public var speaking: Bool
        public var crossing: Crossing?
        public init(time: Double, distance: Double, speed: Double, gait: Drive.Gait = .running, cadence: Double = 160, even: Bool = true, genre: Genre = .funk, busy: Bool = false, speaking: Bool = false, crossing: Crossing? = nil) {
            self.time = time; self.distance = distance; self.speed = speed; self.gait = gait; self.cadence = cadence; self.even = even; self.genre = genre; self.busy = busy; self.speaking = speaking; self.crossing = crossing
        }
    }

    /// Секунды между репликами, между развилками, между шутками и между вопросами.
    static let gap = 120.0, forkGap = 75.0, jokeGap = 480.0, askGap = 480.0
    /// Сколько вопросов за пробежку и сколько ровного бега до первого.
    static let asks = 2, steady = 180.0
    /// Дистанцию говорим не позже чем через столько секунд после отметки.
    static let fresh = 35.0
    /// Одно соло короче. Если музыка занята дольше, соло идут подряд и ждать нечего.
    static let chain = 30.0

    /// Выключенный голос выключает и вопросы. Пропущенное потом не догоняет.
    public var voice = true
    public var microphone = Microphone.unknown

    private let all: [Remark]
    private var left: [Remark], random: SeededRandom
    private var last = Moment(time: 0, distance: 0, speed: 0, gait: .standing)
    /// Когда закончилась последняя реплика, последняя кроме развилок и дистанции и последняя развилка.
    private var spokeAt = -1000.0, otherAt = -1000.0, forkAt = -1000.0, jokeAt = 0.0, speaking: Kind?
    private var passedFork: Int?, busySince: Double?
    private var mark = 0, split: (at: Double, moving: Double) = (0, 0), moving = 0.0, due: (ids: [String], at: Double)?
    private var running = 0.0, off = 0.0, resting = 0.0, back: Double?, walkDone = false
    private var asked: [(at: Double, cadence: Double)] = [], waiting = false, breath: (answer: Breath, at: Double)?
    private var beat = 0.0, faster = 0.0, started = false, over = false

    public init(_ lines: [Remark], seed: UInt64) { all = lines; left = lines; random = SeededRandom(seed) }

    /// Зовётся несколько раз в секунду, и пока она говорит, тоже.
    public mutating func next(_ m: Moment) -> Act? {
        guard !over else { return nil }
        let dt = min(2, max(0, m.time - last.time)); follow(m, dt); last = m
        guard voice else { due = nil; waiting = false; breath = nil; speaking = nil; return nil }
        if m.speaking { return nil }
        if let k = speaking { speaking = nil; spokeAt = m.time; if k == .fork { forkAt = m.time } else if k != .distance { otherAt = m.time } }

        if let b = breath { breath = nil; waiting = false; if m.time - b.at < 6, let r = pick("talk-\(b.answer.rawValue)") { return say(.answer, [r]) } }
        // Ждём ответа на вопрос: перебивать его нечем.
        if waiting { if m.time - spokeAt > 25 { waiting = false }; return nil }
        if let f = fork(m) { return f }
        // Скоро говорить про развилку: длинного не начинаем.
        let soon = m.crossing.map { $0.id != passedFork && $0.distance < 75 && m.time - forkAt > Self.forkGap - 12 && !worth($0, m.genre).isEmpty } ?? false
        guard !soon, !m.busy || (busySince.map { m.time - $0 > Self.chain } ?? false) else { return nil }
        if let d = due, m.time - spokeAt > 3 { due = nil; let all = d.ids.compactMap(find); if m.time - d.at < Self.fresh, !all.isEmpty { return say(.distance, all) } }
        if let a = ask(m) { return a }
        return small(m)
    }
    /// Что услышал микрофон после вопроса.
    public mutating func heard(_ b: Breath) { if waiting { breath = (b, last.time) } }
    /// Вопрос не прозвучал или микрофон не включился: ответа не будет.
    public mutating func unheard() { waiting = false; breath = nil }
    /// Пробежка закончена. После пары минут есть с чем поздравить.
    public mutating func finish() -> Line? {
        guard !over else { return nil }; over = true
        guard voice, last.time > 120, last.distance > 200, let r = pick("finish") else { return nil }
        return Line(kind: .finish, remarks: [r])
    }

    /// То же, но сразу, не дожидаясь случая: для проверки на месте. Развилку берёт настоящую, а пока её нет - придуманную.
    public mutating func now(_ k: Kind) -> Act? {
        guard voice, !over else { return nil }
        waiting = false; breath = nil
        switch k {
        case .fork:
            var exits = last.crossing.map { worth($0, last.genre) } ?? []
            if exits.isEmpty { exits = [.init(.left, Genre.allCases.first { $0 != last.genre }!), .init(.right, last.genre, rare: true)] }
            passedFork = last.crossing?.id; return say(.fork, exits.compactMap(announce))
        case .distance:
            let k = min(20, max(1, Int(last.distance / 500))), pace = k % 2 == 0 ? ["pace-6-00"] : []
            return say(.distance, (["km-\(k / 2)" + (k % 2 == 0 ? "" : "-5")] + pace).compactMap(find))
        case .ask:
            guard microphone == .allowed else { return microphone == .unknown ? .requestMicrophone : nil }
            // Проверяют много раз подряд, а вопросов и ответов в запасе немного.
            left += all.filter { r in r.tag.hasPrefix("talk") && !left.contains(r) }
            guard let r = pick("talk-ask") else { return nil }
            waiting = true; return say(.ask, [r])
        default: return nil
        }
    }

    // MARK: что происходит

    private mutating func follow(_ m: Moment, _ dt: Double) {
        busySince = m.busy ? busySince ?? m.time : nil
        if m.gait != .standing { moving += dt }
        beat += (m.cadence - beat) * (1 - exp(-dt / 20))
        if m.gait == .running {
            // Короткая заминка ровный бег не обнуляет.
            off = 0; if m.even { running += dt }
            if let b = back, m.time - b > 20 { back = nil }
            if resting > 60 { back = m.time }
            resting = 0; walkDone = false
        } else {
            off += dt; resting += dt; back = nil; if off > 5 { running = 0; faster = 0 }
        }
        if let a = asked.last, m.gait == .running, beat > a.cadence * 1.06 { faster += dt } else { faster = 0 }
        let k = Int(m.distance / 500)
        if k > mark {
            var ids = ["km-\(k / 2)" + (k % 2 == 0 ? "" : "-5")]
            if k % 2 == 0 {
                // Темп последнего километра без остановок. Только если прошлый километр тоже видели.
                let s = moving - split.moving; if split.at == Double(k - 2), (240...720).contains(s) { let r = Int((s / 30).rounded()) * 30; ids.append(String(format: "pace-%d-%02d", r / 60, r % 60)) }
                split = (Double(k), moving)
            }
            mark = k; due = (ids, m.time)
        }
    }

    // MARK: развилки

    /// О чём стоит сказать: только то, что меняет музыку. Редкая арка первой.
    private func worth(_ c: Crossing, _ playing: Genre) -> [Crossing.Exit] { let g = c.arriving ?? playing; return Array(c.exits.filter { $0.rare || $0.genre != g }.sorted { $0.rare && !$1.rare }.prefix(2)) }
    private func announce(_ e: Crossing.Exit) -> Remark? { find("fork-\(e.side.rawValue)-\(e.rare ? "rare" : e.genre.word)") }
    private mutating func fork(_ m: Moment) -> Act? {
        guard let c = m.crossing, c.id != passedFork else { return nil }
        // Восемь секунд до поворота. Ближе пяти уже поздно: реплика догнала бы его за поворотом.
        guard c.distance <= min(45, max(30, m.speed * 8)) else { return nil }
        guard c.distance >= max(12, m.speed * 5) else { passedFork = c.id; return nil }
        let all = worth(c, m.genre).compactMap(announce)
        guard m.time - forkAt > Self.forkGap, m.speed > 0.7, !all.isEmpty else { return nil }
        passedFork = c.id; return say(.fork, all)
    }

    // MARK: разговорный темп

    private mutating func ask(_ m: Moment) -> Act? {
        guard microphone != .denied, asked.count < Self.asks, m.gait == .running, m.even, m.time - otherAt > Self.gap, m.time - spokeAt > 20 else { return nil }
        if let c = m.crossing, c.distance < 25 { return nil }
        if let a = asked.last { guard m.time - a.at > Self.askGap && running > Self.steady || faster > 90 else { return nil } } else { guard running > Self.steady else { return nil } }
        guard microphone == .allowed else { return .requestMicrophone }
        guard let r = pick("talk-ask") else { return nil }
        asked.append((m.time, beat)); faster = 0; waiting = true; return say(.ask, [r])
    }

    // MARK: остальное

    private mutating func small(_ m: Moment) -> Act? {
        if !started { if m.time > 20 { started = true } else if m.time > 4 { started = true; if let r = pick("start") { return say(.start, [r]) } }; return nil }
        // Через полторы минуты ходьбы говорить про неё уже поздно.
        if resting > 60, m.gait == .walking, !walkDone {
            if resting > 90 { walkDone = true } else if quiet(m), let r = pick("walk") { walkDone = true; return say(.walk, [r]) }
        }
        guard quiet(m), m.gait == .running else { return nil }
        if let b = back, m.time - b > 6 { back = nil; if let r = pick("back") { return say(.back, [r]) } }
        if m.time - jokeAt > Self.jokeGap, let r = pick("joke") { jokeAt = m.time; return say(.joke, [r]) }
        return nil
    }
    private func quiet(_ m: Moment) -> Bool { m.time - spokeAt > Self.gap }

    // MARK: реплики

    private mutating func say(_ k: Kind, _ r: [Remark]) -> Act { speaking = k; return .say(Line(kind: k, remarks: r)) }
    private func find(_ id: String) -> Remark? { left.first { $0.id == id } }
    /// Случайная из ещё не сказанных. Кончились - молчит.
    private mutating func pick(_ tag: String) -> Remark? {
        let fit = left.indices.filter { left[$0].tag == tag }; guard !fit.isEmpty else { return nil }
        return left.remove(at: fit[min(fit.count - 1, Int(random.unit() * Double(fit.count)))])
    }
}
extension Genre {
    /// Имя жанра в номерах реплик.
    var word: String { switch self { case .funk: "funk"; case .hyperpop: "hyperpop"; case .industrialRock: "industrial"; case .orchestral: "orchestral"; case .garageRock: "garage" } }
}
