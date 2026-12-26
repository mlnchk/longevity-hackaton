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
    /// Дороги, которые проходят сквозь арку: улица вместе со своими тротуарами. Пробежал по любой - пробежал арку.
    func feet(_ p: P2, direction: Double, half: Double) -> [Foot] {
        let u = P2(cos(direction), sin(direction)), v = P2(-u.y, u.x)
        return segments.compactMap { s in
            let a = nodes[s.a] - p, b = nodes[s.b] - p, x = simd_dot(a, u), y = simd_dot(b, u); guard x * y <= 0, x != y else { return nil }
            let k = x / (x - y), q = a + (b - a) * k, l = simd_distance(a, b); guard abs(simd_dot(q, v)) < half, abs(x - y) > l * 0.5 else { return nil }
            return Foot(a: s.a, b: s.b, t: k * l, length: l, point: q + p, way: s.way, off: 0)
        }
    }
}

/// Расстояния по дорогам от одного или нескольких мест, не дальше `reach`. Сквозь `walls` не проходит.
struct Field: Sendable {
    let roots: [Foot], reach: Double
    private(set) var dist: [Double], prev: [Int]
    /// От какого из мест этот узел ближе.
    private(set) var root: [Int]
    /// Узлы от ближних к дальним.
    private(set) var order: [Int] = []
    private let walls: [Int: [Double]]
    private static func key(_ a: Int, _ b: Int) -> Int { min(a, b) << 32 | max(a, b) }

