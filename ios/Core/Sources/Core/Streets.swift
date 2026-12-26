import Foundation
import simd

/// Отрезок дорожки одного жанра: для карты.
public struct Lane: Sendable {
    public let points: [P2], genre: Genre
}

/// Жанр каждой улицы. Зависит только от самой улицы и соседей, поэтому не меняется от пробежки к пробежке.
struct GenreMap: Sendable {
    private(set) var byWay: [Int: Genre] = [:]
    /// Улица целиком: куски OSM с одним названием, а без названия - продолжающие друг друга почти по прямой.
    private(set) var street: [Int: Int] = [:]

    /// Озёра кампуса CMU: garage rock у Tad Chompoo, hyperpop у Ang Kaew, industrial rock между ними и вокруг.
    private static let campus: [(at: GeoPoint, radius: Double, genre: Genre)] = [
        (GeoPoint(lat: 18.80343, lon: 98.94790), 170, .garageRock), (GeoPoint(lat: 18.80720, lon: 98.95004), 255, .hyperpop), (GeoPoint(lat: 18.8045, lon: 98.9487), 420, .industrialRock),
    ]

    /// Funk реже остальных: для него пока один короткий клип, и на длинной улице он бы приелся.
    private static let palette: [Genre] = [.garageRock, .hyperpop, .industrialRock, .orchestral, .garageRock, .hyperpop, .industrialRock, .orchestral, .funk]

    init(_ ways: [Way], projection: Projection, known: [Int: Genre] = [:]) {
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
        for e in ends.values { for a in e.indices { for b in e.indices where b > a && e[a].way != e[b].way {
            let x = ways[e[a].way], y = ways[e[b].way]
            // Почти прямое продолжение той же улицы.
            if x.name == nil, y.name == nil, x.kind == y.kind, simd_dot(e[a].out, e[b].out) < -0.85 { join(e[a].way, e[b].way) }
        } } }
        var members: [Int: [Int]] = [:]; for i in ways.indices { members[find(i), default: []].append(i) }
        var near: [Int: Set<Int>] = [:]
        for t in touch.values { let s = Set(t.map(find)); for a in s { near[a, default: []].formUnion(s.subtracting([a])) } }
        // Порядок и любимый жанр улицы берутся из её имени: добавились дальние улицы - ближние не перекрасились.
        let order = members.map { r, m in (root: r, ways: m, hash: Self.hash(ways[r].name ?? "\\(m.map { ways[$0].id }.min()!)")) }.sorted { ($0.hash, $0.root) < ($1.hash, $1.root) }
        var painted: [Int: Genre] = [:]
        for s in order { if let g = s.ways.lazy.compactMap({ known[ways[$0].id] }).first { painted[s.root] = g } }
        for s in order where painted[s.root] == nil {
            let used = (near[s.root] ?? []).compactMap { painted[$0] }, first = Int(s.hash % UInt64(Self.palette.count))
            painted[s.root] = Self.palette.indices.map { Self.palette[(first + $0) % Self.palette.count] }.min { a, b in used.count { $0 == a } < used.count { $0 == b } }
        }
        let zones = Self.campus.map { (at: projection.meters($0.at), radius: $0.radius, genre: $0.genre) }
        for s in order { for i in s.ways {
            let w = ways[i], mid = Run.point(w.points, at: w.length / 2)
            byWay[w.id] = zones.first { simd_distance($0.at, mid) < $0.radius }?.genre ?? painted[s.root]
            street[w.id] = s.root
        } }
    }
    /// FNV-1a: встроенный хеш Swift меняется при каждом запуске.
    private static func hash(_ s: String) -> UInt64 { s.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 } >> 7 }
}
