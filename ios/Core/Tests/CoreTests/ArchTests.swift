import Foundation
import simd
import Testing
@testable import Core

/// Карта из дорог, заданных в метрах. Общие точки - перекрёстки.
func town(_ roads: [[P2]], _ kinds: [String] = []) throws -> PathNetwork {
    let pr = Projection(origin: origin); var ids: [P2: Int] = [:]
    let e = roads.enumerated().map { i, r -> [String: Any] in
        ["type": "way", "id": i + 1, "tags": ["highway": i < kinds.count ? kinds[i] : "residential"], "nodes": r.map { p in ids[p] ?? { ids[p] = ids.count + 1; return ids.count }() }, "geometry": r.map { p in let g = pr.geo(p); return ["lat": g.lat, "lon": g.lon] }]
    }
    return try PathNetwork(json: JSONSerialization.data(withJSONObject: ["elements": e]), origin: origin)
}
/// Бежит по ломаной и записывает, на каких метрах встретились арки.
func jog(_ r: inout Run, _ line: [P2], laps: Int = 1) -> [Double] {
    var out: [Double] = []; let all = metres(line)
    for _ in 0..<laps { for s in stride(from: 0, through: all, by: 1) { if r.move(to: Run.point(line, at: s), dt: 0.4).contains(where: { !$0.solo }) { out.append(r.distance) } } }
    return out
}
let long = [P2(-1500, 0), P2(-500, 0), P2(500, 0), P2(1500, 0)]

