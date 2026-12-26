import Foundation
import simd
import Testing
@testable import Core

/// Бегун по заданному маршруту: опорные точки соединяются по дорожкам, в конце начинается новый круг.
struct Runner {
    let line: [P2], length: Double
    private(set) var position: P2, at = 0.0
    init(_ n: PathNetwork, through w: [P2]) {
        line = zip(w, w.dropFirst()).flatMap { n.reach(from: $0).route(to: $1) }
        length = zip(line, line.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }; position = line[0]
    }
    /// Маршрут до точки и ещё 10 м дальше: ворота нужно пробежать насквозь.
    init(_ n: PathNetwork, past p: P2, from a: P2) {
        var l = n.reach(from: a).route(to: p); let d = l.last! - (l.last { simd_distance($0, p) > 1 } ?? a); l.append(p + simd_normalize(d) * 10)
        line = l; length = zip(l, l.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }; position = a
    }
    mutating func advance(_ d: Double) { at += d; position = Run.point(line, at: at.truncatingRemainder(dividingBy: length)) }
}
let routes: [String: [P2]] = [
    "Tad Chompoo": [P2(-90, -105), P2(10, -160), P2(-38, -320), P2(-185, -137), P2(-90, -105)],
    "Ang Kaew": [P2(45, -60), P2(284, 100), P2(280, 220), P2(50, 360), P2(10, 240), P2(-110, 200), P2(-90, -105), P2(45, -60)],
    "туда и обратно": [P2(45, -60), P2(284, 100), P2(280, 220), P2(50, 360), P2(-110, 200), P2(50, 360), P2(280, 220), P2(284, 100), P2(45, -60)],
]
let step = 0.25

@Test(arguments: routes.keys.sorted(), [UInt64(1), 2, 3]) func beginnerGrowsTheTrackForTheWholeRun(route: String, seed: UInt64) throws {
    let n = try park(); var me = Runner(n, through: routes[route]!), run = Run(network: n, seed: seed, start: me.position), opened: [String: Double] = [:]
    while run.elapsed < 30 * 60 {
        let before = Stage.title(run.score); me.advance(beginnerPace * step); _ = run.move(to: me.position, dt: step)
        if Stage.title(run.score) != before { opened[Stage.title(run.score)] = run.elapsed / 60 }
    }
    print(route, seed, opened.sorted { $0.value < $1.value }.map { "\($0.key) \(String(format: "%.1f", $0.value))" }.joined(separator: ", "))
    #expect(try #require(opened["Пульс"]) < 1)
    #expect((15.5...23).contains(try #require(opened["Полный газ"])))
    #expect((21...30).contains(try #require(opened["Финал"])))
}

