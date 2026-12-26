import AVFoundation
import Core

/// Эквалайзер, который освобождает в музыке место под голос. Как и когда, решает `VoiceRoom`.
final class VoiceBed: @unchecked Sendable {
    /// Стоит между музыкой и выходом.
    private(set) var node = VoiceBed.make()
    private var room = VoiceRoom(), timer: DispatchSourceTimer?, last = DispatchTime.now()
    /// Своя очередь: главный поток на бегу занят камерой, и спад шёл бы рывками.
    private let queue = DispatchQueue(label: "voice bed", qos: .userInteractive)

    func duck(_ on: Bool, for r: VoiceRoom.Reason) {
        queue.async { [self] in
            room.set(on, for: r)
            guard timer == nil, !room.still else { return }
            let t = DispatchSource.makeTimerSource(queue: queue); last = .now()
            t.schedule(deadline: .now(), repeating: 0.01, leeway: .milliseconds(1))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let now = DispatchTime.now(); step(Double(now.uptimeNanoseconds - last.uptimeNanoseconds) / 1e9); last = now
                if room.still { timer?.cancel(); timer = nil }
            }
            timer = t; t.resume()
        }
    }
    /// Новый узел для нового движка, сразу с нужной громкостью.
    func renew() -> AVAudioUnitEQ { queue.sync { node = Self.make(); apply(); return node } }
    /// Проверка без телефона двигает время сама: `tools/render-run`.
    func duckNow(_ on: Bool, for r: VoiceRoom.Reason) { room.set(on, for: r) }
    func step(_ dt: Double) { room.step(dt); apply() }

    /// Два соседних провала вместе накрывают речь, 300 Гц - 5 кГц, и почти не трогают бочку и бас.
    private static func make() -> AVAudioUnitEQ {
        let q = AVAudioUnitEQ(numberOfBands: 2)
        for (b, hz) in zip(q.bands, [Float(620), 2400]) { b.filterType = .parametric; b.frequency = hz; b.bandwidth = 2; b.gain = 0; b.bypass = false }
        return q
    }
    private func apply() { for b in node.bands { b.gain = Float(room.speech) }; node.globalGain = Float(room.all) }
}
