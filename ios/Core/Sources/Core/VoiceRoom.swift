/// Место, которое музыка уступает голосу. Полоса речи уходит глубоко, вся музыка чуть-чуть: бочка и бас остаются, мелодия отступает.
/// Начало и конец реплики игра знает сама, поэтому громкость голоса никто не слушает.
public struct VoiceRoom: Sendable {
    /// Ради чего уступать. Микрофону мешает вся музыка, поэтому для него глубже.
    public enum Reason: Int, CaseIterable, Sendable { case voice, microphone }
    /// Спад успевает до первого слова: реплика начинается через 0,2 с после `set`. После голоса музыка ждёт следующую фразу и потом мягко возвращается.
    public static let fall = 0.2, hold = 0.5, rise = 0.7
    /// На сколько децибел тише полоса речи и вся музыка вместе с ней.
    private static let speech = [-10.0, -10], all = [-3.0, -16]
    private struct Side { var on = false, depth = 0.0, wait = 0.0 }
    private var sides = Reason.allCases.map { _ in Side() }
    public init() {}

    public mutating func set(_ on: Bool, for r: Reason = .voice) {
        if sides[r.rawValue].on, !on { sides[r.rawValue].wait = Self.hold }
        sides[r.rawValue].on = on
    }
    public mutating func step(_ dt: Double) {
        for i in sides.indices {
            if sides[i].on { sides[i].depth = min(1, sides[i].depth + dt / Self.fall) }
            else if sides[i].wait > 0 { sides[i].wait -= dt }
            else { sides[i].depth = max(0, sides[i].depth - dt / Self.rise) }
        }
    }
    /// Больше ничего не меняется, пока не позовут `set`.
    public var still: Bool { sides.allSatisfy { $0.on ? $0.depth == 1 : $0.depth == 0 } }
    public var speech: Double { deepest(Self.speech) }
    public var all: Double { deepest(Self.all) }
    private func deepest(_ by: [Double]) -> Double { zip(sides, by).map { $0.depth * $0.depth * (3 - 2 * $0.depth) * $1 }.min()! }
}
