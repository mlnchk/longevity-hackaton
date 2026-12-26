import Foundation
import simd

/// Указатель поворота на маршруте. Стоит в точке `position`, виден тем, кто бежит в сторону `incoming`.
public struct Turn: Sendable, Equatable, Identifiable {
    public enum Side: Sendable { case left, right, uTurn }
    public let id: Int, position: P2
    /// Куда бегут до поворота и после него, радианы.
    public let incoming: Double, outgoing: Double, side: Side
}

/// Маршрут для сравнения режимов: петля от места старта с развилкой на два жанра. Дороги, ворота, инструменты и редкие
/// ворота лежат в самом маршруте, поэтому он не зависит ни от режима, ни от дня, ни от повторной загрузки карты.
public struct Loop: Codable, Sendable {
    /// Кусок маршрута одного жанра. `stem` ведёт от старта к развилке, `keep` и `swap` - две её ветки, `home` - обратно к старту.
    public struct Leg: Codable, Sendable {
        public enum Role: String, Codable, Sendable { case stem, keep, swap, home }
        public let role: Role, points: [P2], length: Double
        let paint: Int
        public var genre: Genre { Genre(rawValue: paint) ?? Genre.allCases[abs(paint) % Genre.allCases.count] }
        init(_ r: Role, _ p: [P2], _ g: Genre) { role = r; points = p; length = Loop.measure(p); paint = g.rawValue }
        fileprivate init(_ l: Leg, _ p: [P2]) { role = l.role; points = p; length = l.length; paint = l.paint }
    }
    struct Stand: Codable, Sendable { let id: Int, leg: Int, position: P2, direction: Double, width: Double, instrument: Int, rare: Int?, expires: Double }
    /// Где на Земле ноль координат маршрута.
    public let origin: GeoPoint
    /// Точка маршрута, ближайшая к месту, где его построили.
    public let start: P2
    public let legs: [Leg]
    let stands: [Stand]

