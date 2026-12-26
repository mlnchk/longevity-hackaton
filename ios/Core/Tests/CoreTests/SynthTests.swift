import Foundation
import Testing
@testable import Core

func render(_ s: Synth, _ sec: Double, sr: Double = 44100) -> [Float] {
    var out: [Float] = []; var l = [Float](repeating: 0, count: 512), r = l
    for _ in 0..<Int(sec * sr / 512) { s.render(left: &l, right: &r, frames: 512); for i in 0..<512 { out.append(l[i]); out.append(r[i]) } }
    return out
}
func rms(_ x: [Float]) -> Double { sqrt(x.reduce(0) { $0 + Double($1) * Double($1) } / Double(x.count)) }
/// Доля энергии в верхах: первая разность подчёркивает высокие частоты.
func bright(_ x: [Float]) -> Double { var e = 0.0; for i in stride(from: 2, to: x.count, by: 2) { let d = Double(x[i] - x[i - 2]); e += d * d }; return sqrt(e / Double(x.count / 2)) }

@Test func everyStageIsRicherThanTwoBefore() {
    for seed: UInt64 in [1, 2, 3] {
        var loud: [Double] = [], high: [Double] = [], peak: Float = 0
        for level in 0...10 {
            let s = Synth(sampleRate: 44100, seed: seed); s.update { $0.level = level; $0.bpm = 165 }
            _ = render(s, 1); let x = render(s, 5.9)
            loud.append(rms(x)); high.append(bright(x)); peak = max(peak, x.map(abs).max()!)
            #expect(x.allSatisfy { $0.isFinite })
        }
        print("seed \(seed) громкость", loud.map { String(format: "%.3f", $0) }.joined(separator: " "), "| верха", high.map { String(format: "%.4f", $0) }.joined(separator: " "), "| пик", peak)
        for i in 2...10 { #expect(high[i] > high[i - 2], "верха, ступень \(i)"); }
        for i in 1...10 { #expect(loud[i] > loud[max(0, i - 2)] * 0.93, "громкость, ступень \(i)") }
        #expect(loud[10] > loud[0] * 2); #expect(peak < 0.95)
    }
}
@Test func standingStillMuffles() {
    let s = Synth(sampleRate: 44100, seed: 1); s.update { $0.level = 10; $0.bpm = 165 }
    let run = render(s, 4); s.update { $0.effort = 0 }; _ = render(s, 1.5)
    #expect(bright(render(s, 3)) < bright(run) * 0.2)
}
@Test func fastEnoughForPhone() {
    let s = Synth(sampleRate: 48000, seed: 1); s.update { $0.level = 10; $0.bpm = 185 }
    let t = Date(); _ = render(s, 10, sr: 48000); let load = Date().timeIntervalSince(t) / 10
    print("загрузка ядра на полном газу: \(Int(load * 100))%"); #expect(load < 0.25)
}
/// Послушать нарастание целиком: TREK_WAV=/путь/файл.wav swift test --filter wav
@Test(.enabled(if: ProcessInfo.processInfo.environment["TREK_WAV"] != nil)) func wav() throws {
    let s = Synth(sampleRate: 44100, seed: 5); var x: [Float] = [], k = 0
    s.update { $0.bpm = 165 }
    for score in 0..<96 { let v = min(score, 90); s.update { $0.level = Stage.level(v); $0.fraction = Stage.fraction(v) }; s.collect(index: k, pan: k % 2 == 0 ? -0.4 : 0.4, record: score % 17 == 16); k += 1; x += render(s, 0.85) }
    var d = Data(); func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }; func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
    d += "RIFF".utf8; u32(36 + x.count * 2); d += "WAVEfmt ".utf8; u32(16); u16(1); u16(2); u32(44100); u32(176400); u16(4); u16(16); d += "data".utf8; u32(x.count * 2)
    for v in x { withUnsafeBytes(of: Int16(v * 32000).littleEndian) { d.append(contentsOf: $0) } }
    try d.write(to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["TREK_WAV"]!))
}
