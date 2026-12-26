import Foundation
import simd

/// Куда ведёт выход с развилки относительно того, как бегун в неё вбежит.
public enum Side: String, Sendable, CaseIterable { case left, straight, right }

/// Развилка впереди и что звучит за каждым поворотом. Выходы, где арок нет, сюда не попадают.
public struct Crossing: Sendable, Equatable {
    public struct Exit: Sendable, Equatable {
        public let side: Side, genre: Genre, rare: Bool
        public init(_ side: Side, _ genre: Genre, rare: Bool = false) { self.side = side; self.genre = genre; self.rare = rare }
    }
    public let id: Int
    /// Метры до неё по дороге.
    public let distance: Double
    public let exits: [Exit]
    /// С каким жанром бегун туда прибежит: по дороге к развилке ещё может стоять арка. `nil` - ни одной.
    public let arriving: Genre?
    public init(id: Int, distance: Double, exits: [Exit], arriving: Genre? = nil) { self.id = id; self.distance = distance; self.exits = exits; self.arriving = arriving }
}

extension Run {
    /// Куда бегун движется: по следу за последние метры, а не по компасу и не по телефону.
    /// `nil`, пока он стоит, только начал или топчется.
    public var heading: Double? {
        guard let p = trail.last else { return nil }
        var walked = 0.0
        for (a, b) in zip(trail.dropLast().reversed(), trail.dropFirst().reversed()) {
            walked += simd_distance(a, b)
            if walked >= 8 { let d = p - a; return simd_length(d) > walked * 0.75 ? atan2(d.y, d.x) : nil }
        }
        return nil
    }

    /// Ближайшая развилка по дороге, по которой бегут. `nil`, если направление неизвестно или выбирать не из чего.
    public func crossing(within reach: Double = 90) -> Crossing? {
        guard let p = trail.last, let heading, let here = network.stretch(at: p, heading: heading) else { return nil }
        var path = here, gone = 0.0, arriving: Genre?
        // Стыки, входы во дворы и тротуар вдоль улицы - не развилка: идём дальше прямо.
        for _ in 0..<12 {
            gone += path.length; guard gone <= reach, let end = path.points.last else { return nil }
            arriving = arches(on: path).last?.gate.genre ?? arriving
            let into = path.length < 3 ? heading : path.into
            let ways = network.leaving(end, except: path.source).map { ($0, angleDiff($0.out, into)) }.filter { abs($0.1) < 2.6 }
            guard let ahead = ways.min(by: { abs($0.1) < abs($1.1) }) else { return nil }
            let exits = sides(ways)
            if exits.count > 1 { return Crossing(id: Int((end.x * 2).rounded()) &* 1_000_003 &+ Int((end.y * 2).rounded()), distance: gone, exits: exits, arriving: arriving) }
            path = ahead.0
        }
        return nil
    }