    public func leg(_ r: Leg.Role) -> Leg? { legs.first { $0.role == r } }
    /// Сколько бежать от старта до старта: по короткой и по длинной ветке.
    public var lengths: ClosedRange<Double> {
        let ways = tours(forward: true).map(Self.measure); return ways.min()!...ways.max()!
    }
    static func measure(_ p: [P2]) -> Double { zip(p, p.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }

    /// Тот же маршрут в координатах другой загруженной карты.
    public func placed(_ to: Projection) -> Loop {
        let from = Projection(origin: origin), move = { (p: P2) in to.meters(from.geo(p)) }
        return Loop(origin: to.origin, start: move(start), legs: legs.map { Leg($0, $0.points.map(move)) }, stands: stands.map { Stand(id: $0.id, leg: $0.leg, position: move($0.position), direction: $0.direction, width: $0.width, instrument: $0.instrument, rare: $0.rare, expires: $0.expires) })
    }
    private init(origin: GeoPoint, start: P2, legs: [Leg], stands: [Stand]) { self.origin = origin; self.start = start; self.legs = legs; self.stands = stands }

    /// Полные круги от старта до старта, по каждой ветке свой. Последний кусок может быть дорогой назад по своим следам.
    public func tours(forward: Bool) -> [[P2]] {
        let stem = leg(.stem)?.points ?? [start], home = leg(.home)?.points, ways = [leg(.keep), leg(.swap)].compactMap { $0?.points }
        func join(_ parts: [[P2]]) -> [P2] { parts.reduce(into: []) { out, p in out += out.last == p.first ? p.dropFirst() : p[...] } }
        var out: [[P2]]
        if let home { out = ways.map { join([stem, $0, home]) } }
        // Ветки сходятся: туда по одной, обратно по другой.
        else if ways.count == 2, simd_distance(ways[0].last!, ways[1].last!) < 1 { out = [join([stem, ways[0], ways[1].reversed(), stem.reversed()]), join([stem, ways[1], ways[0].reversed(), stem.reversed()])] }
        else { out = (ways.isEmpty ? [[stem.last!]] : ways).map { join([stem, $0, $0.reversed(), stem.reversed()]) } }
        if !forward { out = out.map { $0.reversed() } }
        return out
    }
    /// Ближайшая к точке точка маршрута.
    public func nearest(_ p: P2) -> (point: P2, distance: Double, leg: Int) {
        var best = (point: start, distance: Double.infinity, leg: 0)
        for (i, l) in legs.enumerated() { for (a, b) in zip(l.points, l.points.dropFirst()) {
            let ab = b - a, l2 = simd_length_squared(ab), q = l2 > 1e-9 ? a + ab * min(1, max(0, simd_dot(p - a, ab) / l2)) : a, d = simd_distance(p, q)
            if d < best.distance { best = (q, d, i) }
        } }
        return best
    }

    /// Повороты маршрута в обе стороны бега. На самой развилке их нет: там стоят указатели веток.
    public var turns: [Turn] {
        var out: [Turn] = []; let fork = leg(.stem)?.points.last
        for tour in tours(forward: true) + tours(forward: false) {
            let all = Self.measure(tour); var s = 14.0, found: [(turn: Double, s: Double)] = []
            while s < all - 14 {
                let t = Self.bend(tour, at: s)
                if abs(t) > 0.7 { if let l = found.last, s - l.s < 24 { if abs(t) > abs(l.turn) { found[found.count - 1] = (t, s) } } else { found.append((t, s)) } }
                s += 2
            }
            for f in found {
                let p = Run.point(tour, at: f.s), a = Self.heading(tour, f.s - 12, f.s - 1), b = Self.heading(tour, f.s + 1, f.s + 12)
                // На развилку вперёд указатель поворота не ставим, на обратном пути он нужен.
                if let fork, legs.count > 2, simd_distance(p, fork) < 16, let stem = leg(.stem)?.points, stem.count > 1, cos(a - Self.heading(stem, Self.measure(stem) - 12, Self.measure(stem))) > 0.5 { continue }
                guard !out.contains(where: { simd_distance($0.position, p) < 14 && cos($0.incoming - a) > 0.5 && cos($0.outgoing - b) > 0.5 }) else { continue }
                out.append(Turn(id: out.count, position: p, incoming: a, outgoing: b, side: abs(f.turn) > 2.6 ? .uTurn : f.turn > 0 ? .left : .right))
            }
        }
        return out
    }
    private static func heading(_ l: [P2], _ a: Double, _ b: Double) -> Double { let d = Run.point(l, at: b) - Run.point(l, at: max(0, a)); return atan2(d.y, d.x) }
    private static func bend(_ l: [P2], at s: Double) -> Double { angleDiff(heading(l, s + 1, s + 12), heading(l, s - 12, s - 1)) }
}

// MARK: ворота

extension Loop {
    /// Порядок, в котором маршрут открывает партии: сначала опора, потом украшения.
    private static let score: [Instrument] = [.kick, .bass, .clicks, .chords, .claps, .arp, .lead]

    /// Ставит ворота и редкие ворота вдоль готовых дорог.
    init(network n: PathNetwork, start: P2, legs: [Leg]) {
        var out: [Stand] = [], order = 0, atFork = 0
        for (k, l) in legs.enumerated() {
            // Обе ветки продолжают трек с одного места, но предлагают разное.
            switch l.role { case .stem: order = 0; case .keep: atFork = order; case .swap: order = atFork + 2; case .home: break }
            var s = l.role == .stem ? 24.0 : 18.0, i = 0
            while s < l.length - 10 {
                let p = Run.point(l.points, at: s), here = n.nearest(p, in: n.ways, within: 3), kind = here.flatMap { h in n.ways.first { $0.id == h.way }?.kind } ?? .path
                let busy = kind == .crossing || kind == .steps || kind != .path && n.nearest(p, in: n.majors, within: 12) != nil
                // Дорога домой может идти по своим следам: там ворота уже стоят.
                let taken = out.contains { simd_distance($0.position, p) < 16 }
                guard !busy, !taken else { s += 5; continue }
                let a = Run.point(l.points, at: s - 3), b = Run.point(l.points, at: s + 3), d = b - a
                i += 1; out.append(Stand(id: (k + 1) * 1000 + i, leg: k, position: p, direction: atan2(d.y, d.x), width: kind == .path ? 7 : kind == .tertiary ? 11 : 9, instrument: Self.score[order % Self.score.count].rawValue, rare: nil, expires: 0))
                order += 1; s += 44
            }
        }
        // Редкие ворота: одни на ветке с новым жанром, вторые на дороге домой или в начале. К обоим успевает и тот, кто чередует шаг и бег.
        for (n, r) in [Leg.Role.swap, .home, .stem].compactMap({ r in legs.firstIndex { $0.role == r } }).prefix(2).enumerated() {
            let l = legs[r], s = l.length * 0.55, p = Run.point(l.points, at: s), d = Run.point(l.points, at: s + 3) - Run.point(l.points, at: s - 3)
            guard l.length > 60 else { continue }
            out.removeAll { $0.rare == nil && simd_distance($0.position, p) < 16 }
            let before = legs.prefix(r).reduce(0) { $0 + $1.length } + s
            out.append(Stand(id: Int.max / 2 + n, leg: r, position: p, direction: atan2(d.y, d.x), width: 7, instrument: Instrument.full.rawValue, rare: n, expires: (before / 1.4 + 120).rounded()))
        }
        self.init(origin: n.projection.origin, start: start, legs: legs, stands: out)
    }

