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
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?, observers: [NSObjectProtocol] = []
    var sampleRate: Double { let r = AVAudioSession.sharedInstance().sampleRate; return r > 8000 ? r : 48000 }

    init() {
        let nc = NotificationCenter.default
        observers = [AVAudioSession.interruptionNotification, .AVAudioEngineConfigurationChange, AVAudioSession.mediaServicesWereResetNotification, UIApplication.willEnterForegroundNotification].map { name in
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                if name == AVAudioSession.interruptionNotification, n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt != 0 { return }
                self?.resume()
            }
        }
    }
    func play(_ synth: Synth) {
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default); try? AVAudioSession.sharedInstance().setActive(true)
        let f = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let n = AVAudioSourceNode(format: f) { _, _, count, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            synth.render(left: b[0].mData!.assumingMemoryBound(to: Float.self), right: b[1].mData!.assumingMemoryBound(to: Float.self), frames: Int(count)); return noErr
        }
        node = n; engine.attach(n); engine.connect(n, to: engine.mainMixerNode, format: f)
        engine.mainMixerNode.outputVolume = Self.silent ? 0 : 1; resume()
    }
    private func resume() { guard node != nil, !engine.isRunning else { return }; try? AVAudioSession.sharedInstance().setActive(true); try? engine.start() }
    func stop() { engine.stop(); if let n = node { engine.detach(n); node = nil } }
}
