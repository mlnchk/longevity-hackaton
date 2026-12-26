import AVFoundation
import Core
import Observation

/// Голоса телефона. Список читается не на главном потоке: система отдаёт его не сразу.
@MainActor @Observable final class PhoneVoices {
    static let shared = PhoneVoices()
    /// Чем говорим. nil - список ещё не прочитан или английских голосов нет.
    private(set) var best: PhoneVoice?
    private(set) var ready = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        load()
        // Голос скачали или удалили в настройках.
        observer = NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.load() } }
    }
    private func load() {
        Task {
            best = await Task.detached(priority: .userInitiated) {
                PhoneVoice.best(AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isPersonalVoice) }.map {
                    PhoneVoice(id: $0.identifier, name: $0.name, language: $0.language, quality: .init(rawValue: $0.quality.rawValue) ?? .basic, female: $0.gender == .female, novelty: $0.voiceTraits.contains(.isNoveltyVoice))
                })
            }.value
            ready = true
        }
    }
    var title: String { best.map { "\($0.name) · \(["basic", "enhanced", "premium"][$0.quality.rawValue - 1])" } ?? (ready ? "no English voice" : "loading") }
}

/// Рот Саманты: читает реплику голосом телефона. Лежит рядом запись `<id>.m4a` - играет её.
/// Музыку не трогает, её приглушает тот, кто говорит.
@MainActor final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    /// Строка в журнал: каким голосом телефона говорит. Пишется раз, пока голос не сменится.
    var note: (String) -> Void = { _ in }
    var told: String?
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?, last: ObjectIdentifier?, said: [AVSpeechUtterance] = [], started = false
    private var ended: CheckedContinuation<Void, Never>?, guardian: Task<Void, Never>?

    override init() {
        super.init(); synth.delegate = self
        // Та же сессия, что у музыки: со своей система сама глушила бы музыку и могла бы увести голос на другой вывод.
        synth.usesApplicationAudioSession = true
        _ = PhoneVoices.shared
    }
    /// Сколько реплику читают глазами: столько она висит без голоса.
    static func reading(_ r: Remark) -> Double { 1.2 + Double(r.text.count) * 0.06 }

    /// Возвращается, когда реплика договорена или её оборвали. Конец сообщает сам проигрыватель или синтезатор.
    func say(_ r: Remark) async {
        guard !Task.isCancelled else { return }
        stop()
        if let url = Bundle.main.url(forResource: r.id, withExtension: "m4a"), let p = try? AVAudioPlayer(contentsOf: url) {
            p.delegate = self; p.volume = AudioOutput.silent ? 0 : 1
            if p.play() { player = p; started = true; last = ObjectIdentifier(p); await end(within: p.duration + 2); return }
        }
        for _ in 0..<20 where !PhoneVoices.shared.ready { try? await Task.sleep(for: .seconds(0.1)); if Task.isCancelled { return } }
        guard let best = PhoneVoices.shared.best, let voice = AVSpeechSynthesisVoice(identifier: best.id) else { try? await Task.sleep(for: .seconds(Self.reading(r))); return }
        if told != best.id { told = best.id; note("voice \(PhoneVoices.shared.title) \(best.id)") }
        said = r.phrases.enumerated().map { i, t in
            let u = AVSpeechUtterance(string: t); u.voice = voice; u.volume = AudioOutput.silent ? 0 : 1; if i > 0 { u.preUtteranceDelay = 0.3 }
            return u
        }
        guard let u = said.last else { return }
        started = false; last = ObjectIdentifier(u); said.forEach(synth.speak)
        await end(within: 6 + Double(r.text.count) * 0.2)
    }
    func stop() { player?.stop(); player = nil; if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }; close() }

    /// Звонок мог оборвать голос так, что конца никто не сообщит. Тогда музыка осталась бы тихой, поэтому есть предел.
    private func end(within limit: Double) async {
        guardian = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5)); guard !Task.isCancelled else { return }
            if self?.started == true { try? await Task.sleep(for: .seconds(max(0, limit - 5))) }
            if !Task.isCancelled { self?.note("voice stuck"); self?.stop() }
        }
        await withCheckedContinuation { ended = $0 }
    }
    private func close() { guardian?.cancel(); guardian = nil; last = nil; said = []; let e = ended; ended = nil; e?.resume() }
    private func over(_ id: ObjectIdentifier) { if id == last { player = nil; close() } }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { Task { @MainActor in started = true } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { let id = ObjectIdentifier(u); Task { @MainActor in over(id) } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { let id = ObjectIdentifier(u); Task { @MainActor in over(id) } }
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) { let id = ObjectIdentifier(p); Task { @MainActor in over(id) } }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ p: AVAudioPlayer, error: Error?) { let id = ObjectIdentifier(p); Task { @MainActor in over(id) } }
}
