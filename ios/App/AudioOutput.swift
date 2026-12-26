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
    private var engine = AVAudioEngine()
    /// Наполняет два канала звуком. Зовётся из звукового потока.
    typealias Render = (_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, _ frames: Int) -> Void
    private var live: (render: Render, recorder: Recorder?, rate: Double)?, player: StemPlayer?, observers: [NSObjectProtocol] = []
    /// Громкость музыки под голосом. Стоит после записи, поэтому в треке провалов нет.
    private var under = AVAudioMixerNode(), ducked = false, fade: Timer?
    private static let low: Float = 0.3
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
        engine.attach(n); engine.attach(bus); engine.connect(n, to: bus, format: f); under = AVAudioMixerNode(); engine.attach(under)
        engine.connect(bus, to: under, format: f); engine.connect(under, to: engine.mainMixerNode, format: f); under.outputVolume = ducked ? Self.low : 1
        if let recorder { bus.installTap(onBus: 0, bufferSize: 4096, format: f) { b, _ in recorder.write(b) } }
        engine.mainMixerNode.outputVolume = Self.silent ? 0 : 1; keep()
    }
    /// Возвращает звук, если он остановился. После звонка первая попытка иногда не удаётся, поэтому игра зовёт это каждые 3 секунды.
    func keep() { guard live != nil, !interrupted, !engine.isRunning else { return }; try? AVAudioSession.sharedInstance().setActive(true); try? engine.start() }
    /// Уводит музыку под голос за 0,25 с и возвращает за 0,6 с. Музыка не останавливается. Звать из главного потока, вызовы парные.
    func duck(_ on: Bool) {
        guard on != ducked else { return }
        ducked = on; fade?.invalidate()
        let goal: Float = on ? Self.low : 1, step = (1 - Self.low) / (on ? 0.25 : 0.6) / 60
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let v = under.outputVolume; under.outputVolume = v < goal ? min(goal, v + step) : max(goal, v - step)
            if under.outputVolume == goal { t.invalidate() }
        }
        RunLoop.main.add(t, forMode: .common); fade = t
    }
    func stop() { live = nil; engine.stop(); player?.stop(); player = nil; engine = AVAudioEngine() }
}