/// Добегает до следующей арки, не дальше `limit` метров.
func reach(_ r: inout Run, _ line: [P2], limit: Double = 1500) -> (gate: Gate, at: P2)? {
    for s in stride(from: 0, through: min(limit, metres(line)), by: 1) { let p = Run.point(line, at: s); if let g = r.move(to: p, dt: 0.4).first(where: { !$0.solo }) { return (g, p) } }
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
    var r = Run(network: try town([[P2(-100, 0), P2(600, 0), P2(1500, 0)], [P2(600, 0), P2(600, 14), P2(-100, 14)]], ["footway", "footway"]), seed: 1, start: .zero, genres: trio), met = 0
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
    while r.distance < 5000 {
        me.advance(1); _ = r.move(to: me.position, dt: 0.4); if !wide, r.distance > 1000 { wide = true; let n = r.lanes.count; r.adopt(whole); #expect(r.lanes.count > n, "новые дороги появились"); me = Wanderer(whole, near: me.position, seed: 5, edge: 340, straight: 0.8) }
        for g in r.rim { #expect(arches[g.id] ?? g.position == g.position); #expect(beyond[g.id] ?? g.genre == g.genre); arches[g.id] = g.position; beyond[g.id] = g.genre }
        for l in r.lanes { if let g = l.genre { #expect(colour[l.zone] ?? g == g); colour[l.zone] = g }; if l.open { open.insert(l.zone) } }
        #expect(open.isSubset(of: r.lanes.filter(\.open).map(\.zone)), "открытое не закрывается")
    }
    #expect(r.passed.count > 3)
}
@Test func fogOpensTheNeighboursOfTheZoneTheRunnerEnters() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, genres: trio); func open() -> Set<Int> { Set(r.lanes.filter(\.open).map(\.zone)) }
    let before = open(); #expect(before.isSuperset(of: r.rim.map(\.leadsTo) + [r.zone!])); #expect(r.lanes.allSatisfy { l in l.open || l.points.allSatisfy { simd_length($0) >= 600 } }, "в 600 м всё цветное"); #expect(r.lanes.contains { !$0.open }); #expect(r.lanes.allSatisfy { $0.open || $0.genre == nil }); #expect(r.opened == nil)
    let one = try #require(reach(&r, [.zero, P2(1400, 0)])), a = try #require(reach(&r, [one.at, P2(1400, 0)])); #expect(open().count > before.count); #expect(open().isSuperset(of: before)); #expect(open().isSuperset(of: r.rim.map(\.leadsTo))); #expect(r.opened?.from == a.gate.position)
}
@Test func surpriseShowsItsGenreOnlyAfterTheRunnerIsInside() throws {
    let n = try park(); var found = 0
    for seed: UInt64 in 0..<8 {
        var me = Wanderer(n, near: P2(-20, 0), seed: seed, edge: 850, straight: 0.5), r = Run(network: n, seed: seed, start: me.position, genres: trio)
        while r.distance < 3000 {
            me.advance(1); let old = r; #expect(r.rim.filter(\.surprise).map(\.leadsTo).count <= r.rim.count); #expect(Set(r.rim.filter(\.surprise).map(\.leadsTo)).count <= 1)
            guard let g = r.move(to: me.position, dt: 0.4).first, !g.solo, g.surprise else { continue }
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
/// Свернул на выход и бежишь прямо: первая встреченная арка - та, что назвал указатель, или до названной ещё один поворот.
@Test func everyForkExitTellsTheArchTheRunnerMeetsThere() throws {
    let n = try block(), r = Run(network: n, seed: 1, start: .zero, genres: trio); var right = 0, met = 0
    for f in r.forks { for e in f.exits where e.distance < 150 {
        guard let m = meet(turn(onto: e, of: f, n, far: e.distance + 40), in: r) else { continue }
        met += 1; if m.gate.genre == e.genre, abs(m.at - e.distance) < 25 { right += 1 }
    } }
    print("выходы развилок: прямо за поворотом названная арка у \(right) из \(met)"); #expect(met > 5); #expect(right * 10 >= met * 9)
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
@Test func soloArchInsideAZoneKeepsTheGenreAndWorksBothWays() throws {
    var r = Run(network: try town([[P2(-900, 0), P2(0, 0), P2(900, 0)], [P2(0, 0), P2(0, 400)]]), seed: 1, start: .zero, genres: trio), solo: Gate?
    for x in 0..<900 { let home = r.genre, z = r.zone; if let g = r.move(to: P2(Double(x), 0), dt: 0.4).first(where: \.solo) { solo = g; #expect(g.genre == home); #expect(r.genre == home); #expect(r.zone == z); break } }
    let g = try #require(solo), n = r.passed.count, x = g.position.x; #expect(r.solos.count == 1); #expect(r.passed.allSatisfy { !$0.gate.solo })
    // Отбежал и вернулся с другой стороны.
    var back = 0; for s in stride(from: 0.0, through: 100, by: 1) { back += r.move(to: P2(x + (s < 50 ? s : 100 - s) + 1, 0), dt: 0.4).count }; for s in 0..<10 { back += r.move(to: P2(x - Double(s), 0), dt: 0.4).filter(\.solo).count }
    #expect(back == 1); #expect(r.passed.count == n)
}
/// На пути соло почти столько же, сколько смен жанра, и ни одна пробежка на 20 минут не остаётся без них.
@Test(arguments: ["старый город", "кампус"]) func wanderingRunnerMeetsSoloArchesAboutAsOftenAsGenres(name: String) throws {
    let city = name != "кампус", n = city ? try block() : try park(), all = (0..<16).map { trip(n, from: P2(Double($0 % 4) * 40 - 60, 0), seed: UInt64($0), metres: 3300, straight: 0.65, edge: city ? 340 : 850, genres: trio) }
    let solos = all.reduce(0) { $0 + $1.solos }, changes = all.reduce(0) { $0 + $1.gaps.count + 1 }; print("\(name): соло \(solos), смен жанра \(changes), по пробежкам \(all.map(\.solos).sorted())")
    #expect(solos * 10 >= changes * 6); #expect(all.filter { $0.solos >= 3 }.count >= 14)
}
/// Пока впереди соло, музыка всё равно знает, сколько до смены жанра.
@Test func buildUpAimsAtTheNextGenreEvenWhenASoloArchIsCloser() throws {
    var r = Run(network: try town([long]), seed: 1, start: .zero, genres: trio), seen = 0
    for x in 0..<1400 { _ = r.move(to: P2(Double(x), 0), dt: 0.4); if let a = r.ahead, a.gate.solo { seen += 1; if let d = r.drop { #expect(!d.gate.solo); #expect(d.distance > a.distance - 16) } } }
    #expect(seen > 50)
}
/// Прямо по улице жанр тот же, свернул - арка сразу за углом.
@Test(arguments: [-1.0, 1]) func turnOntoAnotherStreetMeetsItsArchRightAfterTheCorner(side: Double) throws {
    let n = try town([[P2(-1500, 0), P2(100, 0), P2(1500, 0)], [P2(100, 0), P2(100, 700 * side)]]); var r = Run(network: n, seed: 1, start: .zero, genres: trio); let home = r.genre
    let a = try #require(reach(&r, [.zero, P2(100, 0), P2(100, 600 * side)])); #expect((15...35).contains(abs(a.gate.position.y))); #expect(abs(a.gate.position.x - 100) < 1); #expect(r.genre != home)
    r = Run(network: n, seed: 1, start: .zero, genres: trio); #expect(jog(&r, [.zero, P2(150, 0)]).isEmpty); #expect(r.genre == home)
}
/// Вокруг озера поворотов на другую улицу почти нет, жанр всё равно меняется весь круг, и на стыке кругов тоже.
@Test func lapAroundTheLakeKeepsChangingTheGenre() throws {
    let n = try park(); var me = Runner(n, through: routes["Ang Kaew"]!), r = Run(network: n, seed: 1, start: me.position, genres: trio), met: [Double] = [], heard = Set<Genre>()
    while me.at < me.length * 3 { me.advance(1); if r.move(to: me.position, dt: 0.4).contains(where: { !$0.solo }) { met.append(r.distance) }; heard.insert(r.genre) }
    #expect(heard.count >= 3); #expect(zip(met.dropFirst(), met).allSatisfy { $0 - $1 < 600 }); #expect(met.count >= 9)
}
@Test func noArchStandsWithinSixtyMetresOfTheStart() throws {
    for n in [try block(), try park()] { for k in 0..<12 {
        let start = try #require(n.foot(P2(Double(k % 4) * 60 - 90, Double(k / 4) * 60 - 60), within: 200)).point, w = Run(network: n, seed: UInt64(k), start: start, genres: trio).world
        #expect((w.arches.map(\.position) + w.solos.map(\.position)).allSatisfy { simd_distance($0, start) >= 55 })
    } }
}
/// Большая улица из двух полос и тротуара поперёк жилой: по ней бегут, и зоны через неё не рвутся.
@Test func bigStreetIsOneRoadAndDoesNotTearTheMap() throws {
    let y: [Double] = [0, 14, 24], big = y.map { [P2(-900, $0), P2(0, $0), P2(900, $0)] }, n = try town(big + [[P2(0, -700), P2(0, 0), P2(0, 14), P2(0, 24), P2(0, 700)]], ["primary", "primary", "footway", "residential"])
    var r = Run(network: n, seed: 1, start: P2(0, -200), genres: trio); #expect(r.lanes.allSatisfy { $0.zone >= 0 }); #expect(r.lanes.filter { abs($0.points[0].x) < 500 && $0.open }.count > 5)
    // Цвет на всех трёх линиях одинаковый, кроме нескольких метров у самой арки.
    var same = 0, all = 0; for x in stride(from: -850.0, through: 850, by: 10) { let z = y.compactMap { n.foot(P2(x, $0), course: 0, within: 2).flatMap { r.world.zone($0, n) } }; all += 1; if Set(z).count == 1 { same += 1 } }; #expect(same * 20 >= all * 19)
    // По какой линии ни беги, арки те же.
    let met = y.map { y in r = Run(network: n, seed: 1, start: P2(0, -200), genres: trio); _ = jog(&r, [P2(0, -200), P2(0, y), P2(850, y)]); return r.passed.map { $0.gate.id >> 1 } }; #expect(met[0].count > 2); #expect(Set(met).count == 1)
}
/// Настоящие улицы, бегун сворачивает где попало.
@Test(arguments: [1, 2, 3, 5]) func wanderingRunnerMeetsArchesOftenAndOfDifferentGenres(count: Int) throws {
    let n = try park(), genres = GenreSet(Array(Genre.allCases.prefix(count)))!; let all = (0..<30).map { trip(n, from: P2(Double($0 % 4) * 60 - 90, 0), seed: UInt64($0), metres: 3000, edge: 850, genres: genres) }
    let g = all.flatMap(\.gaps).sorted(), mean = g.reduce(0, +) / Double(g.count), share = all.flatMap(\.share), top = share.reduce(0, +) / Double(share.count)
    print("кампус, жанров \(count): между арками в среднем \(Int(mean)) м, 90% \(Int(g[g.count * 9 / 10])) м, самый частый жанр \(Int(top * 100))% арок, мимо арки \(all.reduce(0) { $0 + $1.quiet - $1.back }) из \(g.count)")
    let every = all.flatMap(\.every).sorted(); print("  вместе с соло: в среднем \(Int(every.reduce(0, +) / Double(every.count))) м, 99% \(Int(every[every.count * 99 / 100])) м"); #expect((120...250).contains(every.reduce(0, +) / Double(every.count))); #expect(every[every.count * 99 / 100] < 700)
    #expect((180...330).contains(mean)); #expect(g[g.count * 9 / 10] < 700); #expect(all.reduce(0) { $0 + $1.quiet - $1.back } * 50 < g.count); #expect(count < 3 || top < 0.62)
}
