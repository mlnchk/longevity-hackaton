import Accelerate
import Foundation
import Testing
@testable import Core

func render(_ s: Synth, _ sec: Double, sr: Double = 44100) -> [Float] {
    let blocks = Int(sec * sr / 512); var out = [Float](repeating: 0, count: blocks * 1024), l = [Float](repeating: 0, count: 512), r = l, one: Float = 1
    for b in 0..<blocks {
        s.render(left: &l, right: &r, frames: 512)
        out.withUnsafeMutableBufferPointer { p in vDSP_vsmul(l, 1, &one, p.baseAddress! + b * 1024, 2, 512); vDSP_vsmul(r, 1, &one, p.baseAddress! + b * 1024 + 1, 2, 512) }
    }
    return out
}
func rms(_ x: [Float]) -> Double { Double(vDSP.rootMeanSquare(x)) }
/// Доля энергии в верхах: первая разность подчёркивает высокие частоты.
func bright(_ x: [Float]) -> Double { rms(jumps(x)) }
/// Разность соседних сэмплов левого канала.
private func jumps(_ x: [Float]) -> [Float] {
    var d = [Float](repeating: 0, count: x.count / 2 - 1)
    x.withUnsafeBufferPointer { vDSP_vsub($0.baseAddress!, 2, $0.baseAddress! + 2, 2, &d, 1, vDSP_Length(d.count)) }
    return d
}
private func track(_ genres: [Genre], level: Int, seed: UInt64 = 1, bpm: Double = 160) -> Synth {
    let s = Synth(sampleRate: 44100, seed: seed); s.update { $0.genres = genres; $0.level = level; $0.bpm = bpm }; return s
}
private func all(_ g: Genre) -> [Genre] { .init(repeating: g, count: Stage.all.count) }
/// Три чистых жанра и три маршрута, где жанр меняется на каждой ступени.
private let mixes: [[Genre]] = Genre.allCases.map(all) + (0..<3).map { k in Stage.all.indices.map { Genre(rawValue: ($0 + k) % 3)! } }

