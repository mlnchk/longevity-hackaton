import Foundation

/// Тренировка «идём и бежим»: отрезки по порядку.
public struct Program: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable { case walk, run }
    public struct Leg: Sendable, Equatable { public let kind: Kind, seconds: Double }
    public let id: String, name: String, about: String, legs: [Leg]
    public var seconds: Double { legs.reduce(0) { $0 + $1.seconds } }

    /// Первая пробежка новичка.
    public static let first = Program(id: "first", name: "Первая пробежка", about: "Идём 5 минут, потом три раза: бежим 1, идём 3", legs: [.init(kind: .walk, seconds: 300)] + (0..<3).flatMap { _ in [.init(kind: .run, seconds: 60), .init(kind: .walk, seconds: 180)] })
    /// Чтобы за пару минут показать, как меняется музыка.
    public static let short = Program(id: "short", name: "Проба", about: "Идём и бежим по 30 секунд", legs: [.walk, .run, .walk, .run, .walk].map { .init(kind: $0, seconds: 30) })
    public static let all = [first, short]
}

/// Ведёт бегуна по программе. Не ругает и не начинает заново: идёшь на беговом отрезке - он просто идёт своим
/// временем, остановился - время ждёт.
public struct Coach: Sendable {
    public enum Event: Sendable, Equatable { case begin(Program.Leg), soon(Program.Kind), finished }
    /// Бег может начаться у ворот настолько раньше или позже срока, секунды.
    static let early = 15.0, late = 25.0
    /// За столько секунд до бега выбираем ворота и показываем их.
    static let lookout = 30.0

    public let program: Program
    /// Номер отрезка. После последнего равен их числу.
    public private(set) var index = 0
    /// Сколько секунд отрезка прошло, без остановок.
    public private(set) var spent = 0.0
    /// Ворота, с которых начнётся бег, и сколько до них метров.
    public private(set) var start: (gate: Int, metres: Double)?
    /// Бегун стоит, время ждёт.
    public private(set) var waiting = false
    private var warned = false, began = false

    public init(_ p: Program) { program = p }
    public var leg: Program.Leg? { index < program.legs.count ? program.legs[index] : nil }
    public var next: Program.Leg? { index + 1 < program.legs.count ? program.legs[index + 1] : nil }
    /// Секунд до конца отрезка. Ждём ворота - уже ноль.
    public var left: Double { max(0, (leg?.seconds ?? 0) - spent) }
    /// 0...1 по всей программе.
    public var progress: Double { (program.legs.prefix(index).reduce(0) { $0 + $1.seconds } + min(spent, leg?.seconds ?? 0)) / program.seconds }
    /// Скоро бег: пора искать для него ворота.
    public var looking: Bool { leg?.kind == .walk && next?.kind == .run && left <= Self.lookout }

    /// Шаг игры. `gates` - ворота впереди, `passed` - пройденные за этот шаг.
    public mutating func update(dt: Double, standing: Bool, speed: Double, gates: [(id: Int, metres: Double)], passed: [Int]) -> [Event] {
        guard let now = leg else { return [] }
        var out: [Event] = []
        if !began { began = true; out.append(.begin(now)) }
        waiting = standing
        if !standing { spent += dt }
        let over = spent - now.seconds
        guard looking else {
            start = nil
            if over >= 0 { return out + step() }
            if over >= -10, !warned, now.seconds > 20, next != nil { warned = true; out.append(.soon(next!.kind)) }
            return out
        }
        if let s = start, passed.contains(s.gate) { return out + step() }
        // Ворота подходят, если дойдём до них около срока. Выбранные держим чуть дольше, чтобы метка не прыгала.
        let ahead = gates.map { (gate: $0.id, metres: $0.metres, at: over + $0.metres / max(1, speed)) }
        func fits(_ g: (gate: Int, metres: Double, at: Double), _ slack: Double) -> Bool { g.at >= -Self.early - slack && g.at <= Self.late + slack }
        if let s = start, let g = ahead.first(where: { $0.gate == s.gate }), fits(g, 8) { start = (g.gate, g.metres) }
        else { start = ahead.filter { fits($0, 0) }.min { abs($0.at) < abs($1.at) }.map { ($0.gate, $0.metres) } }
        // Ворот нет или до них всё никак не дойти: бежим по времени.
        if over >= 0, start == nil || over >= Self.late { return out + step() }
        let wait = start.map { $0.metres / max(1, speed) } ?? -over
        if wait <= 10, !warned, spent > 5 { warned = true; out.append(.soon(.run)) }
        return out
    }
    private mutating func step() -> [Event] {
        index += 1; spent = 0; start = nil; warned = false
        return [leg.map { .begin($0) } ?? .finished]
    }
}

/// Громкость каждой партии. Ничего не знает о том, кто их играет: синтезатор можно заменить дорожками.
public struct Mix: Sendable {
    /// Что остаётся на ходьбе. Ударные и мелодия ждут бега: он звучит как припев.
    static let calm: Set<Instrument> = [.bass, .chords, .arp]
    /// 0...1 по порядку `Instrument.band`.
    public private(set) var gains = [Double](repeating: 1, count: Instrument.band.count)
    public init() {}

    /// `leg` - отрезок программы, `nil` в свободном беге: там играет всё. `live` - партия, которая пишется.
    public mutating func update(leg: Program.Kind?, lineup: [Instrument], live: Instrument?, dt: Double) {
        let soft = lineup.filter(Self.calm.contains), keep = soft.isEmpty ? Set(lineup.prefix(1)) : Set(soft)
        for (i, x) in Instrument.band.enumerated() {
            let want = leg != .walk || x == live || keep.contains(x) ? 1.0 : 0
            // Возвращаются партии быстро, уходят плавно.
            gains[i] += (want - gains[i]) * (1 - exp(-dt / (want > gains[i] ? 0.25 : 1.2)))
        }
    }
}
