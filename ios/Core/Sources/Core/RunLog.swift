import Foundation
import simd

/// Где был бегун в каждую секунду записи. Время считается по записанному звуку, поэтому карта и трек
/// не расходятся даже после звонка. Строки дописываются в файл по ходу бега: сбой теряет последние полсекунды.
public struct RunLog: Sendable {
    public struct Point: Sendable {
        public let time: Double, position: P2, genre: Genre
        public let distance: Double, moving: Double, gates: Int
        /// Из них сменили жанр. Остальные - соло, отрезок они не режут.
        public let drops: Int
        public init(time: Double, position: P2, genre: Genre, distance: Double, moving: Double, gates: Int, drops: Int? = nil) {
            self.time = time; self.position = position; self.genre = genre; self.distance = distance; self.moving = moving; self.gates = gates; self.drops = drops ?? gates
        }
    }
    /// Где на Земле ноль координат.
    public private(set) var origin = GeoPoint(lat: 0, lon: 0)
    public private(set) var points: [Point] = []
    public init() {}

    /// Добавляет точку и возвращает строки для файла. Первая точка GPS может сдвинуть ноль, тогда он пишется заново.
    public mutating func add(_ p: Point, origin o: GeoPoint) -> String {
        var out = ""
        if points.isEmpty || o != origin { origin = o; out = "o \(o.lat) \(o.lon)\n" }
        points.append(p)
        // Число арок стоит дважды: на четвёртом месте раньше был счёт, а старые записи ещё читаются.
        return out + "p \(p.time) \(p.position.x) \(p.position.y) \(p.gates) \(p.genre.rawValue) \(p.distance) \(p.moving) \(p.gates) \(p.drops)\n"
    }
    /// Оборванная последняя строка пропускается.
    public init(text: String) {
        for l in text.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
            let w = l.split(separator: " "), n = w.dropFirst().compactMap { Double($0) }
            if w.first == "o", n.count == 2 { origin = GeoPoint(lat: n[0], lon: n[1]) }
            if w.first == "p", (8...9).contains(n.count), let g = Genre(rawValue: Int(n[4])) { points.append(Point(time: n[0], position: P2(n[1], n[2]), genre: g, distance: n[5], moving: n[6], gates: Int(n[7]), drops: n.count > 8 ? Int(n[8]) : nil)) }
        }
    }

    /// Кусок пробежки от одной арки со сменой жанра до следующей. Стоянка внутри входит в его время, поэтому темп падает.
    public struct Section: Sendable, Equatable {
        public let genre: Genre, start: Double, end: Double, distance: Double
        public init(genre: Genre, start: Double, end: Double, distance: Double) { self.genre = genre; self.start = start; self.end = end; self.distance = distance }
        public var duration: Double { end - start }
        /// Метры в секунду.
        public var speed: Double { duration > 0 ? distance / duration : 0 }
        /// Секунды на километр. `nil`, если почти стоял: шаг медленнее 25 минут на километр темпом не назовёшь.
        public var pace: Double? { speed > 0.67 ? 1000 / speed : nil }
    }
    /// Отрезки по порядку, без дыр от нуля до `end`. Новый начинается в арке со сменой жанра, а без арки там, где сменился жанр.
    public func sections(until end: Double) -> [Section] {
        guard let first = points.first, let last = points.last else { return [] }
        var out: [Section] = [], from = first, start = 0.0
        for (a, b) in zip(points, points.dropFirst()) where (b.drops != a.drops || b.genre != a.genre) && b.time > start && b.time < end {
            out.append(Section(genre: from.genre, start: start, end: b.time, distance: b.distance - from.distance)); from = b; start = b.time
        }
        return out + [Section(genre: from.genre, start: start, end: max(start, end), distance: last.distance - from.distance)]
    }
    /// Самый быстрый отрезок. Короче ста метров или полминуты не считается: там темп решает ошибка GPS.
    public static func fastest(_ all: [Section]) -> Int? {
        all.indices.filter { all[$0].distance >= 100 && all[$0].duration >= 30 && all[$0].pace != nil }.max { all[$0].speed < all[$1].speed }
    }

    /// Последняя точка не позже этой секунды.
    public func index(at t: Double) -> Int? {
        guard !points.isEmpty else { return nil }
        var a = 0, b = points.count
        while b - a > 1 { let m = (a + b) / 2; if points[m].time <= t { a = m } else { b = m } }
        return a
    }
    /// Где бегун был на этой секунде трека. Между точками едет плавно, через скачок координат перепрыгивает.
    public func position(at t: Double) -> P2? {
        guard let i = index(at: t) else { return nil }
        let a = points[i]; guard i + 1 < points.count else { return a.position }
        let b = points[i + 1]; guard b.time > a.time, simd_distance(a.position, b.position) < 25 else { return a.position }
        return a.position + (b.position - a.position) * min(1, max(0, (t - a.time) / (b.time - a.time)))
    }
}
