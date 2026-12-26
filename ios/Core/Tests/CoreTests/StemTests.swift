import Foundation
import Testing
@testable import Core

// MARK: чем проверяем

private func clip(_ id: String, _ g: Genre, bpm: Double = 150, _ parts: [StemTrack.Part]? = nil) -> StemTrack {
    StemTrack(id: id, genre: g, bpm: bpm, bars: (0...24).map { Double($0) * 240 / bpm }, parts: parts ?? (0..<5).map { .init(name: "\(id) \($0)", first: $0 * 4, bars: 4, energy: 2 + Double($0) * 0.7, groove: "\(id)-\($0 / 3)") })
}
private let library = [clip("garage-1", .garageRock), clip("garage-2", .garageRock), clip("hyper-1", .hyperpop, bpm: 160), clip("hyper-2", .hyperpop, bpm: 160)]
/// Соло в темпе garage rock: 8 тактов, группы в клипе нет.
private let sax = StemTrack(id: "sax", genre: .garageRock, bpm: 150, bars: (0...16).map { Double($0) * 1.6 }, parts: [0, 8].map { .init(name: "Red Light", first: $0, bars: 8, layers: [.solo]) }, lead: "Sax")

private func pace(_ cadence: Double) -> Movement { Movement(gait: cadence == 0 ? .standing : cadence < 132 ? .walking : .running, cadence: cadence, energy: MovementMeter.energy(cadence: cadence)) }

/// Пробежка по долям: события случаются перед своей долей.
private struct Session {
    var arranger: Arranger, beats: [Arranger.Beat] = [], tracks: [StemTrack]
    /// Перед какой долей пройдена каждая арка.
    var passed: [Int] = []
    init(_ tracks: [StemTrack] = library, _ cadence: Double = 155, seed: UInt64 = 1) { self.tracks = tracks; arranger = Arranger(tracks: tracks, genre: .garageRock, seed: seed); arranger.move(pace(cadence)) }
    mutating func play(_ n: Int) { for _ in 0..<n { beats.append(arranger.next()) } }
    mutating func arch(_ id: Int, _ g: Genre = .garageRock) { arranger.arch(id: id, genre: g) }
    var last: Arranger.Beat { beats.last! }
    func genre(_ b: Arranger.Beat) -> Genre { tracks[b.track].genre }
}
private func level(_ b: Arranger.Beat, _ l: Layer) -> Double { b.levels[l.rawValue] }

// MARK: тело решает, сколько музыки

@Test func standingWalkingJoggingAndRunningSoundLikeFourDifferentThings() {
    let b = [0.0, 105, 150, 178].map { c in var s = Session(library, c); s.play(80); return s.last }
    #expect(b.map(\.state) == [.stand, .walk, .jog, .run])
    #expect(Layer.allCases.filter { level(b[0], $0) > 0 } == [.pad], "стоим - одна подложка")
    #expect(level(b[1], .plain) > 0.5 && level(b[1], .bass) > 0.3 && level(b[1], .band) == 0 && level(b[1], .drums) == 0, "идём - простой бит и бас")
    #expect(level(b[2], .drums) > 0.9 && level(b[2], .band) > 0 && level(b[2], .band) < level(b[2], .drums) * 0.6, "трусим - живой бит, мелодия сзади")
    #expect(level(b[3], .band) > level(b[2], .band) * 2 && b[3].tone.drive > 0.3 && b[3].tone.tops > b[2].tone.tops, "бежим - мелодия впереди, верх открыт")
    #expect(b[1].bpm < b[2].bpm - 5 && b[2].bpm < b[3].bpm - 5, "и быстрее: \(b.map(\.bpm))")
}

@Test func onTheEdgeBetweenTwoStatesTheMusicDoesNotFlicker() {
    for edge in [127.0, 163] {
        var s = Session(library, edge); s.play(16); for i in 0..<60 { s.arranger.move(pace(edge + (i % 2 == 0 ? 2 : -2))); s.play(2) }
        #expect(Set(s.beats[16...].map(\.state)).count == 1, "у \(edge)")
    }
}

@Test(arguments: [(0.0, 105.0), (105, 150), (150, 178), (178, 150), (178, 105), (150, 0)]) func aChangeOfPaceIsHeardWithinTwoSeconds(from: Double, to: Double) {
    // Кнопка или тело меняет темп посреди доли: от этого до нового состава слоёв.
    var m = MovementMeter(); m.simulate(cadence: from); for _ in 0..<400 { m.update(speed: 0, cadence: 0, dt: 0.02) }
    var a = Arranger(tracks: library, genre: .garageRock, seed: 1); a.move(m.movement); for _ in 0..<33 { _ = a.next() }
    let want = to == 0 ? Arranger.State.stand : to < 123 ? .walk : to < 160 ? .jog : .run
    m.simulate(cadence: to); var t = 0.0, beat = 0.0, heard: Double?
    while t < 5, heard == nil { m.update(speed: 0, cadence: 0, dt: 0.02); a.move(m.movement); t += 0.02; beat += 0.02; if beat >= 0.4 { beat -= 0.4; if a.next().state == want { heard = t } } }
    // Плеер сводит звук на 0,24 с вперёд.
    #expect((heard ?? 9) + 0.24 <= 2, "\(from) -> \(to): \((heard ?? 9) + 0.24) с")
}

