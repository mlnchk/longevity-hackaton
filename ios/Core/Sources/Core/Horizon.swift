import Foundation
import simd

/// Место на дороге: кусок графа `a`-`b` и метры от `a`.
struct Foot: Sendable {
    let a: Int, b: Int, t: Double, length: Double, point: P2, way: Int
    /// Метры от точки до дороги.
    let off: Double
}

extension PathNetwork {
    /// Ближайшее место на дороге. `course` не даёт перескочить на поперечную.
    func foot(_ p: P2, course: Double? = nil, within: Double) -> Foot? {
        var best: Foot?, bestCost = Double.infinity
        for s in segments {
            let a = nodes[s.a], b = nodes[s.b]
            if min(a.x, b.x) - within > p.x || max(a.x, b.x) + within < p.x || min(a.y, b.y) - within > p.y || max(a.y, b.y) + within < p.y { continue }
            let ab = b - a, l = simd_length(ab); guard l > 1e-6 else { continue }
            let t = min(l, max(0, simd_dot(p - a, ab) / l)), q = a + ab * (t / l), d = simd_distance(p, q); guard d < within else { continue }
            let cost = d + (course.map { 9 * abs(sin(angleDiff(atan2(ab.y, ab.x), $0))) } ?? 0)
            if cost < bestCost { bestCost = cost; best = Foot(a: s.a, b: s.b, t: t, length: l, point: q, way: s.way, off: d) }
        }
        return best
    }
}

/// Расстояния по дорогам от одного или нескольких мест, не дальше `reach`. Сквозь `walls` не проходит.
struct Field: Sendable {
    let roots: [Foot], reach: Double
    private(set) var dist: [Double]
    private let walls: [Int: [Double]]
    private static func key(_ a: Int, _ b: Int) -> Int { min(a, b) << 32 | max(a, b) }

