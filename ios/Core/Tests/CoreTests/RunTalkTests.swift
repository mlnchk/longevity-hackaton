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
@Test func sideThatMayLeadToEitherGenreIsNotNamed() throws {
    var j = try Jog(); j.go(30); approach(&j, id: 1, [.init(.left, .hyperpop, mixed: true), .init(.right, .garageRock)]); #expect(j.ids(.fork) == ["fork-right-garage"])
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
    var j = try Jog(.denied); j.go(30); j.talk.passed(); j.go(30); var d = 230.0; j.go(6) { d -= 0.7; $0.arch = .init(id: 1, distance: d) }; j.go(60) { d -= 0.7; $0.arch = .init(id: 1, distance: d, closing: false) }; #expect(j.ids(.arch).isEmpty)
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

/// Бежит куда глаза глядят и собирает развилки, как их видит игра.
func crossings(_ n: PathNetwork, near p: P2, seed: UInt64, metres: Double) -> [(run: Run, c: Crossing)] {
    var me = Wanderer(n, near: p, seed: seed, edge: 350, straight: 0.5), run = Run(network: n, seed: seed, start: me.position, genres: GenreSet(around: .funk)), out: [(Run, Crossing)] = []
    while run.distance < metres { me.advance(1); _ = run.move(to: me.position, dt: 0.35); if let c = run.crossing(), c.distance < 40, out.last?.1.id != c.id { out.append((run, run.proven(c))) } }
    return out
}
/// Путь после развилки: первая точка уже выбрана, дальше на каждом перекрёстке прямо, а с `r` наугад. Назад не поворачивает.
private func onward(_ n: PathNetwork, from fork: Int, to first: Int, metres: Double, _ r: inout SeededRandom, straight: Double) -> [P2] {
    var a = fork, b = first, out = [n.nodes[a], n.nodes[b]], gone = simd_distance(out[0], out[1])
    while gone < metres {
        let into = simd_normalize(n.nodes[b] - n.nodes[a] + P2(1e-9, 0)), next = Array(Set(n.edges[b].map(\.to).filter { $0 != a })).sorted(); guard !next.isEmpty else { break }
        let ahead = next.max { simd_dot(simd_normalize(n.nodes[$0] - n.nodes[b]), into) < simd_dot(simd_normalize(n.nodes[$1] - n.nodes[b]), into) }!
        (a, b) = (b, r.unit() < straight ? ahead : next[min(next.count - 1, Int(r.unit() * Double(next.count)))]); gone += simd_distance(out.last!, n.nodes[b]); out.append(n.nodes[b])
    }
    return out
}
/// Бежит по линии обычным бегом и возвращает первую пройденную арку.
private func firstArch(_ run: Run, along line: [P2]) -> (gate: Gate, at: Double)? {
    var run = run, s = 0.0; let all = zip(line, line.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
    while s < all { s += 1; if let g = run.move(to: Run.point(line, at: s), dt: 0.35).first { return (g, s) } }
    return nil
}
@Test(arguments: ["старый город", "кампус"]) func announcedSideReallyLeadsToThatGenre(name: String) throws {
    let city = name != "кампус", n = city ? try block() : try park(); var right = 0, wrong = 0, unsure = 0, straight = (same: 0, all: 0), any = (same: 0, all: 0), sides: [Side: Int] = [:], r = SeededRandom(5)
    for seed in UInt64(1)...12 { for (run, c) in crossings(n, near: city ? P2(-150, -150) : P2(45, -60), seed: seed, metres: 2500) {
        guard c.arriving == nil, let p = run.trail.last, let f = run.forks.first(where: { id($0.position) == c.id }), let node = n.node[f.position], let came = arrival(run, f) else { continue }
        let before = n.reach(from: p).route(to: f.position); guard zip(before, before.dropFirst()).reduce(0, { $0 + simd_distance($1.0, $1.1) }) < c.distance + 15 else { continue }
        for e in c.exits {
            if e.mixed { unsure += 1; continue }
            let zone: ClosedRange<Double> = e.side == .left ? 0.6...2.5 : e.side == .right ? -2.5...(-0.6) : -0.6...0.6
            let picked = f.exits.filter { zone.contains(angleDiff($0.direction, came)) }; guard picked.count == 1 else { continue }
            let next = Set(n.edges[node].map(\.to)).sorted().min { a, b in func off(_ k: Int) -> Double { let d = n.nodes[k] - f.position; return abs(angleDiff(atan2(d.y, d.x), picked[0].direction)) }; return off(a) < off(b) }!
            // Независимо от поиска игры: ближайшая арка, к которой с этого выхода бегут не назад через развилку.
            let reach = n.reach(from: n.nodes[next]), ways = run.gates.values.sorted { $0.id < $1.id }.map { (d: reach.distance(to: $0.position) ?? .infinity, line: reach.route(to: $0.position)) }
            guard let way = ways.filter({ w in w.d < 450 && !w.line.contains { simd_distance($0, f.position) < 2 } }).min(by: { $0.d < $1.d }), way.line.count > 1 else { continue }
            var line = before + way.line; let tail = line.suffix(2), dir = simd_normalize(tail.last! - tail.first! + P2(1e-9, 0)); line.append(line.last! + dir * 15)
            guard let met = firstArch(run, along: line) else { continue }
            sides[e.side, default: 0] += 1; if met.gate.genre == e.genre { right += 1 } else { wrong += 1; print("не то: \(f.position) \(e.side) обещали \(e.genre) через \(Int(e.distance)) м, встретили \(met.gate.genre) через \(Int(met.at - c.distance)) м, \(run.gates[met.gate.id] == nil ? "новая арка, раскладка сменилась" : "стояла и раньше, от дороги \(Int(way.line.map { simd_distance($0, met.gate.position) }.min()!)) м"), после прошлой арки \(Int(run.sinceArch)) м") }
            // Для сведения: не зная про арку, прямо и наугад.
            if let g = firstArch(run, along: before + onward(n, from: node, to: next, metres: 450, &r, straight: 1)) { straight.all += 1; if g.gate.genre == e.genre { straight.same += 1 } }
            for _ in 0..<3 { if let g = firstArch(run, along: before + onward(n, from: node, to: next, metres: 450, &r, straight: 0.5)) { any.all += 1; if g.gate.genre == e.genre { any.same += 1 } } }
        }
    } }
    print("\(name): сверено выходов \(right + wrong), жанр другой у \(wrong), без обещания \(unsure), стороны \(sides); дальше всё прямо - тот жанр \(straight.same) из \(straight.all), наугад \(any.same) из \(any.all)")
    #expect(right + wrong > 40); #expect(Double(wrong) <= Double(right + wrong) * 0.05); #expect(sides.count == 3)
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
/// Проверка обещаний идёт в фоне: пока её нет или она про другую развилку, жанр не обещан.
@Test func genreIsPromisedOnlyAfterTheCheckOfThisVeryFork() throws {
    let all = crossings(try park(), near: P2(45, -60), seed: 1, metres: 2500).map(\.c), named = all.filter { $0.exits.contains { !$0.mixed } }
    let c = try #require(named.first), other = try #require(named.first { $0.id != c.id })
    func promised(_ c: Crossing) -> [Genre] { c.exits.filter { !$0.mixed }.map(\.genre) }
    #expect(promised(c.promising(nil)).isEmpty); #expect(promised(c.promising(other)).isEmpty); #expect(promised(c.promising(c)) == promised(c))
    // Пока проверка шла, раскладка сменилась: та же развилка, но арки уже другие.
    let moved = Crossing(id: c.id, distance: c.distance, exits: c.exits.map { .init($0.side, $0.genre, distance: $0.distance, mixed: false, via: $0.via, arch: $0.arch + P2(40, 0)) }, arriving: nil, way: c.way)
    #expect(!moved.settled(by: c)); #expect(promised(moved.promising(c)).isEmpty)
}
/// Двадцать минут по настоящим улицам с настоящей раскладкой арок: сколько она говорит и нет ли длинных серий.
@Suite struct RunTalkOnTheMapTests {
    struct Talk { var minutes = 0.0, lines: [(at: Double, line: RunTalk.Line)] = [], arches: [Double] = [], forks = 0, named = 0, proofs: [Double] = [] }
    static func jog(_ n: PathNetwork, from p: P2, seed: UInt64, speed: Double, edge: Double, straight: Double = 0.6) throws -> Talk {
        var me = Wanderer(n, near: p, seed: seed, edge: edge, straight: straight), j = try Jog(); j.talk = RunTalk(try runLines(), seed: seed); j.talk.microphone = .allowed
        var run = Run(network: n, seed: seed, start: me.position, genres: GenreSet(around: .funk)), t = Talk(minutes: 20), proof: Crossing?, named: Set<Int> = []
        for i in 0..<Int(20 * 60 / 0.25) {
            me.advance(speed * 0.25); if !run.move(to: me.position, dt: 0.25).isEmpty { t.arches.append(j.m.time); j.talk.passed() }
            if i % 2 == 0 {
                j.m.crossing = run.crossing()
                if let c = j.m.crossing, c.distance < 50 {
                    // Проверка идёт в фоне: ответ виден только со следующего взгляда на развилку, через полсекунды.
                    j.m.crossing = c.promising(proof); if j.m.crossing!.exits.contains(where: { !$0.mixed }), named.insert(c.id).inserted { t.named += 1 }
                    if !c.settled(by: proof) { if proof?.id != c.id { t.forks += 1 }; let at = ContinuousClock.now; proof = run.proven(c); t.proofs.append((ContinuousClock.now - at) / .milliseconds(1)) }
                }
            }
            j.m.speed = speed; j.m.genre = run.genre; j.m.arch = run.ahead.map { .init(id: $0.gate.id, distance: $0.distance, closing: $0.closing) }; j.m.nearest = run.gates.values.map { simd_distance($0.position, me.position) }.min(); j.go(0.25)
        }
        t.lines = j.said.map { ($0.at, $0.line) }; return t
    }
    @Test(arguments: ["старый город", "кампус"]) func sheGuidesWithoutBecomingANavigator(name: String) throws {
        let city = name != "кампус", n = city ? try block() : try park(), from = city ? P2(-150, -150) : P2(45, -60); var perMinute: [Double] = [], crowd: [Int] = [], late = 0
        for (seed, speed) in [(UInt64(1), 2.2), (2, 2.8), (3, 2.8), (4, 2.8), (5, 3.4)] {
            let t = try Self.jog(n, from: from, seed: seed, speed: speed, edge: 350), kinds = Dictionary(grouping: t.lines, by: \.line.kind).mapValues(\.count)
            let at = t.lines.map(\.at), busiest = at.map { a in at.filter { (a..<a + 60).contains($0) }.count }.max() ?? 0
            let silence = zip(at, at.dropFirst()).map { $1 - $0 }.max() ?? 0
            perMinute.append(Double(at.count) / t.minutes); crowd.append(busiest)
            // Одна реплика на запись, до четырёх секунд каждая.
            for l in t.lines { let end = l.at + 4 * Double(l.line.ids.count); for a in t.arches where l.at < a + 11.5 && end > a - 8 { late += 1 } }
            print("\(name) \(speed) м/с: арок \(t.arches.count), развилок \(t.forks), с названным жанром \(t.named) (проверок \(t.proofs.count), до \(Int(t.proofs.max() ?? 0)) мс), реплик \(at.count), в минуту \(String(format: "%.1f", Double(at.count) / t.minutes)), больше всего за минуту \(busiest), самая длинная тишина \(Int(silence)) с,", kinds.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: " "))
        }
        print("\(name): задето тишины у арок \(late)")
        #expect(perMinute.allSatisfy { $0 < 2.5 }); #expect(crowd.allSatisfy { $0 <= 4 }); #expect(late <= 2)
    }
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
