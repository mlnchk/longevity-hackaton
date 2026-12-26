import Foundation
import simd

/// Реплика Саманты: о чём она, что сказать и с какой интонацией её озвучивали.
public struct Remark: Codable, Sendable, Identifiable, Equatable {
    public let id: String, tag: String, text: String, tone: String
    public init(id: String, tag: String, text: String, tone: String = "") { self.id = id; self.tag = tag; self.text = text; self.tone = tone }
}

/// Что Саманте сказать дальше. Не повторяется, не мусолит один предмет и всё настойчивее замечает, что человек ещё дома.
public struct Banter: Sendable {
    /// Предметы, о которых есть шутки. Остальные метки служебные.
    public static let things: Set<String> = ["bed", "sofa", "desk", "laptop", "screen", "cup", "food", "plant", "cat", "dog", "clothes", "shoes", "window", "door", "mirror", "books", "mess", "empty", "dark"]
    /// Через сколько секунд ожидания у двери пора спросить «всё ещё дома?».
    static let nags = [35.0, 75, 120, 175, 240]
    /// Запись спорная: звучит, только когда других реплик про этот предмет не осталось.
    static let doubtful: Set<String> = ["screen-1"]
    private var left: [Remark], last = "", nagged = 0, random: SeededRandom
    public init(_ all: [Remark], seed: UInt64) { left = all; random = SeededRandom(seed) }

    /// Реплика по сценарию: приветствие, шаг, прощание. `nil`, если таких больше нет.
    public mutating func say(_ tag: String) -> Remark? {
        let all = left.indices.filter { left[$0].tag == tag }, clear = all.filter { !Self.doubtful.contains(left[$0].id) }
        let fit = clear.isEmpty ? all : clear
        guard !fit.isEmpty else { return nil }
        let r = left.remove(at: fit[min(fit.count - 1, Int(random.unit() * Double(fit.count)))]); last = tag; return r
    }
    /// Что сказать между делом. `seen` - что в кадре, самое заметное первым. `waiting` - сколько секунд человек собирается выйти.
    public mutating func next(seen: [String], waiting: Double) -> Remark? {
        // «Всё ещё дома?» идёт строго по нарастанию.
        if nagged < Self.nags.count, waiting >= Self.nags[nagged], last != "home", let i = left.firstIndex(where: { $0.tag == "home" }) { nagged += 1; last = "home"; return left.remove(at: i) }
        for t in seen where Self.things.contains(t) && t != last { if let r = say(t) { return r } }
        // Два общих замечания подряд звучат как радио: лучше дождаться предмета.
        return last == "any" && !seen.isEmpty ? nil : say("any")
    }
    /// О каких предметах ещё есть что сказать.
    public var topics: [String] { Array(Set(left.map(\.tag)).intersection(Self.things)).sorted() }
}

/// Вышел ли человек на улицу. Одного признака мало: с балкона видно небо, а GPS прыгает и дома.
public struct OutsideJudge: Sendable {
    private var frames: [Bool] = [], anchor: (p: P2, accuracy: Double)?, far = 0, sharp = 0
    public init() {}
    /// Что увидела камера. Тёмный или непонятный кадр сюда не попадает.
    public mutating func saw(outdoors: Bool) { frames = (frames + [outdoors]).suffix(3) }
    public mutating func fix(_ p: P2, accuracy a: Double) {
        sharp = a <= 12 ? sharp + 1 : 0
        guard a <= 30 else { return }
        guard let start = anchor else { anchor = (p, a); return }
        // Точку отсчёта уточняем, пока человек не ушёл от неё.
        if a < start.accuracy, simd_distance(p, start.p) < start.accuracy { anchor = (p, a) }
        far = simd_distance(p, start.p) > 20 + min(10, a / 2) ? far + 1 : 0
    }
    public var outside: Bool {
        let sky = frames.filter { $0 }.count
        guard far >= 3, !(frames.count == 3 && sky == 0) else { return false }
        return sky >= 2 || sharp >= 3
    }
}
