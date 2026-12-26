import Foundation
import Testing
@testable import Core

// MARK: чем проверяем

private let everything = Set(Layer.gated)
private func clip(_ id: String, _ g: Genre, bpm: Double = 150, _ parts: [StemTrack.Part]? = nil) -> StemTrack {
    StemTrack(id: id, genre: g, bpm: bpm, bars: (0...24).map { Double($0) * 240 / bpm }, parts: parts ?? (0..<5).map { .init(name: "\(id) \($0)", kind: $0 > 2 ? .chorus : .verse, first: $0 * 4, bars: 4, energy: 2 + Double($0) * 0.7, layers: everything) })
}
private let library = [clip("garage-1", .garageRock), clip("garage-2", .garageRock), clip("hyper-1", .hyperpop, bpm: 160), clip("hyper-2", .hyperpop, bpm: 160)]
private let running = Movement(gait: .running, cadence: 150, energy: 0.6), walking = Movement(gait: .walking, cadence: 110, energy: 0.25), standing = Movement()

/// Пробежка по долям: `events` случаются перед своей долей.
private struct Session {
    var arranger: Arranger, beats: [Arranger.Beat] = []
    init(_ tracks: [StemTrack] = library, _ mode: MusicMode = .gates, seed: UInt64 = 1, move: Movement = running) { arranger = Arranger(tracks: tracks, genre: .garageRock, mode: mode, seed: seed); arranger.move(move) }
    mutating func play(_ n: Int) { for _ in 0..<n { beats.append(arranger.next()) } }
    mutating func gate(_ id: Int, _ g: Genre = .garageRock, rare: Bool = false) { arranger.gate(id: id, genre: g, rare: rare) }
    /// Все слои открыты, музыка разыгралась.
    mutating func warm() { play(8); gate(1); play(12); gate(2); play(12) }
}
private func level(_ b: Arranger.Beat, _ l: Layer) -> Double { b.levels[l.rawValue] }
/// Номера долей, перед которыми музыка перескочила.
private func jumps(_ beats: [Arranger.Beat]) -> [Int] { beats.indices.filter { beats[$0].join != .flow } }

// MARK: ворота

@Test(arguments: [0, 1, 2, 3], [MusicMode.gates, .route]) func gateBringsTheNextLayerInWholeOnADownbeat(late: Int, mode: MusicMode) {
    var s = Session(library, mode); s.play(8 + late); #expect(level(s.beats.last!, .bass) == 0)
    s.gate(1); s.play(12)
    let after = s.beats[(8 + late)...], whole = after.firstIndex { level($0, .bass) > 0.999 }!
    // Уровень стоит в конце доли: полная громкость приходит ровно к первой доле следующего такта.
    #expect(s.beats[whole].beat % 4 == 3); #expect(whole - (8 + late) < 6, "ждать дольше полутора тактов нельзя")
    #expect(zip(after, after.dropFirst()).allSatisfy { level($1, .bass) >= level($0, .bass) }, "слой только прибавляется")
}

@Test(arguments: 1...6 as ClosedRange<UInt64>) func beatAndBassNeverStopAtGatesForksAndModeSwitches(seed: UInt64) {
    var s = Session(seed: seed); s.warm(); let start = s.beats.count
    var r = SeededRandom(seed)
    for i in 0..<60 {
        s.play(3 + Int(r.unit() * 30))
        switch i % 6 { case 3: s.gate(i, i % 12 == 3 ? .hyperpop : .garageRock); case 5: s.gate(i, rare: true); case 4: s.arranger.setMode(i % 12 == 4 ? .route : .gates); default: s.gate(i) }
    }
    #expect(s.beats[start...].allSatisfy { level($0, .drums) == 1 && level($0, .bass) == 1 })
}

