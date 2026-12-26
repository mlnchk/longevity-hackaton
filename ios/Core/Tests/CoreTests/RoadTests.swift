import Foundation
import simd
import Testing
@testable import Core

/// Сворачивает на дорогу развилки и идёт прямо, пока она не кончится или не наберётся `far` метров.
func turn(onto e: Fork.Exit, of f: Fork, _ n: PathNetwork, far: Double) -> [P2] {
    guard let w = n.playable.first(where: { $0.id == e.way }), let k = w.nodes.firstIndex(of: f.id) else { return [] }
    let next = [k + 1, k - 1].filter { w.points.indices.contains($0) }.min { a, b in func off(_ i: Int) -> Double { let d = w.points[i] - f.position; return abs(angleDiff(atan2(d.y, d.x), e.direction)) }; return off(a) < off(b) }!
    var line = [f.position], way = w, at = next, step = next - k, left = far
    while left > 0 {
        let p = way.points[at], d = simd_distance(line.last!, p); line.append(p); left -= d
        if way.points.indices.contains(at + step) { at += step; continue }
        // Дорога кончилась: дальше туда, где прямее всего.
        let u = simd_normalize(p - line[line.count - 2] + P2(1e-9, 0)), node = way.nodes[at]; var best: (w: Way, at: Int, step: Int, k: Double)?
        for o in n.playable where o.id != way.id { for i in o.nodes.indices where o.nodes[i] == node { for s in [1, -1] where o.points.indices.contains(i + s) {
            let c = simd_dot(simd_normalize(o.points[i + s] - p + P2(1e-9, 0)), u); if c > (best?.k ?? 0.2) { best = (o, i + s, s, c) }
        } } }
        guard let b = best else { break }; way = b.w; at = b.at; step = b.step
    }
    return line
}
func metres(_ l: [P2]) -> Double { zip(l, l.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }
/// Первая арка на этом пути.
func meet(_ line: [P2], in run: Run) -> (gate: Gate, at: Double)? {
    var r = run; let all = metres(line)
    for s in stride(from: 0, through: all, by: 1) { if let g = r.move(to: Run.point(line, at: s), dt: 0.5).first(where: { !$0.isRare }) { return (g, s) } }
    return nil
}
let places: [String] = ["старый город", "кампус", "у переулка"]
func place(_ name: String) throws -> (PathNetwork, P2) { switch name { case "старый город": (try block(), .zero); case "кампус": (try park(), P2(45, -60)); default: (try block(), P2(-150, -150)) } }

@Test(arguments: places, [45.0, 20]) func everyTurnAtEveryCrossingLeadsToAnArch(name: String, spacing: Double) throws {
    let (n, start) = try place(name), run = Run(network: n, seed: 1, start: start, home: .hyperpop, spacing: spacing)
    var far: [Double] = [], none = 0, all = 0
    for f in run.forks where simd_distance(f.position, start) < 250 && simd_length(f.position) < 330 { for e in f.exits {
        let line = turn(onto: e, of: f, n, far: spacing * 2.5), l = metres(line)
        // Тупик короче двадцати метров - это вход во двор, а не дорога.
        guard l > max(20, spacing) else { continue }
        all += 1; if let g = meet(line, in: run) { far.append(g.at) } else { none += 1 }
    } }
    far.sort(); print("\(name), шаг \(Int(spacing)): поворотов \(all), без арки \(none), до арки медиана \(Int(far[far.count / 2])) м, 95% \(Int(far[far.count * 95 / 100])) м")
    #expect(all > 40); #expect(Double(none) <= Double(all) * 0.02); #expect(far[far.count * 95 / 100] < spacing * 1.6)
}
@Test(arguments: places, Genre.allCases) func turningAtACrossingCanChangeTheGenre(name: String, home: Genre) throws {
    let (n, start) = try place(name), run = Run(network: n, seed: 1, start: start, home: home); var mixed = 0, all = 0, kept = 0, promised = 0
    for f in run.forks where simd_distance(f.position, start) < 250 && simd_length(f.position) < 330 {
        all += 1; if Set(f.exits.map(\.genre)).count > 1 { mixed += 1 }
        for e in f.exits { let line = turn(onto: e, of: f, n, far: 70); if metres(line) > 45, let g = meet(line, in: run) { promised += 1; if g.gate.genre == e.genre { kept += 1 } } }
    }
    print("\(name), \(home): развилок \(all), с разными жанрами \(mixed); обещаний \(promised), сдержано \(kept)")
    #expect(all > 15); #expect(Double(mixed) > Double(all) * 0.85); #expect(Double(kept) > Double(promised) * 0.85)
    #expect(Set(run.lanes.map(\.genre)).count == 3); #expect(run.genre == home)
    #expect(run.near(start, radius: 60).contains { $0.genre == home }, "улица старта играет выбранный жанр")
}
@Test func pickingAGenreRepaintsTheRoadUnderfootAndKeepsNeighboursApart() throws {
    let n = try block(); var run = Run(network: n, seed: 1, start: .zero, home: .funk)
    _ = run.move(to: .zero, dt: 0.5); let forks = run.forks.map { Set($0.exits.map(\.genre)).count }, spots = Set(run.gates.values.map { [$0.position.x, $0.position.y] })
    for g in Genre.allCases + [.funk] {
        run.choose(g); #expect(run.genre == g)
        #expect(run.near(.zero, radius: 60).contains { $0.genre == g }); #expect(Set(run.lanes.map(\.genre)).count == 3)
        #expect(run.forks.map { Set($0.exits.map(\.genre)).count } == forks, "разные улицы остались разными")
        #expect(Set(run.gates.values.map { [$0.position.x, $0.position.y] }) == spots, "арки не сдвинулись"); #expect(run.gates.allSatisfy { $0.key == $0.value.id })
    }
}
/// Тот же квартал, но загружены только дороги ближе `radius` метров от центра.
func clip(_ radius: Double) throws -> Data {
    let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "chiangmai-old-city.json"), pr = Projection(origin: oldCity)
    var all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: u)) as? [String: Any])
    all["elements"] = (all["elements"] as! [[String: Any]]).filter { e in (e["geometry"] as? [[String: Double]] ?? []).contains { simd_length(pr.meters(GeoPoint(lat: $0["lat"]!, lon: $0["lon"]!))) < radius } }
    return try JSONSerialization.data(withJSONObject: all)
}
@Test func streetsKeepTheirColourWhenMoreOfTheMapArrives() throws {
    let whole = try block(), part = try PathNetwork(json: clip(150), origin: oldCity)
    var run = Run(network: part, seed: 1, start: .zero, home: .garageRock); let near = run.near(.zero, radius: 60), before = zip(part.playable, run.lanes).map { ($0.id, $1.genre) }
    run.adopt(whole); let after = Dictionary(zip(whole.playable, run.lanes).map { ($0.id, $1.genre) }, uniquingKeysWith: { a, _ in a })
    print("дорог сначала \(before.count), потом \(after.count)"); #expect(before.count > 10); #expect(after.count > before.count * 2)
    #expect(before.allSatisfy { after[$0.0] == $0.1 }); #expect(near.allSatisfy { run.gates[$0.id] != nil }, "арки перед глазами не сдвинулись")
}
@Test func archesKeepComingAsTheRunnerGoesFar() throws {
    let n = try park(); var me = Runner(n, through: routes["Ang Kaew"]!), run = Run(network: n, seed: 1, start: me.position, home: .orchestral), marks: [Double] = []
    while me.at < me.length { me.advance(beginnerPace * step); for g in run.move(to: me.position, dt: step) where !g.isRare { marks.append(run.distance) } }
    let gaps = zip(marks.dropFirst(), marks).map { $0 - $1 }.sorted()
    print("круг \(Int(me.length)) м, арок \(marks.count), между ними медиана \(Int(gaps[gaps.count / 2])) м, 90% \(Int(gaps[gaps.count * 9 / 10])) м, максимум \(Int(gaps.last!)) м")
    #expect((30...60).contains(gaps[gaps.count / 2])); #expect(gaps[gaps.count * 9 / 10] < 85)
}
@Test func slidingTheSpacingMovesTheArchesAtOnce() throws {
    let n = try block(), door = try #require(n.snap(.zero, within: 60)).point; var me = Runner(n, through: [door, P2(150, 150)]), run = Run(network: n, seed: 1, start: door, home: .funk), count: [Double: Int] = [:]
    let clock = ContinuousClock()
    for s in [5.0, 80, 45] {
        let t = clock.measure { run.space(s) }, was = run.passed.count; for _ in 0..<Int(50 / 0.5) { me.advance(0.5); _ = run.move(to: me.position, dt: 0.25) }
        count[s] = run.passed.count - was; print("шаг \(Int(s)) м: за 50 м арок \(count[s]!), раскладка \(t)")
        #expect(t < .milliseconds(400))
    }
    #expect(count[5]! >= 6); #expect(count[80]! <= 2)
}
@Test("Знакомство кончилось раньше, чем загрузилась карта: улица, где бегун сейчас, получает выбранный жанр")
func roadUnderfootGetsThePickedGenreWhenTheMapArrivesMidRun() throws {
    let n = try block(); var run = Run(network: .empty(origin: oldCity), seed: 1, start: P2(-150, -150), home: .orchestral)
    for k in 0...150 { _ = run.move(to: P2(-150, -150) + P2(1, 1) * Double(k), dt: 0.6) }
    run.adopt(n); #expect(run.near(.zero, radius: 60).contains { $0.genre == .orchestral })
}
