import Foundation
import simd

/// Где был бегун в каждую секунду записи. Время считается по записанному звуку, поэтому карта и трек
/// не расходятся даже после звонка. Строки дописываются в файл по ходу бега: сбой теряет последние полсекунды.
public struct RunLog: Sendable {
    public struct Point: Sendable {
        public let time: Double, position: P2, score: Int, genre: Genre
        public let distance: Double, moving: Double, gates: Int
        public init(time: Double, position: P2, score: Int, genre: Genre, distance: Double, moving: Double, gates: Int) {
            self.time = time; self.position = position; self.score = score; self.genre = genre; self.distance = distance; self.moving = moving; self.gates = gates
        }
        public var level: Int { Stage.level(score) }
    }
    /// Где на Земле ноль координат.
    public private(set) var origin = GeoPoint(lat: 0, lon: 0)
    public private(set) var points: [Point] = []
    /// Ворота по порядку: с какой секунды какая партия писалась.
    public private(set) var parts: [(time: Double, part: Jam.Part)] = []
    public init() {}

    /// Добавляет точку и возвращает строки для файла. Первая точка GPS может сдвинуть ноль, тогда он пишется заново.
    public mutating func add(_ p: Point, origin o: GeoPoint) -> String {
        var out = ""
        if points.isEmpty || o != origin { origin = o; out = "o \(o.lat) \(o.lon)\n" }
        points.append(p)
        return out + "p \(p.time) \(p.position.x) \(p.position.y) \(p.score) \(p.genre.rawValue) \(p.distance) \(p.moving) \(p.gates)\n"
    }
    public mutating func add(_ p: Jam.Part, time: Double) -> String { parts.append((time, p)); return "g \(time) \(p.instrument.rawValue) \(p.genre.rawValue)\n" }
    /// Состав трека на этой секунде: на каждое место последняя партия. Порядок - по воротам.
    public func lineup(at t: Double) -> [Jam.Part] { parts.prefix { $0.time <= t }.reduce(into: []) { all, x in all.removeAll { $0.instrument == x.part.instrument }; all.append(x.part) } }
    /// Оборванная последняя строка пропускается.
    public init(text: String) {
        for l in text.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
            let w = l.split(separator: " "), n = w.dropFirst().compactMap { Double($0) }
            if w.first == "o", n.count == 2 { origin = GeoPoint(lat: n[0], lon: n[1]) }
            if w.first == "g", n.count == 3, let i = Instrument(rawValue: Int(n[1])), let g = Genre(rawValue: Int(n[2])) { parts.append((n[0], Jam.Part(instrument: i, genre: g))) }
            if w.first == "p", n.count == 8, let g = Genre(rawValue: Int(n[4])) { points.append(Point(time: n[0], position: P2(n[1], n[2]), score: Int(n[3]), genre: g, distance: n[5], moving: n[6], gates: Int(n[7]))) }
        }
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
