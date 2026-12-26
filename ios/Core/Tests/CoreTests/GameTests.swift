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

@Test(arguments: routes.keys.sorted(), [UInt64(1), 2, 3]) func beginnerCanMakeItToEveryRareNoteOnTheMap(route: String, seed: UInt64) throws {
    let n = try park(); var me = Runner(n, through: routes[route]!), run = Run(network: n, seed: seed, start: me.position), seen: [Int: Rare] = [:], missed: [Int: Double] = [:]
    // Бежим своим маршрутом. Если по пути нота не попалась, она просто исчезает.
    while run.elapsed < 27 * 60 {
        me.advance(beginnerPace * step); let was = Set(run.rares.map(\.id)), got = run.move(to: me.position, dt: step)
        for r in run.visibleRares where seen[r.id] == nil {
            seen[r.id] = r
            let life = (r.expires - r.born) / 60; #expect((8...12).contains(life))
            // Настоящая проверка: свернуть к ноте прямо сейчас и добежать в темпе новичка.
            var detour = Runner(n, through: [me.position, r.position]), chase = run, caught = false, t = 0.0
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

@Test func missingARareNoteCostsNothing() throws {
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
    print("GPS \(noise) м: собрано \(got) из \(there)"); #expect(Double(got) > Double(there) * 0.8)
}

@Test func standingWithJitteryGPSGoesNowhere() throws {
    let n = try park(), p = Runner(n, through: routes["Ang Kaew"]!).position; var t = GroundTrack(at: p), run = Run(network: n, seed: 1, start: p), r = SeededRandom(9)
    for i in 0..<(3 * 60 * 10) {
        if i % 10 == 0 { t.fix(p + P2(r.unit() - 0.5, r.unit() - 0.5) * 14, accuracy: 8, speed: 0, course: nil, network: n) }
        t.advance(0.1); _ = run.move(to: t.position, dt: 0.1)
    }
    #expect(run.distance < 15); #expect(run.score == 0)
}
