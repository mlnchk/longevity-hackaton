import Foundation
import simd

/// Кусок дороги между соседними точками OpenStreetMap, от меньшей точки к большей.
struct Span: Hashable, Sendable {
    let a: P2, b: P2
    init(_ p: P2, _ q: P2) { (a, b) = (p.x, p.y) < (q.x, q.y) ? (p, q) : (q, p) }
    var length: Double { simd_distance(a, b) }
}

public struct Way: Sendable {
    public enum Kind: Sendable { case path, crossing, steps, street, road, tertiary, major }
    public let id: Int, kind: Kind, nodes: [Int], points: [P2], length: Double, name: String?
}

/// Сеть реальных дорожек вокруг бегуна из OpenStreetMap.
public struct PathNetwork: Sendable {
    public let projection: Projection
    /// Всё, по чему можно спокойно бежать.
    public let ways: [Way]
    /// Дороги с арками: дорожки, улицы и большие улицы, вдоль них бегут по тротуару. Без переходов и лестниц.
    public let playable: [Way]
    public let trees: [P2]
    public let buildings: [[P2]]
    public let water: [[P2]]
    let links: [Int: [(way: Int, index: Int)]]
    let kinds: [Int: Way.Kind]
    /// Те же дороги, разрезанные перекрёстками.
    let stretches: [Stretch]
    /// Магистрали, где бегать нельзя: только для карты и чтобы не поставить на них арку.
    public let majors: [Way]
    /// Граф для расчёта расстояний: дорожки вместе с тихими улицами.
    let nodes: [P2], edges: [[(to: Int, d: Double, way: Int)]], segments: [(a: Int, b: Int, way: Int)]
    /// Дорога -> её узлы в графе. Точка -> узел. Узлы, где сходятся три дороги и больше.
    let line: [Int: [Int]], node: [P2: Int], crossroads: [P2]
    /// Точки, которых в OpenStreetMap нет: к ним подходят перемычки между полосами одной улицы.
    private let pins: [P2: Span], pinned: [Span: [P2]]
    /// Номер «дороги» у перемычек.
    static let link = -1

    private struct Response: Decodable {
        struct Element: Decodable { let type: String; let id: Int; let tags: [String: String]?; let nodes: [Int]?; let geometry: [GeoPoint]?; let lat, lon: Double? }
        let elements: [Element]
    }

