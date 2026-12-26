import Foundation
import simd
import Testing
@testable import Core

func runLines() throws -> [Remark] {
    let u = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../App/Resources/samantha/run-lines.json")
    return try JSONDecoder().decode([Remark].self, from: Data(contentsOf: u))
}
/// Пробежка по событиям: каждая реплика длится 4 секунды, на вопрос отвечают через 8.
struct Jog {
    var talk: RunTalk, m = RunTalk.Moment(time: 0, distance: 0, speed: 2.8), said: [(at: Double, metres: Double, line: RunTalk.Line)] = [], asksForMicrophone: [Double] = []
    var until = -1.0, answer: RunTalk.Breath? = .easy, answerAt: Double?, drops: [Double] = []
    init(_ mic: RunTalk.Microphone = .allowed) throws { talk = RunTalk(try runLines(), seed: 7); talk.microphone = mic }
    mutating func go(_ seconds: Double, _ change: (inout RunTalk.Moment) -> Void = { _ in }) {
        for _ in 0..<Int(seconds / 0.25) {
            m.time += 0.25; change(&m); m.distance += m.speed * 0.25; m.speaking = m.time < until
            if let a = answerAt, m.time > a { answerAt = nil; if let answer { talk.heard(answer) } }
            switch talk.next(m) {
            case .say(let l): said.append((m.time, m.distance, l)); until = m.time + 4 * Double(l.ids.count); if l.kind == .ask { answerAt = until + 8; until += 8 }
            case .requestMicrophone: asksForMicrophone.append(m.time)
            case nil: break
            }
        }
    }
    func ids(_ k: RunTalk.Kind) -> [String] { said.filter { $0.line.kind == k }.flatMap(\.line.ids) }
}