@Test func standingLeavesOnlyThePadWithinABeat() {
    var s = Session(); s.play(17); s.arranger.move(pace(0)); s.play(1)
    #expect(s.last.state == .stand); s.play(1)
    #expect([Layer.drums, .bass, .band, .plain].allSatisfy { level(s.last, $0) == 0 }); #expect(level(s.last, .pad) > 0.5)
}

@Test func archesDoNotChangeHowDenseTheMusicIs() {
    var a = Session(library, 111), b = a; a.play(200)
    for i in 0..<5 { b.play(40); b.arch(i, i == 2 ? .hyperpop : .garageRock) }
    #expect(a.beats.map(\.state) == b.beats.map(\.state))
}

@Test func speedingUpLiftsOnceAndLandsOnAStrongBeatWithTheWholeBand() {
    var s = Session(library, 105); s.play(25); s.arranger.move(pace(178)); s.play(40)
    let rises = s.beats.indices.filter { s.beats[$0].tone.rise > 0.95 }; #expect(rises.count == 1)
    let land = rises[0] + 1; #expect(land % 2 == 0); #expect(s.beats[land].tone.rise == 0 && s.beats[land].state == .run && s.beats[land - 1].state == .walk)
    #expect(level(s.beats[land - 1], .band) == level(s.last, .band), "к сильной доле группа уже целая")
}

@Test func slowingDownTakesLayersAwayWithoutBreakingTheBeat() {
    var s = Session(library, 178); s.play(25); s.arranger.move(pace(105)); s.play(16)
    #expect(s.last.state == .walk && level(s.last, .band) == 0 && level(s.last, .drums) == 0); #expect(s.beats[8...].allSatisfy { level($0, .drums) + level($0, .plain) >= 0.6 && level($0, .bass) > 0.4 })
}

@Test func brokenStepSimplifiesTheDrumsUntilItEvensOut() {
    var s = Session(); s.play(24); var m = pace(155); m.steadiness = 0.3; s.arranger.move(m); s.play(12)
    #expect(level(s.last, .plain) == 1); #expect(level(s.last, .drums) == 0)
    m.steadiness = 0.65; s.arranger.move(m); s.play(12); #expect(level(s.last, .drums) == 0, "чуть ровнее - ещё не повод дёргаться")
    s.arranger.move(pace(155)); s.play(12); #expect(level(s.last, .drums) == 1)
    #expect(s.beats[8...].allSatisfy { level($0, .drums) + level($0, .plain) > 0.8 }, "на переходе бит не проваливается")
}

// MARK: арка решает, что играет

@Test func themesWaitWhileTheRunnerStands() {
    var s = Session(library, 0); s.play(200); #expect(Set(s.beats.map { $0.track * 100 + $0.part }).count == 1)
}

@Test func everyFourthDropOnTheRunPlaysTheNextRecordedPhraseOverTheWholeBand() {
    var s = Session(library + [sax], 178); s.play(16); for i in 0..<9 { s.arch(i); s.play(48) }
    let drops = s.beats.indices.filter { s.beats[$0].drop != nil }; #expect(drops.map { s.beats[$0].lead } == [nil, nil, nil, .solo, nil, nil, nil, .solo, nil], "новая тема важнее соло")
    let bars = s.beats.filter { $0.lead == .solo }.map { $0.spots[Layer.solo.rawValue].beat / 4 }; #expect(bars.count == 64 && Set(bars) == Set(0..<16), "фразы разные")
    let plain = s.beats[drops[0] + 4], hit = s.beats[drops[3] + 4]; #expect(hit.leadName == "Sax" && level(hit, .solo) > 1 && level(hit, .band) == 0, "мелодия одна")
    #expect([Layer.drums, .bass, .plain].allSatisfy { level(hit, $0) == level(plain, $0) }, "остальные не отступают")
    let after = s.beats[drops[3] + 32]; #expect(after.lead == nil && after.join && after.track == hit.track && after.part == hit.part, "после соло - тема этого дропа"); #expect(level(s.beats[drops[3] + 40], .band) > 1)
}

