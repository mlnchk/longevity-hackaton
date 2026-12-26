import Foundation
import simd

/// Куда ведёт выход с развилки относительно того, как бегун в неё вбежит.
public enum Side: String, Sendable, CaseIterable { case left, straight, right }

/// Развилка впереди и что звучит за каждым поворотом. Выходы, где арок нет, сюда не попадают.
public struct Crossing: Sendable, Equatable {
    public struct Exit: Sendable, Equatable {
        public let side: Side, genre: Genre
        /// Метры от развилки до арки, если свернуть сюда.
        public let distance: Double
        /// Дальше по этой дороге почти на том же расстоянии стоит арка другого жанра, и какая встретится, решит следующий поворот. Обещать жанр нельзя.
        public let mixed: Bool
        /// Там арка-сюрприз: Саманта говорит «surprise», а не жанр.
        public private(set) var surprise = false
        /// Следующая точка дороги за развилкой и сама арка: по ним обещание проверяют.
        let via: P2, arch: P2
        public init(_ side: Side, _ genre: Genre, distance: Double = 0, mixed: Bool = false, surprise: Bool = false) { self.init(side, genre, distance: distance, mixed: mixed, via: .zero, arch: .zero); self.surprise = surprise }
        init(_ side: Side, _ genre: Genre, distance: Double, mixed: Bool, via: P2, arch: P2) { self.side = side; self.genre = genre; self.distance = distance; self.mixed = mixed; self.via = via; self.arch = arch }
    }
    public let id: Int
    /// Метры до неё по дороге.
    public let distance: Double
    public let exits: [Exit]
    /// С каким жанром бегун туда прибежит: по дороге к развилке ещё может стоять арка. `nil` - ни одной.
    public let arriving: Genre?
    /// Дорога от бегуна до неё.
    let way: [P2]
    public init(id: Int, distance: Double, exits: [Exit], arriving: Genre? = nil) { self.init(id: id, distance: distance, exits: exits, arriving: arriving, way: []) }
    init(id: Int, distance: Double, exits: [Exit], arriving: Genre?, way: [P2]) { self.id = id; self.distance = distance; self.exits = exits; self.arriving = arriving; self.way = way }

