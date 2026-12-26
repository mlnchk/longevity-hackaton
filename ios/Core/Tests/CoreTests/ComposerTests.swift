import Foundation
import Testing
@testable import Core

private typealias Gate = (i: Instrument, g: Genre)
private let route: [Gate] = [(.pulse, .industrialRock), (.chords, .garageRock), (.clicks, .industrialRock), (.bass, .hyperpop), (.arp, .hyperpop), (.claps, .garageRock), (.lead, .industrialRock)]
private let sixteenth = 15 / 160.0

/// Бегун с воротами каждые 45 метров. Музыка идёт на 160 шагах в минуту, скорость зависит от места на маршруте.
private struct Jog {
    var composer: Composer, metres = 0.0, step = 0, heard: [(at: Double, note: Note, step: Int)] = []
    var seconds: Double { Double(step) * sixteenth }
    init(seed: UInt64 = 3, usual: Double = beginnerPace) { composer = Composer(seed: seed, key: 24, usual: usual) }
    mutating func tick(_ speed: Double) {
        composer.run(speed: speed, cadence: 0, dt: sixteenth); metres += speed * sixteenth
        for n in composer.step(step % 16, bar: step / 16) { heard.append((seconds, n, step)) }
        step += 1
    }
    mutating func go(_ gates: [Gate], _ speed: (Double) -> Double) {
        let from = metres
        for (k, g) in gates.enumerated() { composer.gate(g.i, g.g); while metres < from + Double(k + 1) * 45 { tick(speed(metres - from)) } }
    }
    mutating func go(seconds s: Double, _ speed: (Double) -> Double) { let from = seconds; while seconds < from + s { tick(speed(seconds - from)) } }
    /// Готовый трек: восемь тактов ровным бегом после последней партии.
    mutating func finished() -> Set<String> {
        go(seconds: 12) { _ in beginnerPace }; while step % 128 != 0 { tick(beginnerPace) }
        let from = step; for _ in 0..<128 { tick(beginnerPace) }
        return Set(heard.filter { $0.step >= from }.map { "\($0.note.role) \($0.step - from) \($0.note.pitch)" })
    }
}
private func track(_ gates: [Gate], _ speed: (Double) -> Double) -> Set<String> { var j = Jog(); j.go(gates, speed); return j.finished() }
/// Доля общих нот двух треков.
private func shared(_ a: Set<String>, _ b: Set<String>) -> Double { Double(a.intersection(b).count) / Double(a.union(b).count) }

private func walk(_: Double) -> Double { 1.25 }
private func even(_: Double) -> Double { beginnerPace }
/// Последние 15 метров каждой партии быстрее на треть.
private func surges(_ m: Double) -> Double { m.truncatingRemainder(dividingBy: 45) > 23 ? beginnerPace * 1.35 : beginnerPace * 0.95 }

