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
    #expect(Double(same) < Double(all) * 0.2); #expect(total.values.min()! > total.values.max()! * 0.3)
    // Одна улица - один жанр, и он тот же при следующей загрузке.
    #expect(Dictionary(grouping: n.playable) { g.street[$0.id]! }.values.allSatisfy { Set($0.map { g.byWay[$0.id]! }).count == 1 })
    #expect(try block().genres.byWay == g.byWay)
}
@Test func campusLakesHaveTheirOwnGenres() throws {
    let n = try park(), run = Run(network: n, seed: 1, start: P2(45, -60))
    func share(_ g: Genre, _ at: [P2]) -> Double { let near = at.flatMap { run.near($0, radius: 60) }; return Double(near.count { $0.genre == g }) / Double(near.count) }
    print("Tad", share(.lofi, [P2(-150, -220), P2(-40, -310)]), "Ang", share(.dnb, [P2(284, 150), P2(170, 330), P2(15, 260)]), "между", share(.techno, [P2(45, -60), P2(120, -40)]))
    #expect(share(.lofi, [P2(-150, -220), P2(-40, -310)]) > 0.9)
    #expect(share(.dnb, [P2(284, 150), P2(170, 330), P2(15, 260)]) > 0.9)
    #expect(share(.techno, [P2(45, -60), P2(120, -40)]) > 0.9)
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
    print(place, m); #expect(Genre.allCases.allSatisfy { m[$0, default: 0] >= 36 })
}
@Test func testLayoutSplitsTheOnlyStreetIntoGenres() throws {
    let json = #"{"elements":[{"type":"way","id":7,"tags":{"highway":"residential"},"nodes":[1,2],"geometry":[{"lat":18.8054,"lon":98.945},{"lat":18.8054,"lon":98.9524}]}]}"#
    let n = try PathNetwork(json: Data(json.utf8), origin: GeoPoint(lat: 18.8054, lon: 98.9487)), test = Run(network: n, seed: 1, start: .zero, test: true)
    #expect(Genre.allCases.allSatisfy { metres(test, n, reach: 150)[$0, default: 0] >= 36 }); #expect(test.lanes.count > 3)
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
@Test func gatesAreFiftyMetresApartAndCarryInstrumentAndGenre() throws {
    let n = try park(); var me = Runner(n, through: routes["Ang Kaew"]!), run = Run(network: n, seed: 1, start: me.position), marks: [Double] = []
    while run.elapsed < 12 * 60 { me.advance(beginnerPace * step); let was = run.level; for g in run.move(to: me.position, dt: step) where !g.isRare { marks.append(run.distance); #expect(g.instrument.rawValue == was + 1); #expect(run.genres[run.level] == g.genre || run.level == was) } }
    let gaps = zip(marks.dropFirst(), marks).map(-).sorted()
    print("между воротами: медиана \(Int(gaps[gaps.count / 2])) м, 90% \(Int(gaps[gaps.count * 9 / 10])) м, максимум \(Int(gaps.last!)) м")
    #expect((38...62).contains(gaps[gaps.count / 2])); #expect(gaps[gaps.count * 9 / 10] < 100)
}
@Test func forkTellsWhichGenreEachRoadLeadsTo() throws {
    let n = try block(), run = Run(network: n, seed: 1, start: .zero)
    print("развилок в квартале \(run.forks.count)"); #expect(run.forks.count > 20)
    for f in run.forks { #expect(f.exits.count >= 3)
        // Иду туда, куда показывает стрелка, и первые же ворота на этой улице в обещанном жанре.
        for e in f.exits { let lane = run.lanes.filter { l in zip(l.points, l.points.dropFirst()).contains { a, b in let ab = b - a, t = min(1, max(0, simd_dot(e.at - a, ab) / max(1e-9, simd_length_squared(ab)))); return simd_distance(a + ab * t, e.at) < 0.1 } }; #expect(lane.contains { $0.genre == e.genre }) }
    }
}
