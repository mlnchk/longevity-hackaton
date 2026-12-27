import AVFoundation
import Core
import Observation
import UIKit

/// Пишет звук игры и след бегуна в `Documents/runs/<время старта>`. AAC в ADTS читается, даже если приложение упало посреди бега.
final class Recorder: @unchecked Sendable {
    private static let root = URL.documentsDirectory.appending(path: "runs")
    let folder: URL
    private(set) var log = RunLog()
    private let lock = NSLock(), text: FileHandle, rate: Double
    private var file: AVAudioFile?, frames = 0.0
    /// Сырые данные движения для разбора шагов после пробежки: полчаса весят около 4 МБ и остаются на телефоне.
    private let body: FileHandle?
    private var felt = Data(), at = 0.0

    init?(sampleRate: Double) {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"
        folder = Self.root.appending(path: f.string(from: .now)); rate = sampleRate
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let log = folder.appending(path: "log.txt"); try Data().write(to: log); text = try FileHandle(forWritingTo: log)
            let move = folder.appending(path: "motion.txt"); try Data("# s секунда ускорение-xyz тяжесть-xyz, g; phone - шагомер, шагов в минуту; map - скорость, м/с; ios - что думает система\n".utf8).write(to: move)
            body = try? FileHandle(forWritingTo: move); body?.seekToEndOfFile()
            file = try AVAudioFile(forWriting: folder.appending(path: "track.aac"), settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch { print("Запись не началась:", error); return nil }
        // Храним три последние пробежки, получасовая весит около 33 МБ.
        for old in Self.folders().dropLast(3) { try? FileManager.default.removeItem(at: old) }
    }
    /// Папки пробежек от старых к новым.
    private static func folders() -> [URL] { ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent } }
    /// Последняя пробежка, которую есть что слушать. Находит и ту, что оборвал сбой.
    static func last() -> URL? {
        folders().last { ((try? FileManager.default.attributesOfItem(atPath: $0.appending(path: "track.aac").path)[.size] as? Int) ?? 0) ?? 0 > 200_000 }
    }

    /// Вызывается не из звукового потока: кодирование его не задерживает.
    func write(_ b: AVAudioPCMBuffer) {
        lock.withLock {
            guard let file else { return }
            do { try file.write(from: b); frames += Double(b.frameLength) } catch { print("Запись оборвалась:", error); self.file = nil }
        }
    }
    func mark(_ run: Run, origin: GeoPoint) {
        let t = lock.withLock { frames } / rate
        let line = log.add(.init(time: t, position: run.trail.last ?? run.start, genre: run.genre, distance: run.distance, moving: run.moving, gates: run.passed.count + run.solos.count, drops: run.passed.count), origin: origin)
        try? text.write(contentsOf: Data(line.utf8))
    }
    /// Пометка между точками следа. `RunLog` её пропускает.
    func note(_ t: String) { try? text.write(contentsOf: Data("v \(String(format: "%.1f", lock.withLock { frames } / rate)) \(t)\n".utf8)) }
    /// Отсчёт акселерометра. На диск уходит пачками, раз в несколько секунд.
    func feel(_ t: Double, _ a: SIMD3<Double>, _ g: SIMD3<Double>) {
        at = t; felt.append(Data(String(format: "s %.2f %.2f %.2f %.2f %.2f %.2f %.2f\n", t, a.x, a.y, a.z, g.x, g.y, g.z).utf8)); if felt.count > 16_000 { flush() }
    }
    /// Что сказали шагомер, карта или система, с тем же временем, что и отсчёты.
    func hear(_ t: String) { felt.append(Data("\(String(format: "%.2f", at)) \(t)\n".utf8)) }
    private func flush() { try? body?.write(contentsOf: felt); felt = Data() }
    func close() { lock.withLock { file = nil }; try? text.close(); flush(); try? body?.close() }
}

/// Проигрывает записанную пробежку. Время трека ведёт бегуна по карте.
@MainActor @Observable final class Playback {
    let log: RunLog, duration: Double
    private(set) var playing = false
    /// Секунда трека для интерфейса, обновляется 20 раз в секунду.
    private(set) var time = 0.0
    @ObservationIgnored private let file: AVAudioFile
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored private var from = 0.0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init?(_ folder: URL) {
        // AVAudioPlayer неверно считает длительность ADTS, AVAudioFile считает по кадрам.
        guard let f = try? AVAudioFile(forReading: folder.appending(path: "track.aac")), f.length > 0, let t = try? String(contentsOf: folder.appending(path: "log.txt"), encoding: .utf8) else { return nil }
        file = f; log = RunLog(text: t); duration = Double(f.length) / f.processingFormat.sampleRate
        engine.attach(node); engine.connect(node, to: engine.mainMixerNode, format: f.processingFormat)
        engine.mainMixerNode.outputVolume = AudioOutput.silent ? 0 : 1
        // Звонок или вынутые наушники ставят на паузу, как в любом плеере.
        observers = [AVAudioSession.interruptionNotification, .AVAudioEngineConfigurationChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: name == .AVAudioEngineConfigurationChange ? engine : nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pause() } }
        }
    }
    /// Точная секунда того, что сейчас слышно.
    var now: Double {
        guard playing, let r = node.lastRenderTime, let p = node.playerTime(forNodeTime: r) else { return time }
        return min(duration, max(from, from + Double(p.sampleTime) / p.sampleRate - AVAudioSession.sharedInstance().outputLatency))
    }
    func toggle() { playing ? pause() : play() }
    func play() {
        if time > duration - 0.3 { time = 0 }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default); try? AVAudioSession.sharedInstance().setActive(true)
        let rate = file.processingFormat.sampleRate, first = AVAudioFramePosition(time * rate)
        node.stop(); from = time
        do { if !engine.isRunning { try engine.start() } } catch { print("Запись не играет:", error); return }
        node.scheduleSegment(file, startingFrame: first, frameCount: AVAudioFrameCount(max(1, file.length - first)), at: nil)
        node.play(); playing = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
    }
    private func tick() { time = now; if time > duration - 0.05 { pause(); time = duration } }
    func pause() { guard playing else { return }; time = now; playing = false; timer?.invalidate(); timer = nil; node.stop(); engine.pause() }
    func seek(to t: Double) { let on = playing; if on { pause() }; time = min(duration, max(0, t)); if on, time < duration - 0.3 { play() } }
    func close() { pause(); engine.stop(); observers.forEach(NotificationCenter.default.removeObserver); observers = [] }
}