@Test func withAllLayersOpenAGateMovesToAnotherPartOnTheBar() {
    var s = Session(); s.warm(); let before = jumps(s.beats).count
    s.play(9); s.gate(3); s.play(8)
    let j = jumps(s.beats); #expect(j.count > before)
    #expect(j.allSatisfy { s.beats[$0].beat % 4 == 0 && s.beats[$0 - 1].beat % 4 == 3 }, "такты не рвутся")
}

@Test func rareGateOpensEverythingAndPlaysTheBrightestPart() {
    var s = Session(); s.play(5); s.gate(1, rare: true); s.play(8)
    let b = s.beats.last!, top = library.filter { $0.genre == .garageRock }.flatMap(\.parts).map(\.energy).max()!
    #expect(library[b.track].parts[b.part].energy > top - 1); #expect(Layer.gated.allSatisfy { level(b, $0) == 1 })
}

@Test(arguments: [MusicMode.gates, .route]) func forkChangesGenreOnTheBarAndKeepsTheLayers(mode: MusicMode) {
    var s = Session(library, mode); s.play(6); s.gate(1); s.play(9); s.arranger.fork(genre: .hyperpop); s.play(8)
    let i = s.beats.firstIndex { library[$0.track].genre == .hyperpop }!
    #expect(s.beats[i].join == .track); #expect(s.beats[i - 1].beat % 4 == 3); #expect(i - 15 < 4, "ждём только конца такта")
    #expect(s.arranger.open == 2); #expect(level(s.beats.last!, .bass) == 1); #expect(level(s.beats.last!, .band) == 0)
    #expect(s.beats.allSatisfy { abs($0.bpm / library[$0.track].bpm - 1) <= Arranger.stretch + 1e-9 })
}

@Test(arguments: 1...5 as ClosedRange<UInt64>) func twentyMinutesNeverRepeatAPartInARow(seed: UInt64) {
    var s = Session(seed: seed); s.warm()
    for i in 0..<70 { s.play(44); s.gate(i * 31 + Int(seed)) }
    // Кусок - это место, а не доля: считаем, что звучало по порядку.
    var order: [SIMD2<Int>] = []; for b in s.beats where b.beat % 4 == 0 { if b.join != .flow || order.last != [b.track, b.part] { order.append([b.track, b.part]) } }
    #expect(zip(order, order.dropFirst()).allSatisfy { $0 != $1 }); #expect(Set(order).count == 10, "звучат все куски обоих клипов")
}

@Test func anotherRouteGivesAnotherOrder() {
    func order(_ ids: [Int]) -> [Int] { var s = Session(); s.warm(); for i in ids { s.play(20); s.gate(i) }; return s.beats.map { $0.track * 100 + $0.part } }
    #expect(order(Array(10..<20)) == order(Array(10..<20))); #expect(order(Array(10..<20)) != order(Array(50..<60)))
}

@Test func partsWithoutBeatOrBassAreSkipped() {
    let holes = [clip("garage-1", .garageRock, [.init(name: "целый", first: 0, bars: 4, layers: everything), .init(name: "без баса", first: 4, bars: 4, energy: 5, layers: [.drums, .band], low: false), .init(name: "без бита", first: 8, bars: 4, energy: 5, layers: [.band]), .init(name: "бас в бочке", first: 12, bars: 4, layers: [.drums, .band])])]
    var s = Session(holes); s.warm(); let start = s.beats.count
    for i in 0..<20 { s.play(24); s.gate(i) }
    #expect(Set(s.beats[start...].map(\.part)) == [0, 3])
}

// MARK: темп

@Test func stepSetsTheTempoOnlyWithinTheComfortableStretch() {
    #expect(Arranger.tempo(150, cadence: 158) == 158); #expect(Arranger.tempo(150, cadence: 78) == 156, "двойной счёт")
    #expect(Arranger.tempo(150, cadence: 110) == 150, "далеко - свой темп"); #expect(Arranger.tempo(150, cadence: 0) == 150)
    var s = Session(move: Movement(gait: .running, cadence: 160, energy: 0.6)); s.play(60)
    #expect(abs(s.beats.last!.bpm - 160) < 0.2); #expect(zip(s.beats, s.beats.dropFirst()).allSatisfy { abs($0.bpm - $1.bpm) < 2 }, "темп не скачет")
    var r = Session(library, .route, move: Movement(gait: .running, cadence: 160, energy: 0.6)); r.play(60); #expect(r.beats.allSatisfy { abs($0.bpm - 150) < 1e-6 }, "в режиме маршрута шаг не влияет")
}

