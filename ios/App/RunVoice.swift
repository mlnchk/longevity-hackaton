import AVFoundation
import Core
import Observation
import SwiftUI

/// Саманта на бегу: решает `RunTalk`, здесь она говорит, показывает реплику и слушает ответ.
@MainActor @Observable final class RunVoice {
    /// Реплика на экране, пока звучит и ещё пару секунд.
    private(set) var line: String?
    private(set) var speaking = false
    /// Ждёт ответа на вопрос: микрофон открыт.
    private(set) var listening = false
    /// Кнопка голоса. Помнится между пробежками. Выключенный голос выключает и вопросы.
    var on = UserDefaults.standard.object(forKey: "voice") as? Bool ?? true { didSet {
        guard on != oldValue else { return }
        UserDefaults.standard.set(on, forKey: "voice"); talk.voice = on; if !on { hush() }
    } }

    /// Приглушить музыку на время реплики.
    @ObservationIgnored var duck: (Bool) -> Void = { _ in }
    /// Строка в журнал пробежки: что сказала и что поняла.
    @ObservationIgnored var note: (String) -> Void = { _ in }
    @ObservationIgnored private let lines: [Remark]
    @ObservationIgnored private var talk: RunTalk
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var saying: Task<Void, Never>?

    init() {
        lines = Bundle.main.url(forResource: "run-lines", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Remark].self, from: $0) } ?? []
        talk = RunTalk([], seed: 0)
    }

    func begin(seed: UInt64) {
        hush(); talk = RunTalk(lines, seed: seed ^ UInt64(Date.now.timeIntervalSince1970)); talk.voice = on
        // Вопросы про дыхание включит микрофон.
        talk.microphone = .denied
    }
    /// Зовётся 10 раз в секунду.
    func step(_ m: RunTalk.Moment) {
        var m = m; m.speaking = speaking || listening
        switch talk.next(m) {
        case .say(let l): say(l)
        case .requestMicrophone, nil: break
        }
    }
    func finish() { hush(); if let l = talk.finish() { say(l) } }
    /// Замолкает сразу и отпускает музыку.
    func hush() { saying?.cancel(); saying = nil; player?.stop(); player = nil; if speaking { duck(false) }; speaking = false; listening = false; line = nil }

    private func say(_ l: RunTalk.Line) {
        saying?.cancel(); speaking = true; note("say \(l.kind.rawValue) \(l.ids.joined(separator: " "))")
        let records = l.remarks.map { Bundle.main.url(forResource: $0.id, withExtension: "m4a") }
        line = l.remarks.map(\.text).joined(separator: " ")
        saying = Task {
            if records.contains(where: { $0 != nil }) { duck(true); try? await Task.sleep(for: .seconds(0.2)) }
            for (r, url) in zip(l.remarks, records) {
                guard !Task.isCancelled else { return }
                // Без записи реплика видна столько, сколько её читают на бегу.
                var length = 1.2 + Double(r.text.count) * 0.06
                if let url, let p = try? AVAudioPlayer(contentsOf: url) { player = p; p.volume = AudioOutput.silent ? 0 : 1; p.play(); length = p.duration + 0.08 }
                try? await Task.sleep(for: .seconds(length))
            }
            guard !Task.isCancelled else { return }
            player = nil; duck(false); speaking = false
            try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { line = nil }
        }
    }
}

/// Кнопка голоса на экране бега.
struct VoiceButton: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        Button { m.voice.on.toggle(); UISelectionFeedbackGenerator().selectionChanged() } label: {
            Image(systemName: m.voice.on ? "speaker.wave.2.fill" : "speaker.slash.fill").font(.text(21, .bold)).contentTransition(.symbolEffect(.replace)).foregroundStyle(m.voice.on ? .white : quiet).frame(width: 56, height: 56).background(key, in: .circle).contentShape(.circle)
        }.buttonStyle(.plain).accessibilityLabel("Samantha's voice").accessibilityValue(m.voice.on ? "On" : "Off").accessibilityHint("Turns her comments and questions on or off")
    }
}
/// Что она говорит, словами.
struct VoiceCaption: View {
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        ZStack {
            if let t = m.voice.line {
                HStack(spacing: Gap.small) { Image(systemName: m.voice.listening ? "mic.fill" : "quote.opening").font(.text(15, .bold)).foregroundStyle(sun); Text(t).font(.text(19, .bold)).fixedSize(horizontal: false, vertical: true) }
                    .foregroundStyle(.white).padding(.horizontal, Gap.wide).padding(.vertical, Gap.edge).background(night, in: .rect(cornerRadius: Corner.card)).id(t).transition(.opacity)
                    .accessibilityElement(children: .combine).accessibilityLabel("Samantha: \(t)")
            }
        }.animation(calm ? nil : .easeOut(duration: 0.2), value: m.voice.line)
    }
}
