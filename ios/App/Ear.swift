import AVFoundation
import Core

/// Ухо Саманты: микрофон телефона на несколько секунд после вопроса.
/// Звук не пишется в файл и никуда не уходит: `TalkTest` берёт из него громкость и признак голоса, сами отсчёты сразу пропадают.
/// Сессию готовит `AudioOutput`, здесь только вход.
final class Ear: @unchecked Sendable {
    private enum Mode { case background, deaf, answer }
    private let lock = NSLock()
    private var engine: AVAudioEngine?, test: TalkTest?, mode = Mode.background, loud = -120.0

    static var permission: RunTalk.Microphone {
        switch AVAudioApplication.shared.recordPermission { case .granted: .allowed; case .denied: .denied; default: .unknown }
    }
    /// Открывает вход и слушает, как громко вокруг. false - вход не дали: звонок, погашенный экран.
    func open() -> Bool {
        close()
        // Микрофон наушников по Bluetooth испортил бы музыку. Сессия его не включает, но проверить дёшево.
        guard let port = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType, port == .builtInMic || port == .headsetMic else { return false }
        let e = AVAudioEngine(), f = e.inputNode.outputFormat(forBus: 0); guard f.sampleRate >= 8000, f.channelCount > 0 else { return false }
        lock.withLock { test = TalkTest(rate: f.sampleRate); loud = -120; mode = .background }
        e.inputNode.installTap(onBus: 0, bufferSize: 4800, format: f) { [weak self] b, _ in
            guard let self, let d = b.floatChannelData else { return }
            let s = UnsafeBufferPointer(start: d[0], count: Int(b.frameLength))
            var e: Float = 0; for x in s { e += x * x }; let now = 10 * log10(Double(e) / Double(max(1, s.count)) + 1e-12)
            lock.withLock { self.loud = now; switch self.mode { case .background: self.test?.background(s); case .answer: self.test?.hear(s); case .deaf: break } }
        }
        do { try e.start() } catch { e.inputNode.removeTap(onBus: 0); lock.withLock { test = nil }; return false }
        engine = e; return true
    }
    /// Громкость за последнюю 0,1 с, дБ. Для столбиков на экране.
    var level: Double { lock.withLock { loud } }
    /// Говорит Саманта: её голос не ответ и не фон.
    func ignore() { lock.withLock { mode = .deaf } }
    func listen() { lock.withLock { test?.ask(); mode = .answer } }
    func result(louder: Double) -> TalkTest.Result? { lock.withLock { test }?.result(louder: louder) }
    func close() { if let e = engine { e.inputNode.removeTap(onBus: 0); e.stop() }; engine = nil; lock.withLock { test = nil } }
}
