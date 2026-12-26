import Foundation
import simd

/// Кусок дороги внутри одной зоны: для карты.
public struct Lane: Sendable {
    public let points: [P2]
    /// Цвет открытой дороги. `nil` у открытой - сюрприз, у закрытой - туман.
    public let genre: Genre?
    public let zone: Int, open: Bool
}

/// Дорога от перекрёстка до перекрёстка или до тупика.
struct Stretch: Sendable {
    let points: [P2], ways: [Int], length: Double, quiet: Bool

    /// Дорога и направление в `s` метрах от начала.
    func at(_ s: Double) -> (p: P2, direction: Double, way: Int) {
        var left = max(0, s)
        for i in ways.indices {
            let d = points[i + 1] - points[i], l = simd_length(d)
            if left <= l || i == ways.count - 1 { return (points[i] + d * (l > 0 ? min(1, left / l) : 0), atan2(d.y, d.x), ways[i]) }
            left -= l
        }
        return (points[0], 0, 0)
    }
    func touches(_ c: P2, _ r: Double) -> Bool {
        zip(points, points.dropFirst()).contains { a, b in let ab = b - a, q = a + ab * min(1, max(0, simd_dot(c - a, ab) / max(1e-9, simd_length_squared(ab)))); return simd_distance_squared(q, c) < r * r }
    }
    static func cut(_ ways: [Way]) -> [Stretch] {
        var links: [Int: [Int: Int]] = [:], place: [Int: P2] = [:], order: [Int] = [], paths = Set<Int>()
        for w in ways { if w.kind == .path { paths.insert(w.id) }
            for (n, p) in zip(w.nodes, w.points) { if place.updateValue(p, forKey: n) == nil { order.append(n) } }
            for (a, b) in zip(w.nodes, w.nodes.dropFirst()) where a != b { if links[a]?[b] == nil { links[a, default: [:]][b] = w.id; links[b, default: [:]][a] = w.id } }
        }
        struct Edge: Hashable { let a: Int, b: Int; init(_ x: Int, _ y: Int) { a = min(x, y); b = max(x, y) } }
        var used = Set<Edge>(), out: [Stretch] = []
        func walk(_ n: Int, _ to: Int) {
            guard used.insert(Edge(n, to)).inserted else { return }
            var line = [n, to], ids = [links[n]![to]!]
            while let next = links[line.last!]!.count == 2 ? links[line.last!]!.first(where: { $0.key != line[line.count - 2] }) : nil, used.insert(Edge(line.last!, next.key)).inserted { line.append(next.key); ids.append(next.value) }
            let p = line.map { place[$0]! }; out.append(Stretch(points: p, ways: ids, length: zip(p, p.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }, quiet: ids.allSatisfy(paths.contains)))
        }
        // Сначала от перекрёстков и тупиков, потом кольца без единого перекрёстка.
        for whole in [false, true] { for n in order { if let l = links[n], whole || l.count != 2 { for to in l.keys.sorted() { walk(n, to) } } } }
        return out
    }
}
