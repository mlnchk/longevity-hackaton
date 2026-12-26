import Foundation
import simd
import Testing
@testable import Core

/// Карта из дорог, заданных в метрах. Общие точки - перекрёстки.
func town(_ roads: [[P2]]) throws -> PathNetwork {
    let pr = Projection(origin: origin); var ids: [P2: Int] = [:]
    let e = roads.enumerated().map { i, r -> [String: Any] in
        ["type": "way", "id": i + 1, "tags": ["highway": "residential"], "nodes": r.map { p in ids[p] ?? { ids[p] = ids.count + 1; return ids.count }() }, "geometry": r.map { p in let g = pr.geo(p); return ["lat": g.lat, "lon": g.lon] }]
    }
    return try PathNetwork(json: JSONSerialization.data(withJSONObject: ["elements": e]), origin: origin)
}
/// Бежит по ломаной и записывает, на каких метрах встретились арки.
func jog(_ r: inout Run, _ line: [P2], laps: Int = 1) -> [Double] {
    var out: [Double] = []; let all = metres(line)
    for _ in 0..<laps { for s in stride(from: 0, through: all, by: 1) { if !r.move(to: Run.point(line, at: s), dt: 0.4).isEmpty { out.append(r.distance) } } }
    return out
}
let long = [P2(-1500, 0), P2(-500, 0), P2(500, 0), P2(1500, 0)]