    /// Проверка (`Run.proven`) про эту же развилку и те же арки. Иначе она устарела, нужна новая.
    public func settled(by proof: Crossing?) -> Bool {
        guard let proof, proof.id == id, proof.exits.count == exits.count else { return false }
        return zip(exits, proof.exits).allSatisfy { $0.side == $1.side && $0.genre == $1.genre && $0.arch == $1.arch }
    }
    /// Развилка, где обещано только проверенное. Пока проверки нет или она устарела, не обещан ни один выход.
    public func promising(_ proof: Crossing?) -> Crossing {
        let known = settled(by: proof) ? proof!.exits.map(\.mixed) : exits.map { _ in true }
        return Crossing(id: id, distance: distance, exits: zip(exits, known).map { e, unsure in Exit(e.side, e.genre, distance: e.distance, mixed: e.mixed || unsure, via: e.via, arch: e.arch) }, arriving: arriving, way: way)
    }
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
        var path = here, gone = 0.0, arriving: Genre?, way = [p]
        // Стыки, входы во дворы и тротуар вдоль улицы - не развилка: идём дальше прямо.
        for _ in 0..<12 {
            gone += path.length; way += path.points; guard gone <= reach, let end = path.points.last else { return nil }
            arriving = arches(on: path).last?.gate.genre ?? arriving
            let into = path.length < 3 ? heading : path.into
            let ways = network.leaving(end, except: path.source).map { ($0, angleDiff($0.out, into)) }.filter { abs($0.1) < 2.6 }
            guard let ahead = ways.min(by: { abs($0.1) < abs($1.1) }) else { return nil }
            let exits = sides(ways)
            if exits.count > 1 { return Crossing(id: Int((end.x * 2).rounded()) &* 1_000_003 &+ Int((end.y * 2).rounded()), distance: gone, exits: exits, arriving: arriving, way: way) }
            path = ahead.0
        }
        return nil
    }

    /// Та же развилка, но обещания проверены: копия пробежки сворачивает на каждую сторону и бежит к обещанной арке.
    /// За поворотом раскладка может смениться или попасться соседняя арка, тогда выход становится `mixed`. Долго для кадра: считать раз на развилку, метров за 50 и не на главном потоке.
    public func proven(_ c: Crossing) -> Crossing {
        Crossing(id: c.id, distance: c.distance, exits: c.exits.map { e in
            Crossing.Exit(e.side, e.genre, distance: e.distance, mixed: e.mixed || !holds(e, after: c.way), via: e.via, arch: e.arch)
        }, arriving: c.arriving, way: c.way)
    }
    private func holds(_ e: Crossing.Exit, after way: [P2]) -> Bool {
        let on = network.reach(from: e.via).route(to: e.arch); guard let fork = way.last, let end = on.last, !on.contains(where: { simd_distance($0, fork) < 1 }) else { return false }
        // Арку нужно пробежать насквозь, поэтому ещё пятнадцать метров дальше.
        let before = on.last { simd_distance($0, end) > 1 } ?? fork, line = way + on + [end + simd_normalize(end - before) * 15]
        var run = self, s = 1.0; let all = zip(line, line.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
        while s < all { if let g = run.move(to: Run.point(line, at: s), dt: 0.35).first { return g.genre == e.genre && s > all - e.distance - 15 }; s += 1 }
        return false
    }
    /// Выходы с арками, по одному на сторону.
    private func sides(_ ways: [(road: Road, turn: Double)]) -> [Crossing.Exit] {
        var found: [(turn: Double, genre: Genre, far: Double, mixed: Bool, via: P2, arch: P2)] = []
        for w in ways where w.road.points.count > 1 {
            let all = arches(leaving: w.road.points[0], via: w.road.points[1]); guard let g = all.first else { continue }
            found.append((w.turn, g.gate.genre, g.distance, all.contains { $0.gate.genre != g.gate.genre && $0.distance < g.distance + Self.close }, w.road.points[1], g.gate.position))
        }
        // Тротуар и улица рядом - один выход: слышна та арка, что ближе.
        var out: [(turn: Double, genre: Genre, far: Double, mixed: Bool, via: P2, arch: P2)] = []
        for f in found.sorted(by: { $0.far < $1.far }) {
            if let i = out.firstIndex(where: { abs(angleDiff($0.turn, f.turn)) < 0.5 }) { if f.genre != out[i].genre, f.far < out[i].far + Self.close { out[i].mixed = true } } else { out.append(f) }
        }
        // Прямо может быть только одна дорога: у вилки буквой Y есть левая и правая.
        let near = out.filter { abs($0.turn) < 0.6 }, ahead = near.count == 1 ? near[0].turn : near.first { x in abs(x.turn) < 0.2 && near.allSatisfy { $0.turn == x.turn || abs($0.turn) > 0.4 } }?.turn
        let named = out.map { Crossing.Exit($0.turn == ahead ? .straight : $0.turn > 0 ? .left : .right, $0.genre, distance: $0.far, mixed: $0.mixed, via: $0.via, arch: $0.arch) }
        // Два разных поворота налево словом «left» не различить: про такую сторону молчим.
        return Side.allCases.compactMap { s in let all = named.filter { $0.side == s }; guard let e = all.first else { return nil }; return Crossing.Exit(s, e.genre, distance: e.distance, mixed: all.contains { $0.mixed || $0.genre != e.genre }, via: e.via, arch: e.arch) }
    }
    /// Арки на этом куске дороги по порядку. Арка соседнего тротуара тоже считается: пробежать мимо неё нельзя.
    private func arches(on road: Road) -> [(gate: Gate, far: Double)] {
        near(road.points[0], radius: road.length + 15).compactMap { g in
            guard let (far, off, dir) = road.place(g.position), off < g.width / 2 + 3, abs(cos(angleDiff(dir, g.direction))) > 0.85 else { return nil }
            return (g, far)
        }.sorted { $0.far < $1.far }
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
