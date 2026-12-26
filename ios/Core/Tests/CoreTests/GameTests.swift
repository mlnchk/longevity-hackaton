import Foundation
import simd
import Testing
@testable import Core

extension Run {
    /// Человек жанры не выбирал: его жанр и ещё два.
    init(network: PathNetwork, seed: UInt64, start: P2, home: Genre, spacing: Double = Run.usualSpacing) { self.init(network: network, seed: seed, start: start, genres: GenreSet(around: home), spacing: spacing) }
}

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

@Test(arguments: routes.keys.sorted(), [UInt64(1), 2, 3]) func beginnerCanMakeItToEveryRareGateOnTheMap(route: String, seed: UInt64) throws {
    let n = try park(); var me = Runner(n, through: routes[route]!), run = Run(network: n, seed: seed, start: me.position, home: .funk), seen: [Int: Rare] = [:], missed: [Int: Double] = [:]; let start = n.reach(from: run.start)
    // Бежим своим маршрутом. Если по пути нота не попалась, она просто исчезает.
    while run.elapsed < 27 * 60 {
        me.advance(beginnerPace * step); let was = Set(run.rares.map(\.id)), got = run.move(to: me.position, dt: step)
        // Во второй половине арка не уводит от старта дальше пяти минут бега.
        for r in run.rares where !was.contains(r.id) && r.born >= Run.turnBack { #expect(try #require(start.distance(to: r.position)) < max(Run.rareReach, start.distance(to: me.position) ?? 0)) }
        for r in run.visibleRares where seen[r.id] == nil {
            seen[r.id] = r
            let life = (r.expires - r.born) / 60; #expect((8...12).contains(life))
            // Настоящая проверка: свернуть к ноте прямо сейчас и добежать в темпе новичка.
            var detour = Runner(n, past: r.position, from: me.position), chase = run, caught = false, t = 0.0
            while t < 5 * 60, !caught { detour.advance(min(beginnerPace * step, detour.length - detour.at)); t += step; caught = chase.move(to: detour.position, dt: step).contains { $0.id == r.id } }
            #expect(caught, "не успел за 5 минут, метров \(r.distance)")
        }
        for id in was.subtracting(run.rares.map(\.id)) where !got.contains(where: { $0.id == id }) { missed[id] = run.elapsed }
    }
    let list = seen.values.sorted { $0.born < $1.born }
    print(route, seed, list.map { "\(Int($0.born / 60)) мин, \(Int($0.distance)) м, до старта \(Int(start.distance(to: $0.position) ?? -1)) м" }.joined(separator: "; "), "пропущено \(missed.count)")
    #expect((3...5).contains(list.count))
}

@Test func missingARareGateCostsNothing() throws {
    let n = try park(); var run = Run(network: n, seed: 1, start: P2(45, -60), home: .funk); let p = n.reach(from: P2(45, -60)).route(to: P2(284, 100))[0]
    while run.rares.isEmpty { _ = run.move(to: p, dt: step) }
    let id = run.rares[0].id, passed = run.passed.count
    while run.rares.contains(where: { $0.id == id }) { _ = run.move(to: p, dt: step) }
    #expect(run.elapsed < 14 * 60); #expect(run.passed.count == passed)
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
        var pocket = Run(network: n, seed: seed, start: me.position, home: .funk), exact = pocket
        for i in 0..<(12 * 60 * 10) {
            let old = me.position; me.advance(beginnerPace / 10)
            if i % 10 == 0 { bias = bias * 0.96 + P2(g(), g()) * noise * 0.28; let d = me.position - old; t.fix(me.position + bias, accuracy: noise * 1.3, speed: beginnerPace, course: atan2(d.y, d.x), network: n) }
            t.advance(0.1); _ = pocket.move(to: t.position, dt: 0.1); _ = exact.move(to: me.position, dt: 0.1)
        }
        got += pocket.passed.count; there += exact.passed.count
    }
    print("GPS \(noise) м: пройдено \(got) из \(there)"); #expect(Double(got) > Double(there) * 0.8)
}