// MARK: движение

@Test func standingLeavesOnlyThePadAndRunningBringsEverything() {
    var s = Session(library, .motion, move: standing); s.play(16)
    #expect(level(s.beats.last!, .pad) == 1); #expect([Layer.drums, .bass, .band, .plain].allSatisfy { level(s.beats.last!, $0) == 0 })
    s.arranger.move(walking); s.play(24); let walk = s.beats.last!
    #expect(level(walk, .drums) > 0.4); #expect(level(walk, .band) < 0.5)
    s.arranger.move(running); s.play(32); let run = s.beats.last!
    #expect(level(run, .drums) > 0.9 && level(run, .bass) > 0.9 && level(run, .pad) == 0); #expect(run.tone.bright > walk.tone.bright)
    s.arranger.move(standing); s.play(10); #expect(level(s.beats.last!, .drums) == 0); #expect(level(s.beats.last!, .pad) == 1)
    #expect(zip(s.beats, s.beats.dropFirst()).allSatisfy { a, b in a.levels.indices.allSatisfy { abs(a.levels[$0] - b.levels[$0]) <= 0.51 } }, "громкость не прыгает")
}

@Test func gatesAndForksDoNotTouchTheMusicOfMotion() {
    func beats(_ gates: Bool) -> [[Double]] { var s = Session(library, .motion); for i in 0..<8 { s.play(20); if gates { s.gate(i, .hyperpop); s.arranger.fork(genre: .hyperpop) } }; return s.beats.map { $0.levels + [Double($0.track), Double($0.beat)] } }
    #expect(beats(true) == beats(false))
}

@Test func speedingUpBuildsAndLandsOnTheDownbeat() {
    var s = Session(library, .motion, move: walking); s.play(24)
    s.arranger.move(Movement(gait: .running, cadence: 150, energy: 0.6, trend: .rising)); s.play(6); s.arranger.move(running); s.play(20)
    let top = s.beats.lastIndex { $0.tone.rise > 0.95 }!
    #expect(s.beats[top + 1].beat % 4 == 0); #expect(s.beats[top + 1].tone.rise == 0); #expect(s.beats[top + 1].join != .flow, "приход открывает новый кусок")
}

@Test func brokenStepSimplifiesTheDrumsUntilItEvensOut() {
    var s = Session(library, .motion); s.play(24)
    s.arranger.move(Movement(gait: .running, cadence: 150, energy: 0.6, steadiness: 0.3)); s.play(12)
    #expect(level(s.beats.last!, .plain) > 0.8); #expect(level(s.beats.last!, .drums) == 0)
    s.arranger.move(Movement(gait: .running, cadence: 150, energy: 0.6, steadiness: 0.65)); s.play(12); #expect(level(s.beats.last!, .drums) == 0, "чуть ровнее - ещё не повод дёргаться")
    s.arranger.move(running); s.play(12); #expect(level(s.beats.last!, .drums) > 0.8)
    #expect(s.beats.allSatisfy { level($0, .drums) + level($0, .plain) > 0.4 }, "на переходе бит не проваливается")
}