    /// Дорожки, стадионы и вода вокруг точки. Крупные дороги нужны, чтобы не класть на них ноты.
    public static func query(around c: GeoPoint, radius: Int) -> String {
        let at = "around:\(radius),\(c.lat),\(c.lon)"
        return """
        [out:json][timeout:12];way(\(at))["highway"~"^(footway|path|pedestrian|track|living_street|residential|cycleway|steps|service|unclassified|tertiary|secondary|primary|trunk|motorway)(_link)?$"]["access"!~"private|no"]["foot"!="no"]["indoor"!="yes"];out geom;way(\(at))["leisure"="track"]["sport"!~"motor|karting|horse|cycling|dog|bmx"];out geom;way(\(at))["natural"="water"];out geom;
        """
    }
    /// Место, где дорожек нет или они ещё не загрузились.
    public static func empty(origin: GeoPoint) -> PathNetwork { try! PathNetwork(json: Data(#"{"elements":[]}"#.utf8), origin: origin) }

    public init(json: Data, origin: GeoPoint) throws {
        let elements = try JSONDecoder().decode(Response.self, from: json).elements
        let pr = Projection(origin: origin)
        var ways: [Way] = [], shut = Set<Int>(), trees: [P2] = [], buildings: [[P2]] = [], water: [[P2]] = []
        for e in elements {
            let tags = e.tags ?? [:]
            if e.type == "node", let lat = e.lat, let lon = e.lon { trees.append(pr.meters(GeoPoint(lat: lat, lon: lon))); continue }
            guard let g = e.geometry, g.count > 1 else { continue }
            let pts = g.map(pr.meters)
            if tags["building"] != nil { buildings.append(pts); continue }
            if tags["natural"] == "water" { water.append(pts); continue }
            guard tags["foot"] != "no", let h = tags["highway"] ?? (tags["leisure"] == "track" ? "path" : nil), let nodes = e.nodes, nodes.count == pts.count else { continue }
            let kind: Way.Kind = switch h {
            case _ where tags["footway"] == "crossing": .crossing
            case "steps": .steps
            case "residential", "living_street": .street
            case "service", "unclassified": .road
            case "tertiary", "tertiary_link": .tertiary
            case "footway", "path", "pedestrian", "track", "cycleway", "bus_stop": .path
            default: .major
            }
            let closed = h.hasPrefix("motorway") || tags["motorroad"] == "yes"
            if closed { shut.insert(e.id) }
            ways.append(Way(id: e.id, kind: kind, nodes: nodes, points: pts, length: zip(pts, pts.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }, name: tags["name"]))
        }
        projection = pr; self.trees = trees; self.buildings = buildings; self.water = water
        majors = ways.filter { shut.contains($0.id) }
        ways.removeAll { shut.contains($0.id) }
        let woven = Self.weave(ways); ways = woven.ways; pins = woven.pins; pinned = Dictionary(grouping: woven.pins.keys, by: { woven.pins[$0]! })
        self.ways = ways
        // Сначала дорожки: если улица идёт вплотную, ноты достанутся дорожке.
        playable = ways.filter { $0.kind == .path } + ways.filter { $0.kind == .street } + ways.filter { $0.kind == .road || $0.kind == .tertiary } + ways.filter { $0.kind == .major }
        kinds = Dictionary(ways.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a }); stretches = Stretch.cut(playable)
        var index: [Int: Int] = [:], nodes: [P2] = [], edges: [[(to: Int, d: Double, way: Int)]] = [], segments: [(a: Int, b: Int, way: Int)] = [], line: [Int: [Int]] = [:]
        for w in ways {
            var prev: Int?
            for (n, p) in zip(w.nodes, w.points) {
                let i = index[n] ?? { nodes.append(p); edges.append([]); index[n] = nodes.count - 1; return nodes.count - 1 }()
                if let a = prev, a != i { let d = simd_distance(nodes[a], p); edges[a].append((i, d, w.id)); edges[i].append((a, d, w.id)); segments.append((a, i, w.id)) }
                prev = i; line[w.id, default: []].append(i)
            }
        }
        for (a, b) in woven.links { if let i = index[a], let j = index[b], i != j { let d = simd_distance(nodes[i], nodes[j]); edges[i].append((j, d, Self.link)); edges[j].append((i, d, Self.link)) } }
        self.nodes = nodes; self.edges = edges; self.segments = segments
        self.line = line; node = Dictionary(nodes.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let calm = Set(playable.map(\.id)); crossroads = nodes.indices.filter { n in Set(edges[n].filter { calm.contains($0.way) }.map(\.to)).count > 2 }.map { nodes[$0] }
        var links: [Int: [(way: Int, index: Int)]] = [:]
        for (i, w) in self.ways.enumerated() { for (k, n) in w.nodes.enumerated() { links[n, default: []].append((i, k)) } }
        self.links = links
    }

    /// Кусок OpenStreetMap, на котором лежат две соседние точки графа.
    func span(_ p: P2, _ q: P2) -> Span { pins[p] ?? pins[q] ?? Span(p, q) }
    /// Место на куске OpenStreetMap в `t` метрах от его начала.
    func foot(on s: Span, _ t: Double) -> Foot? {
        let l = [s.a] + (pinned[s] ?? []).sorted { simd_distance($0, s.a) < simd_distance($1, s.a) } + [s.b]
        guard let k = l.indices.dropFirst().first(where: { simd_distance(l[$0], s.a) >= t - 1e-6 }), let a = node[l[k - 1]], let b = node[l[k]] else { return nil }
        let from = simd_distance(l[k - 1], s.a), len = simd_distance(l[k - 1], l[k]); return Foot(a: a, b: b, t: min(len, max(0, t - from)), length: len, point: s.a + (s.b - s.a) * (t / s.length), way: 0, off: 0)
    }

    // MARK: улица из нескольких линий

    /// Соединяет то, что в OpenStreetMap нарисовано порознь, а для бегуна одно: полосы одной улицы и тротуар вдоль неё - перемычками каждые 60 м, оторванные обрывки - с дорогой ближе 25 м.
    private static func weave(_ ways: [Way]) -> (ways: [Way], links: [(Int, Int)], pins: [P2: Span]) {
        struct Cell: Hashable { let x: Int, y: Int }; let cell = 60.0; var grid: [Cell: [(w: Int, k: Int)]] = [:]
        func at(_ v: Double) -> Int { Int((v / cell).rounded(.down)) }
        for (w, way) in ways.enumerated() { for k in 1..<way.points.count { let a = way.points[k - 1], b = way.points[k]
            for x in at(min(a.x, b.x))...at(max(a.x, b.x)) { for y in at(min(a.y, b.y))...at(max(a.y, b.y)) { grid[Cell(x: x, y: y), default: []].append((w, k)) } }
        } }
        /// Ближайшие места на дорогах вокруг, по одному на дорогу.
        func around(_ p: P2, _ r: Double, _ fits: (Int, P2, P2) -> Bool) -> [(w: Int, k: Int, t: Double, q: P2, d: Double)] {
            var best: [Int: (w: Int, k: Int, t: Double, q: P2, d: Double)] = [:]
            for x in at(p.x - r)...at(p.x + r) { for y in at(p.y - r)...at(p.y + r) { for (w, k) in grid[Cell(x: x, y: y)] ?? [] {
                let a = ways[w].points[k - 1], ab = ways[w].points[k] - a, l = simd_length(ab); guard l > 0.01 else { continue }
                let t = min(l, max(0, simd_dot(p - a, ab) / l)), q = a + ab * (t / l), d = simd_distance(p, q); if d < r, (d, k) < (best[w]?.d ?? .infinity, best[w]?.k ?? 0), fits(w, q, ab / l) { best[w] = (w, k, t, q, d) }
            } } }
            return best.values.sorted { ($0.d, $0.w) < ($1.d, $1.w) }
        }
        struct Place: Hashable { let w: Int, k: Int }
        var extra: [Place: [(t: Double, id: Int, p: P2)]] = [:], pins: [P2: Span] = [:], links: [(Int, Int)] = [], next = -2, sites: [Int: P2] = [:]
        /// Точка дороги для перемычки: своя, если она рядом, иначе новая.
        func pin(_ w: Int, _ k: Int, _ t: Double) -> Int {
            let way = ways[w], a = way.points[k - 1], b = way.points[k], l = simd_distance(a, b)
            if t < 2 { sites[way.nodes[k - 1]] = a; return way.nodes[k - 1] }; if t > l - 2 { sites[way.nodes[k]] = b; return way.nodes[k] }
            if let e = extra[Place(w: w, k: k)]?.first(where: { abs($0.t - t) < 5 }) { return e.id }
            let p = a + (b - a) * (t / l); guard pins[p] == nil else { return way.nodes[k] }
            next -= 1; extra[Place(w: w, k: k), default: []].append((t, next, p)); pins[p] = Span(a, b); sites[next] = p; return next
        }
        var tied = Set<[Int]>(); func tie(_ a: Int, _ b: Int) { if a != b, tied.insert([min(a, b), max(a, b)]).inserted { links.append((a, b)) } }
        for (w, way) in ways.enumerated() where [.major, .tertiary, .road, .street].contains(way.kind) {
            let wide = way.kind == .major ? 28.0 : 18
            let n = max(1, Int(way.length / 60)), gap = way.length / Double(n); var s = 0.0, i = 0
            for k in 1..<way.points.count {
                let a = way.points[k - 1], ab = way.points[k] - a, l = simd_length(ab); guard l > 0.01 else { continue }; let u = ab / l
                while i < n, (Double(i) + 0.5) * gap <= s + l {
                    let t = (Double(i) + 0.5) * gap - s, p = a + u * t; i += 1; var sides = [0, 0]
                    for x in around(p, wide, { v, q, dir in v != w && ways[v].kind != .crossing && ways[v].kind != .steps && abs(simd_dot(dir, u)) > 0.9 && abs(simd_dot(q - p, u)) < 4 && simd_distance(p, q) > 1.5 }) {
                        let side = u.x * (x.q - p).y - u.y * (x.q - p).x > 0 ? 0 : 1; guard sides[side] < 2 else { continue }; sides[side] += 1
                        tie(pin(w, k, t), pin(x.w, x.k, x.t))
                    }
                }
                s += l
            }
        }
        // Обрывки: от меньшего к большему.
        var parent: [Int: Int] = [:]; func top(_ n: Int) -> Int { var n = n; while let p = parent[n], p != n { n = p }; return n }
        func join(_ a: Int, _ b: Int) { let x = top(a), y = top(b); if x != y { parent[x] = y } }
        for w in ways { for n in w.nodes { join(n, w.nodes[0]) } }; for (p, l) in extra { for e in l { join(e.id, ways[p.w].nodes[0]) } }; for (a, b) in links { join(a, b) }
        var parts: [Int: (length: Double, ways: [Int])] = [:]; for (w, way) in ways.enumerated() { let t = top(way.nodes[0]); parts[t, default: (0, [])].length += way.length; parts[t]!.ways.append(w) }
        for part in parts.values.sorted(by: { ($0.length, $0.ways[0]) < ($1.length, $1.ways[0]) }).dropLast() {
            var best: (node: Int, to: (w: Int, k: Int, t: Double, q: P2, d: Double))?
            for w in part.ways { let home = top(ways[w].nodes[0]); for (n, p) in zip(ways[w].nodes, ways[w].points) { if let x = around(p, min(25, best?.to.d ?? 25), { v, _, _ in top(ways[v].nodes[0]) != home }).first { best = (n, x) } } }
            if let b = best { let q = pin(b.to.w, b.to.k, b.to.t); tie(b.node, q); join(b.node, ways[b.to.w].nodes[0]) }
        }
        let out = ways.enumerated().map { w, way -> Way in
            var nodes = [way.nodes[0]], points = [way.points[0]]
            for k in 1..<way.points.count { for e in (extra[Place(w: w, k: k)] ?? []).sorted(by: { $0.t < $1.t }) { nodes.append(e.id); points.append(e.p) }; nodes.append(way.nodes[k]); points.append(way.points[k]) }
            return nodes.count == way.nodes.count ? way : Way(id: way.id, kind: way.kind, nodes: nodes, points: points, length: way.length, name: way.name)
        }
        return (out, links, pins)
    }

    public struct Snap: Sendable { public let point: P2, distance: Double, way: Int, direction: Double }

    /// Ближайшая дорожка. Учитывает курс бега, чтобы не перескакивать на пересекающую, и держится за текущую.
    public func snap(_ p: P2, course: Double? = nil, prefer: Int? = nil, within: Double = 15) -> Snap? {
        nearest(p, in: ways.filter { $0.kind != .major }, course: course, prefer: prefer, within: within)
    }
    func nearest(_ p: P2, in ways: [Way], course: Double? = nil, prefer: Int? = nil, within: Double) -> Snap? {
        var best: Snap?, bestCost = Double.infinity
        for w in ways {
            // Дорога часто идёт вплотную к дорожке. Без явного перевеса считаем, что бегун на дорожке.
            let handicap = w.kind == .path ? 0.0 : w.kind == .street ? 2 : w.kind == .major ? 8 : 5
            for (a, b) in zip(w.points, w.points.dropFirst()) {
                if min(a.x, b.x) - within > p.x || max(a.x, b.x) + within < p.x || min(a.y, b.y) - within > p.y || max(a.y, b.y) + within < p.y { continue }
                let ab = b - a, l2 = simd_length_squared(ab)
                guard l2 > 1e-6 else { continue }
                let q = a + ab * min(1, max(0, simd_dot(p - a, ab) / l2)), d = simd_distance(p, q)
                guard d < within else { continue }
                let dir = atan2(ab.y, ab.x)
                var cost = d + handicap
                if let course { cost += 9 * abs(sin(angleDiff(dir, course))) }
                if w.id == prefer { cost -= 5 }
                if cost < bestCost { bestCost = cost; best = Snap(point: q, distance: d, way: w.id, direction: dir) }
            }
        }
        return best
    }
}

/// Расстояния по дорожкам от одной точки до любой другой.
public struct Reach: Sendable {
    private let net: PathNetwork, from: P2, home: (a: Int, b: Int, q: P2)?
    private var dist: [Double], prev: [Int]

    init(_ net: PathNetwork, from p: P2) {
        self.net = net; from = p; dist = .init(repeating: .infinity, count: net.nodes.count); prev = .init(repeating: -1, count: net.nodes.count)
        home = net.segment(near: p)
        guard let h = home else { return }
        var open = [h.a, h.b], done = [Bool](repeating: false, count: dist.count)
        for n in open { dist[n] = simd_distance(p, h.q) + simd_distance(h.q, net.nodes[n]) }
        while let k = open.indices.min(by: { dist[open[$0]] < dist[open[$1]] }) {
            let n = open.remove(at: k); if done[n] { continue }; done[n] = true
            for e in net.edges[n] where dist[n] + e.d < dist[e.to] { dist[e.to] = dist[n] + e.d; prev[e.to] = n; open.append(e.to) }
        }
    }
    private func end(_ p: P2) -> (d: Double, node: Int?, q: P2)? {
        guard let h = home, let s = net.segment(near: p) else { return nil }
        let off = simd_distance(p, s.q)
        if (h.a, h.b) == (s.a, s.b) { return (simd_distance(from, h.q) + simd_distance(h.q, s.q) + off, nil, s.q) }
        let n = [s.a, s.b].min { dist[$0] + simd_distance(net.nodes[$0], s.q) < dist[$1] + simd_distance(net.nodes[$1], s.q) }!
        return dist[n].isFinite ? (dist[n] + simd_distance(net.nodes[n], s.q) + off, n, s.q) : nil
    }
    /// Метры по дорожкам, `nil`, если дойти нельзя.
    public func distance(to p: P2) -> Double? { end(p)?.d }
    public func route(to p: P2) -> [P2] {
        guard let h = home, let e = end(p) else { return [] }
        var back = [p, e.q], n = e.node ?? -1
        while n >= 0 { back.append(net.nodes[n]); n = prev[n] }
        return (back + [h.q, from]).reversed()
    }
}

extension PathNetwork {
    public func reach(from p: P2) -> Reach { Reach(self, from: p) }
    fileprivate func segment(near p: P2) -> (a: Int, b: Int, q: P2)? {
        var best: (a: Int, b: Int, q: P2)?, d2 = Double.infinity
        for s in segments {
            let a = nodes[s.a], ab = nodes[s.b] - a, l2 = simd_length_squared(ab), q = l2 > 1e-9 ? a + ab * min(1, max(0, simd_dot(p - a, ab) / l2)) : a, d = simd_distance_squared(p, q)
            if d < d2 { d2 = d; best = (s.a, s.b, q) }
        }
        return best
    }
}

/// Бегун для симуляции: бежит по реальному графу дорожек, на развилках выбирает, где был реже.
public struct PathBot: Sendable {
    let net: PathNetwork
    public private(set) var position: P2
    public private(set) var course: Double
    private var way: Int, seg: Int, forward: Bool, visits: [Int: Int] = [:]

    public init?(network: PathNetwork, near p: P2) {
        net = network
        guard let s = network.snap(p, within: 400), let wi = network.ways.firstIndex(where: { $0.id == s.way }) else { return nil }
        let pts = network.ways[wi].points
        let k = (0..<pts.count - 1).min { simd_distance((pts[$0] + pts[$0 + 1]) / 2, s.point) < simd_distance((pts[$1] + pts[$1 + 1]) / 2, s.point) } ?? 0
        way = wi; seg = k + 1; forward = true; position = pts[k]
        course = atan2(pts[k + 1].y - pts[k].y, pts[k + 1].x - pts[k].x)
    }

    public mutating func advance(_ meters: Double) {
        var left = meters, guardN = 0
        while left > 0, guardN < 200 {
            guardN += 1
            let target = net.ways[way].points[seg], d = simd_distance(position, target)
            if d > 1e-6 { course = atan2(target.y - position.y, target.x - position.x) }
            if d > left { position += (target - position) / d * left; return }
            position = target; left -= d
            choose()
        }
    }
    private mutating func choose() {
        let w = net.ways[way], node = w.nodes[seg]
        visits[node, default: 0] += 1
        var options: [(way: Int, next: Int, fwd: Bool, cost: Double)] = []
        for l in net.links[node] ?? [] {
            for f in [true, false] {
                let n = l.index + (f ? 1 : -1), o = net.ways[l.way]
                guard o.nodes.indices.contains(n) else { continue }
                let dir = o.points[n] - position, turn = abs(angleDiff(atan2(dir.y, dir.x), course))
                let penalty = o.kind == .path ? 0.0 : 3
                options.append((l.way, n, f, turn * 0.8 + (turn > 2.8 ? 20 : 0) + penalty + Double(visits[o.nodes[n]] ?? 0) * 2.5))
            }
        }
        guard let o = options.min(by: { $0.cost < $1.cost }) else { return }
        way = o.way; seg = o.next; forward = o.fwd
    }
}
