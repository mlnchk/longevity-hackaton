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
/// Сбываются ли жанры на указателях.
func signs(_ n: PathNetwork, from p: P2, seeds: Range<UInt64>, metres: Double, edge: Double, verbose: Bool = false) -> (right: Int, wrong: Int, silent: Int, choice: Int, forks: Int) {
    var x = (right: 0, wrong: 0, silent: 0, choice: 0, forks: 0)
    for s in seeds {
        var me = Wanderer(n, near: p, seed: s, edge: edge, straight: 0.5), r = Run(network: n, seed: s, start: me.position, genres: GenreSet(around: .funk)), seen: Int?
        while r.distance < metres {
            me.advance(1); _ = r.move(to: me.position, dt: 0.4)
            guard let h = r.heading, let f = r.fork(ahead: me.position, look: h, within: 45), f.id != seen, let node = n.node[f.position] else { continue }; seen = f.id
            let before = n.reach(from: me.position).route(to: f.position), into = before.count > 1 ? f.position - before[before.count - 2] : P2(cos(h), sin(h)), came = atan2(into.y, into.x)
            if let a = r.ahead, a.closing, a.distance < simd_distance(me.position, f.position) + 5 { continue }
            let exits = f.exits.filter { abs(angleDiff($0.direction, came)) < 2.5 }; guard exits.count > 1 else { continue }
            x.forks += 1; if Set(exits.filter { !$0.mixed }.map(\.genre)).count > 1 { x.choice += 1 }
            for e in exits {
                if e.mixed { x.silent += 1; continue }
                func off(_ k: Int) -> Double { let d = n.nodes[k] - f.position; return abs(angleDiff(atan2(d.y, d.x), e.direction)) }
                // Независимо от поиска игры: ближайшая арка, к которой с этого выхода бегут не назад через развилку.
                let next = Set(n.edges[node].map(\.to)).min { off($0) < off($1) }!, reach = n.reach(from: n.nodes[next])
                let ways = r.gates.values.map { (d: reach.distance(to: $0.position) ?? .infinity, line: reach.route(to: $0.position)) }.filter { w in !w.line.contains { simd_distance($0, f.position) < 2 } }
                guard let way = ways.min(by: { $0.d < $1.d }), let end = way.line.last, way.d < 600 else { continue }
                let line = before + way.line, back = line.last { simd_distance($0, end) > 1 } ?? f.position, all = line + [end + simd_normalize(end - back) * 15]
                var copy = r, met: Gate?, at = 0.0; let length = zip(all, all.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
                while met == nil, at < length { at += 1; met = copy.move(to: Run.point(all, at: at), dt: 0.4).first }
                guard let g = met else { continue }
                if g.genre == e.genre { x.right += 1 } else { x.wrong += 1; if verbose { print("не то: развилка \(Int(f.position.x)),\(Int(f.position.y)) обещан \(e.genre) через \(Int(e.distance)), встретили \(g.genre) на \(Int(at)) м, \(r.gates[g.id] == nil ? "новая" : "стояла"), после арки \(Int(r.sinceArch)) м, до обещанной дорогой \(Int(length))") } }
            }
        }
    }
    return x
}