@Test func halfHourRunHearsEveryHalfKilometreWithThePaceOnWholeOnes() throws {
    var j = try Jog(); j.go(30 * 60)
    print(j.said.map { "\(Int($0.at / 60)):\(String(format: "%02d", Int($0.at) % 60)) \($0.line.ids.joined(separator: "+"))" }.joined(separator: "  "))
    // 2,8 м/с - это 5:57 на километр.
    #expect(Array(j.ids(.distance).prefix(5)) == ["km-0-5", "km-1", "pace-6-00", "km-1-5", "km-2"]); #expect(j.ids(.distance).filter { $0.hasPrefix("km") }.count == 10)
    #expect(j.ids(.ask).count == 2); #expect(j.ids(.answer).allSatisfy { $0.hasPrefix("talk-easy") }); #expect(j.ids(.answer).count == 2); #expect(j.ids(.joke).count <= 3)
    let extra = j.said.filter { ![.distance, .fork, .answer].contains($0.line.kind) }.map(\.at)
    for (a, b) in zip(extra, extra.dropFirst()) { #expect(b - a >= 120) }
}
@Test func paceIsKeptQuietForWalkersAndSprinters() throws {
    for v in [1.2, 5.0] { var j = try Jog(); j.go(2100 / v) { $0.speed = v }; #expect(j.ids(.distance).contains("km-2")); #expect(!j.ids(.distance).contains { $0.hasPrefix("pace") }) }
}
@Test func standingAtTheLightsDoesNotSpoilThePace() throws {
    var j = try Jog(); j.go(180); j.go(120) { $0.speed = 0; $0.gait = .standing }; j.go(200) { $0.speed = 2.8; $0.gait = .running }
    #expect(j.ids(.distance).contains("pace-6-00"))
}

/// Подбегает к развилке с 90 метров.
func approach(_ j: inout Jog, id: Int, _ exits: [Crossing.Exit], busy: Bool = false) {
    var d = 90.0; j.go(90 / 2.8) { d -= $0.speed * 0.25; $0.crossing = Crossing(id: id, distance: d, exits: exits); $0.busy = busy }; j.m.crossing = nil; j.m.busy = false
}
@Test func forkIsAnnouncedAboutEightSecondsAhead() throws {
    var j = try Jog(); j.go(30); approach(&j, id: 1, [.init(.left, .funk), .init(.straight, .hyperpop), .init(.right, .garageRock)])
    let f = try #require(j.said.last { $0.line.kind == .fork }); #expect(f.line.ids == ["fork-straight-hyperpop", "fork-right-garage"])
    let left = 90 - (f.at - 30) * 2.8; #expect((25...45).contains(left))
}
@Test func forkWhereNothingChangesIsNotWorthAWord() throws {
    var j = try Jog(); j.go(30); approach(&j, id: 1, [.init(.left, .funk), .init(.right, .funk)]); #expect(j.ids(.fork).isEmpty)
    // В обе стороны одно и то же: выбирать не из чего.
    approach(&j, id: 2, [.init(.left, .hyperpop), .init(.right, .hyperpop)]); #expect(j.ids(.fork).isEmpty)
}
@Test func archBeforeTheForkCountsAsWhatIsPlaying() throws {
    // Играет funk, но до развилки ещё арка hyperpop: прямо музыка не сменится, а налево - вернётся funk.
    var j = try Jog(), d = 60.0; j.go(30); j.go(20) { d -= $0.speed * 0.25; $0.crossing = d > 0 ? Crossing(id: 1, distance: d, exits: [.init(.left, .funk), .init(.straight, .hyperpop)], arriving: .hyperpop) : nil }
    #expect(j.ids(.fork) == ["fork-left-funk"])
}
@Test func denseStreetsDoNotTurnHerIntoANavigator() throws {
    var j = try Jog(); for i in 0..<40 { var d = 50.0; j.go(50 / 2.8) { d -= $0.speed * 0.25; $0.crossing = Crossing(id: i, distance: d, exits: [.init(.left, .hyperpop), .init(.straight, .orchestral)]) } }
    let at = j.said.filter { $0.line.kind == .fork }.map(\.at); print("развилок 40, сказано \(at.count) за \(Int(j.m.time / 60)) мин, всего реплик \(j.said.count)")
    for (a, b) in zip(at, at.dropFirst()) { #expect(b - a >= 75) }; #expect((5...10).contains(at.count))
    // И при этом дистанция и вопрос про дыхание не пропадают.
    #expect(j.ids(.distance).filter { $0.hasPrefix("km") }.count >= 3); #expect(j.ids(.ask).count >= 1)
}
@Test func soloIsNotInterruptedExceptForAFork() throws {
    var j = try Jog(); j.go(170); let n = j.said.count
    // Соло 14 секунд приходится на полкилометра.
    j.go(14) { $0.busy = true }; #expect(j.said.count == n); j.go(6) { $0.busy = false }; #expect(j.said.last?.line.ids == ["km-0-5"])
    approach(&j, id: 9, [.init(.left, .hyperpop), .init(.right, .funk)], busy: true); #expect(j.ids(.fork) == ["fork-left-hyperpop"])
}
@Test func soloAfterSoloStillLetsTheDistanceThrough() throws {
    var j = try Jog(); j.go(6 * 60) { $0.busy = $0.time > 30 }
    #expect(j.ids(.distance).contains("km-0-5")); #expect(j.ids(.distance).contains("km-1"))
}
@Test func lateForkIsDroppedNotSaidAfterTheTurn() throws {
    var j = try Jog(); j.go(30)
    // Пока она говорила, до развилки осталось 10 метров.
    var d = 45.0; j.go(13) { d -= $0.speed * 0.25; $0.crossing = d > 0 ? Crossing(id: 3, distance: d, exits: [.init(.left, .hyperpop)]) : nil; $0.speaking = false; }
    var k = try Jog(); k.go(30); k.until = k.m.time + 13; d = 45; k.go(20) { d -= $0.speed * 0.25; $0.crossing = d > 0 ? Crossing(id: 3, distance: d, exits: [.init(.left, .hyperpop)]) : nil }
    #expect(j.ids(.fork).count == 1); #expect(k.ids(.fork).isEmpty)
}
@Test func deniedMicrophoneEndsQuestionsAndNothingElse() throws {
    var j = try Jog(.unknown); j.go(170); #expect(j.asksForMicrophone.isEmpty)
    j.go(120); #expect(!j.asksForMicrophone.isEmpty); #expect(j.ids(.ask).isEmpty)
    j.talk.microphone = .denied; let n = j.asksForMicrophone.count; j.go(20 * 60)
    #expect(j.asksForMicrophone.count == n); #expect(j.ids(.ask).isEmpty); #expect(j.ids(.distance).contains("km-2")); #expect(!j.ids(.joke).isEmpty)
}
@Test func voiceOffMeansNoQuestionsAndNoBacklogLater() throws {
    var j = try Jog(.unknown); j.talk.voice = false; j.go(15 * 60); #expect(j.said.isEmpty); #expect(j.asksForMicrophone.isEmpty)
    j.talk.voice = true; j.go(5); #expect(!j.ids(.distance).contains { $0.hasPrefix("km-2") })
}
@Test func questionComesAfterThreeEvenMinutesAndTheAnswerFollows() throws {
    for (b, tag) in [(RunTalk.Breath.easy, "talk-easy"), (.hard, "talk-hard"), (.none, "talk-none")] {
        var j = try Jog(); j.answer = b; j.go(6 * 60)
        let q = try #require(j.said.first { $0.line.kind == .ask }); #expect(q.at > 180); #expect(j.ids(.answer).first?.hasPrefix(tag) == true)
    }
    // Микрофон не ответил: она не ждёт вечно.
    var j = try Jog(); j.answer = nil; j.go(12 * 60); #expect(j.ids(.answer).isEmpty); #expect(j.ids(.distance).contains("km-1-5"))
}
@Test func fasterStepBringsTheSecondQuestionSooner() throws {
    func second(_ faster: Bool) throws -> Double { var j = try Jog(); j.go(5 * 60); j.go(15 * 60) { $0.cadence = faster ? 176 : 160 }; let a = j.said.filter { $0.line.kind == .ask }.map(\.at); #expect(a.count == 2); return a[1] - a[0] }
    let quick = try second(true), usual = try second(false); print("второй вопрос: быстрее \(Int(quick)) с, ровно \(Int(usual)) с"); #expect(quick < 300); #expect(usual >= 480)
}
@Test func walkingBreakGetsAKindWordAndAWelcomeBack() throws {
    var j = try Jog(.denied); j.go(150); j.go(180) { $0.gait = .walking; $0.speed = 1.3; $0.cadence = 100 }; j.go(60) { $0.gait = .running; $0.speed = 2.8; $0.cadence = 160 }
    #expect(j.ids(.start).count == 1); #expect(j.ids(.walk).count == 1); #expect(j.ids(.back).count == 1); #expect(j.talk.finish()?.kind == .finish); #expect(j.talk.finish() == nil)
    var short = try Jog(); short.go(20); #expect(short.talk.finish() == nil)
}

// MARK: арки

extension Jog {
    /// Бежит `metres` метров, арки через каждые `every`, первая через 150.
    mutating func through(_ metres: Double, every: Double = 300, _ change: (inout RunTalk.Moment) -> Void = { _ in }) {
        let end = m.distance + metres; var next = m.distance + 150, id = 1
        while m.distance < end {
            go(0.25) { change(&$0); $0.arch = .init(id: id, distance: next - $0.distance) }
            if m.distance >= next { talk.passed(); drops.append(m.time); next += every; id += 1 }
        }
    }
    /// Реплика длится 4 секунды на запись, вопрос вместе с ответом дольше.
    func sounds(at t: Double) -> Bool { said.contains { $0.at < t && t < $0.at + 4 * Double($0.line.ids.count) + ($0.line.kind == .ask ? 8 : 0) } }
}
@Test(arguments: [2.2, 2.8, 3.6]) func musicHasTheArchToItself(speed: Double) throws {
    var j = try Jog(); j.through(4000) { $0.speed = speed }; #expect(j.drops.count > 10)
    // За двенадцать секунд до арки и первые двенадцать после неё ни слова.
    let late = j.drops.flatMap { d in stride(from: -11.5, to: 11.5, by: 0.5).filter { j.sounds(at: d + $0) }.map { "\(Int(d)) \($0)" } }; #expect(late.isEmpty)
    let asked = j.said.filter { $0.line.kind == .ask }.allSatisfy { a in j.drops.allSatisfy { !(a.at..<a.at + 29).contains($0) } }, km = j.ids(.distance).filter { $0.hasPrefix("km") }.count; print("\(speed) м/с, 4 км: отметок \(km), вопросов \(j.ids(.ask).count):", j.said.map { "\(Int($0.metres))м \($0.line.ids.joined(separator: "+"))" }.joined(separator: "  ")); #expect(asked)
    #expect(j.ids(.ask).count == 2); #expect(km >= 7)
}
@Test func runnerHearsOneCountdownPerArchAndWalkerBoth() throws {
    func perArch(_ v: Double, _ gait: Drive.Gait) throws -> [Int] { var j = try Jog(.denied); j.through(150 + 300 * 6 - 1) { $0.speed = v; $0.gait = gait }; let a = j.said.filter { $0.line.kind == .arch }.map(\.at); return zip(j.drops, j.drops.dropFirst()).map { x, y in a.filter { x < $0 && $0 < y }.count } }
    let run = try perArch(2.8, .running), walk = try perArch(1.2, .walking); print("реплик на арку: бегом \(run), шагом \(walk)")
    #expect(run.allSatisfy { $0 <= 1 }); #expect(run.reduce(0, +) >= 4); #expect(walk.filter { $0 == 2 }.count >= 3)
}
@Test func turningAwayFromTheArchStopsTheCountdown() throws {
    var j = try Jog(.denied); j.go(30); var d = 230.0; j.go(6) { d -= 0.7; $0.arch = .init(id: 1, distance: d) }; j.go(60) { $0.arch = nil }; #expect(j.ids(.arch).isEmpty)
}
@Test func missedMarkIsReplacedWithTheRealDistance() throws {
    // Арка встала сразу в 146 метрах: «двести» уже неправда.
    var j = try Jog(.denied); j.go(200); j.talk.passed(); j.go(20); var d = 146.0
    j.go(10) { d -= 0.7; $0.arch = .init(id: 5, distance: d) }
    let l = try #require(j.said.last { $0.line.kind == .arch }), left = d + j.m.distance - l.metres, n = try #require(l.line.remarks[0].text.split { !$0.isNumber }.first.flatMap { Double($0) })
    #expect(abs(n - left) <= 6, "сказано \(n), осталось \(left)"); #expect((110...150).contains(n))
}
@Test func forkBehindTheArchIsNotPromisedYet() throws {
    var j = try Jog(.denied), d = 90.0; j.go(30); j.go(30) { d -= 0.7; $0.crossing = d > 0 ? Crossing(id: 1, distance: d, exits: [.init(.left, .hyperpop), .init(.right, .garageRock)]) : nil; $0.arch = .init(id: 1, distance: max(1, d - 5)) }
    #expect(j.ids(.fork).isEmpty)
}
@Test func dropGetsAWordOnlyNowAndThen() throws {
    var j = try Jog(.denied); j.through(150 + 300 * 8); let n = j.said.filter { $0.line.kind == .drop }.count; print("дропов \(j.drops.count), похвал \(n)"); #expect((2...3).contains(n))
}

// MARK: настоящие улицы

/// Бежит по маршруту и собирает развилки, как их видит игра.
func crossings(_ n: PathNetwork, _ route: [P2], home: Genre) -> [(run: Run, heading: Double, c: Crossing)] {
    var me = Runner(n, through: route), run = Run(network: n, seed: 1, start: me.position, home: home), out: [(Run, Double, Crossing)] = []
    while me.at < me.length { me.advance(1); _ = run.move(to: me.position, dt: 0.35); if let c = run.crossing(), c.distance < 40, out.last?.2.id != c.id, let h = run.heading { out.append((run, h, c)) } }
    return out
}
@Test(arguments: ["старый город", "кампус"]) func announcedSideReallyLeadsToThatGenre(name: String) throws {
    let city = name != "кампус", n = city ? try block() : try park(), route = city ? [P2(-150, -150), P2(150, -100), P2(160, 150), P2(-120, 170), P2(-150, -150)] : routes["Ang Kaew"]!
    let all = crossings(n, route, home: .funk); var right = 0, wrong = 0, sides: [Side: Int] = [:]
    for (run, _, c) in all { for e in c.exits {
        // Независимо от поиска: сворачиваем на эту сторону по развилкам карты и смотрим первую арку.
        guard let f = run.forks.first(where: { id($0.position) == c.id }), let came = arrival(run, f) else { continue }
        let zone: ClosedRange<Double> = e.side == .left ? 0.6...2.5 : e.side == .right ? -2.5...(-0.6) : -0.6...0.6
        let picked: [Fork.Exit] = f.exits.filter { zone.contains(angleDiff($0.direction, came)) }
        // Переносим бегуна прямо на развилку, чтобы арки до неё не считались.
        var there = run; for q in [f.position + P2(900, 0), f.position] { _ = there.move(to: q, dt: 1) }
        guard picked.count == 1, let g = meet(turn(onto: picked[0], of: f, n, far: 90), in: there) else { continue }
        sides[e.side, default: 0] += 1
        if g.gate.genre == e.genre { right += 1 } else { wrong += 1; print("не то: \(f.position) \(e.side) обещали \(e.genre), встретили \(g.gate.genre) через \(Int(g.at)) м") }
    } }
    print("\(name): развилок \(all.count), сверено выходов \(right + wrong), жанр другой у \(wrong), стороны \(sides)")
    #expect(right + wrong > 10); #expect(Double(wrong) <= Double(right + wrong) * 0.05); #expect(sides.count == 3)
}
private func id(_ p: P2) -> Int { Int((p.x * 2).rounded()) &* 1_000_003 &+ Int((p.y * 2).rounded()) }
/// Направление, с которым бегун вбежит в развилку: от ближайшего к нему выхода через неё.
private func arrival(_ r: Run, _ f: Fork) -> Double? {
    guard let p = r.trail.last, let e = f.exits.min(by: { simd_distance($0.at, p) < simd_distance($1.at, p) }) else { return nil }
    let d = f.position - e.at; return atan2(d.y, d.x)
}
@Test func sheStaysQuietUntilTheDirectionIsClear() throws {
    let n = try block(); var run = Run(network: n, seed: 1, start: P2(-150, -150), home: .funk)
    _ = run.move(to: P2(-150, -150), dt: 1); #expect(run.crossing() == nil)
    // Топчется на месте: GPS гуляет, направления нет.
    for k in 0..<30 { _ = run.move(to: P2(-150, -150) + P2(cos(Double(k) * 2.1), sin(Double(k) * 2.1)) * 3, dt: 1) }; #expect(run.heading == nil)
}
@Test func runInTheOldCityWithArchesSolosAndForks() throws {
    let n = try block(); var me = Runner(n, through: [P2(-150, -150), P2(150, -100), P2(160, 150), P2(-120, 170), P2(-150, -150)]), run = Run(network: n, seed: 1, start: me.position, home: .funk), j = try Jog(), soloEnds = -1.0
    j.go(20 * 60) { m in
        me.advance(2.6 * 0.25); m.speed = 2.6
        for _ in run.move(to: me.position, dt: 0.25) { soloEnds = m.time + 14 }
        m.busy = m.time < soloEnds; m.genre = run.genre; if Int(m.time * 4) % 2 == 0 { m.crossing = run.crossing() }
    }
    let kinds = Dictionary(grouping: j.said, by: \.line.kind).mapValues(\.count); print("старый город, 20 минут:", kinds, j.said.map { "\(Int($0.at)) \($0.line.ids.joined(separator: "+"))" }.joined(separator: "  "))
    #expect(j.ids(.distance).filter { $0.hasPrefix("km") }.count >= 5); #expect((3...14).contains(kinds[.fork] ?? 0)); #expect(j.said.count <= 28)
}

@Test func buttonsForTryingItOutSpeakAtOnceAndAsOftenAsAsked() throws {
    var j = try Jog(); j.go(10)
    func ids(_ a: RunTalk.Act?) -> [String] { if case .say(let l) = a { l.ids } else { [] } }
    #expect(ids(j.talk.now(.fork)) == ["fork-left-\(Genre.allCases.filter { $0 != .funk }[0].word)", "fork-right-\(Genre.allCases.filter { $0 != .funk }[1].word)"]); #expect(ids(j.talk.now(.distance)) == ["km-0-5"])
    for _ in 0..<9 {
        #expect(ids(j.talk.now(.ask)).first?.hasPrefix("talk-ask") == true); j.go(1); j.talk.heard(.hard); j.said = []; j.go(1)
        #expect(j.ids(.answer).first?.hasPrefix("talk-hard") == true); j.go(5)
    }
    j.talk.microphone = .unknown; #expect(j.talk.now(.ask) == .requestMicrophone)
}
