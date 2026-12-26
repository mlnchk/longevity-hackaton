import Foundation
import simd
@testable import Core

/// Бегун без маршрута: на каждом перекрёстке сворачивает наугад, назад только из тупика. За край карты не выбегает.
struct Wanderer {
    let net: PathNetwork, edge: Double, straight: Double
    private(set) var position: P2
    private var from: Int, to: Int, r: SeededRandom
    /// `straight` - как часто он пробегает перекрёсток прямо, не выбирая.
    init(_ n: PathNetwork, near p: P2, seed: UInt64, edge: Double, straight: Double) {
        net = n; self.edge = edge; self.straight = straight; r = SeededRandom(seed); let f = n.foot(p, within: 300)!; position = f.point; (from, to) = seed % 2 == 0 ? (f.a, f.b) : (f.b, f.a)
    }
    mutating func advance(_ metres: Double) {
        var left = metres
        while left > 0 {
            let goal = net.nodes[to], d = simd_distance(position, goal)
            if d > left { position += (goal - position) / d * left; return }
            let into = simd_normalize(goal - net.nodes[from] + P2(1e-9, 0)); position = goal; left -= d
            var next = Array(Set(net.edges[to].map(\.to).filter { $0 != from })).sorted(); let inside = next.filter { simd_length(net.nodes[$0]) < max(edge, simd_length(goal)) }; if !inside.isEmpty { next = inside }
            let ahead = next.max { simd_dot(simd_normalize(net.nodes[$0] - goal), into) < simd_dot(simd_normalize(net.nodes[$1] - goal), into) }
            let pick = next.isEmpty || inside.isEmpty && simd_length(goal) > edge ? from : r.unit() < straight ? ahead! : next[min(next.count - 1, Int(r.unit() * Double(next.count)))]
            (from, to) = (to, pick)
        }
    }
}
/// Что бегун встретил за пробежку.
struct Trip {
    /// Метры от старта до первой арки и между следующими.
    var first: Double?, gaps: [Double] = []
    /// То же вместе с арками-соло.
    var every: [Double] = [], solos = 0
    /// Самая большая доля одного жанра среди арок вокруг каждой зоны, где он побывал и где арок не меньше двух.
    var share: [Double] = [], quiet = 0, back = 0
    /// `quiet` - жанр сменился без арки, `back` - из них развернулся у арки и вернулся раньше, чем она снова ожила.
    /// Зоны, где один жанр занимает больше половины арок и поделить их ровнее было можно: не все они ведут к одному соседу.
    var heavy = 0
}
func trip(_ n: PathNetwork, from p: P2, seed: UInt64, metres: Double, straight: Double = 0.5, edge: Double, genres: GenreSet, spacing: Double = Run.usualSpacing, verbose: Bool = false) -> Trip {
    var me = Wanderer(n, near: p, seed: seed, edge: edge, straight: straight), r = Run(network: n, seed: seed, start: me.position, genres: genres, spacing: spacing), t = Trip(), last = 0.0, any = 0.0, zone = -1
    while r.distance < metres {
        me.advance(1); let was = r.zone, hit = r.move(to: me.position, dt: 0.4)
        if !hit.isEmpty { t.every.append(r.distance - any); any = r.distance }
        if hit.first?.solo == true { t.solos += 1 } else if !hit.isEmpty { if t.first == nil { t.first = r.distance } else { t.gaps.append(r.distance - last) }; last = r.distance } else if r.zone != was { t.quiet += 1; if let g = r.passed.last?.gate, let z = r.zone, let was, g.leadsTo == was, r.world.arches[g.id >> 1].beyond(was) == z { t.back += 1 }; if verbose, let z = r.zone, let was { let a = r.world.arches.filter { Set([$0.a, $0.b]) == [z, was] }.min { simd_distance($0.position, me.position) < simd_distance($1.position, me.position) }; print("тихо:", was, "->", z, me.position, a.map { "арка \($0.id) \($0.position) \(Int($0.direction * 57)) кусков \($0.spans.count); прошлая \(r.passed.last.map { "\($0.gate.id >> 1) \($0.gate.position)" } ?? "нет"), после неё \(Int(r.sinceArch)) м; след \(r.trail.suffix(16).map { [Int($0.x), Int($0.y)] })" } ?? "общей арки нет: след \(r.trail.suffix(16).map { [Int($0.x), Int($0.y)] }) рядом \(r.world.arches.filter { simd_distance($0.position, me.position) < 90 }.map { "\($0.id): \($0.a)-\($0.b) [\(Int($0.position.x)), \(Int($0.position.y))]" })") } }
        if let z = r.zone, z != zone { zone = z; let rim = r.rim.filter { !$0.solo }; if rim.count > 1 { let c = Dictionary(grouping: rim, by: { $0.surprise ? -1 : $0.genre.rawValue }).mapValues(\.count); t.share.append(Double(c.values.max()!) / Double(rim.count)); let one = Dictionary(grouping: rim, by: \.leadsTo).mapValues(\.count).values.max()!; if c.values.max()! > max((rim.count + 1) / 2, one) { t.heavy += 1 } } }
    }
    return t
}
