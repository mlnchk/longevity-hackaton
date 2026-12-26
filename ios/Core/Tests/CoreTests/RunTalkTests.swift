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
    // Приветствие на старте не в счёт: первый вопрос приходит через две минуты бега.
    let extra = j.said.filter { ![.distance, .fork, .answer, .start].contains($0.line.kind) }.map(\.at)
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
@Test func surpriseBehindATurnIsCalledASurpriseAndNeverByItsGenre() throws {
    var j = try Jog(); j.go(30); approach(&j, id: 1, [.init(.left, .hyperpop), .init(.straight, .orchestral), .init(.right, .garageRock, surprise: true)]); #expect(j.ids(.fork) == ["fork-left-hyperpop", "fork-right-surprise"])
    // Настоящий жанр совпал с тем, что играет, или с соседним выходом: всё равно сюрприз, молчание его бы выдало.
    for (id, g) in [Genre.funk, .hyperpop].enumerated() { var j = try Jog(); j.go(30); approach(&j, id: id, [.init(.left, .hyperpop), .init(.right, g, surprise: true)]); #expect(j.ids(.fork) == ["fork-left-hyperpop", "fork-right-surprise"]) }
}
@Test func surpriseArchKeepsItsSecretUntilTheRunnerIsThrough() throws {
    var j = try Jog(.denied); j.go(200); j.talk.passed(); j.go(20); var d = 230.0
    j.go(230 / 2.8) { d -= 0.7; $0.arch = .init(id: 5, distance: max(0, d), surprise: true) }; j.m.arch = nil
    let before = j.said.filter { $0.line.kind == .arch }; #expect(!before.isEmpty); #expect(before.allSatisfy { $0.line.ids[0].hasPrefix("surprise") })
    let words = Genre.allCases.map(\.word) + ["funk", "pop", "rock", "orchestra", "industrial", "garage"]; #expect(try runLines().filter { $0.id.contains("surprise") }.allSatisfy { r in !words.contains { r.text.lowercased().contains($0) } })
    // Вторая арка подряд: обычную он не похвалил бы, а сюрприз не оставляет без слова. Дроп при этом звучит один.
    let at = j.m.time; j.talk.passed(surprise: true); j.go(25); let r = try #require(j.said.last); #expect(r.line.ids[0].hasPrefix("reveal")); #expect(r.at - at >= 12)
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
    var j = try Jog(.unknown); j.go(110); #expect(j.asksForMicrophone.isEmpty)
    j.go(120); #expect(!j.asksForMicrophone.isEmpty); #expect(j.ids(.ask).isEmpty)
    j.talk.microphone = .denied; let n = j.asksForMicrophone.count; j.go(20 * 60)
    #expect(j.asksForMicrophone.count == n); #expect(j.ids(.ask).isEmpty); #expect(j.ids(.distance).contains("km-2")); #expect(!j.ids(.joke).isEmpty)
}
@Test func voiceOffMeansNoQuestionsAndNoBacklogLater() throws {
    var j = try Jog(.unknown); j.talk.voice = false; j.go(15 * 60); #expect(j.said.isEmpty); #expect(j.asksForMicrophone.isEmpty)
    j.talk.voice = true; j.go(5); #expect(!j.ids(.distance).contains { $0.hasPrefix("km-2") })
}
@Test func questionComesAfterTwoEvenMinutesAndTheAnswerFollows() throws {
    for (b, tag) in [(RunTalk.Breath.easy, "talk-easy"), (.hard, "talk-hard"), (.none, "talk-none")] {
        var j = try Jog(); j.answer = b; j.go(6 * 60)
        let q = try #require(j.said.first { $0.line.kind == .ask }); #expect((120...150).contains(q.at)); #expect(j.ids(.answer).first?.hasPrefix(tag) == true)
    }
    // Микрофон не ответил: она не ждёт вечно.
    var j = try Jog(); j.answer = nil; j.go(12 * 60); #expect(j.ids(.answer).isEmpty); #expect(j.ids(.distance).contains("km-1-5"))
}
@Test func beginnerWhoRunsAMinuteAndWalksAMinuteAndAHalfIsAskedWhileRunning() throws {
    var j = try Jog()
    for _ in 0..<5 {
        for (seconds, gait, speed) in [(60.0, Drive.Gait.running, 2.6), (90, .walking, 1.3)] {
            j.go(seconds) { $0.gait = gait; $0.speed = speed }
        }
    }
    let asked = j.said.filter { $0.line.kind == .ask }.map(\.at), first = try #require(asked.first); #expect(first < 7 * 60)
    // Спрашивает на бегу, а не на шаге и не с первых шагов после отдыха.
    #expect(asked.allSatisfy { (40...60).contains($0.truncatingRemainder(dividingBy: 150)) })
}
@Test func phoneInThePocketWithoutTheMicrophoneStillHearsTheRest() throws {
    // Запрос с погашенным экраном показать нельзя, поэтому ответа на него нет всю пробежку.
    var j = try Jog(.unknown); j.go(20 * 60); #expect(!j.asksForMicrophone.isEmpty); #expect(!j.ids(.joke).isEmpty); #expect(j.ids(.distance).contains("km-2"))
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

// MARK: соло-арки

/// Соло-арки каждые `every` метров, первая через 120. Возвращает, когда их пробежали.
private func solos(_ j: inout Jog, _ metres: Double, every: Double, playing: Double = 0) -> [Double] {
    let end = j.m.distance + metres; var next = j.m.distance + 120, at: [Double] = []
    while j.m.distance < end { j.go(0.25) { $0.solo = max(0, next - $0.distance); let t = $0.time; $0.busy = at.last.map { t - $0 < playing } ?? false }; if j.m.distance >= next { j.talk.passedSolo(); at.append(j.m.time); next += every } }
    return at
}
@Test func soloArchIsNeverAnnouncedAndGetsAShortSilence() throws {
    var j = try Jog(); let at = solos(&j, 5000, every: 160); #expect(at.count > 25); #expect(j.ids(.arch).isEmpty)
    #expect(at.flatMap { a in stride(from: -3.5, to: 7.5, by: 0.5).filter { j.sounds(at: a + $0) } }.isEmpty)
    // Короткая тишина остальному не мешает: километры и вопросы на месте.
    #expect(j.ids(.distance).filter { $0.hasPrefix("km") }.count >= 9); #expect(j.ids(.ask).count == 2)
}
@Test func wordAfterASoloIsRareAndWaitsForTheSoloToEnd() throws {
    var j = try Jog(.denied); let at = solos(&j, 2500, every: 160, playing: 20), words = j.said.filter { $0.line.kind == .solo }.map(\.at); print("соло \(at.count), слов после них \(words.count)")
    #expect(!words.isEmpty); #expect(words.count <= (at.count + 3) / 4); #expect(words.allSatisfy { w in at.last { $0 < w }.map { w - $0 >= 19 } ?? false })
}

/// Арка стоит в 28 метрах за углом. Пока бегун поворачивает, курс у него старый, и две секунды ближайшей кажется другая, в ста метрах.
@Test func cornerDoesNotMakeHerPromiseAFarArchWhenOneIsAroundIt() throws {
    var j = try Jog(.denied); j.go(60); var d = 60.0
    while d > 0 { let turning = (22...28).contains(d); j.go(0.25) { d -= $0.speed * 0.25; $0.arch = turning ? .init(id: 2, distance: 98) : .init(id: 1, distance: max(0, d)) } }
    #expect(j.said.allSatisfy { $0.at < 60 })
    // А если он и правда свернул к дальней, про неё она скажет.
    var k = try Jog(.denied); k.go(60); d = 60
    while d > 28 { k.go(0.25) { d -= $0.speed * 0.25; $0.arch = .init(id: 1, distance: d) } }
    d = 104; while d > 60 { k.go(0.25) { d -= $0.speed * 0.25; $0.arch = .init(id: 2, distance: d) } }
    #expect(k.ids(.arch).contains { $0.hasPrefix("arch-100") })
}

// MARK: голограммы

/// Пробегает мимо голограммы: видит её с 45 метров, пробежав, больше не видит.
private func pass(_ j: inout Jog, hologram id: Int, _ side: Side?, _ change: (inout RunTalk.Moment) -> Void = { _ in }) {
    let at = j.m.distance + 60; while j.m.distance < at { j.go(0.25) { change(&$0); let d = at - $0.distance; $0.hologram = d <= 45 ? .init(id: id, distance: max(0, d), side: side) : nil } }; j.m.hologram = nil
}
/// Что она сказала про голограммы, словами.
private func words(_ j: Jog, _ k: RunTalk.Kind = .hologram) -> [String] { j.said.filter { $0.line.kind == k }.map { $0.line.remarks[0].text } }

@Test func hologramGetsOnePhraseWithTheRightSideAndNeverTheSameTwiceInARow() throws {
    var j = try Jog(.denied), sides: [Side?] = []; j.go(60)
    for i in 0..<40 { let s: Side? = [.left, .right, .right, nil, .left, .straight][i % 6]; let n = words(j).count; pass(&j, hologram: i, s); j.go(40); let new = words(j).dropFirst(n); #expect(new.count <= 1); if new.count == 1 { sides.append(s) } }
    let all = words(j); print("голограмм 40, фраз \(all.count), разных \(Set(all).count)"); #expect(all.count >= 36); #expect(Set(all).count >= 18)
    for (t, s) in zip(all, sides) { let w = t.lowercased(); #expect(!w.contains("left") || s == .left, "\(t)"); #expect(!w.contains("right") || s == .right, "\(t)") }
    #expect(all.contains { $0.contains("left") } && all.contains { $0.contains("right") })
    let plain = all.map { $0.lowercased().replacing("left", with: "*").replacing("right", with: "*") }; #expect(zip(plain, plain.dropFirst()).allSatisfy { $0 != $1 })
}
@Test func firstHologramPhraseSaysToPointThePhone() throws {
    for seed in UInt64(1)...12 { for side in [Side.left, .right, nil] {
        var j = try Jog(.denied); j.talk = RunTalk(try runLines(), seed: seed); j.talk.microphone = .denied; j.go(60); pass(&j, hologram: 1, side)
        let t = try #require(words(j).first); #expect(t.contains("Point your") || t.contains("Hold your phone up"), "\(t)")
    } }
}
@Test func hologramStaysSilentWhereTheMusicOrTheCountdownNeedsRoom() throws {
    // Сразу за голограммой арка: последние двенадцать секунд перед ней занимать нельзя.
    var j = try Jog(.denied); j.go(60); var d = 90.0; pass(&j, hologram: 1, .left) { d -= $0.speed * 0.25; $0.arch = .init(id: 1, distance: d) }
    #expect(j.said.allSatisfy { $0.line.kind != .hologram })
    // Отметка в двести метров важнее, и фраза про голограмму её не сдвигает.
    var k = try Jog(.denied); k.go(200); k.talk.passed(); k.go(60); d = 240; pass(&k, hologram: 1, .left) { d -= $0.speed * 0.25; $0.arch = .init(id: 2, distance: d) }; #expect(k.ids(.arch).first?.hasPrefix("arch-200") == true)
    // Соло-арка между бегуном и голограммой.
    var s = try Jog(.denied); s.go(60); d = 25; pass(&s, hologram: 1, .left) { d -= $0.speed * 0.25; $0.solo = max(0, d) }; #expect(words(s).isEmpty)
}
@Test func hologramTooCloseToRaiseThePhoneIsLeftAlone() throws {
    // Договорила другое, когда до голограммы осталось двадцать метров.
    var j = try Jog(.denied); j.go(60); j.until = j.m.time + 15; pass(&j, hologram: 1, .left); #expect(words(j).isEmpty)
}
@Test func openedHologramGetsAShortReactionEveryOtherTime() throws {
    var j = try Jog(.denied); j.go(60); var n: [Int] = []
    for i in 0..<10 { pass(&j, hologram: i, .left); j.talk.found(); let was = words(j, .found).count; j.go(40); n.append(words(j, .found).count - was) }
    #expect(n == [1, 0, 1, 0, 1, 0, 1, 0, 1, 0]); #expect(words(j, .found).allSatisfy { $0.split(separator: " ").count <= 4 })
    // В тишине после арки не отзывается и потом не догоняет.
    j.talk.passed(); j.talk.found(); let was = words(j, .found).count; j.go(40); #expect(words(j, .found).count == was)
}
@Test func voiceOffSilencesHologramsToo() throws {
    var j = try Jog(.denied); j.talk.voice = false; j.go(60); for i in 0..<5 { pass(&j, hologram: i, .right); j.talk.found(); j.go(20) }; #expect(j.said.isEmpty)
}
@Test func streetFullOfHologramsKeepsHerUnderFourLinesAMinute() throws {
    var j = try Jog(); j.go(30); for i in 0..<60 { pass(&j, hologram: i, .left); j.talk.found() }
    let at = j.said.map(\.at); #expect(at.allSatisfy { a in at.filter { (a..<a + 60).contains($0) }.count <= 4 }); #expect(j.ids(.distance).filter { $0.hasPrefix("km") }.count >= 6)
}

// MARK: настоящие улицы

@Test func sheStaysQuietUntilTheDirectionIsClear() throws {
    let n = try block(); var run = Run(network: n, seed: 1, start: P2(-150, -150), home: .funk)
    _ = run.move(to: P2(-150, -150), dt: 1); #expect(run.crossing() == nil)
    // Топчется на месте: GPS гуляет, направления нет.
    for k in 0..<30 { _ = run.move(to: P2(-150, -150) + P2(cos(Double(k) * 2.1), sin(Double(k) * 2.1)) * 3, dt: 1) }; #expect(run.heading == nil)
}
/// Двадцать минут по настоящим улицам с настоящей раскладкой арок: сколько она говорит и нет ли длинных серий.
@Suite struct RunTalkOnTheMapTests {
    struct Talk { var minutes = 0.0, lines: [(at: Double, line: RunTalk.Line)] = [], arches: [Double] = [], solos: [Double] = [], forks: Set<Int> = [], holograms: Set<Int> = [] }
    static func jog(_ n: PathNetwork, from p: P2, seed: UInt64, speed: Double, edge: Double, straight: Double = 0.6) throws -> Talk {
        var me = Wanderer(n, near: p, seed: seed, edge: edge, straight: straight), j = try Jog(); j.talk = RunTalk(try runLines(), seed: seed); j.talk.microphone = .allowed
        var run = Run(network: n, seed: seed, start: me.position, genres: GenreSet(around: .funk)), t = Talk(minutes: 20)
        for i in 0..<Int(20 * 60 / 0.25) {
            me.advance(speed * 0.25); if let g = run.move(to: me.position, dt: 0.25).last(where: { !$0.solo }) { t.arches.append(j.m.time); j.talk.passed(surprise: g.surprise) }
            if run.solos.count > t.solos.count { t.solos.append(j.m.time); j.talk.passedSolo() }
            if i % 2 == 0 { j.m.crossing = run.crossing(); if let c = j.m.crossing, c.distance < 45 { t.forks.insert(c.id) } }
            j.m.speed = speed; j.m.genre = run.genre; j.m.arch = run.drop.map { .init(id: $0.gate.id, distance: $0.distance, closing: $0.closing, surprise: $0.gate.surprise) }; func far(_ solo: Bool) -> Double? { run.far.filter { run.gates[$0.key]?.solo == solo }.values.min() }; j.m.nearest = far(false); j.m.solo = far(true)
            // Голограмму открывает в пятнадцати метрах, каждую третью пробегает мимо.
            j.m.hologram = run.hologram.map { .init($0) }; if let h = run.hologram { t.holograms.insert(h.hologram.id); if h.distance < 15, h.hologram.id % 3 != 0, run.open(h.hologram.id) { j.talk.found() } }
            j.go(0.25)
        }
        t.lines = j.said.map { ($0.at, $0.line) }; return t
    }
    @Test(arguments: ["старый город", "кампус"]) func sheGuidesWithoutBecomingANavigator(name: String) throws {
        let city = name != "кампус", n = city ? try block() : try park(), from = city ? P2(-150, -150) : P2(45, -60); var perMinute: [Double] = [], crowd: [Int] = [], quiet: [Double] = [], late = 0, lateSolo = 0
        for (seed, speed) in [(UInt64(1), 2.2), (2, 2.8), (3, 2.8), (4, 2.8), (5, 3.4)] {
            let t = try Self.jog(n, from: from, seed: seed, speed: speed, edge: 350), kinds = Dictionary(grouping: t.lines, by: \.line.kind).mapValues(\.count)
            let at = t.lines.map(\.at), busiest = at.map { a in at.filter { (a..<a + 60).contains($0) }.count }.max() ?? 0
            let silence = zip(at, at.dropFirst()).map { $1 - $0 }.max() ?? 0
            perMinute.append(Double(at.count) / t.minutes); crowd.append(busiest); quiet.append(silence)
            // Одна реплика на запись, до четырёх секунд каждая.
            for l in t.lines { let end = l.at + 4 * Double(l.line.ids.count); for a in t.arches where l.at < a + 11.5 && end > a - 8 { late += 1 }; for a in t.solos where l.at < a + 7.5 && end > a - 1 { lateSolo += 1 } }
            print("\(name) \(speed) м/с: арок \(t.arches.count), соло \(t.solos.count), развилок \(t.forks.count), голограмм \(t.holograms.count), реплик \(at.count), в минуту \(String(format: "%.1f", Double(at.count) / t.minutes)), больше всего за минуту \(busiest), самая длинная тишина \(Int(silence)) с,", kinds.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: " "))
        }
        print("\(name): задето тишины у арок \(late), у соло \(lateSolo)")
        #expect(perMinute.allSatisfy { $0 < 2.5 }); #expect(crowd.allSatisfy { $0 <= 4 }); #expect(late <= 2); #expect(lateSolo <= 2)
        // Арки на соседних улицах её не глушат.
        #expect(quiet.allSatisfy { $0 < 240 })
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
