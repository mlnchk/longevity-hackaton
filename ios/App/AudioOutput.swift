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
    /// Сессия, в которой можно слушать микрофон. `play` спрашивает это до старта музыки. Стало false - вывод из-за неё переезжал, микрофон не открывать.
    var listens = false
    /// Куда играла музыка до этой сессии. Уйти оттуда из-за микрофона она не должна.
    private var output: AVAudioSession.Port?
    private var session: AVAudioSession { .sharedInstance() }
    var sampleRate: Double { let r = AVAudioSession.sharedInstance().sampleRate; return r > 8000 ? r : 48000 }

    init() {
        let nc = NotificationCenter.default
        observers = [AVAudioSession.interruptionNotification, .AVAudioEngineConfigurationChange, AVAudioSession.mediaServicesWereResetNotification, AVAudioSession.routeChangeNotification, UIApplication.willEnterForegroundNotification].map { name in
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard let self else { return }
                if name == AVAudioSession.routeChangeNotification {
                    // Вывод может переехать и чуть позже смены категории.
                    let why = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    if why == AVAudioSession.RouteChangeReason.categoryChange.rawValue, live != nil, !interrupted, session.category == .playAndRecord, port != output { deafen(); keep() }
                    return
                }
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
        try? session.setCategory(.playback, mode: .default)
        if listens { try? session.setActive(true); listen() }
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
    private var port: AVAudioSession.Port? { session.currentRoute.outputs.first?.portType }
    /// Разрешает сессии микрофон. HFP не включаем: с ним наушники ушли бы в телефонный режим.
    @discardableResult private func listen() -> Bool {
        output = port
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP, .allowAirPlay, .defaultToSpeaker]); try session.setActive(true)
        } catch { deafen(); return false }
        guard port == output else { deafen(); return false }
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true); listens = true; return true
    }
    private func deafen() { listens = false; try? session.setCategory(.playback, mode: .default) }
    /// Включает микрофонную сессию на ходу, если разрешение дали посреди пробежки. false - вывод из-за этого переехал или категория не встала,
    /// всё возвращено как было. Музыка может на миг прерваться, поэтому звать, пока она приглушена.
    func openMicrophone() -> Bool {
        guard live != nil, !interrupted else { return false }
        if session.category == .playAndRecord { return true }
        let open = listen(); keep(); return open
    }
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
    func stop() {
        live = nil; engine.stop(); player?.stop(); player = nil; engine = AVAudioEngine()
        // Итог пробежки играет без микрофона.
        if session.category == .playAndRecord { try? session.setCategory(.playback, mode: .default) }
    }
}