@Test(arguments: [true, false]) func aDropPlaysARecordedSoloOnlyOverABassItAgreesWith(agrees: Bool) {
    let lows = agrees ? library.flatMap { t in t.parts.indices.map { "\(t.id):\($0)" } } : []
    let solo = StemTrack(id: "sax", genre: .garageRock, bpm: 150, bars: (0...8).map { Double($0) * 1.6 }, parts: [.init(name: "Red Light", first: 0, bars: 8, layers: [.solo], basses: lows)], lead: "Sax")
    var s = Session(library + [solo], 178); s.play(16); for i in 0..<4 { s.arch(i); s.play(48) }
    #expect(s.beats.contains { level($0, .solo) > 0 } == agrees); #expect(s.beats.filter { $0.drop != nil }.count == 4)
}

@Test func soloInAnotherKeyStaysSilent() {
    let theme = StemTrack(id: "a", genre: .garageRock, bpm: 150, bars: (0...8).map { Double($0) * 1.6 }, parts: [.init(name: "A", first: 0, bars: 8)], key: "E minor")
    var s = Session([theme, sax]); s.arranger.move(pace(178)); s.play(8); for i in 0..<4 { s.arch(i); s.play(40) }; #expect(s.beats.allSatisfy { $0.lead == nil })
}

@Test func choosingAnotherGenreChangesItOnTheBarWithoutLosingTheBeat() {
    var s = Session(); s.play(17); s.arranger.choose(.hyperpop); s.play(20)
    let i = s.beats.firstIndex { s.genre($0) == .hyperpop }!
    #expect(i == 20); #expect(s.beats[i].lead == nil); #expect(s.beats[8...].allSatisfy { level($0, .drums) == 1 && level($0, .bass) > 0.9 })
    #expect(s.beats.allSatisfy { abs($0.bpm / s.tracks[$0.track].bpm - 1) <= Arranger.stretch + 1e-9 })
    #expect(s.beats[i...].allSatisfy { b in b.spots[0..<4].allSatisfy { s.tracks[$0.track].genre == .hyperpop } }, "ни один слой не остался в старом жанре")
}

/// Бежит к арке: `expected` - сколько секунд до неё по мнению игры, `arrive` - сколько на самом деле, nil - не дошёл.
private extension Session {
    mutating func run(to expected: Double, arrive: Double?, for whole: Double, genre g: Genre = .garageRock) {
        var t = 0.0, done = false
        while t < whole {
            if let a = arrive, t >= a, !done { done = true; arranger.arch(id: 1, genre: g) } else if !done { arranger.approach(max(0, expected - t), genre: g) }
            play(1); t += 60 / last.bpm
        }
    }
    /// Доля дропа.
    var dropped: Int? { beats.firstIndex { $0.drop != nil } }
}

@Test(arguments: [150.0, 178]) func musicBuildsToTheArchAndDropsIntoAnotherThemeAtOnce(cadence: Double) {
    var s = Session(library, cadence); s.play(24); let calm = s.last; s.run(to: 14, arrive: 14, for: 22)
    let d = s.dropped!, up = s.beats[24..<d]
    #expect(up.first!.tone.rise == 0 && up.first!.roll == 1, "за 14 секунд ещё рано"); #expect(up.map(\.roll) == up.map(\.roll).sorted() && s.beats[d - 1].roll >= 2, "барабаны учащаются: \(up.map(\.roll))")
    #expect(Set(s.beats[(d - 14)..<d].map { $0.track * 100 + $0.part }).count == 1, "новая тема ждёт дропа")
    #expect(s.beats[(d - 2)..<d].allSatisfy { level($0, .bass) == 0 }, "бас ушёл"); #expect(up.allSatisfy { level($0, .drums) >= level(calm, .drums) }, "бит слышен до конца")
    let hit = s.beats[d]; #expect(hit.track != calm.track || hit.part != calm.part); #expect(hit.spots[0..<4].allSatisfy { $0.fresh && $0.beat % 16 == 0 }, "всё с первой доли")
    #expect(level(hit, .bass) >= level(calm, .bass) && level(hit, .band) > level(calm, .band) && hit.tone.rise == 0); #expect(s.beats[d...].allSatisfy { $0.lead == nil })
}