    init(_ net: PathNetwork, from roots: [Foot], reach: Double = .infinity, walls: [Foot] = []) {
        self.roots = roots; self.reach = reach
        dist = .init(repeating: .infinity, count: net.nodes.count); prev = .init(repeating: -1, count: net.nodes.count); root = prev
        // Стена записана метрами от узла с меньшим номером.
        var w: [Int: [Double]] = [:]; for f in walls { w[Self.key(f.a, f.b), default: []].append(f.a < f.b ? f.t : f.length - f.t) }; self.walls = w
        var heap: [(d: Double, n: Int)] = []
        func push(_ d: Double, _ n: Int) {
            heap.append((d, n)); var i = heap.count - 1
            while i > 0, heap[(i - 1) / 2].d > heap[i].d { heap.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        }
        func pop() -> (d: Double, n: Int)? {
            guard let top = heap.first else { return nil }
            let last = heap.removeLast(); guard !heap.isEmpty else { return top }
            heap[0] = last; var i = 0
            while true { var m = i; for c in [2 * i + 1, 2 * i + 2] where c < heap.count && heap[c].d < heap[m].d { m = c }; if m == i { break }; heap.swapAt(i, m); i = m }
            return top
        }
        for (k, f) in roots.enumerated() { for x in sides(f) where f.off + x.length < dist[x.to] { dist[x.to] = f.off + x.length; prev[x.to] = -1; root[x.to] = k; push(dist[x.to], x.to) } }
        while let (d, n) = pop() {
            guard d <= dist[n], d <= reach else { continue }; order.append(n)
            for e in net.edges[n] where d + e.d < dist[e.to] && !walled(n, e.to) { dist[e.to] = d + e.d; prev[e.to] = n; root[e.to] = root[n]; push(dist[e.to], e.to) }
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
    func distance(to f: Foot) -> Double { let w = ways(from: f); return min(w.a, w.b) }
    /// Метры, если выйти из узла `n` к соседнему `m` и не возвращаться через `n`.
    func distance(leaving n: Int, to m: Int, _ length: Double) -> Double? {
        var best = dist[m] < dist[n] + length - 0.01 ? length + dist[m] : .infinity
        for r in roots { if (r.a, r.b) == (n, m) { best = min(best, r.t) } else if (r.b, r.a) == (n, m) { best = min(best, r.length - r.t) } }
        return best.isFinite ? best : nil
    }

    // MARK: кольцо

    /// Место для арки на пути, который дальше только удаляется от начала.
    struct Spot { let foot: Foot, direction: Double, at: Double, dead: Bool }
    private struct Arc { let from: Int?, to: Int, begin: P2, end: P2, d: Double, length: Double, way: Int }

    /// Места ровно в `r` метрах по дорогам, по одному на каждом пути. Где арке стоять нельзя, место сдвигается дальше по дороге, но не больше чем на `slip`.
    func ring(_ r: Double, _ net: PathNetwork, slip: Double, fit: (P2, Int) -> Bool) -> [Spot] {
        guard let start = roots.first else { return [] }
        // Докуда можно убежать через узел, не возвращаясь: по короткому хвосту видно двор или тупик.
        var far = dist
        for n in order.reversed() { for e in net.edges[n] {
            if prev[e.to] == n { far[n] = max(far[n], dist[e.to] > reach ? dist[e.to] : far[e.to]) } else if e.to != prev[n], !walled(n, e.to) { far[n] = max(far[n], dist[n] + e.d / 2 + 100) }
        } }
        var out: [Spot] = []
        func settle(_ x: Arc, _ t0: Double, _ spare: Double) {
            var t = t0, spare = spare; let u = x.length > 1e-6 ? (x.end - x.begin) / x.length : .zero
            while t <= x.length {
                // Навстречу подошёл другой путь: там стоит его арка.
                if x.d + t > dist[x.to] + x.length - t + 0.01 { return }
                let p = x.begin + u * t
                if fit(p, x.way) {
                    let a = x.from ?? (x.to == start.a ? start.b : start.a), whole = simd_distance(net.nodes[a], net.nodes[x.to])
                    out.append(Spot(foot: Foot(a: a, b: x.to, t: whole - (x.length - t), length: whole, point: p, way: x.way, off: 0), direction: atan2(u.y, u.x), at: x.d + t, dead: far[x.to] - x.d - t < 30)); return
                }
                t += 4; spare -= 4; if spare < 0 { return }
            }
            for e in net.edges[x.to] where e.to != x.from && !same(x.to, e.to, start) && !walled(x.to, e.to) { settle(Arc(from: x.to, to: e.to, begin: x.end, end: net.nodes[e.to], d: x.d + x.length, length: e.d, way: e.way), t - x.length, spare) }
        }
        func enter(_ x: Arc) { let t = r - x.d; if t > 0, t <= x.length { settle(x, t, slip) } }
        for s in sides(start) { enter(Arc(from: nil, to: s.to, begin: start.point, end: net.nodes[s.to], d: start.off, length: s.length, way: start.way)) }
        for n in order where dist[n] < r { for e in net.edges[n] where !same(n, e.to, start) && !walled(n, e.to) { enter(Arc(from: n, to: e.to, begin: net.nodes[n], end: net.nodes[e.to], d: dist[n], length: e.d, way: e.way)) } }
        return out
    }
    private func same(_ a: Int, _ b: Int, _ f: Foot) -> Bool { (a, b) == (f.a, f.b) || (b, a) == (f.a, f.b) }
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

/// Бег вперёд без разворотов: на каждом перекрёстке любая дорога, назад только из тупика.
struct Onward {
    let net: PathNetwork, from: Int, to: Int, at: Double
    private struct Leg { let from: Int, to: Int, skip: Double, d: Double, way: Int }

    /// `course` говорит, в какую сторону по дороге бегут.
    init(_ n: PathNetwork, _ f: Foot, course: Double) {
        let ab = n.nodes[f.b] - n.nodes[f.a], forward = cos(angleDiff(atan2(ab.y, ab.x), course)) > 0
        net = n; (from, to, at) = forward ? (f.a, f.b, f.t) : (f.b, f.a, f.length - f.t); way = f.way
    }
    private let way: Int
    private func key(_ a: Int, _ b: Int) -> Int { a << 32 | b }
    /// Метры от узла до арок на каждом куске, в обе стороны.
    private func marks(_ walls: [Foot]) -> [Int: [Double]] {
        var m: [Int: [Double]] = [:]; for f in walls { m[key(f.a, f.b), default: []].append(f.t); m[key(f.b, f.a), default: []].append(f.length - f.t) }; return m
    }
    private func next(_ x: Leg, _ d: Double) -> [Leg] {
        let on = net.edges[x.to].filter { $0.to != x.from }; return (on.isEmpty ? net.edges[x.to] : on).map { Leg(from: x.to, to: $0.to, skip: 0, d: d, way: $0.way) }
    }
    /// Можно ли пробежать `metres` и не встретить арки.
    func escapes(_ metres: Double, walls: [Foot]) -> Bool {
        let m = marks(walls); var seen: [Int: Double] = [:], open = [Leg(from: from, to: to, skip: at, d: 0, way: way)]
        while let x = open.popLast() {
            let k = key(x.from, x.to); if x.skip == 0 { if let s = seen[k], s >= x.d - 0.5 { continue }; seen[k] = x.d }
            if m[k]?.contains(where: { $0 >= x.skip }) == true { continue }
            let d = x.d + simd_distance(net.nodes[x.from], net.nodes[x.to]) - x.skip; if d > metres { return true }
            open += next(x, d)
        }
        return false
    }
    /// Проходит все дороги вперёд и на каждой после `start` метров предлагает место. `place` ставит арку и отвечает, где она пересекает дороги, или отказывается.
    func cast(from start: Double, to end: Double, walls: [Foot], place: (P2, Double, Int) -> [Foot]?) {
        var m = marks(walls), seen: Set<Int> = [], open = [Leg(from: from, to: to, skip: at, d: 0, way: way)]
        while let i = open.indices.min(by: { open[$0].d < open[$1].d }) {
            let x = open.remove(at: i), k = key(x.from, x.to); if x.skip == 0, !seen.insert(k).inserted { continue }
            let a = net.nodes[x.from], b = net.nodes[x.to], l = simd_distance(a, b); if x.d > end || m[k]?.contains(where: { $0 >= x.skip }) == true { continue }
            var t = max(x.skip, x.skip + start - x.d), stop = false
            while t < l, !stop {
                if let f = place(a + (b - a) * (t / l), atan2(b.y - a.y, b.x - a.x), x.way) { for (k, v) in marks(f) { m[k, default: []] += v }; stop = true }
                t += 3
            }
            if !stop { open += next(x, x.d + l - x.skip) }
        }
    }
}