@Test func standingWithJitteryGPSGoesNowhere() throws {
    let n = try park(), p = Runner(n, through: routes["Ang Kaew"]!).position; var t = GroundTrack(at: p), run = Run(network: n, seed: 1, start: p, home: .funk), r = SeededRandom(9)
    for i in 0..<(3 * 60 * 10) {
        if i % 10 == 0 { t.fix(p + P2(r.unit() - 0.5, r.unit() - 0.5) * 14, accuracy: 8, speed: 0, course: nil, network: n) }
        t.advance(0.1); _ = run.move(to: t.position, dt: 0.1)
    }
    #expect(run.distance < 15); #expect(run.passed.isEmpty)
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
        let start = w.points[0], run = Run(network: n, seed: 1, start: start, home: .funk)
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
        let run = Run(network: n, seed: 1, start: start, home: .funk)
        far.append(run.near(start, radius: 100).filter { n.nearest($0.position, in: lanes, within: 12) != nil }.map { simd_distance($0.position, start) }.min() ?? 999)
    }
    print("старт на tertiary: \(far.count) мест, до ворот на этой же улице", far.map { Int($0) })
    #expect(far.count > 2); #expect(far.allSatisfy { $0 < 45 })
}
@Test func pathsArrivingMidRunKeepEverythingCollected() throws {
    let n = try park(); var me = Runner(n, through: routes["Ang Kaew"]!), run = Run(network: .empty(origin: origin), seed: 1, start: me.position, home: .funk)
    while run.elapsed < 5 * 60 { me.advance(beginnerPace * step); _ = run.move(to: me.position, dt: step) }
    let score = run.passed.count, distance = run.distance; #expect(score > 8)
    run.adopt(n); #expect(run.passed.count == score); #expect(run.distance == distance)
    while run.elapsed < 10 * 60 { me.advance(beginnerPace * step); _ = run.move(to: me.position, dt: step) }
    #expect(run.passed.count > score + 8); #expect(!run.visibleRares.isEmpty || !run.rares.isEmpty)
}
@Test func gatesNeverStandOnABigRoadEvenWithoutPaths() throws {
    // Есть только шоссе, бегун бежит по его краю.
    let json = #"{"elements":[{"type":"way","id":1,"tags":{"highway":"primary"},"nodes":[1,2],"geometry":[{"lat":18.8054,"lon":98.93},{"lat":18.8054,"lon":98.97}]}]}"#
    var run = Run(network: try PathNetwork(json: Data(json.utf8), origin: origin), seed: 1, start: P2(0, 9), home: .funk), p = P2(0, 9)
    while run.elapsed < 5 * 60 { p.x += beginnerPace * step; _ = run.move(to: p, dt: step); #expect(run.gates.values.allSatisfy { abs($0.position.y) > 11 }) }
    #expect(run.passed.count > 7)
}
@Test func indoorsWithoutGPSStepsKeepTheTrackGoing() {
    var t = GroundTrack(at: .zero), run = Run(network: .empty(origin: origin), seed: 1, start: .zero, home: .funk)
    // Дом: точки грубые и прыгают, шагомер работает.
    for i in 0..<(3 * 60 * 10) { if i % 30 == 0 { t.fix(P2(i % 60 == 0 ? 12 : -9, 6), accuracy: 40, speed: nil, course: nil, network: nil) }; t.advance(0.1, cadence: 110); _ = run.move(to: t.position, dt: 0.1) }
    #expect(run.passed.count >= 3); let d = run.distance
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

// MARK: ворота и развилки

@Test func gatesStandAcrossTheRoadAndOnlyRunningThroughCounts() throws {
    let n = try park(), run = Run(network: n, seed: 1, start: P2(45, -60), home: .funk), g = try #require(run.near(P2(284, 150), radius: 80).first), u = P2(cos(g.direction), sin(g.direction)), side = P2(-u.y, u.x)
    #expect(abs(sin(angleDiff(g.direction, try #require(n.nearest(g.position, in: n.playable, within: 1)).direction))) < 0.1)
    func pass(from a: P2, to b: P2) -> Bool { var r = run; for k in 0...60 { if r.move(to: a + (b - a) * (Double(k) / 60), dt: 0.1).contains(where: { $0.id == g.id }) { return true } }; return false }
    #expect(pass(from: g.position - u * 8, to: g.position + u * 8)); #expect(pass(from: g.position + u * 8, to: g.position - u * 8), "в обратную сторону")
    #expect(pass(from: g.position - u * 8 + side * 6, to: g.position + u * 8 + side * 8), "GPS ошибся вбок")
    #expect(!pass(from: g.position - u * 8, to: g.position - u * 1.5), "не добежал")
    #expect(!pass(from: g.position - u * 8 + side * 25, to: g.position + u * 8 + side * 25), "соседняя дорога")
}
@Test func signsShowTheForkOnMyRoadAndNotOnTheOneNextToIt() throws {
    let n = try block(), run = Run(network: n, seed: 1, start: .zero, home: .funk); var right = 0, all = 0
    for f in run.forks where simd_length(f.position) < 250 { for e in f.exits {
        // Подбегаю к развилке по одной из её дорог, до неё 9 м.
        all += 1; let to = f.position - e.at; if run.fork(ahead: e.at, look: atan2(to.y, to.x))?.id == f.id { right += 1 }
    } }
    print("развилка впереди найдена \(right) из \(all)"); #expect(Double(right) > Double(all) * 0.95)
}
@Test("Запись после звонка: пока звук стоял, бегун ушёл дальше, и перемотка ставит его туда, где звучала эта секунда. Оборванная сбоем строка не мешает")
func replayFollowsTheSound() {
    var log = RunLog(), text = ""
    let origin = GeoPoint(lat: 18.8, lon: 98.95)
    // 10 секунд звука на 30 метрах, звонок на 60 метров без звука, ещё 10 секунд звука.
    let steps: [(t: Double, x: Double)] = (0...10).map { (Double($0), Double($0) * 3) } + [(10, 60), (10, 90)] + (1...10).map { (10 + Double($0), 90 + Double($0) * 3) }
    for s in steps { text += log.add(.init(time: s.t, position: P2(s.x, 0), genre: .industrialRock, distance: s.x, moving: s.t, gates: 1), origin: origin) }
    let back = RunLog(text: text + "p 21 12")
    #expect(back.origin.lat == origin.lat && back.points.count == steps.count)
    #expect(back.position(at: 4.5)!.x == 13.5)
    #expect(back.position(at: 15.5)!.x == 106.5)
    #expect(back.position(at: 99)!.x == 120)
    #expect(back.points[back.index(at: 15.5)!].genre == .industrialRock)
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
    #expect(panel.level == .mid); #expect((0.4...1.1).contains(try #require(up.first).at), "через полсекунды, а не сразу")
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
    for h in hold(&g, 2, { _ in gravity(-70) }) + hold(&g, 2, { _ in gravity(-10) }) { panel.held(h.hold) }; #expect(panel.level == .mid)
    panel.lock(true); #expect(panel.level == .top); panel.pull(to: .mid); #expect(panel.level == .top, "без камеры играем по карте")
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
