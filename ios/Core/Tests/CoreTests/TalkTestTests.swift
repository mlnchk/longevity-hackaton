import Foundation
import Testing
@testable import Core

/// Голос здесь собран из тонов, вдохи и ветер из шума. Настоящего запыхавшегося бегуна эти примеры не заменяют.
@Suite struct TalkTestTests {
    private static let rate = 16000.0
    /// Кусок звука: слоги голоса, вдох или тишина, секунды.
    private enum Part { case words(Double), breath(Double), hush(Double) }
    private static func sound(_ parts: [Part], random: inout SeededRandom) -> [Float] {
        var out: [Float] = [], phase = 0.0
        for p in parts {
            switch p {
            case .hush(let s): out += [Float](repeating: 0, count: Int(s * rate))
            case .breath(let s): out += (0..<Int(s * rate)).map { i in Float((random.unit() - 0.5) * 0.1 * sin(.pi * Double(i) / (s * rate))) }
            case .words(let s):
                for i in 0..<Int(s * rate) {
                    let t = Double(i) / rate; phase += 2 * .pi * (150 + 25 * sin(t * 5)) / rate
                    // Пять слогов в секунду с короткими согласными между ними.
                    let syllable = pow(max(0, sin(.pi * (t * 5).truncatingRemainder(dividingBy: 1))), 0.5)
                    out.append(Float(0.12 * syllable * (sin(phase) + 0.6 * sin(2 * phase) + 0.5 * sin(3 * phase) + 0.3 * sin(5 * phase))))
                }
            }
        }
        return out
    }
    /// Две секунды шума вокруг, потом ответ в том же шуме.
    private func judge(_ parts: [Part], noise: Double = 0.002, louder: Double = 0, hum: Double = 0) -> TalkTest.Result {
        var random = SeededRandom(7), t = TalkTest(rate: Self.rate), smooth = 0.0
        func around(_ x: [Float], _ gain: Double) -> [Float] {
            x.enumerated().map { i, v in
                smooth += ((random.unit() - 0.5) * 2 - smooth) * 0.3; let s = Double(i) / Self.rate
                return v + Float(gain * smooth * 2 + hum * gain * (1 + 0.6 * sin(2 * .pi * 2 * s)) * (sin(2 * .pi * 220 * s) + sin(2 * .pi * 440 * s)))
            }
        }
        let quiet = around([Float](repeating: 0, count: Int(2 * Self.rate)), noise)
        var words = SeededRandom(3); var answer = Self.sound(parts, random: &words); answer += [Float](repeating: 0, count: max(0, Int(8 * Self.rate) - answer.count))
        let after = around(answer, noise * pow(10, louder / 20))
        quiet.withUnsafeBufferPointer { t.background($0) }; t.ask()
        // Микрофон отдаёт звук кусками, и границы кусков ничего не значат.
        for i in stride(from: 0, to: after.count, by: 1111) { after[i..<min(after.count, i + 1111)].withUnsafeBufferPointer { t.hear($0) } }
        return t.result(louder: louder)
    }
    private let sentence: [Part] = [.hush(0.6), .words(3.4), .breath(0.5), .words(2)]
    private let gasps: [Part] = [.hush(0.6), .words(0.7), .breath(0.8), .words(0.6), .breath(0.9), .words(0.8), .breath(0.8), .words(0.6), .breath(0.8)]

    @Test(arguments: [0.002, 0.02]) func Длинная_фраза_на_одном_дыхании_значит_легко(noise: Double) { #expect(judge(sentence, noise: noise).breath == .easy) }
    @Test(arguments: [0.002, 0.02]) func Пара_слов_между_вдохами_значит_тяжело(noise: Double) { #expect(judge(gasps, noise: noise).breath == .hard) }
    @Test func Утонувший_в_шуме_голос_не_оценивается() {
        #expect(judge(sentence, noise: 0.3).breath == .none)
        #expect(judge(gasps, noise: 0.3).breath == .none)
    }
    @Test func Молчание_одно_слово_и_пыхтение_без_слов_не_оцениваются() {
        #expect(judge([]).breath == .none)
        #expect(judge([.hush(0.6), .words(0.5)]).breath == .none)
        #expect(judge(Array(repeating: .breath(0.5), count: 14)).breath == .none)
    }
    @Test func Музыка_ставшая_громче_не_сходит_за_ответ() { #expect(judge([], noise: 0.01, louder: 14, hum: 1).breath == .none) }
}
