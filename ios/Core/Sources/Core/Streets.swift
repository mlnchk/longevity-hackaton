import Foundation
import simd

/// Отрезок дорожки одного жанра: для карты.
public struct Lane: Sendable {
    public let points: [P2], genre: Genre
}

/// Улицы целиком: куски OSM с одним названием, а без названия - продолжающие друг друга почти по прямой.
struct Streets: Sendable {
    /// Дорога -> её улица. Улица названа наименьшим номером дороги в ней.
    private(set) var of: [Int: Int] = [:]
    /// Улица -> соседи и сколько у них общих перекрёстков.
    private(set) var near: [Int: [Int: Int]] = [:]
    private(set) var length: [Int: Double] = [:]

    init(_ ways: [Way]) {
        var root = Array(ways.indices)
        func find(_ i: Int) -> Int { var i = i; while root[i] != i { i = root[i] }; return i }
        func join(_ a: Int, _ b: Int) { let x = find(a), y = find(b); if x != y { root[max(x, y)] = min(x, y) } }
        var ends: [Int: [(way: Int, out: P2)]] = [:], touch: [Int: Set<Int>] = [:], names: [String: Int] = [:]
        for (i, w) in ways.enumerated() {
            if let n = w.name { if let j = names[n] { join(i, j) } else { names[n] = i } }
            for n in w.nodes { touch[n, default: []].insert(i) }
            let p = w.points, last = p.count - 1
            ends[w.nodes[0], default: []].append((i, simd_normalize(p[1] - p[0] + P2(1e-9, 0)))); ends[w.nodes[last], default: []].append((i, simd_normalize(p[last - 1] - p[last] + P2(1e-9, 0))))
        }
        for (n, e) in ends {
            // Не перекрёсток, а стык двух кусков: дорога та же, жанр посреди неё не меняется.
            if e.count == 2, touch[n]!.count == 2 { join(e[0].way, e[1].way); continue }
            // На перекрёстке безымянную дорогу продолжает только самая прямая.
            var pairs: [(k: Double, a: Int, b: Int)] = []
            for a in e.indices { for b in e.indices where b > a && e[a].way != e[b].way {
                let x = ways[e[a].way], y = ways[e[b].way], k = simd_dot(e[a].out, e[b].out)
                if x.name == nil, y.name == nil, x.kind == y.kind, k < -0.85 { pairs.append((k, a, b)) }
            } }
            var taken = Set<Int>(); for p in pairs.sorted(by: { $0 < $1 }) where !taken.contains(p.a) && !taken.contains(p.b) { taken.formUnion([p.a, p.b]); join(e[p.a].way, e[p.b].way) }
        }
        // Тротуар вдоль улицы - та же улица: арка на обоих одна, и жанр должен быть один.
        let roads = ways.indices.filter { ways[$0].kind != .path }.map { i in (i, ways[i].points.reduce((P2(repeating: .infinity), P2(repeating: -.infinity))) { (simd_min($0.0, $1), simd_max($0.1, $1)) }) }
        for (i, w) in ways.enumerated() where w.kind == .path && w.name == nil && w.length > 12 {
            let near = roads.filter { r in w.points.contains { p in all(p .> r.1.0 - 9) && all(p .< r.1.1 + 9) } }; guard !near.isEmpty else { continue }
            var beside: [Int: Int] = [:], n = 0, along = 0
            for s in stride(from: 4, to: w.length, by: 8) {
                n += 1; let p = Run.point(w.points, at: s), d = Run.point(w.points, at: s + 2) - Run.point(w.points, at: s - 2)
                var hit = Set<Int>()
                for r in near { for (a, b) in zip(ways[r.0].points, ways[r.0].points.dropFirst()) {
                    let ab = b - a, l = simd_length(ab); guard l > 1e-6 else { continue }
                    let q = a + ab * min(1, max(0, simd_dot(p - a, ab) / (l * l))); if simd_distance(p, q) < 9, abs(simd_dot(d, ab)) > 0.94 * l * simd_length(d) { hit.insert(find(r.0)) }
                } }
                if !hit.isEmpty { along += 1 }; for h in hit { beside[h, default: 0] += 1 }
            }
            if let b = beside.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), Double(along) > Double(n) * 0.6 { join(i, b.key) }
        }
        var name: [Int: Int] = [:]; for (i, w) in ways.enumerated() { let r = find(i); name[r] = min(name[r] ?? .max, w.id) }
        for (i, w) in ways.enumerated() { let s = name[find(i)]!; of[w.id] = s; length[s, default: 0] += w.length }
        for t in touch.values { let s = Set(t.map { name[find($0)]! }); for a in s { for b in s where a != b { near[a, default: [:]][b, default: 0] += 1 } } }
    }
}

