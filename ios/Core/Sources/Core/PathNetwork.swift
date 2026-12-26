import Foundation
import simd

public struct Way: Sendable {
    public enum Kind: Sendable { case path, crossing, steps, street }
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

    private struct Response: Decodable {
        struct Element: Decodable { let type: String; let id: Int; let tags: [String: String]?; let nodes: [Int]?; let geometry: [GeoPoint]?; let lat, lon: Double? }
        let elements: [Element]
    }

    public static func query(around c: GeoPoint, radius: Int = 900) -> String {
        """
        [out:json][timeout:25];way(around:\(radius),\(c.lat),\(c.lon))["highway"~"^(footway|path|pedestrian|track|living_street|residential|cycleway|steps)$"]["access"!~"private|no"]["foot"!="no"]["indoor"!="yes"];out geom;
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
            let kind: Way.Kind = tags["footway"] == "crossing" ? .crossing : h == "steps" ? .steps : h == "residential" || h == "living_street" ? .street : .path
            ways.append(Way(id: e.id, kind: kind, nodes: nodes, points: pts, length: zip(pts, pts.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }))
        }
        projection = pr; self.trees = trees; self.buildings = buildings; self.water = water
        let paths = ways.filter { $0.kind == .path }
        // В городе без размеченных тротуаров остаются только тихие жилые улицы.
        let enough = paths.reduce(0) { $0 + $1.length } > 1500
        playable = enough ? paths : ways.filter { $0.kind == .path || $0.kind == .street }
        self.ways = enough ? ways.filter { $0.kind != .street } : ways
        var links: [Int: [(way: Int, index: Int)]] = [:]
        for (i, w) in self.ways.enumerated() { for (k, n) in w.nodes.enumerated() { links[n, default: []].append((i, k)) } }
        self.links = links
    }

    public struct Snap: Sendable { public let point: P2, distance: Double, way: Int, direction: Double }

    /// Ближайшая дорожка. Учитывает курс бега, чтобы не перескакивать на пересекающую, и держится за текущую.
    public func snap(_ p: P2, course: Double? = nil, prefer: Int? = nil, within: Double = 15) -> Snap? {
        var best: Snap?, bestCost = Double.infinity
        for w in ways {
            for (a, b) in zip(w.points, w.points.dropFirst()) {
                if min(a.x, b.x) - within > p.x || max(a.x, b.x) + within < p.x || min(a.y, b.y) - within > p.y || max(a.y, b.y) + within < p.y { continue }
                let ab = b - a, l2 = simd_length_squared(ab)
                guard l2 > 1e-6 else { continue }
                let q = a + ab * min(1, max(0, simd_dot(p - a, ab) / l2)), d = simd_distance(p, q)
                guard d < within else { continue }
                let dir = atan2(ab.y, ab.x)
                var cost = d
                if let course { cost += 9 * abs(sin(angleDiff(dir, course))) }
                if w.id == prefer { cost -= 2 }
                if cost < bestCost { bestCost = cost; best = Snap(point: q, distance: d, way: w.id, direction: dir) }
            }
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