@Test func aLateArchFindsTheMusicStillWaitingAndAnEarlyOneDropsRightAway() {
    for (expected, arrive) in [(12.0, 16.0), (12, 17.5), (12, 5), (30, 3)] {
        var s = Session(library, 170); s.play(24); s.run(to: expected, arrive: arrive, for: arrive + 4)
        let at = s.beats[24..<s.dropped!].map { 60 / $0.bpm }.reduce(0, +); #expect(abs(at - arrive) < 0.45, "ждали \(expected), пришла \(arrive), дроп на \(at)")
        if expected == 12, arrive > 12 { #expect(s.beats[s.dropped! - 1].roll >= 2 && s.beats[s.dropped! - 1].tone.rise > 0.6, "на пике ждёт") }
    }
}

@Test func whenTheArchNeverComesTheMusicLetsGoWithoutADrop() {
    var turned = Session(library, 170); turned.play(24); let calm = turned.last; turned.run(to: 12, arrive: nil, for: 9); turned.arranger.approach(nil, genre: nil); turned.play(6)
    #expect(turned.dropped == nil && turned.last.levels == calm.levels && turned.last.tone.rise == 0, "за такт с небольшим всё как было")
    var stopped = Session(library, 170); stopped.play(24); stopped.run(to: 12, arrive: nil, for: 9); stopped.arranger.move(pace(0)); stopped.play(2)
    #expect(stopped.dropped == nil && stopped.last.state == .stand && stopped.last.tone.rise == 0)
    var lost = Session(library, 170); lost.play(24); lost.run(to: 12, arrive: nil, for: 24); #expect(lost.dropped == nil && lost.last.levels == calm.levels, "вечно не нарастает")
}

@Test func onAWalkTheArchChangesTheThemeWithoutABang() {
    var s = Session(library, 105); s.play(24); let calm = s.last; s.run(to: 12, arrive: 12, for: 24)
    #expect(s.dropped == nil && s.beats.allSatisfy { $0.roll == 1 }); let i = s.beats.lastIndex { $0.join }!; #expect(i > 24)
    #expect(s.last.track != calm.track || s.last.part != calm.part); #expect(level(s.beats[i + 4], .band) > 0 && level(s.beats[i + 4], .band) < 0.4, "мелодия выходит вполголоса")
    #expect(s.beats[8...].allSatisfy { level($0, .plain) > 0.6 }, "ровный бит не прерывается")
}

@Test func anArchOfAnotherGenreDropsIntoThatGenre() {
    var s = Session(library, 170); s.play(24); s.run(to: 12, arrive: 12, for: 18, genre: .hyperpop); let d = s.dropped!
    #expect(s.beats[d...].allSatisfy { b in b.spots[0..<5].allSatisfy { s.tracks[$0.track].genre == .hyperpop } })
}

/// Арки одна за другой: секунды между ними, за каждой свой жанр. `approach` зовётся всё время, как в игре.
private extension Session {
    mutating func run(through arches: [(after: Double, genre: Genre)], then rest: Double) {
        for (i, a) in arches.enumerated() { var t = 0.0; while t < a.after { arranger.approach(a.after - t, genre: a.genre); play(1); t += 60 / last.bpm }; passed.append(beats.count); arranger.arch(id: i, genre: a.genre) }
        arranger.approach(100, genre: .funk); var t = 0.0; while t < rest { play(1); t += 60 / last.bpm }
    }
    func seconds(_ r: Range<Int>) -> Double { beats[r].map { 60 / $0.bpm }.reduce(0, +) }
}

@Test(arguments: [150.0, 178], [20.0, 25, 40]) func theNextArchBuildsOnlyAfterTheBrightBarsOfTheLastDrop(cadence: Double, gap: Double) {
    var s = Session(library, cadence); s.play(24); s.run(through: [(14, .garageRock), (gap, .hyperpop)], then: 8)
    let d = s.beats.indices.filter { s.beats[$0].drop != nil }; #expect(d.count == 2)
    #expect(s.beats[d[0]..<d[0] + 32].allSatisfy { $0.tone.rise == 0 && $0.roll == 1 && level($0, .bass) > 0.9 }, "8 тактов дропа звучат целиком")
    #expect(s.beats[d[1] - 1].tone.rise > 0.6 && s.beats[d[1] - 1].roll >= 2, "и всё равно успевает нарасти"); #expect(s.genre(s.beats[d[1]]) == .hyperpop)
}

@Test(arguments: [150.0, 178], [3.0, 8, 12, 15]) func anArchRightAfterADropOnlyChangesTheTheme(cadence: Double, gap: Double) {
    for g in [Genre.garageRock, .hyperpop] {
        var s = Session(library, cadence); s.play(24); s.run(through: [(14, .garageRock), (gap, g)], then: 8); let d = s.dropped!
        #expect(s.beats.filter { $0.drop != nil }.count == 1); #expect(s.beats[d...].allSatisfy { $0.tone.rise == 0 && $0.roll == 1 && level($0, .drums) >= 1 && level($0, .bass) > 0.9 }, "ни шума, ни дробей, ни дыр")
        let i = s.beats[s.passed[1]...].firstIndex { $0.join }!; #expect((i - d) % 4 == 0 && i - s.passed[1] < 4, "с ближайшего такта")
        #expect(s.genre(s.beats[i]) == g && s.beats[i].track != s.beats[i - 1].track, "другая песня")
        #expect(s.beats[i].spots[0..<5].allSatisfy { s.tracks[$0.track].genre == g })
    }
}

@Test(arguments: 1...6 as ClosedRange<UInt64>) func goingBackThroughTheSameArchBringsTheOldGenreWithAnotherSong(seed: UInt64) {
    var s = Session(library, 178, seed: seed); s.play(24); s.run(through: [(14, .hyperpop), (30, .garageRock), (30, .hyperpop)], then: 4)
    let d = s.beats.indices.filter { s.beats[$0].drop != nil }; #expect(d.map { s.genre(s.beats[$0]) } == [.hyperpop, .garageRock, .hyperpop])
    #expect(s.beats[d[1]].track != s.beats[d[0] - 1].track); #expect(s.beats[d[2]].track != s.beats[d[1] - 1].track)
}

@Test(arguments: [0.0, 105, 150, 178]) func missingTheArchChangesTheGenreQuietlyAtTheEndOfAPhrase(cadence: Double) {
    var s = Session(library, cadence); s.play(26); let was = s.last; s.arranger.drift(to: .hyperpop); s.play(24)
    let i = s.beats.firstIndex { s.genre($0) == .hyperpop }!; #expect(i % 16 == 0 && i <= 26 + 16)
    #expect(s.dropped == nil && s.beats[24...].allSatisfy { $0.tone.rise == 0 && $0.roll == 1 && $0.levels == was.levels }, "громкость та же")
    #expect(s.beats[i...].allSatisfy { b in b.spots[0..<5].allSatisfy { s.tracks[$0.track].genre == .hyperpop } })
    var back = Session(library, cadence); back.play(26); back.arranger.drift(to: .hyperpop); back.arranger.drift(to: .garageRock); back.play(24); #expect(back.beats.allSatisfy { back.genre($0) == .garageRock }, "вернулся раньше, чем сменилось")
}

// MARK: соло-арка

@Test(arguments: [105.0, 150, 178]) func aSoloArchBringsASoloOnTheNextBarOverTheSameSong(cadence: Double) {
    var s = Session(library + [sax], cadence); s.play(26); let was = s.last; s.arranger.solo(id: 1); s.play(60)
    let on = s.beats.indices.filter { s.beats[$0].lead == .solo }; #expect(on.first == 28 && on.count == 32, "с ближайшего такта на 8 тактов")
    let mid = s.beats[40], calm = [Layer.drums, .plain, .bass]; #expect(calm.allSatisfy { level(mid, $0) == level(was, $0) }, "бит и бас те же"); #expect(level(mid, .band) == 0 && level(mid, .solo) >= max(0.55, level(was, .band) * 1.2))
    #expect(mid.track == was.track && s.dropped == nil && s.beats[26...].allSatisfy { $0.tone.rise == 0 && $0.roll == 1 }, "без нарастания и удара")
    #expect(s.beats[70].lead == nil && s.beats[70].track == was.track, "потом снова та же песня")
}

@Test func soloGetsLouderWithTheRunner() {
    let l = [105.0, 150, 178].map { c in var s = Session(library + [sax], c); s.play(24); s.arranger.solo(id: 1); s.play(12); return level(s.last, .solo) }
    #expect(l[0] < l[1] && l[1] < l[2])
}

@Test func eachSoloArchPlaysAnotherPhrase() {
    var s = Session(library + [sax], 178); s.play(24); for i in 0..<2 { s.arranger.solo(id: i); s.play(48) }
    let bars = s.beats.filter { $0.lead == .solo }.map { $0.spots[Layer.solo.rawValue].beat / 4 }; #expect(Set(bars) == Set(0..<16))
    let organ = StemTrack(id: "organ", genre: .garageRock, bpm: 150, bars: sax.bars, parts: sax.parts, lead: "Organ")
    var two = Session(library + [sax, organ], 178); two.play(24); for i in 0..<4 { two.arranger.solo(id: i); two.play(48) }
    let names = two.beats.compactMap(\.leadName).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }; #expect(names.count == 4, "инструменты чередуются: \(names)")
}

