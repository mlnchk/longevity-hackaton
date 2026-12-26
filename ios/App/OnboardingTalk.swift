import AVFoundation
import Core
import Observation
import SwiftUI

/// Живая проба разговорного теста до первой пробежки: те же `Ear`, `TalkTest` и вопросы, что на бегу, только без музыки.
/// Заодно спрашивает микрофон: на бегу телефон в кармане, и системный вопрос там никто не увидит.
@MainActor @Observable final class TalkTrial {
    enum Phase: Equatable { case idle, permission, room, asking, listening, heard(RunTalk.Breath), denied, closed }
    private(set) var phase = Phase.idle
    /// Громкость голоса за последние полторы секунды, 0...1, свежая справа.
    private(set) var levels = TalkTrial.flat
    /// Сколько времени на ответ прошло, 0...1.
    private(set) var passed = 0.0
    private(set) var question = ""
    var over: Bool { switch phase { case .heard, .denied, .closed: true; default: false } }

    static let answer = 8.0, room = 2.0
    private static let flat = [Double](repeating: 0, count: 15)
    @ObservationIgnored private let samantha: Samantha
    @ObservationIgnored private let ear = Ear()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var questions: [Remark] = []
    @ObservationIgnored private lazy var lines: [Remark] = Bundle.main.url(forResource: "run-lines", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Remark].self, from: $0) } ?? []

    init(samantha: Samantha) { self.samantha = samantha }

    /// `done` зовётся, когда итог на экране. Оборванная проба его не зовёт.
    func start(done: @escaping () -> Void) {
        stop(); phase = Ear.permission == .unknown ? .permission : .room
        task = Task {
            let end = await run(); guard !Task.isCancelled else { return }
            close(); phase = end; done()
            // Отвечает теми же словами, что и на бегу.
            if case .heard(let b) = end, let r = lines.filter({ $0.tag == "talk-\(b.rawValue)" }).last { samantha.say(r) }
        }
    }
    /// Обрывает пробу: человек ушёл с экрана или из приложения.
    func stop() {
        guard task != nil else { return }
        task?.cancel(); task = nil; samantha.drop(); close(); phase = .idle
    }
    private func close() {
        ear.close(); levels = Self.flat; passed = 0
        let s = AVAudioSession.sharedInstance(); if s.category == .playAndRecord { try? s.setCategory(.playback, mode: .default) }
    }

    private func run() async -> Phase {
        #if DEBUG
        // -talk easy, hard или none: ответ без человека и микрофона, для симулятора. closed - вход занят. Другое слово - настоящая проба.
        let fake = UserDefaults.standard.string(forKey: "talk").flatMap(RunTalk.Breath.init)
        if UserDefaults.standard.string(forKey: "talk") == "closed" { return .closed }
        #else
        let fake: RunTalk.Breath? = nil
        #endif
        if fake == nil {
            guard await AVAudioApplication.requestRecordPermission() else { return .denied }
            // Системное окно ещё закрывается, до этого вход могут не дать.
            for _ in 0..<30 where UIApplication.shared.applicationState != .active { await pause(0.1) }
        }
        // Её прошлая реплика попала бы в фон.
        for _ in 0..<40 where samantha.speaking && !Task.isCancelled { await pause(0.1) }
        guard !Task.isCancelled else { return .idle }
        samantha.drop(); phase = .room
        if fake == nil { guard openSession() else { return .closed }; await pause(0.2); guard !Task.isCancelled else { return .idle }; guard ear.open() else { return .closed } }
        await pause(Self.room); guard !Task.isCancelled else { return .idle }

        if questions.isEmpty { questions = lines.filter { $0.tag == "talk-ask" } }
        guard !questions.isEmpty else { return .closed }
        let q = questions.removeFirst(); question = q.text; ear.ignore(); phase = .asking
        if UIAccessibility.isVoiceOverRunning { AccessibilityNotification.Announcement(q.text).post() }
        await samantha.tell(q); guard !Task.isCancelled else { return .idle }
        // Хвост её голоса из динамика ещё звучит.
        await pause(0.35); guard !Task.isCancelled else { return .idle }

        ear.listen(); phase = .listening
        let from = Date.now
        while case let t = Date.now.timeIntervalSince(from), t < Self.answer {
            passed = t / Self.answer
            levels = levels.dropFirst() + [fake == nil ? Self.height(ear.level) : max(0, sin(t * 2.1)) * (0.45 + 0.4 * abs(sin(t * 9)))]
            await pause(0.1); guard !Task.isCancelled else { return .idle }
        }
        return .heard(fake ?? ear.result(louder: 0)?.breath ?? .none)
    }
    private func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    /// Тихая комната около -55 дБ, голос с вытянутой руки около -20.
    private static func height(_ db: Double) -> Double { min(1, max(0, (db + 52) / 36)) }
    /// Сессия как на бегу: без HFP, чтобы наушники не ушли в телефонный режим.
    private func openSession() -> Bool {
        let s = AVAudioSession.sharedInstance()
        do { try s.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .allowAirPlay, .defaultToSpeaker]); try s.setActive(true); return true } catch { return false }
    }
}

/// Живой уровень голоса: столбики растут от середины.
struct VoiceBars: View {
    let levels: [Double]
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        HStack(spacing: 4) { ForEach(levels.indices, id: \.self) { i in Capsule().fill(sun).frame(width: 5, height: 6 + 74 * levels[i]) } }
            .frame(height: 80).animation(calm ? nil : .linear(duration: 0.1), value: levels)
    }
}