@Test func meterTellsStandingWalkingRunningAndABrokenStep() {
    func feel(_ m: inout MovementMeter, seconds: Double, speed: Double, cadence: Double, g: Double, uneven: Double = 0) {
        var r = SeededRandom(3), phase = 0.0, gap = 0.5
        for _ in 0..<Int(seconds * 50) {
            if cadence > 0 { phase += 0.02 / gap; if phase >= 1 { phase -= 1; gap = 60 / cadence * (1 + uneven * (r.unit() * 2 - 1)) } }
            m.shake(0, g * (cadence > 0 ? 0.4 + 2.2 * exp(-phase * 9) : 1), 0, dt: 0.02); m.update(speed: speed, cadence: cadence, dt: 0.02)
        }
    }
    var m = MovementMeter(); feel(&m, seconds: 12, speed: 0, cadence: 0, g: 0.01); #expect(m.movement.gait == .standing); #expect(m.movement.energy < 0.05)
    feel(&m, seconds: 10, speed: 1.3, cadence: 110, g: 0.25); let walk = m.movement; #expect(walk.gait == .walking); #expect(walk.steadiness > 0.75)
    feel(&m, seconds: 4, speed: 2.6, cadence: 158, g: 0.9); #expect(m.movement.trend == .rising)
    feel(&m, seconds: 20, speed: 2.6, cadence: 158, g: 0.9); #expect(m.movement.gait == .running); #expect(m.movement.trend == .even); #expect(m.movement.energy > walk.energy + 0.3); #expect(m.movement.steadiness > 0.75)
    feel(&m, seconds: 10, speed: 2.3, cadence: 150, g: 0.9, uneven: 0.6); #expect(m.movement.steadiness < 0.5)
    feel(&m, seconds: 3, speed: 0.8, cadence: 100, g: 0.2); #expect(m.movement.trend == .falling)
}

// MARK: звук

/// Клип из чистых тонов: щелчок на каждой доле, ровный бас и мелодия.
private final class Tones: StemSource {
    let rate = 48000.0
    func read(track: Int, layer: Layer, from: Int, count: Int, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>) {
        for i in 0..<count {
            let f = from + i, t = Double(f) / rate, beat = 60 / library[track].bpm
            let u = (t + 1e-9).truncatingRemainder(dividingBy: beat)
            let tone: Double = switch layer {
            case .drums, .plain: u < 0.03 ? 0.4 * exp(-u * 120) * sin(2 * .pi * 1800 * u) : 0
            case .bass: 0.2 * sin(2 * .pi * 80 * t)
            case .band: 0.2 * sin(2 * .pi * 440 * t)
            case .pad: 0.1 * sin(2 * .pi * 220 * t)
            }
            let x = f < 0 ? 0 : tone
            l[i] = Float(x); r[i] = Float(x)
        }
    }
}
private func render(_ seconds: Double, _ mode: MusicMode = .gates, move: Movement = running, at events: [(Double, (inout Arranger) -> Void)]) -> (sound: [Float], mixer: StemMixer) {
    var a = Arranger(tracks: library, genre: .garageRock, mode: mode, seed: 3); a.move(move)
    let m = StemMixer(a, source: Tones(), rate: 48000); var l = [Float](repeating: 0, count: 480), r = l, out: [Float] = [], todo = events[...]
    for k in 0..<Int(seconds * 100) { while let e = todo.first, e.0 * 100 <= Double(k) { e.1(&m.arranger); todo.removeFirst() }; m.render(&l, &r, frames: 480); out += l }
    return (out, m)
}

@Test(arguments: [150.0, 158, 142]) func everyBeatIsHeardOnTimeThroughGatesAndForks(cadence: Double) {
    let (x, m) = render(40, move: Movement(gait: .running, cadence: cadence, energy: 0.6), at: [(3, { $0.gate(id: 1, genre: .garageRock) }), (7, { $0.gate(id: 2, genre: .garageRock) }), (13, { $0.gate(id: 3, genre: .garageRock) }), (20, { $0.gate(id: 4, genre: .hyperpop) }), (30, { $0.gate(id: 5, genre: .hyperpop, rare: true) })])
    var worst = 0.0
    for b in m.beats where b.frame > 2000 && b.frame + 3000 < x.count {
        // Щелчок в 1800 Гц: ищем его по резкому изменению соседних отсчётов.
        let near = (b.frame - 1200..<b.frame + 1200).map { abs(x[$0 + 1] - 2 * x[$0] + x[$0 - 1]) }
        let hit = near.firstIndex { $0 > 0.006 }
        #expect(hit != nil, "доля \(b.frame) пропала"); worst = max(worst, abs(Double((hit ?? 0) - 1200)) / 48)
    }
    #expect(worst < 14, "удар ушёл от доли на \(worst) мс")
}

