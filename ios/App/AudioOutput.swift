import AVFoundation
import Core
import UIKit

final class AudioOutput {
    /// Глушит только динамики: синтез и запись идут как обычно. Симулятор молчит, пока не попросят `-sound YES`,
    /// на телефоне то же делает `-mute YES`.
    static let silent: Bool = {
        #if targetEnvironment(simulator)
        !UserDefaults.standard.bool(forKey: "sound")
        #else
        UserDefaults.standard.bool(forKey: "mute")
        #endif
    }()
    private var engine = AVAudioEngine(), bell = AVAudioPlayerNode()
    /// Наполняет два канала звуком. Зовётся из звукового потока.
    typealias Render = (_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ frames: Int) -> Void
    private var live: (render: Render, recorder: Recorder?, rate: Double)?, player: StemPlayer?, observers: [NSObjectProtocol] = []
    /// Звук забрал звонок или другое приложение. Не отбираем, пока нам его не вернут.
    private var interrupted = false
    var sampleRate: Double { let r = AVAudioSession.sharedInstance().sampleRate; return r > 8000 ? r : 48000 }

    init() {
        let nc = NotificationCenter.default
        observers = [AVAudioSession.interruptionNotification, .AVAudioEngineConfigurationChange, AVAudioSession.mediaServicesWereResetNotification, UIApplication.willEnterForegroundNotification].map { name in
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let self else { return }
                if name == AVAudioSession.interruptionNotification, n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt != 0 { interrupted = true; return }
                if name != .AVAudioEngineConfigurationChange { interrupted = false }
                // После сброса звуковой службы старый движок мёртв.
                if name == AVAudioSession.mediaServicesWereResetNotification, live != nil { engine = AVAudioEngine(); build() } else { keep() }
            }
        }
    }
    /// `recorder` получает готовый звук до регулятора громкости: запись идёт и в беззвучном режиме.
    func play(_ music: StemPlayer, into recorder: Recorder?) { play(rate: music.rate, into: recorder) { music.render(left: $0, right: $1, frames: $2) }; player = music; music.start(); build() }
    func play(_ synth: Synth, into recorder: Recorder?, rate: Double) { play(rate: rate, into: recorder) { synth.render(left: $0, right: $1, frames: $2) }; build() }
    private func play(rate: Double, into recorder: Recorder?, _ render: @escaping Render) { stop(); interrupted = false; live = (render, recorder, rate) }
    private func build() {
        guard let (render, recorder, rate) = live else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, bus = AVAudioMixerNode(), level = SoundLevel.shared
        let n = AVAudioSourceNode(format: f) { _, _, count, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            let l = b[0].mData!.assumingMemoryBound(to: Float.self), r = b[1].mData!.assumingMemoryBound(to: Float.self)
            render(l, r, Int(count)); level.feed(l, r, frames: Int(count), rate: rate); return noErr
        }
        engine.attach(n); engine.attach(bus); engine.connect(n, to: bus, format: f); engine.connect(bus, to: engine.mainMixerNode, format: f)
        // Сигналы программы идут мимо записи: в треке их нет.
        bell = AVAudioPlayerNode(); engine.attach(bell); engine.connect(bell, to: engine.mainMixerNode, format: f)
        if let recorder { bus.installTap(onBus: 0, bufferSize: 4096, format: f) { b, _ in recorder.write(b) } }
        engine.mainMixerNode.outputVolume = Self.silent ? 0 : 1; keep()
    }
    /// Возвращает звук, если он остановился. После звонка первая попытка иногда не удаётся, поэтому игра зовёт это каждые 3 секунды.
    func keep() { guard live != nil, !interrupted, !engine.isRunning else { return }; try? AVAudioSession.sharedInstance().setActive(true); try? engine.start() }
    /// Короткий сигнал поверх музыки: ноты подряд.
    func cue(_ notes: [Double]) {
        let f = bell.outputFormat(forBus: 0), each = 0.13, tail = 0.35, n = Int((each * Double(notes.count) + tail) * f.sampleRate)
        guard live != nil, engine.isRunning, let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n)), let out = b.floatChannelData else { return }
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n {
            let t = Double(i) / f.sampleRate; var x = 0.0
            for (k, hz) in notes.enumerated() { let u = t - Double(k) * each; if u > 0 { x += (sin(2 * .pi * hz * u) + 0.3 * sin(4 * .pi * hz * u)) * min(1, u / 0.004) * exp(-u * 11) } }
            for c in 0..<Int(f.channelCount) { out[c][i] = Float(x * 0.3 * min(1, Double(n - i) / 400)) }
        }
        bell.scheduleBuffer(b); bell.play()
    }
    func stop() { live = nil; engine.stop(); player?.stop(); player = nil; engine = AVAudioEngine() }
}
