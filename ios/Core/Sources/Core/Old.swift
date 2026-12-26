// Нужно только Composer и Synth. Удаляется вместе с ними.

/// Инструмент в воротах. Темп бега после ворот пишет его партию.
public enum Instrument: Int, CaseIterable, Sendable {
    case pulse = 1, clicks, bass, claps, chords, kick, arp, rave, lead, full
    public var name: String {
        switch self {
        case .pulse, .kick: "Бочка"; case .clicks: "Тарелки"; case .claps: "Хлопки"; case .bass, .rave: "Бас"
        case .chords: "Аккорды"; case .arp: "Арпеджио"; case .lead: "Мелодия"; case .full: "Полный газ"
        }
    }
    /// Что ворота предлагают: по одному инструменту на каждое место в составе трека.
    public static let band: [Instrument] = [.kick, .clicks, .claps, .bass, .chords, .arp, .lead]
}

/// Ступени трека. Каждая добавляет звук и остаётся до конца пробежки. `need` - сколько ворот пройти.
/// Пороги рассчитаны на новичка: «Пульс» в первую минуту, «Полный газ» около 20-й.
public struct Stage: Sendable {
    public let name: String, need: Int
    public static let all: [Stage] = [
        .init(name: "Воздух", need: 0), .init(name: "Пульс", need: 1), .init(name: "Щелчки", need: 4),
        .init(name: "Бас", need: 7), .init(name: "Хлопки", need: 11), .init(name: "Аккорды", need: 16),
        .init(name: "Прямая бочка", need: 21), .init(name: "Арпеджио", need: 27), .init(name: "Рейв-бас", need: 33),
        .init(name: "Мелодия", need: 40), .init(name: "Полный газ", need: 47),
    ]
    /// После «Полного газа» трек поднимается ещё три раза. Третий подъём - финал.
    public static let lift = 5, lifts = 3
    public static func level(_ score: Int) -> Int { all.lastIndex { score >= $0.need } ?? 0 }
    public static func lift(_ score: Int) -> Int { min(lifts, max(0, score - all.last!.need) / lift) }
    /// Имя того, что звучит сейчас.
    public static func title(_ score: Int) -> String {
        switch lift(score) { case 0: all[level(score)].name; case 1: "Выше"; case 2: "Ещё выше"; default: "Финал" }
    }
    /// Что откроется следующим и сколько ворот осталось.
    public static func next(_ score: Int) -> (name: String, left: Int)? {
        let l = level(score)
        if l + 1 < all.count { return (all[l + 1].name, all[l + 1].need - score) }
        guard lift(score) < lifts else { return nil }
        let need = all[l].need + (lift(score) + 1) * lift
        return (title(need), need - score)
    }
    /// 0...1 внутри текущей ступени.
    public static func fraction(_ score: Int) -> Double {
        let l = level(score)
        guard l + 1 < all.count else { return lift(score) == lifts ? 1 : Double((score - all[l].need) % lift) / Double(lift) }
        return Double(score - all[l].need) / Double(all[l + 1].need - all[l].need)
    }
}
/// Голос, который редкие ворота добавляют в трек до конца пробежки.
public enum RareSound: Int, CaseIterable, Sendable { case bells, strings, horn
    public var name: String { switch self { case .bells: "Колокола"; case .strings: "Струны"; case .horn: "Рог" } }
}