@Test func sameRouteRunDifferentlyMakesDifferentTracks() {
    let w = track(route, walk), e = track(route, even), s = track(route, surges)
    print("нот шагом \(w.count), ровно \(e.count), с рывками \(s.count); общих шаг/ровно \(shared(w, e)), ровно/рывки \(shared(e, s)), шаг/рывки \(shared(w, s))")
    #expect(shared(w, e) < 0.6); #expect(shared(e, s) < 0.7); #expect(shared(w, s) < 0.6)
    #expect(Double(w.count) < Double(e.count) * 0.7, "шаг даёт редкую партию")
    #expect(w.count > 100, "но трек остаётся треком")
    #expect(track(route, even) == e, "один и тот же бег - один и тот же трек")
}
@Test(arguments: [[6, 5, 4, 3, 2, 1, 0], [1, 0, 2, 3, 4, 5, 6], [3, 4, 0, 6, 1, 5, 2]]) func sameGatesInAnotherOrderMakeAnotherTrack(order: [Int]) {
    let same = shared(track(route, even), track(order.map { route[$0] }, even))
    print("порядок \(order): общих нот \(same)"); #expect(same < 0.6)
}
@Test(arguments: [Instrument.pulse, .clicks, .bass, .claps, .chords, .arp, .lead], Genre.allCases) func paceWritesThePartAndItStaysInTheLoop(instrument: Instrument, genre: Genre) {
    func rhythm(_ j: Jog, from a: Double, to b: Double) -> [Int: Set<Int>] {
        Dictionary(grouping: j.heard.filter { $0.at >= a && $0.at < b && $0.note.role == Role(instrument) }) { ($0.step / 16) % 4 }.mapValues { Set($0.map { $0.step % 16 }) }
    }
    // Ровный бег: луп повторяет то, что бегун слышал, пока играл.
    var steady = Jog(); steady.composer.gate(instrument, genre); steady.go(seconds: 60, even)
    #expect(rhythm(steady, from: 6, to: 18) == rhythm(steady, from: 24, to: 36)); #expect(!rhythm(steady, from: 24, to: 36).isEmpty)
    // Первую половину шёл, вторую бежал: и в лупе начало редкое, а конец плотный.
    var grown = Jog(); grown.composer.gate(instrument, genre); while grown.metres < 44 { grown.tick(grown.metres < 20 ? 1.2 : 2.7) }; grown.go(seconds: 20) { _ in 2.4 }
    let loop = rhythm(grown, from: grown.seconds - 12, to: grown.seconds)
    #expect((loop[0]?.count ?? 0) + (loop[1]?.count ?? 0) < (loop[2]?.count ?? 0) + (loop[3]?.count ?? 0), "\(loop)")
}
@Test(arguments: [1.65, 2.1, 3.4]) func onlyTheRunnersOwnPaceMatters(usual: Double) {
    // Две минуты бега: игра узнаёт обычный темп. Дальше важно только отношение к нему.
    var j = Jog(); j.go(seconds: 120) { _ in usual }
    #expect(j.composer.pace.stride == .steady, "\(j.composer.pace.usual)")
    j.go(seconds: 4) { _ in usual * 1.3 }; #expect(j.composer.pace.stride == .fast)
    j.go(seconds: 6) { _ in usual * 0.55 }; #expect(j.composer.pace.stride == .walk)
}
@Test(arguments: [(1.2, 2.1), (2.1, 2.8), (2.1, 1.2)]) func paceChangeIsHeardWithinTwoSeconds(from: Double, to: Double) {
    // Партия уже пишется, темп меняется на девятой секунде: ритм расходится с тем, где бегун темп не менял.
    func run(_ change: Bool) -> [(at: Double, note: Note, step: Int)] { var j = Jog(); j.composer.gate(.arp, .industrialRock); j.go(seconds: 14) { $0 > 9 && change ? to : from }; return j.heard }
    let a = Dictionary(grouping: run(false), by: \.step), b = Dictionary(grouping: run(true), by: \.step)
    let first = (0..<149).first { a[$0]?.map(\.note) != b[$0]?.map(\.note) }.map { Double($0) * sixteenth - 9 }
    print("\(from) → \(to) м/с: слышно через \(first ?? .infinity) с"); #expect((first ?? 99) < 2)
}
@Test func noisyGPSDoesNotShakeTheTrack() {
    var r = SeededRandom(7), v = 0.0, changes = 0, turning = 0, last = Pace.Stride.steady, j = Jog(); j.go(seconds: 20, even); last = j.composer.pace.stride
    for k in 0..<Int(300 / sixteenth) {
        if k % 11 == 0 { v = beginnerPace + (r.unit() + r.unit() + r.unit() - 1.5) * 0.5; if r.unit() < 0.03 { v = 0 } }
        j.tick(v); if j.composer.pace.stride != last { changes += 1; last = j.composer.pace.stride }; if j.composer.pace.trend != .even { turning += 1 }
    }
    print("за 5 минут ровного бега с шумом: смен \(changes), ложных рывков \(Double(turning) * sixteenth) с")
    #expect(changes < 10); #expect(Double(turning) * sixteenth < 15)
}
@Test func secondGateOfTheSameInstrumentReplacesThePart() {
    var j = Jog(); j.go([(.kick, .industrialRock), (.arp, .hyperpop)], even); j.go(seconds: 1, even)
    let before = j.composer.loops[1].sheet.steps
    j.go([(.arp, .hyperpop)], even)
    #expect(j.composer.loops.map(\.instrument) == [.kick, .arp]); #expect(j.composer.loops[1].sheet.steps != before)
    j.go([(.kick, .garageRock)], even); #expect(j.composer.loops.map(\.genre) == [.hyperpop, .garageRock])
    // «Полный газ» обновляет самую старую партию, новых не добавляет.
    j.go([(.full, .industrialRock)], even); #expect(j.composer.loops.map(\.instrument) == [.kick, .arp]); #expect(j.composer.loops.map(\.genre) == [.garageRock, .industrialRock])
}
/// Через `Synth`, как это видит приложение.
@Test func screenShowsWhatIsBeingRecorded() {
    let s = Synth(sampleRate: 44100, seed: 1); s.update { $0.bpm = 160 }
    var l = [Float](repeating: 0, count: 512), r = l
    func run(_ seconds: Double, _ v: Double) { for _ in 0..<Int(seconds * 44100 / 512) { s.run(speed: v, dt: 512 / 44100); s.render(left: &l, right: &r, frames: 512) } }
    run(2, 2); #expect(s.jam.take == nil)
    s.gate(.bass, .hyperpop); run(5, 2)
    #expect(s.jam.take?.part == Jam.Part(instrument: .bass, genre: .hyperpop)); #expect(abs((s.jam.take?.left ?? 0) - 30) < 1.5)
    let left = s.jam.take?.left ?? 0
    run(5, 0); #expect(abs((s.jam.take?.left ?? 0) - left) < 1.5, "остановился - запись ждёт")
    run(18, 2); #expect(s.jam.take == nil); #expect(s.jam.loops == [Jam.Part(instrument: .bass, genre: .hyperpop)])
    s.gate(.claps, .garageRock, zone: 12); run(3, 2); #expect(abs((s.jam.take?.progress ?? 0) - 0.5) < 0.12, "ворота стоят чаще - запись короче"); run(5, 2); #expect(s.jam.take == nil)
    // Финиш посреди партии: остановился и слушает трек.
    s.gate(.kick, .industrialRock); run(5, 2); run(8, 0); #expect(s.jam.stride == .still)
    s.replay(); s.render(left: &l, right: &r, frames: 512); for _ in 0..<20 { s.render(left: &l, right: &r, frames: 512) }; #expect(s.jam.take == nil); #expect(s.jam.loops.count == 3); #expect(s.jam.stride != .still)
}
@Test func fullBandPlaysCleanAndLouderThanOneInstrument() {
    func play(_ gates: [Gate], _ v: Double) -> [Float] {
        let s = Synth(sampleRate: 44100, seed: 2); s.update { $0.bpm = 160; $0.level = 10; $0.effort = v < 1.6 ? 0.5 : 1 }
        for g in gates { s.gate(g.i, g.g); for _ in 0..<40 { s.run(speed: v, dt: 0.5); _ = render(s, 0.05) }; _ = render(s, 0.5) }
        return render(s, 6)
    }
    let one = play([route[0]], beginnerPace), band = play(route, beginnerPace), strolled = play(route, 1.25)
    let squashed = Double(band.count { abs($0) > 0.85 }) / Double(band.count)
    print("громкость: одна партия \(rms(one)), все \(rms(band)), шагом \(rms(strolled)); верха ровно \(bright(band)), шагом \(bright(strolled)); перегруз \(squashed)")
    #expect(rms(band) > rms(one)); #expect(squashed < 0.02); #expect(rms(strolled) < rms(band)); #expect(bright(strolled) < bright(band) * 0.8)
}