@Test(arguments: zip(mixes, [1, 2, 3, 1, 2, 3] as [UInt64])) func everyStageIsRicherThanTwoBefore(genres: [Genre], seed: UInt64) {
    var loud: [Double] = [], high: [Double] = [], squashed = 0.0
    for level in 0...10 {
        let s = track(genres, level: level, seed: seed, bpm: 165)
        _ = render(s, 1); let x = render(s, 5.9)
        loud.append(rms(x)); high.append(bright(x))
        // Выше 0,85 выходной ограничитель уже слышно давит звук.
        squashed = max(squashed, Double(vDSP.absolute(x).count { $0 > 0.85 }) / Double(x.count))
        #expect(x.allSatisfy { $0.isFinite })
    }
    print(genres.prefix(3), "громкость", loud.map { String(format: "%.3f", $0) }.joined(separator: " "), "| верха", high.map { String(format: "%.4f", $0) }.joined(separator: " "), "| перегруз", squashed)
    for i in 2...10 { #expect(high[i] > high[i - 2], "верха, ступень \(i)") }
    for i in 1...10 { #expect(loud[i] > loud[max(0, i - 2)] * 0.93, "громкость, ступень \(i)") }
    #expect(loud[10] > loud[0] * 2); #expect(squashed < 0.02)
}
/// Рисунок такта: громкость и верха каждой из 16 долей, усреднённые по тактам. Не зависит от громкости трека.
private func pattern(_ genre: Genre, level: Int, seed: UInt64) -> [Double] {
    let s = track(all(genre), level: level, seed: seed), slot = Int(44100 * 15 / 160.0) * 2, x = render(s, 12.1)
    func unit(_ v: [Double]) -> [Double] { let n = sqrt(v.reduce(0) { $0 + $1 * $1 }); return v.map { $0 / n } }
    var low = [Double](repeating: 0, count: 16), top = low
    for k in 0..<128 { let part = Array(x[Int(Double(k) * 44100 * 15 / 160) * 2 ..< Int(Double(k) * 44100 * 15 / 160) * 2 + slot]); low[k % 16] += rms(part); top[k % 16] += bright(part) }
    return unit(low) + unit(top)
}
@Test(arguments: [0, 1, 4, 10]) func genresHaveTheirOwnGroove(level: Int) {
    func far(_ a: [Double], _ b: [Double]) -> Double { sqrt(zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }) }
    let p = Genre.allCases.map { g in [1, 2].map { pattern(g, level: level, seed: $0) } }
    let same = p.map { far($0[0], $0[1]) }.max()!
    let other = [(0, 1), (0, 2), (1, 2)].map { far(p[$0.0][0], p[$0.1][0]) }.min()!
    print("ступень \(level): внутри жанра \(same), между жанрами \(other)")
    #expect(other > same * 1.5)
}
@Test func stageWithoutGenrePlaysTechno() {
    #expect(render(track([], level: 10), 4) == render(track(all(.industrialRock), level: 10), 4))
    #expect(render(track([.garageRock, .hyperpop], level: 10), 4) == render(track([.garageRock, .hyperpop] + all(.industrialRock).dropFirst(2), level: 10), 4))
}
/// Такт при 160 шагах в минуту длится 1,5 секунды. Меняем жанр посреди второго такта.
@Test(arguments: [0, 5, 10]) func genreChangesOnTheBarWithoutAClick(level: Int) {
    let bar = Int(1.5 * 44100)
    func peak(_ x: [Float]) -> Float { vDSP.maximumMagnitude(jumps(x)) }
    for (from, to) in [(Genre.garageRock, Genre.hyperpop), (.hyperpop, .industrialRock), (.industrialRock, .garageRock)] {
        let old = render(track(all(from), level: level), 6), new = render(track(all(to), level: level), 6)
        let s = track(all(from), level: level); var x = render(s, 2.2); s.update { $0.genres = all(to) }; x += render(s, 3.8)
        let same = min(x.count, old.count), change = zip(x, old).enumerated().first { $1.0 != $1.1 }.map { $0.offset / 2 } ?? same
        print("\(from) → \(to), ступень \(level): смена на \(Double(change) / 44100) с, скачок \(peak(x)) против \(peak(old)) и \(peak(new))")
        #expect(abs(change - bar * 2) < 200, "смена на границе такта")
        #expect(peak(Array(x[(bar * 2 - 2000) * 2 ..< (bar * 2 + 6000) * 2])) <= max(peak(old), peak(new)) * 1.1)
    }
}
@Test func standingStillMuffles() {
    let s = Synth(sampleRate: 44100, seed: 1); s.update { $0.level = 10; $0.bpm = 165 }
    let run = render(s, 4); s.update { $0.effort = 0 }; _ = render(s, 1.5)
    #expect(bright(render(s, 3)) < bright(run) * 0.2)
}
@Test(arguments: Genre.allCases) func walkingIsCalmerButKeepsTheWholeTrack(genre: Genre) {
    let s = track(all(genre), level: 8, bpm: 165)
    _ = render(s, 2); let run = render(s, 6)
    s.update { $0.effort = 0.5; $0.bpm = 118 }; _ = render(s, 4); let walk = render(s, 6)
    s.update { $0.effort = 0 }; _ = render(s, 2); let still = render(s, 6)
    s.update { $0.effort = 1; $0.bpm = 165 }; _ = render(s, 4); let again = render(s, 6)
    print(genre, "громкость бег/шаг/стоянка", rms(run), rms(walk), rms(still), "верха", bright(run), bright(walk), bright(still))
    #expect(bright(walk) < bright(run) * 0.8); #expect(rms(walk) > rms(run) * 0.5)
    #expect(bright(walk) > bright(still) * 3)
    #expect(bright(again) > bright(run) * 0.85, "побежал снова, всё собранное на месте")
}
/// Вычитаем из трека с редкой нотой точно такой же трек без неё: остаётся только её партия.
@Test(arguments: RareSound.allCases) func rareVoiceIsHeardOverTheTrack(sound: RareSound) {
    for level in [1, 5, 10] {
        func mix(_ r: Set<RareSound>) -> [Float] { let s = Synth(sampleRate: 44100, seed: 2); s.update { $0.level = level; $0.bpm = 160; $0.rares = r }; _ = render(s, 1.5); return render(s, 6) }
        let base = mix([]), rare = mix([sound]), part = rms(zip(rare, base).map(-)) / rms(base)
        print(sound, "ступень", level, "доля в миксе", part)
        #expect(part > 0.25)
    }
}
/// Время процессора, а не часов: соседние тесты не мешают.
private func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
@Test func fastEnoughForPhone() {
    for genre in Genre.allCases {
        let s = Synth(sampleRate: 48000, seed: 1); s.update { $0.genres = all(genre); $0.level = 10; $0.bpm = 185; $0.lift = 3; $0.rares = Set(RareSound.allCases) }
        let t = cpu(); _ = render(s, 5, sr: 48000); let load = (cpu() - t) / 5
        print("\(genre), загрузка ядра на полном газу: \(Int(load * 100))%"); #expect(load < 0.25)
    }
}
/// Послушать нарастание целиком: TREK_WAV=/путь/файл.wav swift test --filter wav
@Test(.enabled(if: ProcessInfo.processInfo.environment["TREK_WAV"] != nil)) func wav() throws {
    let s = Synth(sampleRate: 44100, seed: 5); var x: [Float] = [], k = 0
    s.update { $0.bpm = 165 }
    for score in 0..<96 { let v = score * 2; s.update { $0.level = Stage.level(v); $0.fraction = Stage.fraction(v); $0.lift = Stage.lift(v) }; if score == 40 { s.update { $0.rares = [.bells] }; s.collect(rare: .bells) }; s.collect(index: k, pan: k % 2 == 0 ? -0.4 : 0.4, record: score % 17 == 16); k += 1; x += render(s, 0.85) }
    var d = Data(); func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }; func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
    d += "RIFF".utf8; u32(36 + x.count * 2); d += "WAVEfmt ".utf8; u32(16); u16(1); u16(2); u32(44100); u32(176400); u16(4); u16(16); d += "data".utf8; u32(x.count * 2)
    for v in x { withUnsafeBytes(of: Int16(v * 32000).littleEndian) { d.append(contentsOf: $0) } }
    try d.write(to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["TREK_WAV"]!))
}
