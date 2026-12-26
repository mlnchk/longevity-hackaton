import AVFoundation
import Core

/// Маленький проигрыватель онбординга: куски жанров по кругу, удар под каждый шаг, темп под человека.
/// С музыкой пробежки не связан.
@MainActor final class OnboardingSound {
    struct Clip { let buffer: AVAudioPCMBuffer, bpm: Double, low: [Float], high: [Float] }
    private struct Deck { let player = AVAudioPlayerNode(), mixer = AVAudioMixerNode(); var goal: Float = 0 }
    private let engine = AVAudioEngine(), speed = AVAudioUnitTimePitch(), tone = AVAudioUnitEQ(numberOfBands: 1), drum = AVAudioPlayerNode()
    private var decks = [Deck(), Deck()], live = 0, clips: [String: Clip] = [:], thump: AVAudioPCMBuffer?, sum = AVAudioMixerNode(), under: Float = 1, wanted: String?, observer: NSObjectProtocol?
    private var at = 0.0, base = 1.0, nudge = 0.0, open = 1.0, running = false
    private(set) var playing: String?
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!

    /// Читает куски заранее и не на главном потоке: первый присед не должен ждать диск.
    func load() {
        guard clips.isEmpty else { return }
        Task {
            let all = await Task.detached(priority: .userInitiated) { () -> [String: Clip] in
                var out: [String: Clip] = [:]
                for (name, bpm) in [("beat", 160.0)] + Genre.allCases.map({ ($0.clip, $0.clipBPM) }) { out[name] = Self.read(name, bpm) }
                return out
            }.value
            clips = all
            if let w = wanted { wanted = nil; play(w) }
        }
    }
    nonisolated private static func read(_ name: String, _ bpm: Double) -> Clip? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "m4a"), let f = try? AVAudioFile(forReading: url), f.length > 0, f.processingFormat.channelCount == 2, f.processingFormat.sampleRate == 48000,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil, let d = b.floatChannelData else { return nil }
        // Громкость низа и верха каждые 1/100 секунды: по ней дышит кольцо.
        let n = Int(b.frameLength), hop = 480; var low: [Float] = [], high: [Float] = [], smooth: Float = 0
        for i in stride(from: 0, to: n - hop, by: hop) {
            var a: Float = 0, c: Float = 0
            for j in i..<i + hop { let x = (d[0][j] + d[1][j]) / 2; smooth += (x - smooth) * 0.02; a += smooth * smooth; c += (x - smooth) * (x - smooth) }
            low.append((a / Float(hop)).squareRoot()); high.append((c / Float(hop)).squareRoot())
        }
        func even(_ v: [Float]) -> [Float] { let top = max(0.001, v.sorted()[v.count * 95 / 100]); return v.map { min(1, $0 / top) } }
        return Clip(buffer: b, bpm: bpm, low: even(low), high: even(high))
    }

    func start() {
        guard !running else { return }
        running = true
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default); try? s.setPreferredIOBufferDuration(0.006); try? s.setActive(true)
        if engine.attachedNodes.count < 3 { build() }
        engine.mainMixerNode.outputVolume = AudioOutput.silent ? 0 : 1
        try? engine.start(); if engine.isRunning { drum.play() }
    }
    private func build() {
        let f = Self.format
        for n in [speed, tone, drum, sum] + decks.flatMap({ [$0.player, $0.mixer] }) { engine.attach(n) }
        for d in decks { engine.connect(d.player, to: d.mixer, format: f); engine.connect(d.mixer, to: sum, format: f); d.mixer.outputVolume = 0 }
        engine.connect(sum, to: speed, format: f); engine.connect(speed, to: tone, format: f); engine.connect(tone, to: engine.mainMixerNode, format: f); engine.connect(drum, to: engine.mainMixerNode, format: f)
        tone.bands[0].filterType = .lowPass; tone.bands[0].bypass = false; tone.bands[0].frequency = 18000
        thump = Self.kick()
        // Наушники воткнули или вынули: движок встаёт, поднимаем его и тот же кусок.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self, self.running else { return }; self.running = false; self.start(); self.replay() }
        }
    }
    private static func kick() -> AVAudioPCMBuffer? {
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12000), let d = b.floatChannelData else { return nil }
        b.frameLength = 12000; var phase = 0.0
        for i in 0..<12000 {
            let t = Double(i) / 48000; phase += 2 * .pi * (46 + 130 * exp(-t * 38)) / 48000
            let v = Float(tanh(1.5 * sin(phase)) * exp(-t * 15) * min(1, t * 900) * min(1, (0.25 - t) * 80) * 0.62); d[0][i] = v; d[1][i] = v
        }
        return b
    }
    func pause() { guard running else { return }; running = false; engine.pause() }
    func resume() { guard !running, engine.attachedNodes.count >= 3 else { return }; start(); replay() }
    func stop() { running = false; for d in decks { d.player.stop() }; drum.stop(); engine.stop(); playing = nil; if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil; try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }

    /// После остановки движка проигрыватели молчат, пока им не дать кусок снова.
    private func replay() { if let p = playing { playing = nil; play(p) } }
    /// Включает кусок сначала, прежний быстро уходит.
    func play(_ name: String) {
        guard running else { return }
        guard let c = clips[name] else { wanted = name; return }
        guard name != playing else { return }
        decks[live].goal = 0; live = 1 - live
        let d = decks[live]; d.player.stop(); d.mixer.outputVolume = 0.25
        d.player.scheduleBuffer(c.buffer, at: nil, options: .loops); if engine.isRunning { d.player.play() }
        decks[live].goal = 0.9; playing = name; at = 0; nudge = 0; retune()
    }
    /// Удар в ту же долю секунды, что и шаг.
    func step() {
        guard running, engine.isRunning, let thump else { return }
        drum.scheduleBuffer(thump, at: nil, options: .interrupts)
        // Сильная доля убегает от ноги - чуть притормаживаем, отстаёт - догоняем.
        guard let p = playing, let c = clips[p] else { return }
        let grid = c.bpm * (cadence > 0 && abs(log(cadence / c.bpm)) > abs(log(cadence * 2 / c.bpm)) ? 0.5 : 1)
        var off = (at * grid / 60).truncatingRemainder(dividingBy: 1); if off > 0.5 { off -= 1 }
        nudge = -max(-0.08, min(0.08, off * 0.3)); apply()
    }
    /// Шаг человека, под который подстроена музыка. 0 - её собственный темп.
    var cadence = 0.0 { didSet { if abs(cadence - oldValue) > 0.5 { retune() } } }
    func settle() { nudge = 0; apply() }
    private func retune() {
        guard let p = playing, let c = clips[p] else { return }
        // Шаг может попадать в каждую долю или через одну: берём то, что меньше искажает музыку.
        let r = [cadence / c.bpm, cadence * 2 / c.bpm].min { abs(log($0)) < abs(log($1)) } ?? 1
        base = cadence > 0 ? min(1.42, max(0.7, r)) : 1; apply()
    }
    private func apply() { speed.rate = Float(base * (1 + nudge)) }
    /// Приглушает музыку, пока говорит Саманта.
    func hush(_ on: Bool) { under = on ? 0.22 : 1 }
    /// Музыка молчит, пока идёт проба голоса.
    var muted = false
    /// 0 - музыка за стеной, 1 - рядом.
    func clear(_ k: Double) { open = max(0, min(1, k)) }

    /// Каждый кадр: плавные громкости, фильтр и место в куске.
    func tick(_ dt: Double) {
        guard running else { return }
        at += dt * base * (1 + nudge)
        for d in decks { d.mixer.outputVolume += (d.goal - d.mixer.outputVolume) * Float(1 - exp(-dt * 14)); if d.goal == 0, d.mixer.outputVolume < 0.004, d.player.isPlaying { d.player.stop() } }
        let loud = muted ? 0 : under; sum.outputVolume += (loud - sum.outputVolume) * Float(1 - exp(-dt * (loud < 1 ? 9 : 3)))
        let want = 420 * pow(43, open), now = Double(tone.bands[0].frequency); tone.bands[0].frequency = Float(now * pow(want / now, 1 - exp(-dt * 6)))
    }
    /// Что слышно сейчас: низ и верх, 0...1.
    var level: (low: Double, high: Double) {
        guard running, let p = playing, let c = clips[p], !c.low.isEmpty else { return (0, 0) }
        let i = Int(at * 100) % c.low.count
        return (Double(c.low[i]), Double(c.high[i]))
    }
}
