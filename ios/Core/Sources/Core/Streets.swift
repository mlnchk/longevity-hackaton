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

/// Жанры дорог, только из набора бегуна. Соседние улицы стараются отличаться.
struct Paint: Sendable {
    private(set) var genres: [Genre]
    /// Дорога -> её жанр.
    private(set) var of: [Int: Genre] = [:]

    init(_ g: GenreSet) { genres = g.list }
    func genre(_ way: Int) -> Genre { of[way] ?? genres[0] }

    /// Красит новый участок. Уже покрашенные улицы цвет не меняют, самая первая получает первый жанр набора.
    mutating func lay(_ net: PathNetwork, here: Int?) {
        var c = Coat(net, of); if c.done.isEmpty, let r = here.flatMap({ net.streets.of[$0] }) { c.done[r] = genres[0] }
        c.fill(genres); of = c.ways(net)
    }
    /// Набор сменился. Улицы, чей жанр остался, цвет не меняют, остальные красятся заново. Улица под ногами `here` получает `under`.
    mutating func pick(_ new: GenreSet, under: Genre?, here: Int?, _ net: PathNetwork) {
        let added = new.list.filter { !genres.contains($0) }, s = net.streets, mine = here.flatMap { s.of[$0] }; genres = new.list
        var c = Coat(net, of); c.done = c.done.filter { new.contains($0.value) }
        if let mine, let under, c.done[mine] != under {
            for n in (s.near[mine] ?? [:]).keys where c.done[n] == under { c.done[n] = nil }
            c.done[mine] = under
        }
        c.fill(genres); for g in added { c.share(g, of: genres.count, around: mine) }
        of = c.ways(net)
    }

    /// Раскраска улиц одного участка.
    private struct Coat {
        let s: Streets
        var done: [Int: Genre] = [:]
        init(_ net: PathNetwork, _ of: [Int: Genre]) { s = net.streets; for w in net.playable { if let g = of[w.id] { done[s.of[w.id]!] = g } } }
        func ways(_ net: PathNetwork) -> [Int: Genre] { Dictionary(net.playable.compactMap { w in done[s.of[w.id]!].map { (w.id, $0) } }, uniquingKeysWith: { a, _ in a }) }

        /// Сколько метров у каждого жанра и сколько общих перекрёстков у улицы с улицами каждого жанра.
        private func used() -> [Double] { var u = [Double](repeating: 0, count: Genre.allCases.count); for (r, g) in done { u[g.rawValue] += s.length[r] ?? 0 }; return u }
        private func clash(_ r: Int) -> [Int] { var c = [Int](repeating: 0, count: Genre.allCases.count); for (n, x) in s.near[r] ?? [:] { if let g = done[n] { c[g.rawValue] += x } }; return c }
        /// Улицы вширь от данных, у оставшихся островков свой порядок.
        private func wide(from first: [Int]) -> [Int] {
            var out = first, seen = Set(first), at = 0
            for r in s.length.keys.sorted() + [.min] {
                while at < out.count { for n in (s.near[out[at]] ?? [:]).keys.sorted() where seen.insert(n).inserted { out.append(n) }; at += 1 }
                if r != .min, seen.insert(r).inserted { out.append(r) }
            }
            return out
        }
        /// Красит улицы без жанра: меньше всего совпадений с соседями, потом меньше всего метров.
        mutating func fill(_ genres: [Genre]) {
            let free = wide(from: done.keys.sorted()).filter { done[$0] == nil }; var used = used()
            func best(_ c: [Int]) -> Genre { genres.enumerated().min { (Double(c[$0.element.rawValue]), used[$0.element.rawValue], $0.offset) < (Double(c[$1.element.rawValue]), used[$1.element.rawValue], $1.offset) }!.element }
            for r in free { let g = best(clash(r)); done[r] = g; used[g.rawValue] += s.length[r] ?? 0 }
            // Первый проход идёт вслепую: улицы, которым не повезло с соседями, перекрашиваем.
            for _ in 0..<6 { for r in free.sorted() { let c = clash(r), old = done[r]!, g = best(c); if c[g.rawValue] < c[old.rawValue] { used[old.rawValue] -= s.length[r] ?? 0; used[g.rawValue] += s.length[r] ?? 0; done[r] = g } } }
        }
        /// Новому жанру нужны свои улицы. Берём их у жанров, которым досталось больше равной доли, ближние первыми.
        mutating func share(_ g: Genre, of count: Int, around mine: Int?) {
            var used = used(); let fair = used.reduce(0, +) / Double(count)
            for r in wide(from: mine.map { [$0] } ?? []) where r != mine && used[g.rawValue] < fair {
                guard let old = done[r], old != g, used[old.rawValue] > fair else { continue }
                let c = clash(r); guard c[g.rawValue] == 0 || c[g.rawValue] < c[old.rawValue] else { continue }
                done[r] = g; used[old.rawValue] -= s.length[r] ?? 0; used[g.rawValue] += s.length[r] ?? 0
            }
        }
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