/// Краски дорог. Их три: улица старта и ещё две, соседние улицы стараются отличаться.
/// Какой жанр у краски, решает `palette`, поэтому смена жанра не перемешивает карту.
struct Paint: Sendable {
    var palette: [Genre]
    private(set) var slot: [Int: Int] = [:]

    /// Рядом с выбранным жанром - два других. Funk и industrial rock почти одного цвета, вместе их не берём.
    init(_ home: Genre, seed: UInt64) {
        let clash: Set<Genre> = [.funk, .industrialRock]
        let rest = Genre.allCases.filter { $0 != home }, pairs = rest.indices.flatMap { i in rest[(i + 1)...].map { [rest[i], $0] } }.filter { !clash.isSubset(of: Set($0 + [home])) }
        var r = SeededRandom(seed ^ 0x9A1); palette = [home] + pairs[min(pairs.count - 1, Int(r.unit() * Double(pairs.count)))]
    }
    func genre(_ way: Int) -> Genre { palette[slot[way] ?? 0] }

    /// Красит новый участок. Уже покрашенные улицы цвет не меняют.
    mutating func lay(_ net: PathNetwork, start: Int?) {
        let s = net.streets; var done: [Int: Int] = [:], used = [0.0, 0, 0]
        for w in net.playable { if let k = slot[w.id] { done[s.of[w.id]!] = k } }
        if done.isEmpty, let start, let home = s.of[start] { done[home] = 0 }
        let fixed = Set(done.keys); for (r, k) in done { used[k] += s.length[r] ?? 0 }
        func clash(_ r: Int) -> [Int] { var c = [0, 0, 0]; for (n, x) in s.near[r] ?? [:] { if let k = done[n] { c[k] += x } }; return c }
        func best(_ r: Int) -> Int { let c = clash(r); return (0..<3).min { (Double(c[$0]), used[$0], $0) < (Double(c[$1]), used[$1], $1) }! }
        // От старта вширь, у оставшихся островков свой порядок.
        var queue = fixed.sorted(), seen = fixed, left = s.length.keys.sorted()[...]
        while true {
            if queue.isEmpty { while let r = left.first, seen.contains(r) { left.removeFirst() }; guard let r = left.popFirst() else { break }; seen.insert(r); queue = [r] }
            let r = queue.removeFirst(); if done[r] == nil { let k = best(r); done[r] = k; used[k] += s.length[r] ?? 0 }
            for n in (s.near[r] ?? [:]).keys.sorted() where seen.insert(n).inserted { queue.append(n) }
        }
        // Первый проход идёт вслепую: улицы, которым не повезло с соседями, перекрашиваем.
        for _ in 0..<6 { for r in done.keys.sorted() where !fixed.contains(r) { let k = done[r]!, b = best(r), c = clash(r); if c[b] < c[k] { used[k] -= s.length[r] ?? 0; used[b] += s.length[r] ?? 0; done[r] = b } } }
        slot = Dictionary(net.playable.map { ($0.id, done[s.of[$0.id]!] ?? 0) }, uniquingKeysWith: { a, _ in a })
    }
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
