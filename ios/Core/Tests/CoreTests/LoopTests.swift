import Foundation
import simd
import Testing
@testable import Core

let places: [(String, P2)] = [("Ang Kaew", P2(284, 100)), ("Tad Chompoo", P2(-90, -105)), ("между озёрами", P2(0, 0)), ("север", P2(50, 360)), ("старый город", .zero), ("угол квартала", P2(-150, 120))]
func map(_ name: String) throws -> PathNetwork { try name.contains("город") || name.contains("квартал") ? block() : park() }
func route(_ i: Int, _ seed: UInt64 = 1) throws -> (net: PathNetwork, loop: Loop) { let p = places[i], n = try map(p.0); return (n, try #require(Loop.make(n, near: p.1, seed: seed))) }
/// Пробегает линию целиком и возвращает пройденные ворота.
func trot(_ run: inout Run, _ line: [P2]) -> [Gate] {
    var got: [Gate] = [], s = 0.0; let all = Loop.measure(line)
    while s < all { s += beginnerPace * step; got += run.move(to: Run.point(line, at: s), dt: step) }
    return got
}

@Test(arguments: places.indices, [UInt64(1), 2, 3]) func routeIsAnHonestLoopWithAChoiceOfTwoGenres(place: Int, seed: UInt64) throws {
    let t = Date.now, (n, l) = try route(place, seed), tours = l.tours(forward: true)
    print("маршрут \(places[place].0) \(seed): \(l.legs.map { "\($0.role) \(Int($0.length))" }.joined(separator: ", ")), круги \(tours.map { Int(Loop.measure($0)) }), поворотов \(l.turns.count), \(String(format: "%.2f", Date.now.timeIntervalSince(t))) с")
    #expect(l.lengths.lowerBound > 700 && l.lengths.upperBound < 1700); #expect(simd_distance(l.start, places[place].1) < 120)
    #expect(Set(l.legs.map(\.genre)).count == 2); #expect(try #require(l.leg(.keep)).genre != #require(l.leg(.swap)).genre)
    for tour in tours {
        #expect(simd_distance(tour.first!, l.start) < 1 && simd_distance(tour.last!, l.start) < 1, "круг возвращает к старту")
        // Между соседними точками нет прыжков мимо дорог.
        for s in stride(from: 0, to: Loop.measure(tour), by: 10) { #expect(n.snap(Run.point(tour, at: s), within: 3) != nil) }
    }
}
@Test(arguments: places.indices) func bothBranchesOfTheForkCanBeRunHome(place: Int) throws {
    let (n, l) = try route(place), keep = try #require(l.leg(.keep)).genre, swap = try #require(l.leg(.swap)).genre
    for (tour, first) in zip(l.tours(forward: true), [keep, swap]) {
        var run = Run(network: n, seed: 1, start: l.start, loop: l); let got = trot(&run, tour).filter { !$0.isRare }
        let stem = try #require(l.leg(.stem)).length, onStem = run.passed.filter { $0.at * beginnerPace < stem && !$0.gate.isRare }.count
        #expect(got.count >= 12); #expect(got[onStem...].first?.genre == first, "жанр выбранной ветки")
        #expect(run.passed.contains { $0.gate.isRare }, "редкие ворота на пути")
    }
}
/// То, ради чего маршрут и нужен: одни и те же ворота на тех же местах в каждом режиме.
@Test func routeIsTheSameInEveryModeAndAfterRestart() throws {
    let (n, l) = try route(0), kept = try JSONDecoder().decode(Loop.self, from: JSONEncoder().encode(l))
    // Назавтра карта загрузилась вокруг другой точки.
    let shifted = Projection(origin: n.projection.geo(P2(130, -70))), back = kept.placed(shifted).placed(n.projection)
    func layout(_ r: Run) -> [String] { (Array(r.gates.values) + r.rares.map(\.gate)).map { "\(Int($0.position.x.rounded())) \(Int($0.position.y.rounded())) \($0.instrument)" }.sorted() }
    let first = Run(network: n, seed: 1, start: l.start, loop: l); #expect(first.gates.count > 20)
    for mode in MusicMode.allCases { for route in [l, kept, back] {
        var r = Run(network: n, seed: 77, start: P2(200, 90), loop: route); if mode == .motion { r.only = .orchestral }
        #expect(layout(r) == layout(first)); #expect(Set(r.gates.values.map(\.genre)).count == (mode == .motion ? 1 : 2))
    } }
}
@Test func switchingModeMidRunKeepsPassedGatesPassed() throws {
    let (n, l) = try route(0); var run = Run(network: n, seed: 1, start: l.start, loop: l); let all = run.gates.count, line = l.legs[0].points
    // Полторы минуты: первые ворота ещё не вернулись.
    var s = 0.0, got = 0; while s < 170 { s += beginnerPace * step; got += run.move(to: Run.point(line, at: s), dt: step).count }
    #expect(got >= 3); let left = run.gates.count; #expect(left == all - got)
    run.only = .funk; #expect(run.gates.count == left); #expect(run.gates.values.allSatisfy { $0.genre == .funk }); #expect(run.score == got); #expect(run.forks.allSatisfy { $0.exits.allSatisfy { $0.genre == .funk } })
    run.only = nil; #expect(run.gates.count == left); #expect(Set(run.gates.values.map(\.genre)).count == 2)
}
@Test(arguments: places.indices) func newRouteIsReallyNew(place: Int) throws {
    let (n, l) = try route(place), other = try #require(Loop.another(n, near: places[place].1, than: l, seed: 40)); #expect(other.legs.map { Int($0.length) } != l.legs.map { Int($0.length) })
}
@Test func onlyTheRouteHasColourAndGates() throws {
    let (n, l) = try route(0); let run = Run(network: n, seed: 1, start: l.start, loop: l)
    #expect(Set(run.lanes.map(\.genre)).count == 2); for g in run.gates.values { #expect(l.nearest(g.position).distance < 1) }
}
@Test(arguments: places.indices) func forkShowsBothGenresBeforeTheRunnerReachesIt(place: Int) throws {
    let (n, l) = try route(place); let run = Run(network: n, seed: 1, start: l.start, loop: l), stem = l.legs[0], s = max(0, stem.length - 30)
    let p = Run.point(stem.points, at: s), d = Run.point(stem.points, at: s + 5) - p, f = try #require(run.fork(ahead: p, look: atan2(d.y, d.x)))
    #expect(f.exits.count == 3); #expect(Set(f.exits.dropFirst().map(\.genre)).count == 2); #expect(Set(f.exits.dropFirst().compactMap(\.instrument)).count == 2)
}
/// Указатель стоит у каждого поворота и показывает туда, куда маршрут и ведёт.
@Test(arguments: places.indices) func signsPointWhereTheRouteGoes(place: Int) throws {
    let (n, l) = try route(place); let run = Run(network: n, seed: 1, start: l.start, loop: l)
    #expect(run.turns.count > 2)
    for tour in l.tours(forward: true) + l.tours(forward: false) {
        for t in run.turns {
            // Там, где круг проходит через поворот в его сторону, после него бежим по стрелке.
            for s in stride(from: 15.0, to: Loop.measure(tour) - 15, by: 2) where simd_distance(Run.point(tour, at: s), t.position) < 1 {
                let a = Run.point(tour, at: s) - Run.point(tour, at: s - 12), b = Run.point(tour, at: s + 12) - Run.point(tour, at: s)
                guard cos(atan2(a.y, a.x) - t.incoming) > 0.9, cos(atan2(b.y, b.x) - t.outgoing) > 0.9, t.side != .uTurn else { continue }
                #expect((angleDiff(atan2(b.y, b.x), atan2(a.y, a.x)) > 0) == (t.side == .left))
            }
        }
    }
}
@Test func runnerWhoLeftTheRouteIsLedBack() throws {
    let (n, l) = try route(0); let run = Run(network: n, seed: 1, start: l.start, loop: l)
    #expect(run.wayBack(from: l.start) == nil)
    let far = try #require(n.playable.flatMap(\.points).first { l.nearest($0).distance > 120 }), way = try #require(run.wayBack(from: far))
    #expect(l.nearest(way.last!).distance < 1)
}
@Test func placeWithoutRoadsHasNoRoute() { #expect(Loop.make(.empty(origin: origin), near: .zero, seed: 1) == nil) }