    /// Все ворота маршрута. `only` красит их в один жанр: так выглядит режим, где дорога не меняет музыку.
    func gates(only: Genre?) -> (plain: [Gate], rare: [Rare]) {
        var plain: [Gate] = [], rare: [Rare] = []
        for s in stands {
            let sound = s.rare.map { RareSound.allCases[$0 % RareSound.allCases.count] }
            // Другой цвет - другой номер: сцена узнаёт, что ворота пора перерисовать.
            let g = Gate(id: s.id + (only == nil ? 0 : 500_000), kind: sound.map { .rare($0) } ?? .plain, position: s.position, direction: s.direction, width: s.width, genre: only ?? legs[s.leg].genre, instrument: Instrument(rawValue: s.instrument) ?? .kick)
            if let sound { rare.append(Rare(gate: g, sound: sound, born: 0, expires: s.expires, distance: 0)) } else { plain.append(g) }
        }
        return (plain, rare)
    }
    /// Развилка для бегущих вперёд и место, где ветки сошлись, для бегущих назад.
    func forks(only: Genre?) -> [Fork] {
        func fork(_ id: Int, from: Leg.Role, _ ends: [(leg: Leg, tail: Bool)]) -> Fork? {
            guard let i = legs.firstIndex(where: { $0.role == from }), ends.count > 1 else { return nil }
            let at = ends[0].tail ? ends[0].leg.points.last! : ends[0].leg.points[0], back = legs[i].points
            func exit(_ pts: [P2], _ l: Leg) -> Fork.Exit {
                let q = Run.point(pts, at: min(9, Self.measure(pts) / 2)), d = q - at, k = legs.firstIndex { $0.role == l.role }!
                let first = stands.filter { $0.leg == k && $0.rare == nil }.min { simd_distance($0.position, at) < simd_distance($1.position, at) }
                return .init(at: q, direction: atan2(d.y, d.x), genre: only ?? l.genre, instrument: first.flatMap { Instrument(rawValue: $0.instrument) }, gate: first?.id, way: 0, forward: true)
            }
            let exits = [exit(from == .home ? back : back.reversed(), legs[i])] + ends.map { exit($0.tail ? $0.leg.points.reversed() : $0.leg.points, $0.leg) }
            return Fork(id: id, position: at, exits: exits, from: i)
        }
        let ways = [leg(.keep), leg(.swap)].compactMap { $0 }
        return [fork(1, from: .stem, ways.map { ($0, false) }), fork(2, from: .home, ways.map { ($0, true) })].compactMap { $0 }
    }
}

// MARK: поиск маршрута

extension Loop {
    /// Строит маршрут от места `p`. `seed` - номер варианта: другой номер, другой маршрут. `nil`, если дорог рядом нет.
    public static func make(_ n: PathNetwork, near p: P2, seed: UInt64) -> Loop? {
        guard let g = Graph(n), let home = g.start(near: p) else { return nil }
        var r = SeededRandom(seed)
        let first = Int(r.unit() * Double(Genre.allCases.count)), a = Genre.allCases[first], b = Genre.allCases[(first + 1 + Int(r.unit() * Double(Genre.allCases.count - 1))) % Genre.allCases.count]
        let out = g.walk(from: home, reach: 900)
        // Дальние точки петли: по одной в каждом направлении и поясе расстояний.
        var far: [Int: (node: Int, rank: Double)] = [:]
        for v in g.at.indices where (230...760).contains(out.length[v]) && g.next[v].count > 1 {
            let d = g.at[v] - g.at[home], cell = Int((atan2(d.y, d.x) + .pi) / (2 * .pi) * 11.99) * 8 + Int(out.length[v] / 140), rank = r.unit()
            if rank < far[cell]?.rank ?? 2 { far[cell] = (v, rank) }
        }
        var rings: [(path: [Int], cost: Double)] = []
        for v in far.keys.sorted().map({ far[$0]!.node }) {
            let there = out.path(to: v), used = Set(there), close = g.beside(there, except: [home, v])
            let back = g.walk(from: v, reach: 4000, target: home) { x, y in used.contains(x) && used.contains(y) ? 6 : close.contains(x) && close.contains(y) ? 3 : 1 }.path(to: home)
            guard back.count > 1 else { continue }
            let ring = there + back.dropFirst(), all = g.length(ring), twice = zip(back, back.dropFirst()).reduce(0) { $0 + (used.contains($1.0) && used.contains($1.1) ? simd_distance(g.at[$1.0], g.at[$1.1]) : 0) }
            guard (800...1600).contains(all) else { continue }
            rings.append((ring, abs(all - 1250) / 400 + twice / all * 6 + g.noise(ring) * 2 + r.unit() * 0.6))
        }
        rings.sort { $0.cost < $1.cost }
        func points(_ x: some Collection<Int>) -> [P2] { x.map { g.at[$0] } }

        // Лучший случай: петля, а на ней обход по соседней улице. По любой ветке бегун возвращается на петлю.
        var best: (legs: [Leg], cost: Double)?
        for ring in rings.prefix(10) {
            let v = ring.path, s = g.marks(v), on = Set(v)
            guard on.count > v.count - 3 else { continue }
            let forks = v.indices.filter { g.next[v[$0]].count > 2 && s[$0] > 260 && s[$0] < min(820, s.last! - 240) }
            let few = forks.count > 9 ? stride(from: 0, to: forks.count, by: forks.count / 8 + 1).map { forks[$0] } : forks
            for i in few {
                let side = g.walk(from: v[i], reach: 620, stop: on)
                for j in v.indices where j > i + 1 && s[j] - s[i] > 130 && s[j] < s.last! - 60 {
                    let way = side.path(to: v[j]); guard way.count > 2 else { continue }
                    let main = Array(v[i...j]), l = g.length(way), m = s[j] - s[i]
                    guard l > 130, l < m + 380, s.last! - m + l < 1650, g.apart(way, main) > 28 else { continue }
                    let angle = abs(angleDiff(g.heading(way), g.heading(main))); guard angle > 0.6 else { continue }
                    let cost = ring.cost + abs(s[i] - 560) / 500 + abs(l - m) / 400 + max(0, 420 - m) / 500 - min(80, g.apart(way, main)) / 120 + g.noise(way) + r.unit() * 0.9
                    guard cost < best?.cost ?? .infinity else { continue }
                    // На прежнем жанре остаётся та ветка, что идёт прямее.
                    let into = g.heading(Array(v[...i].reversed())) + .pi, straight = cos(g.heading(main) - into) >= cos(g.heading(way) - into)
                    let (keep, swap) = straight ? (main, way) : (way, main)
                    best = ([Leg(.stem, points(v[...i]), a), Leg(.keep, points(keep), a), Leg(.swap, points(swap), b), Leg(.home, points(v[j...]), b)], cost)
                }
            }
        }
        if let best { return Loop(network: n, start: g.at[home], legs: best.legs) }

        // Обхода нет: развилка там, где к петле подводит общий кусок дороги, а ветки - две стороны самой петли.
        func shared(_ v: [Int]) -> Int { var k = 0; while k < v.count / 2, v[k] == v[v.count - 1 - k] { k += 1 }; return max(0, k - 1) }
        // Развилка прямо на старте хуже: выбирать ещё не из чего. Берём такую петлю, только если другой нет.
        let ranked = rings.map { x in let stem = g.length(Array(x.path[...shared(x.path)])); return (path: x.path, cost: x.cost + (stem < 90 ? 6 : abs(stem - 300) / 300)) }.sorted { $0.cost < $1.cost }
        for ring in ranked {
            let v = ring.path, i = shared(v), loop = Array(v[i...(v.count - 1 - i)]); guard loop.count > 4, Set(loop).count > loop.count - 2 else { continue }
            let s = g.marks(loop), mid = s.firstIndex { $0 > s.last! / 2 }!; guard s.last! > 300 else { continue }
            return Loop(network: n, start: g.at[home], legs: [Leg(.stem, i == 0 ? points([home, home]) : points(v[...i]), a), Leg(.keep, points(loop[...mid]), a), Leg(.swap, points(loop[mid...].reversed()), b)])
        }

        // Петли нет совсем: туда и обратно, по возможности с двумя тупиками на выбор.
        guard let end = g.at.indices.filter({ out.length[$0] < 720 }).max(by: { out.length[$0] < out.length[$1] }), out.length[end] > 60 else { return nil }
        let v = out.path(to: end), s = g.marks(v), on = Set(v)
        var pick: (i: Int, way: [Int], cost: Double)?
        for i in v.indices where g.next[v[i]].count > 2 && s[i] > min(150, s.last! * 0.3) && s[i] < s.last! - 60 {
            let side = g.walk(from: v[i], reach: 320, stop: on)
            guard let e = g.at.indices.filter({ side.length[$0] < 320 && !on.contains($0) }).max(by: { side.length[$0] < side.length[$1] }), side.length[e] > 60 else { continue }
            let c = abs(s[i] - 400) / 300 - side.length[e] / 300; if c < pick?.cost ?? .infinity { pick = (i, side.path(to: e), c) }
        }
        if let pick { return Loop(network: n, start: g.at[home], legs: [Leg(.stem, points(v[...pick.i]), a), Leg(.keep, points(v[pick.i...]), a), Leg(.swap, points(pick.way), b)]) }
        let mid = max(1, s.firstIndex { $0 > s.last! / 2 } ?? 1)
        return Loop(network: n, start: g.at[home], legs: mid < v.count - 1 ? [Leg(.stem, points(v[...mid]), a), Leg(.swap, points(v[mid...]), b)] : [Leg(.stem, points(v), a)])
    }