    /// Выходы с арками, по одному на сторону.
    private func sides(_ ways: [(road: Road, turn: Double)]) -> [Crossing.Exit] {
        var found: [(turn: Double, genre: Genre, rare: Bool, far: Double)] = []
        for w in ways { if let g = first(on: w.road) { found.append((w.turn, g.genre, g.rare, g.far)) } }
        // Тротуар и улица рядом - один выход: слышна та арка, что ближе.
        var out: [(turn: Double, genre: Genre, rare: Bool, far: Double)] = []
        for f in found.sorted(by: { $0.far < $1.far }) where !out.contains(where: { abs(angleDiff($0.turn, f.turn)) < 0.5 }) { out.append(f) }
        // Прямо может быть только одна дорога: у вилки буквой Y есть левая и правая.
        let near = out.filter { abs($0.turn) < 0.6 }, ahead = near.count == 1 ? near[0].turn : near.first { x in abs(x.turn) < 0.2 && near.allSatisfy { $0.turn == x.turn || abs($0.turn) > 0.4 } }?.turn
        let named = out.map { Crossing.Exit($0.turn == ahead ? .straight : $0.turn > 0 ? .left : .right, $0.genre, rare: $0.rare) }
        // Два разных поворота налево словом «left» не различить: про такую сторону молчим.
        return Side.allCases.compactMap { s in let all = named.filter { $0.side == s }; return all.dropFirst().allSatisfy { $0 == all[0] } ? all.first : nil }
    }
    /// Арки на этом куске дороги по порядку. Арка соседнего тротуара тоже считается: пробежать мимо неё нельзя.
    private func arches(on road: Road) -> [(gate: Gate, far: Double)] {
        near(road.points[0], radius: road.length + 15).compactMap { g in
            guard let (far, off, dir) = road.place(g.position), off < g.width / 2 + 3, abs(cos(angleDiff(dir, g.direction))) > 0.85 else { return nil }
            return (g, far)
        }.sorted { $0.far < $1.far }
    }
    /// Первая арка на выходе. Редкая важнее, если стоит до следующего перекрёстка.
    private func first(on road: Road) -> (genre: Genre, rare: Bool, far: Double)? {
        var path = road, before = 0.0, met: (genre: Genre, rare: Bool, far: Double)?
        for hop in 0..<4 {
            let on = arches(on: path).filter { $0.far > 2 || hop > 0 }
            if let r = on.first(where: { $0.gate.isRare }) { return (r.gate.genre, true, before + r.far) }
            if met == nil, let g = on.first { met = (g.gate.genre, false, before + g.far) }
            before += path.length
            // На коротком куске между перекрёстками арки может не быть: заглядываем за него.
            guard met == nil, before < 60, let end = path.points.last else { break }
            let into = path.into
            guard let next = network.leaving(end, except: path.source).min(by: { abs(angleDiff($0.out, into)) < abs(angleDiff($1.out, into)) }), abs(angleDiff(next.out, into)) < 1 else { break }
            path = next
        }
        return met
    }
}

/// Кусок дороги до перекрёстка в ту сторону, куда бегут.
struct Road {
    let points: [P2], length: Double, source: Int
    init(_ p: [P2], source: Int) { points = p; self.source = source; length = zip(p, p.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }
    /// Направление первых и последних девяти метров.
    var out: Double { let d = Run.point(points, at: min(9, length)) - points[0]; return atan2(d.y, d.x) }
    var into: Double { let d = points.last! - Run.point(points, at: max(0, length - 9)); return atan2(d.y, d.x) }
    /// Где на куске стоит точка: метры от начала, метры вбок и направление дороги там.
    func place(_ p: P2) -> (far: Double, off: Double, direction: Double)? {
        var best: (far: Double, off: Double, direction: Double)?, s = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            let ab = b - a, l = simd_length(ab); guard l > 1e-6 else { continue }
            let k = min(1, max(0, simd_dot(p - a, ab) / (l * l))), off = simd_distance(p, a + ab * k)
            if off < best?.off ?? .infinity { best = (s + k * l, off, atan2(ab.y, ab.x)) }
            s += l
        }
        return best
    }
}
extension PathNetwork {
    /// Остаток дороги перед бегуном, от него до перекрёстка.
    func stretch(at p: P2, heading: Double) -> Road? {
        var best: (cost: Double, i: Int, k: Int, q: P2, forward: Bool)?
        for (i, w) in stretches.enumerated() where w.touches(p, 20) {
            for k in w.ways.indices {
                let a = w.points[k], ab = w.points[k + 1] - a, l2 = simd_length_squared(ab); guard l2 > 1e-6 else { continue }
                let q = a + ab * min(1, max(0, simd_dot(p - a, ab) / l2)), along = cos(angleDiff(atan2(ab.y, ab.x), heading)), d = simd_distance(p, q)
                // Бегут поперёк этой дороги, значит, не по ней.
                guard d < 20, abs(along) > 0.7 else { continue }
                let cost = d + 9 * (1 - abs(along)) + (w.quiet ? 0 : 2)
                if cost < best?.cost ?? .infinity { best = (cost, i, k, q, along > 0) }
            }
        }
        return best.map { b in let pts = stretches[b.i].points; return Road([b.q] + (b.forward ? Array(pts[(b.k + 1)...]) : pts[...b.k].reversed()), source: b.i) }
    }
    /// Дороги, которые выходят из этого перекрёстка.
    func leaving(_ n: P2, except: Int) -> [Road] {
        stretches.indices.flatMap { i -> [Road] in
            let p = stretches[i].points; guard i != except, p.count > 1 else { return [] }
            return (p.first == n ? [Road(p, source: i)] : []) + (p.last == n ? [Road(p.reversed(), source: i)] : [])
        }
    }
}