    init(_ net: PathNetwork, from roots: [Foot], reach: Double = .infinity, walls: [Foot] = []) {
        self.roots = roots; self.reach = reach
        dist = .init(repeating: .infinity, count: net.nodes.count)
        // Стена записана метрами от узла с меньшим номером.
        var w: [Int: [Double]] = [:]; for f in walls { w[Self.key(f.a, f.b), default: []].append(f.a < f.b ? f.t : f.length - f.t) }; self.walls = w
        var heap = Heap()
        for f in roots { for x in sides(f) where f.off + x.length < dist[x.to] { dist[x.to] = f.off + x.length; heap.push(dist[x.to], x.to) } }
        while let (d, n) = heap.pop() {
            guard d <= dist[n], d <= reach else { continue }
            for e in net.edges[n] where d + e.d < dist[e.to] && !walled(n, e.to) { dist[e.to] = d + e.d; heap.push(dist[e.to], e.to) }
        }
    }
    func walled(_ a: Int, _ b: Int) -> Bool { !walls.isEmpty && walls[Self.key(a, b)] != nil }
    /// Куда можно пойти от этого места, если на его же куске дороги нет стены.
    private func sides(_ f: Foot) -> [(to: Int, length: Double)] {
        let w = (walls[Self.key(f.a, f.b)] ?? []).map { f.a < f.b ? $0 : f.length - $0 }
        return (w.contains { $0 < f.t } ? [] : [(f.a, f.t)]) + (w.contains { $0 >= f.t } ? [] : [(f.b, f.length - f.t)])
    }
    /// Метры до места, если идти в сторону `a` и в сторону `b`.
    func ways(from f: Foot) -> (a: Double, b: Double) {
        var x = dist[f.a] + f.t, y = dist[f.b] + f.length - f.t
        for r in roots {
            guard (r.a, r.b) == (f.a, f.b) || (r.b, r.a) == (f.a, f.b) else { continue }
            let t = r.a == f.a ? r.t : r.length - r.t; if t <= f.t { x = min(x, r.off + f.t - t) } else { y = min(y, r.off + t - f.t) }
        }
        return (x, y)
    }
    /// Точка кратчайшего пути в `lead` метрах от места `f`, если уйти к `a` или к `b`. Ближе к цели - сама цель.
    func point(from f: Foot, toA: Bool, lead: Double, _ net: PathNetwork) -> P2 {
        func spot(_ r: Foot) -> P2 { net.nodes[r.a] + (net.nodes[r.b] - net.nodes[r.a]) * (r.t / r.length) }
        var at = f.point, left = lead, n = toA ? f.a : f.b
        /// Шагнуть к `q`. `false`, если метры кончились.
        func go(_ q: P2) -> Bool { let d = simd_distance(at, q); if d >= left { at += (q - at) * (left / d); return false }; at = q; left -= d; return true }
        let on = roots.filter { Self.key($0.a, $0.b) == Self.key(f.a, f.b) && simd_dot(spot($0) - f.point, net.nodes[n] - f.point) > 0 }.min { simd_distance(spot($0), at) < simd_distance(spot($1), at) }
        if let on { _ = go(spot(on)); return at }
        for _ in 0..<100 {
            guard go(net.nodes[n]) else { return at }
            if let r = roots.first(where: { ($0.a == n ? $0.t : $0.b == n ? $0.length - $0.t : .infinity) + $0.off < dist[n] + 0.01 }) { _ = go(spot(r)); return at }
            guard let e = net.edges[n].filter({ dist[$0.to] < dist[n] && !walled(n, $0.to) }).min(by: { $0.d + dist[$0.to] < $1.d + dist[$1.to] }) else { return at }
            n = e.to
        }
        return at
    }
    func distance(to f: Foot) -> Double { let w = ways(from: f); return min(w.a, w.b) }
    /// Метры, если выйти из узла `n` к соседнему `m` и не возвращаться через `n`.
    func distance(leaving n: Int, to m: Int, _ length: Double) -> Double? {
        var best = dist[m] < dist[n] + length - 0.01 ? length + dist[m] : .infinity
        for r in roots { if (r.a, r.b) == (n, m) { best = min(best, r.t) } else if (r.b, r.a) == (n, m) { best = min(best, r.length - r.t) } }
        return best.isFinite ? best : nil
    }
}

/// Перекрёсток, где сходятся три и больше заметных направления.
struct Joint: Sendable {
    struct Exit: Sendable { let at: P2, direction: Double, way: Int, via: Int, length: Double }
    let id: Int, node: Int, position: P2, exits: [Exit]

    static func all(_ net: PathNetwork) -> [Joint] {
        var at: [Int: [Exit]] = [:], place: [Int: (node: Int, p: P2)] = [:]
        for w in net.playable where w.length > 12 {
            guard let line = net.line[w.id] else { continue }
            var walked = 0.0
            for k in w.points.indices {
                if k > 0 { walked += simd_distance(w.points[k - 1], w.points[k]) }
                let n = w.nodes[k], p = w.points[k]
                for (s, next) in [(walked + 9, k + 1), (walked - 9, k - 1)] where s > 0 && s < w.length {
                    let q = Run.point(w.points, at: s), d = q - p
                    at[n, default: []].append(Exit(at: q, direction: atan2(d.y, d.x), way: w.id, via: line[next], length: simd_distance(p, w.points[next]))); place[n] = (line[k], p)
                }
            }
        }
        var out: [Joint] = []
        for n in at.keys.sorted() {
            guard let (node, p) = place[n], at[n]!.count > 2, !out.contains(where: { simd_distance($0.position, p) < 16 }) else { continue }
            var exits: [Exit] = []
            for e in at[n]! where !exits.contains(where: { abs(angleDiff($0.direction, e.direction)) < 0.6 }) { exits.append(e) }
            if exits.count > 2 { out.append(Joint(id: n, node: node, position: p, exits: exits)) }
        }
        return out
    }
}