    /// Другой маршрут от того же места. Дорог мало - хотя бы жанры другие.
    public static func another(_ n: PathNetwork, near p: P2, than old: Loop?, seed: UInt64) -> Loop? {
        var last: Loop?; let was = old?.legs.map { Int($0.length) }
        for k in 0..<8 { last = make(n, near: p, seed: seed &+ UInt64(k)); if last?.legs.map({ Int($0.length) }) != was { break } }
        return last
    }

    /// Дороги, по которым можно бежать, графом. Тихая дорожка дешевле улицы, лестница дороже всего.
    private struct Graph {
        var at: [P2] = [], next: [[(to: Int, d: Double, cost: Double)]] = []
        init?(_ n: PathNetwork) {
            var index: [Int: Int] = [:]
            for w in n.ways {
                let k = switch w.kind { case .path: 1.0; case .crossing: 1.1; case .street: 1.15; case .road: 1.35; case .tertiary: 2.0; case .steps: 4.0; case .major: 20.0 }
                var prev: Int?
                for (id, p) in zip(w.nodes, w.points) {
                    let i = index[id] ?? { at.append(p); next.append([]); index[id] = at.count - 1; return at.count - 1 }()
                    if let a = prev, a != i { let d = simd_distance(at[a], at[i]); next[a].append((i, d, d * k)); next[i].append((a, d, d * k)) }
                    prev = i
                }
            }
            if at.isEmpty { return nil }
        }
        /// Ближайший узел, от которого есть куда бежать: обрывок дорожки во дворе не годится.
        func start(near p: P2) -> Int? {
            let close = at.indices.filter { simd_distance(at[$0], p) < 220 }.sorted { simd_distance(at[$0], p) < simd_distance(at[$1], p) }
            var bad: Set<Int> = [], spare: (node: Int, far: Double)?
            for v in close where !bad.contains(v) {
                let w = walk(from: v, reach: 500), seen = at.indices.filter { w.length[$0].isFinite }, far = seen.map { w.length[$0] }.max() ?? 0
                if far > 330 { return v }
                bad.formUnion(seen); if far > spare?.far ?? 60 { spare = (v, far) }
            }
            return spare?.node
        }
        struct Walk { var length: [Double], prev: [Int]
            func path(to v: Int) -> [Int] { guard length[v].isFinite else { return [] }; var out = [v], x = v; while prev[x] >= 0 { x = prev[x]; out.append(x) }; return out.reversed() }
        }
        /// Кратчайшие пути. Узлы из `stop` достижимы, но дальше них путь не идёт.
        func walk(from a: Int, reach: Double, target: Int? = nil, stop: Set<Int> = [], _ weight: (Int, Int) -> Double = { _, _ in 1 }) -> Walk {
            var w = Walk(length: .init(repeating: .infinity, count: at.count), prev: .init(repeating: -1, count: at.count)), cost = w.length, done = [Bool](repeating: false, count: at.count)
            var heap: [(c: Double, v: Int)] = [(0, a)]; cost[a] = 0; w.length[a] = 0
            func up() { var i = heap.count - 1; while i > 0, heap[i].c < heap[(i - 1) / 2].c { heap.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 } }
            func pop() -> (c: Double, v: Int) {
                let top = heap[0], last = heap.removeLast(); if heap.isEmpty { return top }; heap[0] = last; var i = 0
                while true { var m = i; for k in [2 * i + 1, 2 * i + 2] where k < heap.count && heap[k].c < heap[m].c { m = k }; if m == i { return top }; heap.swapAt(i, m); i = m }
            }
            while !heap.isEmpty {
                let x = pop(); if done[x.v] { continue }; done[x.v] = true
                if x.v == target { break }
                if x.v != a, stop.contains(x.v) { continue }
                for e in next[x.v] where !(x.v == a && stop.contains(e.to)) {
                    let c = x.c + e.cost * weight(x.v, e.to), l = w.length[x.v] + e.d
                    if c < cost[e.to], l <= reach { cost[e.to] = c; w.length[e.to] = l; w.prev[e.to] = x.v; heap.append((c, e.to)); up() }
                }
            }
            return w
        }
        /// Узлы не дальше 22 м от пути: вторая сторона той же улицы.
        func beside(_ path: [Int], except: [Int]) -> Set<Int> {
            var line: [P2] = []; let s = marks(path); for d in stride(from: 0, to: s.last ?? 0, by: 8) { line.append(Run.point(path.map { at[$0] }, at: d)) }
            func cell(_ p: P2) -> SIMD2<Int> { SIMD2(Int((p.x / 24).rounded(.down)), Int((p.y / 24).rounded(.down))) }
            let cells = Dictionary(grouping: line, by: cell); var out: Set<Int> = []
            for v in at.indices where !except.contains(v) { let c = cell(at[v]); search: for x in -1...1 { for y in -1...1 { for p in cells[c &+ SIMD2(x, y)] ?? [] where simd_distance(p, at[v]) < 22 { out.insert(v); break search } } } }
            return out
        }
        func marks(_ path: [Int]) -> [Double] { var s = 0.0, prev: Int?; return path.map { v in if let p = prev { s += simd_distance(at[p], at[v]) }; prev = v; return s } }
        func length(_ path: [Int]) -> Double { marks(path).last ?? 0 }
        /// Доля пути по улицам с машинами и лестницам.
        func noise(_ path: [Int]) -> Double {
            var bad = 0.0, all = 0.0
            for (a, b) in zip(path, path.dropFirst()) { if let e = next[a].filter({ $0.to == b }).min(by: { $0.cost < $1.cost }) { all += e.d; bad += e.cost - e.d } }
            return all > 0 ? bad / all : 0
        }
        /// Куда путь уходит из первой точки.
        func heading(_ path: [Int]) -> Double { let p = path.map { at[$0] }, d = Run.point(p, at: 14) - p[0]; return atan2(d.y, d.x) }
        /// Насколько далеко один путь отходит от другого.
        func apart(_ a: [Int], _ b: [Int]) -> Double {
            let line = b.map { at[$0] }, s = marks(b).last ?? 0, dots = stride(from: 0, to: s, by: 12).map { Run.point(line, at: $0) }
            return a.map { v in dots.map { simd_distance($0, at[v]) }.min() ?? 0 }.max() ?? 0
        }
    }
}