@Test func whereSoloArchesStandTheDropsLeaveTheSoloToThem() {
    var s = Session(library + [sax], 178); s.play(24); for i in 0..<6 { s.arch(i); s.play(48); s.arranger.solo(id: i); s.play(48) }
    let drops = s.beats.filter { $0.drop != nil }; #expect(drops.count == 6 && drops.allSatisfy { $0.lead == nil })
}

@Test func withoutARecordedSoloTheMelodyItselfComesForward() {
    var s = Session(library, 150); s.play(26); let was = s.last; s.arranger.solo(id: 1); s.play(12)
    #expect(s.last.lead == .band && s.last.leadName != nil && level(s.last, .band) > level(was, .band) * 1.4 && s.last.tone.echo > 0)
    s.play(30); #expect(s.last.lead == nil && level(s.last, .band) == level(was, .band))
}

@Test func aSoloBringsTheBassItAgreesWithButNotWhenTheMatchIsAccidental() {
    for (fits, plays) in [((0..<5).map { "garage-2:\($0)" }, true), (["garage-2:0"], false)] {
        let solo = StemTrack(id: "sax", genre: .garageRock, bpm: 150, bars: (0...8).map { Double($0) * 1.6 }, parts: [.init(name: "S", first: 0, bars: 8, layers: [.solo], basses: fits)], lead: "Sax")
        for seed in UInt64(1)...6 {
            var s = Session(library + [solo], 178, seed: seed); s.play(24); s.arranger.solo(id: 1); s.play(20); let on = s.beats.filter { level($0, .solo) > 0 }
            if plays { #expect(!on.isEmpty) }
            #expect(on.allSatisfy { b in fits.contains("\(s.tracks[b.spots[1].track].id):\(b.spots[1].beat / 16)") })
        }
    }
}

@Test(arguments: [150.0, 178], [10.0, 14, 20, 30]) func aSoloEndsBeforeTheBuildOfTheNextDrop(cadence: Double, gap: Double) {
    var s = Session(library + [sax], cadence); s.play(24); s.run(to: gap + 3, arrive: nil, for: 3, genre: .hyperpop); s.arranger.solo(id: 1); s.run(to: gap, arrive: gap, for: gap + 4, genre: .hyperpop)
    let d = s.dropped!, on = s.beats.indices.filter { s.beats[$0].lead == .solo }; #expect(on.count >= 12, "хотя бы 3 такта: \(on.count)")
    #expect(s.beats[on.first!...on.last!].allSatisfy { $0.tone.rise == 0 && $0.roll == 1 }); #expect(on.last! < d && s.beats[d - 1].tone.rise > 0.6, "и нарастание успевает"); #expect(s.genre(s.beats[d]) == .hyperpop)
}

// MARK: повторы

/// Темы по порядку: новая запись на каждой смене куска.
private func themes(_ s: Session) -> [Int] { var out: [Int] = []; for b in s.beats { let k = b.track * 100 + b.part; if out.last != k { out.append(k) } }; return out }

@Test(arguments: 1...4 as ClosedRange<UInt64>, [0, 45]) func aThemeReturnsOnlyAfterAllTheOthers(seed: UInt64, archEvery: Int) {
    var s = Session(seed: seed); for i in 0..<4 * 4 * 50 { if archEvery > 0, i % archEvery == archEvery - 1 { s.arch(i) }; s.play(1) }; let t = themes(s)
    for i in stride(from: 0, to: 40, by: 10) { #expect(Set(t[i..<i + 10]).count == 10, "круг \(i / 10): \(t[i..<i + 10])") }
    #expect(zip(t, t.dropFirst()).allSatisfy { $0 != $1 })
}

@Test func onTheSecondRoundAThemeGetsAnotherBassThatFitsIt() {
    let parts = (0..<3).map { i in StemTrack.Part(name: "\(i)", first: i * 4, bars: 4, basses: i == 0 ? ["two:1"] : nil) }
    var s = Session([clip("one", .garageRock, parts), clip("two", .garageRock)]); s.play(4 * 4 * 40)
    let pairs = s.beats.map { b in [b.track * 100 + b.part, b.spots[1].track * 100 + b.spots[1].beat / 16] }
    #expect(pairs.contains([0, 101])); #expect(pairs.allSatisfy { $0[0] == $0[1] || $0 == [0, 101] }, "неподходящий бас не звучит")
    #expect(pairs.first { $0[0] == 0 } == [0, 0], "сначала свой")
}

@Test func whenAllThemesHavePlayedTheBeatAndBassHoldTheFloorAlone() {
    var s = Session(); s.play(4 * 4 * 26); let quiet = s.beats[4...].filter { level($0, .band) == 0 }
    #expect((12...32).contains(quiet.count), "\(quiet.count) долей"); #expect(quiet.allSatisfy { level($0, .drums) + level($0, .plain) >= 0.9 && level($0, .bass) >= 0.9 })
}

@Test(arguments: [0, 45, 90]) func theSameDrumPatternNeverRunsLongerThanSixteenBars(every: Int) {
    for tracks in [library, [clip("one", .garageRock, (0..<4).map { .init(name: "\($0)", first: $0 * 4, bars: 4, groove: "same") })]] {
        var s = Session(tracks); for i in 0..<900 { if every > 0, i % every == every - 1 { s.arch(i) }; s.play(1) }
        var run = 0, longest = 0, was = ""; for b in s.beats { run = b.groove == was ? run + 1 : 1; was = b.groove; longest = max(longest, run) }
        #expect(longest <= 16 * 4 + (every > 0 ? 3 : 0), "\(longest) долей подряд: дроп посреди такта добавляет до трёх")
    }
}

@Test func stepSetsTheTempoOnlyWithinTheComfortableStretch() {
    #expect(Arranger.tempo(150, cadence: 158, .jog) == 158); #expect(Arranger.tempo(150, cadence: 78, .walk) == 156, "двойной счёт")
    #expect(Arranger.tempo(150, cadence: 110, .walk) == 138 && Arranger.tempo(150, cadence: 178, .run) == 162, "не дотянуться - медленнее на ходьбе, быстрее на бегу"); #expect(Arranger.tempo(150, cadence: 0, .stand) == 150)
    var s = Session(library, 160); s.play(80)
    #expect(abs(s.last.bpm - 160) < 0.2); #expect(zip(s.beats, s.beats.dropFirst()).allSatisfy { abs($0.bpm - $1.bpm) < 2 }, "темп не скачет")
}

// MARK: датчики

/// Бегун с телефоном: удар стопы - всплеск ускорения. Шагомер и GPS отстают на три секунды, как на телефоне.
private struct Body {
    var meter = MovementMeter(), time = 0.0, phase = 0.0, gap = 0.5, random = SeededRandom(3), past: [(Double, Double)] = []
    mutating func go(_ seconds: Double, cadence: Double, g: Double, speed: Double, uneven: Double = 0, stopAt: ((MovementMeter) -> Bool)? = nil) -> Double {
        let start = time
        while time < start + seconds {
            time += 0.02; if cadence > 0 { phase += 0.02 / gap; if phase >= 1 { phase -= 1; gap = 60 / cadence * (1 + uneven * (random.unit() * 2 - 1)) } }
            meter.shake(0.01, g * (cadence > 0 ? 0.4 + 2.2 * exp(-phase * 9) : 0.02), 0, dt: 0.02)
            past.append((cadence, speed)); let late = past.count > 150 ? past[past.count - 150] : (0, 0)
            meter.update(speed: late.1, cadence: late.0, dt: 0.02)
            if let stopAt, stopAt(meter) { break }
        }
        return time - start
    }
}

@Test(arguments: [(110.0, 0.25, 1.3), (150, 0.8, 2.4), (170, 1.0, 3.0)]) func stoppingIsFeltWithinASecondAndAHalf(cadence: Double, g: Double, speed: Double) {
    var b = Body(); _ = b.go(12, cadence: cadence, g: g, speed: speed); #expect(b.meter.movement.gait == (cadence > 130 ? .running : .walking)); #expect(abs(b.meter.movement.cadence - cadence) < 5)
    let wait = b.go(5, cadence: 0, g: g, speed: 0) { $0.movement.gait == .standing }; #expect(wait > 0.5 && wait < 1.4, "\(wait) с")
}

@Test func aShortHesitationDoesNotDropTheMusic() {
    var b = Body(); _ = b.go(12, cadence: 150, g: 0.8, speed: 2.4)
    for _ in 0..<4 { let t = b.go(0.45, cadence: 0, g: 0.8, speed: 2.4) { $0.movement.gait == .standing }; #expect(t > 0.44); _ = b.go(4, cadence: 150, g: 0.8, speed: 2.4) { $0.movement.gait == .standing }; #expect(b.meter.movement.gait == .running) }
}

@Test func startingAgainIsFeltAfterAFewSteps() {
    var b = Body(); _ = b.go(8, cadence: 0, g: 0.5, speed: 0); #expect(b.meter.movement.gait == .standing)
    #expect(b.go(6, cadence: 110, g: 0.25, speed: 1.3) { $0.movement.gait != .standing } < 2.5)
}

@Test func fasterStepsMeanMoreEnergyAndABrokenStepIsNoticed() {
    var b = Body(), last = 0.0
    for (c, g) in [(100.0, 0.22), (115, 0.28), (140, 0.7), (155, 0.85), (170, 1.0)] { _ = b.go(10, cadence: c, g: g, speed: c / 60); #expect(b.meter.movement.energy > last + 0.07, "\(c)"); last = b.meter.movement.energy; #expect(b.meter.movement.steadiness > 0.75) }
    _ = b.go(10, cadence: 160, g: 0.9, speed: 2.6, uneven: 0.6); #expect(b.meter.movement.steadiness < 0.5)
}

@Test func developerSliderReplacesTheSensors() {
    var m = MovementMeter(); func run(_ s: Double) { for _ in 0..<Int(s * 60) { m.shake(0.9, 0.9, 0, dt: 1 / 60); m.update(speed: 3, cadence: 170, dt: 1 / 60) } }
    m.simulate(cadence: 0); run(3); #expect(m.movement.gait == .standing); #expect(m.movement.energy < 0.02)
    m.simulate(cadence: 110); run(6); #expect(m.movement.gait == .walking); #expect(m.movement.cadence == 110)
    m.simulate(cadence: 170); run(1); #expect(m.movement.trend == .rising); run(10); #expect(m.movement.gait == .running); #expect(m.movement.trend == .even)
    #expect(m.source == .slider); m.simulate(cadence: 170, broken: true); run(3); #expect(m.movement.steadiness < 0.5)
    m.simulate(cadence: 105); run(1); #expect(m.movement.trend == .falling)
}

// MARK: звук

/// Клип из чистых тонов: щелчок на каждой доле, ровный бас и мелодия.
private final class Tones: StemSource {
    let rate = 48000.0
    func read(track: Int, layer: Layer, from: Int, count: Int, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>) {
        for i in 0..<count {
            let f = from + i, t = Double(f) / rate, beat = 60 / library[track].bpm, u = (t + 1e-9).truncatingRemainder(dividingBy: beat)
            let tone: Double = switch layer {
            case .drums, .plain: u < 0.03 ? 0.4 * exp(-u * 120) * sin(2 * .pi * 1800 * u) : 0
            case .bass: 0.2 * sin(2 * .pi * 80 * t)
            case .band: 0.2 * sin(2 * .pi * 440 * t)
            case .pad, .solo: 0.1 * sin(2 * .pi * 220 * t)
            }
            l[i] = Float(f < 0 ? 0 : tone); r[i] = l[i]
        }
    }
}
private func render(_ seconds: Double, _ cadence: Double = 170, at events: [(Double, (inout Arranger) -> Void)] = []) -> (sound: [Float], mixer: StemMixer) {
    var a = Arranger(tracks: library, genre: .garageRock, seed: 3); a.move(pace(cadence))
    let m = StemMixer(a, source: Tones(), rate: 48000); var l = [Float](repeating: 0, count: 480), r = l, out: [Float] = [], todo = events[...]
    for k in 0..<Int(seconds * 100) { while let e = todo.first, e.0 * 100 <= Double(k) { e.1(&m.arranger); todo.removeFirst() }; m.render(&l, &r, frames: 480); out += l }
    return (out, m)
}

@Test(arguments: [150.0, 158, 142]) func everyBeatIsHeardOnTimeThroughDropsAndGenres(cadence: Double) {
    let (x, m) = render(40, cadence, at: [(3, { $0.arch(id: 1, genre: .garageRock) }), (22, { $0.arch(id: 4, genre: .hyperpop) }), (30, { $0.arch(id: 5, genre: .hyperpop) })])
    // Тарелка дропа шумит полторы секунды, под ней щелчок не найти.
    var worst = 0.0; let drops = m.beats.filter { $0.beat.drop != nil }.map(\.frame); #expect(drops.count >= 2)
    for b in m.beats where !drops.contains(where: { $0 <= b.frame + 1200 && b.frame < $0 + 76800 }) && b.frame > 48000 * 2 && b.frame + 3000 < x.count {
        // Щелчок в 1800 Гц: ищем его по резкому изменению соседних отсчётов.
        let near = (b.frame - 1200..<b.frame + 1200).map { abs(x[$0 + 1] - 2 * x[$0] + x[$0 - 1]) }, hit = near.firstIndex { $0 > 0.006 }
        #expect(hit != nil, "доля \(b.frame) пропала"); worst = max(worst, abs(Double((hit ?? 0) - 1200)) / 48)
    }
    #expect(worst < 14, "удар ушёл от доли на \(worst) мс")
}

@Test func bassStaysLevelAtTheSeams() {
    let (x, m) = render(40, at: [(18, { $0.arch(id: 4, genre: .hyperpop) }), (28, { $0.arch(id: 5, genre: .garageRock) })])
    let seams = m.beats.filter { $0.beat.join && $0.frame > 48000 * 3 && $0.frame < x.count - 48000 }; #expect(seams.count >= 3)
    for s in seams {
        // 80 Гц в окнах по 25 мс вокруг стыка: провала быть не должно.
        for k in -8..<8 {
            let a = s.frame + k * 1200; var c = 0.0, q = 0.0; for i in 0..<1200 { let w = 2 * Double.pi * 80 * Double(i) / 48000; c += Double(x[a + i]) * cos(w); q += Double(x[a + i]) * sin(w) }
            #expect((c * c + q * q).squareRoot() / 600 > 0.09, "бас провалился у \(Double(a) / 48000) с, окно \(k): \((c * c + q * q).squareRoot() / 600)")
        }
    }
    #expect(x.allSatisfy { abs($0) < 1 })
}