@Test func straightRoadMeetsTheFirstArchEarlyAndThenOneEveryStep() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, home: .funk); #expect(r.gates.count == 2, "по одной в каждую сторону")
    let m = jog(&r, [.zero, P2(1400, 0)]); #expect(m.count == 5); for (k, x) in m.enumerated() { #expect(abs(x - (150 + 300 * Double(k))) < 8) }
}
@Test func everyRoadOfAForkHasItsOwnArchOfItsOwnGenre() throws {
    let fork = P2(80, 0), ends = [P2(900, 0), P2(80, 900), P2(80, -900)], n = try town([[P2(-900, 0), fork, ends[0]], [ends[1], fork, ends[2]]])
    let r = Run(network: n, seed: 1, start: .zero, home: .funk), f = try #require(r.fork(ahead: .zero, look: 0, within: 90)); #expect(f.exits.count == 4)
    let onward = f.exits.filter { abs($0.direction) < 2 }; #expect(Set(onward.map(\.genre)).count == 3); #expect(onward.allSatisfy { abs($0.distance - 70) < 8 })
    // Куда ни сверни, встретишь обещанное.
    for (e, end) in onward.map({ e in (e, ends.min { abs(angleDiff(atan2($0.y, $0.x - 80), e.direction)) < abs(angleDiff(atan2($1.y, $1.x - 80), e.direction)) }!) }) {
        var x = r; let m = jog(&x, [.zero, fork, fork + simd_normalize(end - fork) * 200]); #expect(m.count == 1); #expect(x.passed.first?.gate.genre == e.genre); #expect(abs((m.first ?? 0) - 80 - e.distance) < 5)
    }
}
@Test func turningBackStillLeadsToAnArch() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, home: .funk)
    // Арка на 150 м, потом ещё 200 м вперёд и обратно мимо того же места.
    let m = jog(&r, [.zero, P2(350, 0), P2(-600, 0)]); #expect(m.count >= 3); #expect(zip(m.dropFirst(), m).allSatisfy { $0 - $1 <= 450 })
}
@Test(arguments: [40.0, 100, 140]) func runningRoundTheBlockIsNotEmpty(side: Double) throws {
    let c = [P2(0, 0), P2(side, 0), P2(side, side), P2(0, side), P2(0, 0)]; var r = Run(network: try town([c]), seed: 1, start: .zero, home: .funk)
    let m = jog(&r, c, laps: Int(3000 / (side * 4))), g = zip(m.dropFirst(), m).map { $0 - $1 }; print("круг \(Int(side * 4)) м: арки через", g.map { Int($0) })
    #expect(m.first! < 300); #expect(g.count >= 6); #expect(g.allSatisfy { (250...450).contains($0) })
}
@Test func archStaysPutWhileTheRunnerIsOnTheWayToIt() throws {
    let whole = try block(), part = try PathNetwork(json: clip(230), origin: oldCity); var me = Runner(whole, through: [P2(-150, -150), P2(150, -100), P2(160, 150)]), r = Run(network: part, seed: 1, start: me.position, home: .garageRock)
    while !(r.ahead?.closing == true && r.ahead!.distance < 100) { me.advance(1); _ = r.move(to: me.position, dt: 0.4) }
    let goal = r.ahead!.gate; r.adopt(whole); #expect(r.ahead?.gate.id == goal.id); #expect(r.gates[goal.id]?.position == goal.position)
    #expect(r.gates.count > 1); #expect(shown(r).isSubset(of: GenreSet(around: .garageRock).list))
}
@Test func distanceToTheArchCountsDownOnlyWhenRunningToIt() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, home: .funk); _ = jog(&r, [.zero, P2(60, 0)])
    let a = try #require(r.ahead); #expect(a.closing); #expect(a.gate.position.x > 0); #expect(abs(a.distance - 90) < 6)
    for _ in 0..<20 { _ = r.move(to: P2(60, 0), dt: 0.5) }; #expect(r.ahead?.closing == false, "остановился")
    _ = jog(&r, [P2(60, 0), P2(30, 0)]); #expect(r.ahead?.gate.id != a.gate.id, "развернулся: впереди теперь другая")
}
@Test func withoutRoadsOneArchWaitsAheadAndTurnsWithTheRunner() {
    var r = Run(network: .empty(origin: origin), seed: 1, start: .zero, home: .funk); let m = jog(&r, [.zero, P2(400, 0), P2(400, 700), P2(-300, 700)]); print("без дорог: арки на", m.map { Int($0) })
    #expect(r.gates.count == 1); #expect(m.count >= 5); #expect(zip(m.dropFirst(), m).allSatisfy { $0 - $1 <= 450 }); #expect(m[0] < 170)
}
@Test func roadsArrivingMidRunTakeOverFromTheOpenField() throws {
    var me = Runner(try park(), through: routes["Ang Kaew"]!), r = Run(network: .empty(origin: origin), seed: 1, start: me.position, home: .funk), m: [Double] = []
    while r.distance < 1500 { me.advance(1); if !r.move(to: me.position, dt: 0.4).isEmpty { m.append(r.distance) }; if r.layout > 0, r.distance > 60, r.lanes.isEmpty { r.adopt(try park()) } }
    #expect(r.gates.count > 1); #expect(m[0] < 300); #expect(zip(m.dropFirst(), m).allSatisfy { $0 - $1 <= 450 })
}
@Test func oneGenreStillGivesAnArchEveryStep() throws {
    let g = gaps(try park(), from: P2(45, -60), seed: 3, metres: 3000, straight: 0.6, edge: 850, genres: set(.industrialRock)); #expect(g.gaps.count >= 6); #expect(g.gaps.allSatisfy { $0 <= 450 })
}
@Test func newStepFromTheMenuWorksAtOnce() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, home: .funk); r.space(60); #expect(r.gates.values.allSatisfy { abs(abs($0.position.x) - 30) < 8 })
    let m = jog(&r, [.zero, P2(600, 0)]); #expect((9...11).contains(m.count))
}
/// Настоящий кампус, бегун сворачивает где попало.
@Test(arguments: [0.0, 0.6]) func wanderingRunnerNeverWaitsLongerThanAStepAndAHalf(straight: Double) throws {
    let n = try park(); var all: [Double] = [], first: [Double] = []
    for s: UInt64 in 0..<6 { let g = gaps(n, from: P2(Double(s) * 40 - 100, 0), seed: s, metres: 3000, straight: straight, edge: 850); all += g.gaps; first.append(g.first) }
    print("кампус, прямо \(Int(straight * 100))%: между арками в среднем \(Int(all.reduce(0, +) / Double(all.count))) м, самый долгий \(Int(all.max()!)) м, первая не позже \(Int(first.max()!)) м")
    #expect(all.max()! <= 450); #expect(first.max()! <= 300)
}
@Test func exitWhoseNextTurnDecidesTheGenrePromisesNone() throws {
    // Направо дорога через 40 м делится на две одинаковые, прямо и налево - одна.
    let a = P2(80, 0), b = P2(80, -40), n = try town([[P2(-900, 0), a, P2(900, 0)], [a, P2(80, 900)], [a, b], [P2(-820, -40), b, P2(980, -40)]])
    let f = try #require(Run(network: n, seed: 1, start: .zero, home: .funk).fork(ahead: .zero, look: 0, within: 90))
    func exit(_ d: Double) -> Fork.Exit? { f.exits.first { abs(angleDiff($0.direction, d)) < 0.3 } }
    #expect(exit(-.pi / 2)?.mixed == true); #expect(exit(.pi / 2)?.mixed == false); #expect(exit(0)?.mixed == false)
}
/// Случайный бег. На каждой развилке впереди копия бегуна сворачивает на каждый выход, где указатель называет жанр, и обычным бегом добегает до первой арки.
@Test(arguments: ["старый город", "кампус"]) func signOnAForkComesTrue(name: String) throws {
    let city = name != "кампус", x = try signs(city ? block() : park(), from: city ? P2(-150, -150) : P2(45, -60), seeds: 0..<4, metres: 2000, edge: city ? 350 : 850)
    print("указатели, \(name): верно \(x.right), неверно \(x.wrong), без жанра \(x.silent), развилок с выбором \(x.choice) из \(x.forks)")
    #expect(x.right > 40); #expect(Double(x.wrong) <= Double(x.right + x.wrong) * 0.05); #expect(x.silent < x.right)
}
