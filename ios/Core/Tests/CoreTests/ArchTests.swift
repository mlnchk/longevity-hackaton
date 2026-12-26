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

/// Добегает до следующей арки, не дальше `limit` метров.
func reach(_ r: inout Run, _ line: [P2], limit: Double = 1500) -> (gate: Gate, at: P2)? {
    for s in stride(from: 0, through: min(limit, metres(line)), by: 1) { let p = Run.point(line, at: s); if let g = r.move(to: p, dt: 0.4).first { return (g, p) } }
    return nil
}
let trio = set(.funk, .hyperpop, .orchestral)

@Test func runnerReturnsThroughTheArchAndHearsTheFormerGenre() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, genres: trio); let home = r.genre
    let a = try #require(reach(&r, [.zero, P2(1400, 0)])); #expect(a.gate.genre != home); #expect(r.genre == a.gate.genre)
    let x = a.gate.position.x; #expect(reach(&r, [a.at, P2(x + 60, 0)]) == nil)
    let b = try #require(reach(&r, [P2(x + 60, 0), .zero])); #expect(b.gate.position == a.gate.position); #expect(b.gate.genre == home); #expect(r.genre == home)
}
@Test func archJustPassedStaysSilentUntilTheRunnerLeaves() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, genres: trio); let home = r.genre
    let a = try #require(reach(&r, [.zero, P2(1400, 0)])), x = a.gate.position.x, near = [a.at, P2(x + 20, 0), P2(x - 15, 0), P2(x + 20, 0)]
    #expect(jog(&r, near).isEmpty, "топчется у арки"); #expect(r.genre == a.gate.genre)
    #expect(jog(&r, [P2(x + 20, 0), P2(x - 38, 0)]).isEmpty); for _ in 0..<6 { #expect(r.move(to: P2(x - 38, 0), dt: 1).isEmpty) }; #expect(r.genre == home, "ушёл обратно: прежний жанр без дропа")
    #expect(jog(&r, [P2(x - 38, 0), P2(x - 60, 0), P2(x + 10, 0)]).count == 1, "отошёл и вернулся")
}
@Test func jumpingPastTheArchChangesTheGenreQuietlyAfterFiveSeconds() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, genres: trio); let home = r.genre; _ = jog(&r, [.zero, P2(40, 0)])
    let g = try #require(r.ahead?.gate), x = g.position.x + 30
    for k in 0..<4 { #expect(r.move(to: P2(x + Double(k) * 2.5, 0), dt: 1).isEmpty) }; #expect(r.genre == home, "ещё не ясно, где он")
    for k in 4..<8 { #expect(r.move(to: P2(x + Double(k) * 2.5, 0), dt: 1).isEmpty) }; #expect(r.genre == g.genre); #expect(r.passed.isEmpty)
}
@Test func archOnTheRoadNextToMineDoesNotCount() throws {
    // Дорожка в 14 м от моей сходится с ней только в одном конце, и границы зон на них в разных местах.
    var r = Run(network: try town([[P2(-100, 0), P2(600, 0), P2(1500, 0)], [P2(600, 0), P2(600, 14), P2(-100, 14)]]), seed: 1, start: .zero, genres: trio), met = 0
    let line = [.zero, P2(600, 0), P2(600, 14), P2(-90, 14)]
    for s in stride(from: 0, through: metres(line), by: 1) { let p = Run.point(line, at: s); for g in r.move(to: p, dt: 0.4) { met += 1; #expect(simd_distance(g.position, p) < 5) } }
    #expect(met >= 3)
}
/// Настоящий круг: дорожки в 4 м друг от друга, арки у поворотов.
@Test(arguments: ["старый город", "кампус"]) func everyLapOnRealStreetsGoesThroughTheSameArches(name: String) throws {
    let city = name != "кампус", n = try city ? block() : park(); var me = Runner(n, through: city ? [P2(-150, -150), P2(150, -100), P2(160, 150), P2(-120, 170), P2(-150, -150)] : routes["Ang Kaew"]!), r = Run(network: n, seed: 1, start: me.position, genres: trio), laps: [[Int]] = []
    for _ in 0..<4 { var met: [Int] = []; while me.at < Double(laps.count + 1) * me.length { me.advance(1); let was = r.zone; let g = r.move(to: me.position, dt: 0.4); met += g.map(\.id); #expect(r.zone == was || !g.isEmpty, "жанр сменился без арки") }; laps.append(met) }
    #expect(laps[1].count > 4); #expect(laps[2] == laps[1]); #expect(laps[3] == laps[1])
}
/// Дороги догружаются посреди пробежки, а всё, что бегун уже видел, стоит на месте и в тех же цветах.
@Test func nothingTheRunnerHasSeenEverChanges() throws {
    let whole = try block(); var me = Wanderer(try PathNetwork(json: clip(230), origin: oldCity), near: P2(-20, 0), seed: 3, edge: 180, straight: 0.5), r = Run(network: me.net, seed: 3, start: me.position, genres: trio)
    var arches: [Int: P2] = [:], beyond: [Int: Genre] = [:], colour: [Int: Genre] = [:], open = Set<Int>(), wide = false
    while r.distance < 3000 {
        me.advance(1); _ = r.move(to: me.position, dt: 0.4); if !wide, r.distance > 1000 { wide = true; let n = r.lanes.count; r.adopt(whole); #expect(r.lanes.count > n, "новые дороги появились") }
        for g in r.rim { #expect(arches[g.id] ?? g.position == g.position); #expect(beyond[g.id] ?? g.genre == g.genre); arches[g.id] = g.position; beyond[g.id] = g.genre }
        for l in r.lanes { if let g = l.genre { #expect(colour[l.zone] ?? g == g); colour[l.zone] = g }; if l.open { open.insert(l.zone) } }
        #expect(open.isSubset(of: r.lanes.filter(\.open).map(\.zone)), "открытое не закрывается")
    }
    #expect(r.passed.count > 5)
}
@Test func fogOpensTheNeighboursOfTheZoneTheRunnerEnters() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, genres: trio); func open() -> Set<Int> { Set(r.lanes.filter(\.open).map(\.zone)) }
    let before = open(); #expect(before == Set(r.rim.map(\.leadsTo) + [r.zone!])); #expect(r.lanes.contains { !$0.open }); #expect(r.lanes.allSatisfy { $0.open || $0.genre == nil }); #expect(r.opened == nil)
    let a = try #require(reach(&r, [.zero, P2(1400, 0)])); #expect(open().count == before.count + 1); #expect(open().isSuperset(of: r.rim.map(\.leadsTo))); #expect(r.opened?.from == a.gate.position)
}
@Test func surpriseShowsItsGenreOnlyAfterTheRunnerIsInside() throws {
    let n = try park(); var found = 0
    for seed: UInt64 in 0..<4 {
        var me = Wanderer(n, near: P2(-20, 0), seed: seed, edge: 850, straight: 0.5), r = Run(network: n, seed: seed, start: me.position, genres: trio)
        while r.distance < 3000 {
            me.advance(1); let old = r; #expect(r.rim.filter(\.surprise).map(\.leadsTo).count <= r.rim.count); #expect(Set(r.rim.filter(\.surprise).map(\.leadsTo)).count <= 1)
            guard let g = r.move(to: me.position, dt: 0.4).first, g.surprise else { continue }
            found += 1; #expect(old.lanes.allSatisfy { $0.zone != g.leadsTo || $0.genre == nil }); #expect(g.genre != old.genre); #expect(!trio.contains(g.genre), "жанр, который не выбирали")
            #expect(r.genre == g.genre); #expect(r.lanes.contains { $0.zone == g.leadsTo && $0.genre == g.genre })
        }
    }
    #expect(found > 2)
}
@Test func standingWithTheBackToTheNearestArchTheNextOneIsInFront() throws {
    let n = try town([long]); var r = Run(network: n, seed: 1, start: .zero, genres: trio)
    let near = try #require(r.rim.min { abs($0.position.x - 30) < abs($1.position.x - 30) }), p = P2(near.position.x > 0 ? 30 : -30, 0), front = near.position.x > 0 ? Double.pi : 0
    _ = r.move(to: p, dt: 0.4); #expect(r.ahead?.gate.id == near.id, "направления нет: ближайшая")
    r = Run(network: n, seed: 1, start: p, genres: trio); _ = r.move(to: p, dt: 0.4, facing: front)
    let a = try #require(r.ahead); #expect(cos(front) * (a.gate.position.x - p.x) > 0); #expect(!a.closing)
    // Тупик: перед глазами арок нет, поэтому ведём к той, что сзади.
    let deadEnd = try town([[P2(-900, 0), P2(60, 0)]]); r = Run(network: deadEnd, seed: 1, start: .zero, genres: trio); _ = r.move(to: .zero, dt: 0.4, facing: 0); #expect(r.ahead != nil)
}
@Test func arrowPointsLeftBeforeTheTurnAndStraightAfterIt() throws {
    var r = Run(network: try town([[P2(-900, 0), P2(80, 0), P2(80, 900)]]), seed: 1, start: .zero, genres: trio)
    func arrow(_ look: Double) -> Double { angleDiff(atan2(r.toward!.y - r.trail.last!.y, r.toward!.x - r.trail.last!.x), look) }
    _ = jog(&r, [.zero, P2(40, 0)]); #expect(abs(arrow(0)) < 0.1, "до поворота далеко")
    _ = jog(&r, [P2(40, 0), P2(74, 0)]); #expect(r.ahead!.gate.position.y > 20); #expect((0.8...1.6).contains(arrow(0)))
    _ = jog(&r, [P2(74, 0), P2(80, 0), P2(80, 20)]); #expect(abs(arrow(.pi / 2)) < 0.15)
}
@Test func distanceToTheArchCountsDownOnlyWhenRunningToIt() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, genres: trio); _ = jog(&r, [.zero, P2(60, 0)])
    let a = try #require(r.ahead); #expect(a.closing); #expect(a.gate.position.x > 0); #expect(abs(a.distance - (a.gate.position.x - 60)) < 6)
    for _ in 0..<20 { _ = r.move(to: P2(60, 0), dt: 0.5) }; #expect(r.ahead?.closing == false, "остановился")
    _ = jog(&r, [P2(60, 0), P2(30, 0)]); #expect(r.ahead?.gate.id != a.gate.id, "развернулся: впереди теперь другая")
}
@Test(arguments: [set(.funk), set(.funk, .hyperpop), trio, GenreSet(Genre.allCases)!]) func everyLapOfAStadiumHasArchesAndGenres(genres: GenreSet) throws {
    func half(_ x: Double, _ a: Double) -> [P2] { (0...10).map { let t = a + Double($0) / 10 * .pi; return P2(x + 36.5 * cos(t), 36.5 * sin(t)) } }
    var c = half(42, -.pi / 2) + half(-42, .pi / 2); c.append(c[0]); var r = Run(network: try town([c]), seed: 1, start: c[0], genres: genres); let want = genres.list.count > 2 ? 3 : 2
    for lap in 0..<5 {
        var heard = Set([r.genre]), n = 0; for s in stride(from: 0, to: metres(c), by: 1) { n += r.move(to: Run.point(c, at: s), dt: 0.4).count; heard.insert(r.genre) }
        #expect(n >= (lap == 0 ? want - 1 : want)); #expect(heard.count >= min(want, genres.list.count))
    }
}
@Test func everyForkExitTellsTheArchTheRunnerMeetsThere() throws {
    let n = try block(), r = Run(network: n, seed: 1, start: .zero, genres: trio); var right = 0, all = 0
    for f in r.forks { for e in f.exits where e.distance < 200 {
        let line = turn(onto: e, of: f, n, far: e.distance + 15); guard metres(line) > e.distance else { continue }
        all += 1; if let m = meet(line, in: r), m.gate.genre == e.genre, abs(m.at - e.distance) < 12 { right += 1 }
    } }
    print("выходы развилок: прямо за поворотом названная арка у \(right) из \(all)"); #expect(all > 5); #expect(right * 10 >= all * 9)
}
@Test func withoutRoadsOneArchWaitsAheadAndTurnsWithTheRunner() {
    var r = Run(network: .empty(origin: origin), seed: 1, start: .zero, genres: trio); let m = jog(&r, [.zero, P2(400, 0), P2(400, 700), P2(-300, 700)])
    #expect(r.gates.count == 1); #expect(m.count >= 5); #expect(zip(m.dropFirst(), m).allSatisfy { $0 - $1 <= 450 }); #expect(m[0] < 170)
}
@Test func roadsArrivingMidRunTakeOverFromTheOpenField() throws {
    let more = try park()
    var me = Runner(try park(), through: routes["Ang Kaew"]!), r = Run(network: .empty(origin: origin), seed: 1, start: me.position, genres: trio), onRoad = 0
    while r.distance < 1500 { me.advance(1); onRoad += r.move(to: me.position, dt: 0.4).filter { $0.leadsTo >= 0 }.count; if r.distance > 60, r.lanes.isEmpty { r.adopt(more) } }
    #expect(r.zone != nil); #expect(onRoad > 2)
}
/// Настоящие улицы, бегун сворачивает где попало.
@Test(arguments: [1, 2, 3, 5]) func wanderingRunnerMeetsArchesOftenAndOfDifferentGenres(count: Int) throws {
    let n = try park(), genres = GenreSet(Array(Genre.allCases.prefix(count)))!; let all = (0..<30).map { trip(n, from: P2(Double($0 % 4) * 60 - 90, 0), seed: UInt64($0), metres: 3000, edge: 850, genres: genres) }
    let g = all.flatMap(\.gaps).sorted(), mean = g.reduce(0, +) / Double(g.count), share = all.flatMap(\.share), top = share.reduce(0, +) / Double(share.count)
    print("кампус, жанров \(count): между арками в среднем \(Int(mean)) м, 90% \(Int(g[g.count * 9 / 10])) м, самый частый жанр \(Int(top * 100))% арок, мимо арки \(all.reduce(0) { $0 + $1.quiet - $1.back }) из \(g.count)")
    #expect((180...330).contains(mean)); #expect(g[g.count * 9 / 10] < 520); #expect(all.reduce(0) { $0 + $1.quiet - $1.back } * 50 < g.count); #expect(count < 3 || top < 0.62)
}
