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
    /// Что ухо поняло в последний раз, с числами. Для дев-меню.
    private(set) var verdict: String?
    /// Кнопка голоса. Помнится между пробежками. Выключенный голос выключает и вопросы.
    var on = UserDefaults.standard.object(forKey: "voice") as? Bool ?? true { didSet {
        guard on != oldValue else { return }
        UserDefaults.standard.set(on, forKey: "voice"); talk.voice = on; if !on { hush() }
    } }

    /// Приглушить музыку на время реплики.
    @ObservationIgnored var duck: (Bool) -> Void = { _ in }
    /// Приглушить её глубже, пока открыт микрофон.
    @ObservationIgnored var clear: (Bool) -> Void = { _ in }
    /// Дать сессии микрофон. false - музыка из-за этого переехала бы, вопросов в этой пробежке не будет.
    @ObservationIgnored var openMicrophone: () -> Bool = { false }
    /// Громкость музыки из динамика телефона, дБ. В наушниках она микрофону не мешает, тогда nil.
    @ObservationIgnored var loudness: () -> Double? = { nil }
    /// Строка в журнал пробежки: что сказала и что поняла.
    @ObservationIgnored var note: (String) -> Void = { _ in } { didSet { speaker.note = note } }
    @ObservationIgnored private let lines: [Remark]
    @ObservationIgnored private var talk: RunTalk
    @ObservationIgnored private let speaker = Speaker()
    @ObservationIgnored private var saying: Task<Void, Never>?
    @ObservationIgnored private let ear = Ear()
    @ObservationIgnored private var cleared = false
    @ObservationIgnored private var requested = false
    /// Спросить сразу, как дадут микрофон: вопрос вызвали кнопкой.
    @ObservationIgnored private var retry = false

    init() {
        lines = Bundle.main.url(forResource: "run-lines", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Remark].self, from: $0) } ?? []
        talk = RunTalk([], seed: 0)
    }

    func begin(seed: UInt64) {
        hush(); speaker.told = nil; talk = RunTalk(lines, seed: seed ^ UInt64(Date.now.timeIntervalSince1970)); talk.voice = on
        talk.microphone = Ear.permission; requested = false
    }
    /// Музыке стоит сразу начать в сессии с микрофоном: разрешение уже есть и вопросы будут.
    var hears: Bool { on && Ear.permission == .allowed }
    /// Зовётся 10 раз в секунду.
    func step(_ m: RunTalk.Moment) {
        var m = m; m.speaking = speaking || listening
        act(talk.next(m))
    }
    /// Реплика сразу, по кнопке из дев-меню.
    func now(_ k: RunTalk.Kind) { hush(); if k == .ask { talk.microphone = Ear.permission; requested = false; retry = talk.microphone == .unknown; if talk.microphone == .denied { verdict = "microphone is off in Settings" } }; act(talk.now(k)) }
    private func act(_ a: RunTalk.Act?) {
        switch a {
        case .say(let l): l.kind == .ask ? ask(l.remarks) : say(l.remarks, l.kind.rawValue)
        case .requestMicrophone: request()
        case nil: break
        }
    }
    /// Соло-арка: музыка та же, тишина короче.
    func passedSolo() { talk.passedSolo() }
    /// Открыл голограмму.
    func found() { talk.found() }
    /// Пробежал арку: дальше восемь тактов слышно только музыку.
    func passed(surprise: Bool = false) { talk.passed(surprise: surprise) }
    func finish() { hush(); if let l = talk.finish() { say(l.remarks, l.kind.rawValue) } }
    /// Замолкает сразу и отпускает музыку.
    func hush() { saying?.cancel(); saying = nil; speaker.stop(); if speaking { duck(false) }; speaking = false; deafen(); line = nil }
    private func deafen() { ear.close(); listening = false; if cleared { cleared = false; clear(false) } }

    /// Любая реплика из дев-меню, чтобы услышать голос. `alone` - музыки нет, и сессию никто не держит.
    func trial(alone: Bool) {
        guard let r = lines.filter({ ["joke", "start", "finish"].contains($0.tag) && $0.text != line }).randomElement() else { return }
        hush(); let s = AVAudioSession.sharedInstance()
        if alone { try? s.setCategory(.playback, mode: .default); try? s.setActive(true) }
        say([r], "trial")
        if alone { let mine = saying; Task { await mine?.value; if mine?.isCancelled == false { try? s.setActive(false, options: .notifyOthersOnDeactivation) } } }
    }

    /// Разрешение нужно к первому вопросу, а не на старте. Отказ - вопросов не будет, остальное работает.
    private func request() {
        guard !requested, UIApplication.shared.applicationState == .active else { return }
        requested = true
        Task { let ok = await AVAudioApplication.requestRecordPermission(); note("mic \(ok ? "allowed" : "denied")"); talk.microphone = ok ? .allowed : .denied; if ok, retry { act(talk.now(.ask)) }; retry = false }
    }
    /// Вопрос и ответ: сначала две секунды слышно, как шумно вокруг, потом она спрашивает и восемь секунд слушает.
    private func ask(_ remarks: [Remark]) {
        saying?.cancel(); deafen(); speaking = true; cleared = true; clear(true)
        saying = Task {
            // Микрофон включается под уже тихую музыку: если она на миг прервётся, это почти не слышно.
            try? await Task.sleep(for: .seconds(0.3)); guard !Task.isCancelled else { return }
            let session = openMicrophone()
            if session { try? await Task.sleep(for: .seconds(0.2)); guard !Task.isCancelled else { return } }
            guard session, ear.open() else {
                verdict = session ? "microphone didn't open" : "music would move, no microphone"; note("mic closed \(session ? "input" : "session")"); if !session { talk.microphone = .denied }
                talk.unheard(); deafen(); speaking = false; return
            }
            let before = await loudest(2); guard !Task.isCancelled else { return }
            ear.ignore(); note("say ask \(remarks.map(\.id).joined(separator: " "))"); line = remarks.map(\.text).joined(separator: " ")
            for r in remarks { await speaker.say(r); guard !Task.isCancelled else { return } }
            // Хвост её голоса из динамика ещё звучит.
            try? await Task.sleep(for: .seconds(0.35)); guard !Task.isCancelled else { return }
            ear.listen(); listening = true; speaking = false
            let during = await loudest(8); guard !Task.isCancelled else { return }
            let r = ear.result(louder: during.flatMap { d in before.map { d - $0 } } ?? 0); deafen(); line = nil
            if let r { let t = String(format: "%@ speech %.1f longest %.1f phrases %d pauses %.2f above %.0f", r.breath.rawValue, r.speech, r.longest, r.phrases, r.pauses, r.above); verdict = t; note("talk \(t)") }
            talk.heard(r?.breath ?? .none)
        }
    }
    /// Ждёт и возвращает самое громкое, что за это время сыграла музыка.
    private func loudest(_ seconds: Double) async -> Double? {
        var top: Double?
        for _ in 0..<Int(seconds * 10) { if let l = loudness() { top = max(top ?? l, l) }; try? await Task.sleep(for: .seconds(0.1)); if Task.isCancelled { break } }
        return top
    }

    private func say(_ remarks: [Remark], _ kind: String) {
        saying?.cancel(); speaking = true; note("say \(kind) \(remarks.map(\.id).joined(separator: " "))")
        line = remarks.map(\.text).joined(separator: " ")
        saying = Task {
            duck(true); try? await Task.sleep(for: .seconds(0.2))
            for r in remarks { guard !Task.isCancelled else { return }; await speaker.say(r) }
            guard !Task.isCancelled else { return }
            duck(false); speaking = false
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
