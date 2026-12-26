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
/// Метры между арками за `metres` метров бега, включая последний неоконченный промежуток. Первая арка отдельно.
func gaps(_ n: PathNetwork, from p: P2, seed: UInt64, metres: Double, straight: Double, edge: Double, spacing: Double = Run.usualSpacing, genres: GenreSet = GenreSet(around: .funk)) -> (first: Double, gaps: [Double]) {
    var me = Wanderer(n, near: p, seed: seed, edge: edge, straight: straight), run = Run(network: n, seed: seed, start: me.position, genres: genres, spacing: spacing), marks: [Double] = []
    while run.distance < metres { me.advance(1); if !run.move(to: me.position, dt: 0.4).isEmpty { marks.append(run.distance) } }
    marks.append(metres); return (marks[0], zip(marks.dropFirst(), marks).map { $0 - $1 })
}