@Test func bassStaysLevelAndNothingClicksAtTheSeams() {
    let (x, m) = render(30, at: [(2, { $0.gate(id: 1, genre: .garageRock) }), (6, { $0.gate(id: 2, genre: .garageRock) }), (12, { $0.gate(id: 3, genre: .garageRock) }), (18, { $0.gate(id: 4, genre: .hyperpop) }), (24, { $0.gate(id: 5, genre: .hyperpop) })])
    let seams = m.beats.filter { $0.beat.join != .flow && $0.frame > 48000 * 10 }; #expect(seams.count >= 3)
    for s in seams {
        // 80 Гц в окнах по 25 мс вокруг стыка: провала быть не должно.
        for k in -8..<8 {
            let a = s.frame + k * 1200; var c = 0.0, q = 0.0; for i in 0..<1200 { let w = 2 * Double.pi * 80 * Double(i) / 48000; c += Double(x[a + i]) * cos(w); q += Double(x[a + i]) * sin(w) }
            #expect((c * c + q * q).squareRoot() / 600 > 0.09, "бас провалился у \(Double(a) / 48000) с")
        }
    }
    #expect(x.allSatisfy { abs($0) < 1 })
}

@Test func openLayersSoundExactlyLikeTheFileAtItsOwnTempo() {
    let (x, m) = render(14, .route, at: [(0.5, { $0.gate(id: 1, genre: .garageRock) }), (3, { $0.gate(id: 2, genre: .garageRock) })])
    let b = m.beats.first { $0.frame > 48000 * 9 && $0.beat.join == .flow }!, s = Tones(); var sum = [Float](repeating: 0, count: 9600), l = sum, r = sum
    for layer in Layer.gated { s.read(track: b.beat.track, layer: layer, from: b.beat.beat * 19200, count: 9600, &l, &r); for i in l.indices { sum[i] += l[i] } }
    #expect((0..<9600).allSatisfy { abs(x[b.frame + $0] - sum[$0]) < 1e-3 })
}

@Test func atATrafficLightMotionModeFallsBackToThePadEvenWhenTheProgramSaysRun() {
    let (x, _) = render(18, .motion, move: Movement(gait: .running, cadence: 150, energy: 0.7), at: [(0, { $0.program = .running }), (8, { $0.move(Movement(gait: .standing)) })])
    // Щелчок в 1800 Гц слышен по резкому изменению соседних отсчётов, подложка в 220 Гц остаётся.
    func click(_ r: Range<Double>) -> Float { (Int(r.lowerBound * 48000)..<Int(r.upperBound * 48000)).map { abs(x[$0 + 1] - 2 * x[$0] + x[$0 - 1]) }.max()! }
    let still = x[(14 * 48000)..<(17 * 48000)]
    #expect(click(14..<17) < click(4..<7) * 0.05); #expect(still.map(abs).max()! > 0.02)
}

@Test func oneSpeedUpGivesOneBuildHoweverLongItLasts() {
    var s = Session(library, .motion, move: walking); s.play(24)
    s.arranger.move(Movement(gait: .running, cadence: 150, energy: 0.6, trend: .rising)); s.play(64)
    func builds() -> Int { zip(s.beats, s.beats.dropFirst()).filter { $0.tone.rise > 0.5 && $1.tone.rise == 0 }.count }
    #expect(builds() == 1)
    s.arranger.move(running); s.play(8); s.arranger.move(Movement(gait: .running, cadence: 150, energy: 0.6, trend: .rising)); s.play(24)
    #expect(builds() == 2, "новое ускорение - новый разгон")
}
