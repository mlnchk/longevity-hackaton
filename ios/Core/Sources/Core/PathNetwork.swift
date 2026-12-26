import Foundation
import simd

public struct Way: Sendable {
    public enum Kind: Sendable { case path, crossing, steps, street, road }
    public let id: Int, kind: Kind, nodes: [Int], points: [P2], length: Double
}

/// Сеть реальных дорожек вокруг бегуна из OpenStreetMap.
public struct PathNetwork: Sendable {
    public let projection: Projection
    public let ways: [Way]
    /// Пути, где можно класть ноты: без переходов через дорогу и без лестниц.
    public let playable: [Way]
    public let trees: [P2]
    public let buildings: [[P2]]
    public let water: [[P2]]
    let links: [Int: [(way: Int, index: Int)]]
    /// Дороги с машинами: ноты на них не лежат, но они замыкают круги, поэтому нужны для маршрутов и карты.
    public let streets: [Way]
    /// Граф для расчёта расстояний: дорожки вместе с улицами.
    let nodes: [P2], edges: [[(to: Int, d: Double)]], segments: [(a: Int, b: Int)]

    private struct Response: Decodable {
        struct Element: Decodable { let type: String; let id: Int; let tags: [String: String]?; let nodes: [Int]?; let geometry: [GeoPoint]?; let lat, lon: Double? }
        let elements: [Element]
    }

    public static func query(around c: GeoPoint, radius: Int = 900) -> String {
        """
        [out:json][timeout:25];way(around:\(radius),\(c.lat),\(c.lon))["highway"~"^(footway|path|pedestrian|track|living_street|residential|cycleway|steps|service|unclassified)$"]["service"!~"driveway|parking_aisle"]["access"!~"private|no"]["foot"!="no"]["indoor"!="yes"];out geom;way(around:\(radius),\(c.lat),\(c.lon))["natural"="water"];out geom;way(around:500,\(c.lat),\(c.lon))["building"];out geom;
        """
    }

    public init(json: Data, origin: GeoPoint) throws {
        let elements = try JSONDecoder().decode(Response.self, from: json).elements
        let pr = Projection(origin: origin)
        var ways: [Way] = [], trees: [P2] = [], buildings: [[P2]] = [], water: [[P2]] = []
        for e in elements {
            let tags = e.tags ?? [:]
            if e.type == "node", let lat = e.lat, let lon = e.lon { trees.append(pr.meters(GeoPoint(lat: lat, lon: lon))); continue }
            guard let g = e.geometry, g.count > 1 else { continue }
            let pts = g.map(pr.meters)
            if tags["building"] != nil { buildings.append(pts); continue }
            if tags["natural"] == "water" { water.append(pts); continue }
            guard let h = tags["highway"], let nodes = e.nodes, nodes.count == pts.count else { continue }
            let kind: Way.Kind = tags["footway"] == "crossing" ? .crossing : h == "steps" ? .steps : h == "residential" || h == "living_street" ? .street : h == "service" || h == "unclassified" ? .road : .path
            ways.append(Way(id: e.id, kind: kind, nodes: nodes, points: pts, length: zip(pts, pts.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }))
        }
        projection = pr; self.trees = trees; self.buildings = buildings; self.water = water
        let paths = ways.filter { $0.kind == .path }
        // В городе без размеченных тротуаров остаются только тихие жилые улицы.
        let enough = paths.reduce(0) { $0 + $1.length } > 1500
        playable = enough ? paths : ways.filter { $0.kind == .path || $0.kind == .street }
        let isStreet = { (w: Way) in w.kind == .road || (enough && w.kind == .street) }
        self.ways = ways.filter { !isStreet($0) }
        streets = ways.filter(isStreet)
        var index: [Int: Int] = [:], nodes: [P2] = [], edges: [[(to: Int, d: Double)]] = [], segments: [(a: Int, b: Int)] = []
        for w in ways {
            var prev: Int?
            for (n, p) in zip(w.nodes, w.points) {
                let i = index[n] ?? { nodes.append(p); edges.append([]); index[n] = nodes.count - 1; return nodes.count - 1 }()
                if let a = prev, a != i { let d = simd_distance(nodes[a], p); edges[a].append((i, d)); edges[i].append((a, d)); segments.append((a, i)) }
                prev = i
            }
        }
        self.nodes = nodes; self.edges = edges; self.segments = segments
        var links: [Int: [(way: Int, index: Int)]] = [:]
        for (i, w) in self.ways.enumerated() { for (k, n) in w.nodes.enumerated() { links[n, default: []].append((i, k)) } }
        self.links = links
    }

    public struct Snap: Sendable { public let point: P2, distance: Double, way: Int, direction: Double }

    /// Ближайшая дорожка. Учитывает курс бега, чтобы не перескакивать на пересекающую, и держится за текущую.
    public func snap(_ p: P2, course: Double? = nil, prefer: Int? = nil, within: Double = 15, roads: Bool = true) -> Snap? {
        var best: Snap?, bestCost = Double.infinity
        for w in roads ? ways + streets : ways {
            // Дорога часто идёт вплотную к дорожке. Без явного перевеса считаем, что бегун на дорожке.
            let handicap = w.kind == .path ? 0.0 : w.kind == .road ? 5 : 1
            for (a, b) in zip(w.points, w.points.dropFirst()) {
                if min(a.x, b.x) - within > p.x || max(a.x, b.x) + within < p.x || min(a.y, b.y) - within > p.y || max(a.y, b.y) + within < p.y { continue }
                let ab = b - a, l2 = simd_length_squared(ab)
                guard l2 > 1e-6 else { continue }
                let q = a + ab * min(1, max(0, simd_dot(p - a, ab) / l2)), d = simd_distance(p, q)
                guard d < within else { continue }
                let dir = atan2(ab.y, ab.x)
                var cost = d + handicap
                if let course { cost += 9 * abs(sin(angleDiff(dir, course))) }
                if w.id == prefer { cost -= 2 }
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
        guard let s = network.snap(p, within: 400, roads: false), let wi = network.ways.firstIndex(where: { $0.id == s.way }) else { return nil }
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