@Test(arguments: routes.keys.sorted(), [UInt64(1), 2, 3]) func beginnerCanMakeItToEveryRareGateOnTheMap(route: String, seed: UInt64) throws {
    let n = try park(); var me = Runner(n, through: routes[route]!), run = Run(network: n, seed: seed, start: me.position), seen: [Int: Rare] = [:], missed: [Int: Double] = [:]
    // Бежим своим маршрутом. Если по пути нота не попалась, она просто исчезает.
    while run.elapsed < 27 * 60 {
        me.advance(beginnerPace * step); let was = Set(run.rares.map(\.id)), got = run.move(to: me.position, dt: step)
        for r in run.visibleRares where seen[r.id] == nil {
            seen[r.id] = r
            let life = (r.expires - r.born) / 60; #expect((8...12).contains(life))
            // Настоящая проверка: свернуть к ноте прямо сейчас и добежать в темпе новичка.
            var detour = Runner(n, past: r.position, from: me.position), chase = run, caught = false, t = 0.0
            while t < 5 * 60, !caught { detour.advance(min(beginnerPace * step, detour.length - detour.at)); t += step; caught = chase.move(to: detour.position, dt: step).contains { $0.id == r.id } }
            #expect(caught, "не успел за 5 минут, метров \(r.distance)"); #expect(chase.sounds.contains(r.sound))
        }
        for id in was.subtracting(run.rares.map(\.id)) where !got.contains(where: { $0.id == id }) { missed[id] = run.elapsed }
    }
    let list = seen.values.sorted { $0.born < $1.born }, start = n.reach(from: run.start)
    print(route, seed, list.map { "\($0.sound.name) \(Int($0.born / 60)) мин, \(Int($0.distance)) м, до старта \(Int(start.distance(to: $0.position) ?? -1)) м" }.joined(separator: "; "), "пропущено \(missed.count)")
    #expect((2...3).contains(list.count))
    // Во второй половине нота лежит ближе к старту, чем в первой, или рядом с ним.
    for r in list where r.born >= Run.turnBack { #expect(try #require(start.distance(to: r.position)) < 450) }
}

@Test func missingARareGateCostsNothing() throws {
    let n = try park(); var run = Run(network: n, seed: 1, start: P2(45, -60)); let p = n.reach(from: P2(45, -60)).route(to: P2(284, 100))[0]
    while run.rares.isEmpty { _ = run.move(to: p, dt: step) }
    let id = run.rares[0].id, score = run.score
    while run.rares.contains(where: { $0.id == id }) { _ = run.move(to: p, dt: step) }
    #expect(run.elapsed < 14 * 60); #expect(run.score == score)
}

@Test func walkingCalmsTheTrackAndOnlyStoppingFadesIt() {
    var d = Drive()
    func go(_ speed: Double, _ cadence: Double, _ sec: Double) { for _ in 0..<Int(sec / 0.1) { d.update(speed: speed, cadence: cadence, dt: 0.1) } }
    go(beginnerPace, 158, 20); #expect(d.effort > 0.95); #expect(d.bpm > 150)
    go(0.3, 0, 3); #expect(d.effort > 0.95, "притормозил на повороте")
    go(1.3, 108, 60); #expect((0.4...0.6).contains(d.effort)); #expect(d.bpm < 130)
    go(0, 0, 20); #expect(d.effort == 0)
    go(beginnerPace, 158, 15); #expect(d.effort > 0.95)
}

/// Телефон в кармане: камеры нет, только GPS с ошибкой, которая медленно гуляет.
@Test(arguments: [4.0, 7]) func pocketRunCollectsByGPSAlone(noise: Double) throws {
    let n = try park(); var got = 0, there = 0
    for seed: UInt64 in 1...4 {
        var r = SeededRandom(seed); func g() -> Double { (0..<6).reduce(0.0) { s, _ in s + r.unit() - 0.5 } * 1.41 }
        var me = Runner(n, through: routes["Ang Kaew"]!), bias = P2(g(), g()) * noise, t = GroundTrack(at: me.position)
        var pocket = Run(network: n, seed: seed, start: me.position), exact = pocket
        for i in 0..<(12 * 60 * 10) {
            let old = me.position; me.advance(beginnerPace / 10)
            if i % 10 == 0 { bias = bias * 0.96 + P2(g(), g()) * noise * 0.28; let d = me.position - old; t.fix(me.position + bias, accuracy: noise * 1.3, speed: beginnerPace, course: atan2(d.y, d.x), network: n) }
            t.advance(0.1); _ = pocket.move(to: t.position, dt: 0.1); _ = exact.move(to: me.position, dt: 0.1)
        }
        got += pocket.score; there += exact.score
    }
    print("GPS \(noise) м: пройдено \(got) из \(there)"); #expect(Double(got) > Double(there) * 0.8)
}

@Test func standingWithJitteryGPSGoesNowhere() throws {
    let n = try park(), p = Runner(n, through: routes["Ang Kaew"]!).position; var t = GroundTrack(at: p), run = Run(network: n, seed: 1, start: p), r = SeededRandom(9)
    for i in 0..<(3 * 60 * 10) {
        if i % 10 == 0 { t.fix(p + P2(r.unit() - 0.5, r.unit() - 0.5) * 14, accuracy: 8, speed: 0, course: nil, network: n) }
        t.advance(0.1); _ = run.move(to: t.position, dt: 0.1)
    }
    #expect(run.distance < 15); #expect(run.score == 0)
}

// MARK: любая точка мира

let oldCity = GeoPoint(lat: 18.7880, lon: 98.9930)
/// Квартал в центре Чиангмая, настоящие данные OpenStreetMap, радиус 350 м.
func block() throws -> PathNetwork {
    try PathNetwork(json: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "chiangmai-old-city.json")), origin: oldCity)
}
@Test func cityBlockHasGatesAroundEveryDoorstep() throws {
    let n = try block()
    var first: [Double] = [], around: [Int] = []
    for w in n.playable where simd_length(w.points[0]) < 200 {
        let start = w.points[0], run = Run(network: n, seed: 1, start: start)
        first.append(run.near(start, radius: 150).map { simd_distance($0.position, start) }.min() ?? 999); around.append(run.near(start, radius: 150).count)
        // Ни одних ворот на проезжей части крупной дороги.
        for p in run.gates.values { #expect((n.nearest(p.position, in: n.majors, within: 5) == nil) || n.nearest(p.position, in: n.ways.filter { $0.kind == .path }, within: 1) != nil) }
    }
    first.sort(); around.sort()
    print("квартал: до первых ворот медиана \(first[first.count / 2]) м, максимум \(first.last!); ворот в 150 м минимум \(around[0]), медиана \(around[around.count / 2])")
    #expect(first[first.count / 2] < 31); #expect(first.last! < 45); #expect(around[0] >= 8)
}
@Test func startOnATertiaryLanePutsGatesOnThatLane() throws {
    let n = try block(), lanes = n.ways.filter { $0.kind == .tertiary }
    var far: [Double] = []
    for w in lanes where w.length > 60 {
        // Берём точку улицы внутри загруженного круга.
        guard let start = stride(from: 20.0, to: w.length - 20, by: 20).map({ Run.point(w.points, at: $0) }).first(where: { simd_length($0) < 300 }) else { continue }
        let run = Run(network: n, seed: 1, start: start)
        far.append(run.near(start, radius: 100).filter { n.nearest($0.position, in: lanes, within: 12) != nil }.map { simd_distance($0.position, start) }.min() ?? 999)
    }
    print("старт на tertiary: \(far.count) мест, до ворот на этой же улице", far.map { Int($0) })
    #expect(far.count > 2); #expect(far.allSatisfy { $0 < 45 })
}
/// Когда и какие ступени открылись за 30 минут в темпе новичка.
func grow(_ run: inout Run, _ next: (Double) -> P2) -> [String: Double] {
    var opened: [String: Double] = [:]
    while run.elapsed < 30 * 60 {
        let before = Stage.title(run.score); _ = run.move(to: next(beginnerPace * step), dt: step)
        if Stage.title(run.score) != before { opened[Stage.title(run.score)] = run.elapsed / 60 }
    }
    print(opened.sorted { $0.value < $1.value }.map { "\($0.key) \(String(format: "%.1f", $0.value))" }.joined(separator: ", ")); return opened
}
@Test(arguments: [UInt64(1), 2, 3]) func cityBlockRunGrowsTheTrackToo(seed: UInt64) throws {
    let n = try block()
    // Круг по кварталу: четыре угла примерно в 150 м от центра.
    var me = Runner(n, through: [P2(-150, -150), P2(150, -150), P2(150, 150), P2(-150, 150), P2(-150, -150)]), run = Run(network: n, seed: seed, start: me.position)
    print("круг \(Int(me.length)) м"); let t = grow(&run) { me.advance($0); return me.position }
    #expect(try #require(t["Пульс"]) < 1); #expect((15.5...24).contains(try #require(t["Полный газ"])))
}
/// OSM ответил пустым списком: карты нет, а музыка есть. Бегун петляет и пару раз резко сворачивает.
@Test func placeWithoutAnyPathsStillGrowsTheTrack() throws {
    var run = Run(network: .empty(origin: origin), seed: 1, start: .zero), p = P2.zero, a = 0.0, ran = 0.0
    let t = grow(&run) { d in ran += d; a += ran.truncatingRemainder(dividingBy: 800) > 760 ? 0.03 : 0.001; p += P2(cos(a), sin(a)) * d; return p }
    #expect(try #require(t["Пульс"]) < 1); #expect((15.5...23).contains(try #require(t["Полный газ"])))
}
@Test func pathsArrivingMidRunKeepEverythingCollected() throws {
    let n = try park(); var me = Runner(n, through: routes["Ang Kaew"]!), run = Run(network: .empty(origin: origin), seed: 1, start: me.position)
    while run.elapsed < 5 * 60 { me.advance(beginnerPace * step); _ = run.move(to: me.position, dt: step) }
    let score = run.score, distance = run.distance; #expect(score > 8)
    run.adopt(n); #expect(run.score == score); #expect(run.distance == distance)
    while run.elapsed < 10 * 60 { me.advance(beginnerPace * step); _ = run.move(to: me.position, dt: step) }
    #expect(run.score > score + 8); #expect(!run.visibleRares.isEmpty || !run.rares.isEmpty)
}
@Test func gatesNeverStandOnABigRoadEvenWithoutPaths() throws {
    // Есть только шоссе, бегун бежит по его краю.
    let json = #"{"elements":[{"type":"way","id":1,"tags":{"highway":"primary"},"nodes":[1,2],"geometry":[{"lat":18.8054,"lon":98.93},{"lat":18.8054,"lon":98.97}]}]}"#
    var run = Run(network: try PathNetwork(json: Data(json.utf8), origin: origin), seed: 1, start: P2(0, 9)), p = P2(0, 9)
    while run.elapsed < 5 * 60 { p.x += beginnerPace * step; _ = run.move(to: p, dt: step); #expect(run.gates.values.allSatisfy { abs($0.position.y) > 11 }) }
    #expect(run.score > 7)
}
@Test func indoorsWithoutGPSStepsKeepTheTrackGoing() {
    var t = GroundTrack(at: .zero), run = Run(network: .empty(origin: origin), seed: 1, start: .zero)
    // Дом: точки грубые и прыгают, шагомер работает.
    for i in 0..<(3 * 60 * 10) { if i % 30 == 0 { t.fix(P2(i % 60 == 0 ? 12 : -9, 6), accuracy: 40, speed: nil, course: nil, network: nil) }; t.advance(0.1, cadence: 110); _ = run.move(to: t.position, dt: 0.1) }
    #expect(run.score >= 3); let d = run.distance
    for _ in 0..<300 { t.advance(0.1, cadence: 0); _ = run.move(to: t.position, dt: 0.1) }
    #expect(run.distance - d < 15, "встал, и метры не бегут")
}

/// Сервер карт недоступен, молчит, ругается или отвечает вторым.
@Test(.timeLimit(.minutes(1))) func loadingPathsAlwaysEndsQuickly() async throws {
    let good = Data(#"{"elements":[]}"#.utf8), busy = Data(#"{"elements":[],"remark":"runtime error: Query timed out"}"#.utf8)
    func load(_ f: @escaping PathLoader.Fetch) async throws -> Data { try await PathLoader.load(around: origin, radius: 350, timeout: 1, patience: 0.1, fetch: f) }
    let clock = ContinuousClock()
    await #expect(throws: (any Error).self, "нет сети") { try await load { _, _ in throw URLError(.notConnectedToInternet) } }
    let hang = await clock.measure { await #expect(throws: (any Error).self, "сервер молчит") { try await load { _, _ in try await Task.sleep(for: .seconds(60)); return good } } }
    #expect(hang < .seconds(3))
    await #expect(throws: (any Error).self, "сервер перегружен") { try await load { _, _ in busy } }
    let second = try await load { s, _ in if s == PathLoader.servers[0] { return busy }; return good }
    #expect(second == good)
}

// MARK: тестовая раскладка

/// Два соседних перекрёстка, кампус и одинокая улица: что есть в двух минутах ходьбы.
let testPlaces: [String: P2] = ["квартал": P2(0, 0), "на tertiary": P2(-14, -23), "угол квартала": P2(-150, -150)]
@Test(arguments: testPlaces.keys.sorted()) func testLayoutPutsRareGatesTwoMinutesAway(place: String) throws {
    let n = try block(), run = Run(network: n, seed: 1, start: testPlaces[place]!, test: true), walk = n.reach(from: run.start)
    print(place, run.rares.map { "\($0.sound.name) \(Int($0.distance)) м" })
    #expect(run.visibleRares.count >= 2)
    for r in run.rares { #expect(try #require(walk.distance(to: r.position)) < 160); #expect((8 * 60...12 * 60).contains(r.expires - r.born)) }
}
@Test func testLayoutOpensMostStagesInTwoMinutesOfWalking() throws {
    let n = try block(); var run = Run(network: n, seed: 1, start: .zero, test: true), walked = 0.0, last = P2.zero
    // Пешком сквозь ближние редкие ворота, дальше к следующим.
    for r in run.rares.prefix(2) {
        var me = Runner(n, past: r.position, from: walked == 0 ? .zero : last)
        while me.at < me.length - 1 { me.advance(1.35 * step); walked += 1.35 * step; _ = run.move(to: me.position, dt: step); last = me.position }
    }
    print("ступень", Stage.title(run.score), "за \(Int(walked)) м, голоса", run.sounds)
    #expect(run.level >= 8); #expect(run.sounds.count >= 2)
}

// MARK: жанры

/// Метры дорожек каждого жанра не дальше `reach` от старта.
func metres(_ run: Run, _ n: PathNetwork, reach: Double) -> [Genre: Int] {
    let walk = n.reach(from: run.start); var out: [Genre: Int] = [:]
    for p in run.near(run.start, radius: reach) where (walk.distance(to: p.position) ?? .infinity) < reach { out[p.genre, default: 0] += Int(run.spacing) }
    return out
}
@Test func neighbouringStreetsSoundDifferentAndStayTheSame() throws {
    let n = try block(), g = n.genres; var same = 0, all = 0, seen: Set<[Int]> = [], total: [Genre: Double] = [:]
    for a in n.playable { total[g.byWay[a.id]!, default: 0] += a.length; for b in n.playable where g.street[a.id]! < g.street[b.id]! && !Set(a.nodes).isDisjoint(with: b.nodes) && seen.insert([g.street[a.id]!, g.street[b.id]!]).inserted { all += 1; if g.byWay[a.id] == g.byWay[b.id] { same += 1 } } }
    print("соседних улиц \(all), одинаковых \(same)", total.mapValues { Int($0) })
    #expect(Double(same) < Double(all) * 0.2); #expect(Set(total.keys) == Set(Genre.allCases)); #expect(total.values.max()! < total.values.reduce(0, +) * 0.45, "ни один жанр не занимает полкарты")
    // Одна улица - один жанр, и он тот же при следующей загрузке.
    #expect(Dictionary(grouping: n.playable) { g.street[$0.id]! }.values.allSatisfy { Set($0.map { g.byWay[$0.id]! }).count == 1 })
    #expect(try block().genres.byWay == g.byWay)
}
@Test func campusLakesHaveTheirOwnGenres() throws {
    let n = try park(), run = Run(network: n, seed: 1, start: P2(45, -60))
    func share(_ g: Genre, _ at: [P2]) -> Double { let near = at.flatMap { run.near($0, radius: 60) }; return Double(near.count { $0.genre == g }) / Double(near.count) }
    print("Tad", share(.garageRock, [P2(-150, -220), P2(-40, -310)]), "Ang", share(.hyperpop, [P2(284, 150), P2(170, 330), P2(15, 260)]), "между", share(.industrialRock, [P2(45, -60), P2(120, -40)]))
    #expect(share(.garageRock, [P2(-150, -220), P2(-40, -310)]) > 0.9)
    #expect(share(.hyperpop, [P2(284, 150), P2(170, 330), P2(15, 260)]) > 0.9)
    #expect(share(.industrialRock, [P2(45, -60), P2(120, -40)]) > 0.9)
}
@Test func instrumentKeepsTheGenreOfTheStreetWhereItOpened() throws {
    let n = try park(); var me = Runner(n, through: [P2(-38, -320), P2(10, -160), P2(45, -60), P2(120, -40), P2(284, 100), P2(280, 220)]), run = Run(network: n, seed: 1, start: me.position), opened: [Int: Genre] = [0: run.genre]
    while me.at < me.length - 5 {
        let was = run.level; me.advance(beginnerPace * step); _ = run.move(to: me.position, dt: step)
        if run.level > was { opened[run.level] = run.genre }
        for (l, g) in opened { #expect(run.genres[l] == g) }
    }
    print("по пути от Tad Chompoo к Ang Kaew", opened.sorted { $0.key < $1.key }.map { "\(Stage.all[$0.key].name): \($0.value)" })
    #expect(run.genres.count == Stage.all.count); #expect(Set(opened.values).count == 3)
}
@Test(arguments: testPlaces.keys.sorted()) func testLayoutHasAllGenresTwoMinutesAway(place: String) throws {
    let n = try block(), run = Run(network: n, seed: 1, start: testPlaces[place]!, test: true), m = metres(run, n, reach: 160)
    print(place, m); #expect(Run.sampler.allSatisfy { m[$0, default: 0] >= 36 })
}
@Test func testLayoutSplitsTheOnlyStreetIntoGenres() throws {
    let json = #"{"elements":[{"type":"way","id":7,"tags":{"highway":"residential"},"nodes":[1,2],"geometry":[{"lat":18.8054,"lon":98.945},{"lat":18.8054,"lon":98.9524}]}]}"#
    let n = try PathNetwork(json: Data(json.utf8), origin: GeoPoint(lat: 18.8054, lon: 98.9487)), test = Run(network: n, seed: 1, start: .zero, test: true)
    #expect(Run.sampler.allSatisfy { metres(test, n, reach: 150)[$0, default: 0] >= 36 }); #expect(test.lanes.count > 3)
    #expect(Set(Run(network: n, seed: 1, start: .zero).lanes.map(\.genre)).count == 1, "обычный режим улицу не делит")
}

// MARK: ворота и развилки

@Test func gatesStandAcrossTheRoadAndOnlyRunningThroughCounts() throws {
    let n = try park(), run = Run(network: n, seed: 1, start: P2(45, -60)), g = try #require(run.near(P2(284, 150), radius: 80).first), u = P2(cos(g.direction), sin(g.direction)), side = P2(-u.y, u.x)
    #expect(abs(sin(angleDiff(g.direction, try #require(n.nearest(g.position, in: n.playable, within: 1)).direction))) < 0.1)
    func pass(from a: P2, to b: P2) -> Bool { var r = run; for k in 0...60 { if r.move(to: a + (b - a) * (Double(k) / 60), dt: 0.1).contains(where: { $0.id == g.id }) { return true } }; return false }
    #expect(pass(from: g.position - u * 8, to: g.position + u * 8)); #expect(pass(from: g.position + u * 8, to: g.position - u * 8), "в обратную сторону")
    #expect(pass(from: g.position - u * 8 + side * 6, to: g.position + u * 8 + side * 8), "GPS ошибся вбок")
    #expect(!pass(from: g.position - u * 8, to: g.position - u * 1.5), "не добежал")
    #expect(!pass(from: g.position - u * 8 + side * 25, to: g.position + u * 8 + side * 25), "соседняя дорога")
}
@Test func gatesAreFiftyMetresApartAndNeighboursOfferDifferentInstruments() throws {
    let n = try park(); var me = Runner(n, through: routes["Ang Kaew"]!), run = Run(network: n, seed: 1, start: me.position), marks: [(at: Double, i: Instrument)] = []
    while run.elapsed < 12 * 60 { me.advance(beginnerPace * step); for g in run.move(to: me.position, dt: step) where !g.isRare { marks.append((run.distance, g.instrument)) } }
    let gaps = zip(marks.dropFirst(), marks).map { $0.at - $1.at }.sorted()
    print("между воротами: медиана \(Int(gaps[gaps.count / 2])) м, 90% \(Int(gaps[gaps.count * 9 / 10])) м, максимум \(Int(gaps.last!)) м;", marks.map(\.i.name).joined(separator: ", "))
    #expect((38...62).contains(gaps[gaps.count / 2])); #expect(gaps[gaps.count * 9 / 10] < 100)
    #expect(zip(marks, marks.dropFirst()).allSatisfy { $0.i != $1.i }); #expect(Set(marks.map(\.i)).count == Instrument.band.count, "за круг можно собрать весь состав")
}
/// Куда приведёт дорога развилки: идём от неё прямо до первых ворот.
func follow(_ e: Fork.Exit, of f: Fork, in run: Run, _ n: PathNetwork) -> Gate? {
    guard let g = e.gate.flatMap({ run.gates[$0] }) else { return nil }
    // Стрелка смотрит на эту дорогу: до ворот через неё не дальше, чем напрямик от развилки.
    let whole = n.reach(from: f.position).distance(to: g.position) ?? .infinity, past = n.reach(from: e.at).distance(to: g.position) ?? .infinity
    var r = run, me = Runner(n, past: g.position, from: e.at), got: Gate?
    while got == nil, me.at < me.length - 0.5 { me.advance(0.5); got = r.move(to: me.position, dt: step).first { !$0.isRare } }
    return past < whole ? got : nil
}
@Test func everyRoadOfAForkOffersItsOwnInstrumentAndKeepsThePromise() throws {
    var kept = 0, all = 0
    for (n, start) in [(try block(), P2.zero), (try park(), P2(45, -60))] {
        let run = Run(network: n, seed: 1, start: start); #expect(run.forks.count > 20)
        for f in run.forks where simd_distance(f.position, start) < 400 {
            #expect(f.exits.count >= 3)
            var gates: [Int: Instrument] = [:]; for e in f.exits { if let g = e.gate { gates[g] = e.instrument } }
            #expect(Set(gates.values).count == gates.count, "две дороги предлагают одно и то же")
            for e in f.exits where e.instrument != nil { all += 1; if let g = follow(e, of: f, in: run, n), g.instrument == e.instrument, g.genre == e.genre { kept += 1 } }
        }
    }
    print("обещаний на развилках \(all), сдержано \(kept)"); #expect(all > 100); #expect(Double(kept) > Double(all) * 0.9)
}
@Test func signsShowTheForkOnMyRoadAndNotOnTheOneNextToIt() throws {
    let n = try block(), run = Run(network: n, seed: 1, start: .zero); var right = 0, all = 0
    for f in run.forks where simd_length(f.position) < 250 { for e in f.exits {
        // Подбегаю к развилке по одной из её дорог, до неё 9 м.
        all += 1; let to = f.position - e.at; if run.fork(ahead: e.at, look: atan2(to.y, to.x))?.id == f.id { right += 1 }
    } }
    print("развилка впереди найдена \(right) из \(all)"); #expect(Double(right) > Double(all) * 0.95)
}
@Test func anotherTurnAtTheForkMakesAnotherBand() throws {
    let n = try block(), start = P2(0, 0), base = Run(network: n, seed: 1, start: start); var checked = 0
    /// Добегаем до развилки, сворачиваем и бежим ещё 100 м. Музыка слышит только ворота и темп.
    func band(_ f: Fork, _ e: Fork.Exit) -> [Jam.Part] {
        var run = base, music = Composer(seed: 1, key: 24), p = start, me = Runner(n, through: [start, f.position]), beat = 0
        func go(_ q: P2) { for g in run.move(to: q, dt: step) where !g.isRare { music.gate(g.instrument, g.genre) }; music.run(speed: beginnerPace, cadence: 160, dt: step); _ = music.step(beat % 16, bar: beat / 16); beat += 1; p = q }
        while me.at < me.length - 0.6 { me.advance(beginnerPace * step); go(me.position) }
        var on = Runner(n, past: run.gates[e.gate!]?.position ?? e.at, from: f.position); while on.at < on.length - 0.6 { on.advance(beginnerPace * step); go(on.position) }
        return music.parts.map { Jam.Part(instrument: $0.instrument, genre: $0.genre) }
    }
    for f in base.forks where (60...250).contains(simd_distance(f.position, start)) {
        let roads = f.exits.filter { $0.gate != nil }.prefix(2); guard roads.count == 2, roads[0].gate != roads[1].gate else { continue }
        checked += 1; let a = band(f, roads[0]), b = band(f, roads[1])
        #expect(band(f, roads[0]) == a, "тот же выбор - тот же состав"); #expect(!a.isEmpty); #expect(a != b)
        if checked == 1 { print("налево", a.map { "\($0.instrument.name) \($0.genre)" }, "направо", b.map { "\($0.instrument.name) \($0.genre)" }) }
        if checked == 12 { break }
    }
    #expect(checked > 5)
}

@Test("Запись после звонка: пока звук стоял, бегун ушёл дальше, и перемотка ставит его туда, где звучала эта секунда. Оборванная сбоем строка не мешает")
func replayFollowsTheSound() {
    var log = RunLog(), text = ""
    let origin = GeoPoint(lat: 18.8, lon: 98.95)
    // 10 секунд звука на 30 метрах, звонок на 60 метров без звука, ещё 10 секунд звука.
    let steps: [(t: Double, x: Double)] = (0...10).map { (Double($0), Double($0) * 3) } + [(10, 60), (10, 90)] + (1...10).map { (10 + Double($0), 90 + Double($0) * 3) }
    for s in steps { text += log.add(.init(time: s.t, position: P2(s.x, 0), score: s.t > 12 ? 4 : 1, genre: .industrialRock, distance: s.x, moving: s.t, gates: 1), origin: origin) }
    for (t, i, g) in [(2.0, Instrument.bass, Genre.hyperpop), (6, .kick, .garageRock), (14, .bass, .industrialRock)] { text += log.add(Jam.Part(instrument: i, genre: g), time: t) }
    let back = RunLog(text: text + "p 21 12")
    #expect(back.origin.lat == origin.lat && back.points.count == steps.count)
    #expect(back.position(at: 4.5)!.x == 13.5)
    #expect(back.position(at: 15.5)!.x == 106.5)
    #expect(back.position(at: 99)!.x == 120)
    #expect(back.points[back.index(at: 15.5)!].level == 2)
    #expect(back.lineup(at: 10) == [.init(instrument: .bass, genre: .hyperpop), .init(instrument: .kick, genre: .garageRock)]); #expect(back.lineup(at: 20) == [.init(instrument: .kick, genre: .garageRock), .init(instrument: .bass, genre: .industrialRock)])
}

// MARK: телефон в руке и панель

/// Гравитация в осях телефона, когда задняя камера смотрит на `tilt` градусов выше горизонта.
func gravity(_ tilt: Double) -> SIMD3<Double> { let a = tilt * .pi / 180; return SIMD3(0, -cos(a), sin(a)) }
/// Держит телефон `sec` секунд, возвращает все смены положения и секунду каждой.
func hold(_ g: inout Grip, _ sec: Double, _ at: (Double) -> SIMD3<Double>) -> [(at: Double, hold: Grip.Hold)] {
    (0..<Int(sec / 0.05)).compactMap { i in let t = Double(i) * 0.05; return g.update(gravity: at(t), dt: 0.05).map { (t, $0) } }
}
@Test func raisingThePhoneShowsTheRoadAndLoweringItShowsTheMap() throws {
    var g = Grip(), panel = Panel()
    for h in hold(&g, 3, { _ in gravity(-65) }) { panel.held(h.hold) }; #expect(panel.level == .top)
    let up = hold(&g, 3) { _ in gravity(-8) }; for h in up { panel.held(h.hold) }
    #expect(panel.level == .low); #expect((0.4...1.1).contains(try #require(up.first).at), "через полсекунды, а не сразу")
    #expect(hold(&g, 3) { _ in gravity(-35) }.isEmpty, "чуть наклонил - ничего не меняется")
    for h in hold(&g, 2, { _ in gravity(-88) }) { panel.held(h.hold) }; #expect(panel.level == .top)
}
@Test(arguments: [1.3, 2.7]) func swingingTheArmDoesNotMoveThePanel(steps: Double) {
    // Телефон в руке перед собой, кисть ходит на 30° вверх и вниз в такт шагам.
    var g = Grip(); _ = hold(&g, 3) { _ in gravity(-15) }; #expect(g.hold == .raised)
    #expect(hold(&g, 60) { t in gravity(-18 + 30 * sin(2 * .pi * steps * t)) }.isEmpty)
    // Рука опущена и машет: телефон боком, камера смотрит куда попало.
    var low = Grip(); _ = hold(&low, 3) { _ in SIMD3(-0.95, -0.2, 0.2) }; #expect(low.hold == .lowered)
    #expect(hold(&low, 60) { t in let a = 0.7 * sin(2 * .pi * steps * t); return SIMD3(-cos(a), -0.2 + sin(a) * 0.8, 0.2) }.isEmpty)
}
@Test func panelPulledByHandStaysUntilThePhoneMoves() {
    var g = Grip(), panel = Panel(); for h in hold(&g, 2, { _ in gravity(-10) }) { panel.held(h.hold) }
    panel.pull(to: .top); for h in hold(&g, 60, { t in gravity(-10 + 12 * sin(t * 9)) }) { panel.held(h.hold) }
    #expect(panel.level == .top, "потянул сам - панель не спорит")
    for h in hold(&g, 2, { _ in gravity(-70) }) + hold(&g, 2, { _ in gravity(-10) }) { panel.held(h.hold) }; #expect(panel.level == .low)
    panel.lock(true); #expect(panel.level == .top); panel.pull(to: .low); #expect(panel.level == .top, "без камеры играем по карте")
}
/// Панель закрыла камеру на полминуты, бегун пробежал дальше, и ARKit всё это время молчал.
@Test func gatesStayOnTheRoadAfterTheCameraRested() throws {
    let n = try park(); var me = Runner(n, through: routes["Ang Kaew"]!), al = Aligner()
    let twist = 0.21, start = me.position; func ar(_ p: P2) -> P2 { let d = p - start; return P2(d.x * cos(-twist) - d.y * sin(-twist), d.x * sin(-twist) + d.y * cos(-twist)) }
    func run(_ sec: Double) { for i in 0..<Int(sec * 10) { me.advance(beginnerPace / 10); al.moved(to: ar(me.position), dt: 0.1); al.seed(at: me.position); if i % 10 == 0 { al.fix(me.position, accuracy: 5, course: nil, network: n) } } }
    run(90); let known = al.angle; #expect(abs(known - twist) < 0.08)
    me.advance(beginnerPace * 30); al.resume(at: me.position, ar: ar(me.position)); run(5)
    #expect(abs(al.angle - twist) < 0.09, "поворот, который узнали, не забыт"); #expect(simd_distance(al.toMap(ar(me.position)), me.position) < 2)
}

// MARK: программа «идём и бежим»

/// Идёт по программе. `gates` говорит, что впереди на этой секунде и что пройдено.
func follow(_ c: inout Coach, _ sec: Double, standing: Bool = false, gates: (Double, Coach) -> (ahead: [(id: Int, metres: Double)], passed: [Int]) = { _, _ in ([], []) }) -> [(at: Double, event: Coach.Event)] {
    (0..<Int(sec / step)).flatMap { i in let t = Double(i) * step, g = gates(t, c); return c.update(dt: step, standing: standing, speed: 1.3, gates: g.ahead, passed: g.passed).map { (t, $0) } }
}
func begins(_ e: [(at: Double, event: Coach.Event)]) -> [Int] { e.compactMap { if case .begin = $0.event { Int($0.at.rounded()) } else { nil } } }

@Test func firstRunAlternatesWalkingAndRunningForSeventeenMinutes() {
    var c = Coach(.first); let e = follow(&c, 18 * 60)
    #expect(begins(e) == [0, 300, 360, 540, 600, 780, 840]); #expect(e.last?.event == .finished); #expect(abs((e.last?.at ?? 0) - 17 * 60) < 1); #expect(c.leg == nil)
    let warned = e.filter { if case .soon = $0.event { true } else { false } }.map { Int($0.at.rounded()) }
    #expect(warned == [290, 350, 530, 590, 770, 830], "за 10 секунд до каждой смены")
    #expect((120...180).contains(Program.short.seconds))
}
@Test(arguments: [288.0, 300, 318]) func runningStartsAtTheGate(at gate: Double) {
    // Ворота стоят каждые 34 секунды ходьбы, одни из них приходятся около пятой минуты.
    let times = (-9...20).map { gate + Double($0) * 34 }
    var c = Coach(.first), shown: Double?
    let e = follow(&c, 420) { t, now in
        let ahead = times.indices.filter { times[$0] > t && times[$0] < t + 60 }.map { (id: $0, metres: (times[$0] - t) * 1.3) }
        if shown == nil, now.start != nil { shown = t }
        return (ahead, times.indices.filter { times[$0] <= t && times[$0] > t - step })
    }
    let runs = begins(e)[1]; print("ворота на \(gate) с, бег с \(runs), показаны с \(shown ?? -1)")
    #expect(times.contains { abs($0 - Double(runs)) < 1 }, "бег начался в воротах"); #expect((285...326).contains(runs))
    #expect((shown ?? 999) < Double(runs) - 8, "ворота видно заранее"); #expect(abs(begins(e)[2] - runs - 60) <= 1, "бежим полную минуту")
}
@Test func turningAwayFromTheGateStartsTheRunByTime() {
    // Ворота были впереди, но бегун свернул, и они отдаляются.
    var c = Coach(.first); let e = follow(&c, 400) { t, _ in ([(id: 1, metres: t < 295 ? (310 - t) * 1.3 : 20 + (t - 295) * 1.3)], []) }
    #expect((300...326).contains(begins(e)[1]))
}
@Test func stoppingWaitsAndWalkingInsteadOfRunningIsFine() {
    var c = Coach(.first); _ = follow(&c, 310); #expect(c.leg?.kind == .run); let left = c.left
    let quiet = follow(&c, 90, standing: true); #expect(quiet.isEmpty); #expect(c.waiting); #expect(c.left == left, "стоял на светофоре - время ждало")
    // Весь беговой отрезок прошёл шагом: дальше всё по плану.
    let e = follow(&c, 60); #expect(!c.waiting); #expect(begins(e).count == 1); #expect(c.leg?.kind == .walk); #expect(c.index == 2)
}
@Test func realRouteStartsMostRunsAtGates() throws {
    let n = try park(); var atGate = 0, all = 0
    for r in routes.keys.sorted() { for seed: UInt64 in 1...3 {
        var me = Runner(n, through: routes[r]!), run = Run(network: n, seed: seed, start: me.position), c = Coach(.first), look = 0.0
        while c.leg != nil {
            let v = c.leg!.kind == .run ? beginnerPace : 1.35, was = me.position; me.advance(v * step); let d = me.position - was; if simd_length(d) > 0 { look = atan2(d.y, d.x) }
            let got = run.move(to: me.position, dt: step), had = c.start?.gate
            for e in c.update(dt: step, standing: false, speed: v, gates: c.looking ? run.ahead(of: me.position, look: look) : [], passed: got.map(\.id)) {
                if case .begin(let l) = e, l.kind == .run { all += 1; if had != nil, got.contains(where: { $0.id == had }) { atGate += 1 } }
            }
        }
    } }
    print("беговых отрезков \(all), начались в воротах \(atGate)"); #expect(Double(atGate) > Double(all) * 0.7)
}
@Test func walkingThinsTheTrackAndRunningBringsEverythingBack() {
    let band: [Instrument] = [.kick, .bass, .clicks, .chords, .lead]; var m = Mix()
    func loud(_ i: Instrument) -> Double { m.gains[Instrument.band.firstIndex(of: i)!] }
    m.update(leg: .walk, lineup: band, live: nil, dt: 20); #expect(band.filter { loud($0) > 0.5 } == [.bass, .chords])
    m.update(leg: .walk, lineup: band, live: .claps, dt: 20); #expect(loud(.claps) > 0.9, "то, что пишешь, слышно всегда")
    m.update(leg: .run, lineup: band, live: nil, dt: 2); #expect(band.allSatisfy { loud($0) > 0.95 })
    m.update(leg: .walk, lineup: [.kick, .claps], live: nil, dt: 20); #expect(loud(.kick) > 0.9, "одни ударные - трек всё равно не молчит"); #expect(loud(.claps) < 0.1)
    m.update(leg: nil, lineup: band, live: nil, dt: 20); #expect(band.allSatisfy { loud($0) > 0.95 }, "свободный бег играет всё")
}
/// Через настоящий звук: на ходьбе трек тише, но слышен.
@Test func walkingLegSoundsCalmerThanTheRun() {
    func play(_ leg: Program.Kind) -> [Float] {
        let s = Synth(sampleRate: 44100, seed: 2); var m = Mix(); m.update(leg: leg, lineup: Instrument.band, live: nil, dt: 30)
        s.update { $0.bpm = 160; $0.level = 6; for (i, g) in m.gains.enumerated() { $0.layers[i] = g } }
        for i in Instrument.band { s.gate(i, .industrialRock); for _ in 0..<20 { s.run(speed: beginnerPace, dt: 1); _ = render(s, 0.05) } }
        return render(s, 6)
    }
    let walk = rms(play(.walk)), run = rms(play(.run)); print("громкость на ходьбе \(walk), на беге \(run)"); #expect(walk > 0.01); #expect(walk < run * 0.8)
}
