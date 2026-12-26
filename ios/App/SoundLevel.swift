import AVFoundation
import simd
import Synchronization

/// Уровень звука, который приложение играет прямо сейчас: низ и верх отдельно, 0...1.
/// Звуковой поток кладёт пики, кадр их забирает. Громкость трека не важна: уровень считается от его же недавних пиков.
final class SoundLevel: @unchecked Sendable {
    static let shared = SoundLevel()
    /// Сколько прошлого помнит кольцо и с каким шагом.
    static let count = 64, rate = 60.0

    // Пишет только звуковой поток.
    private var bass: Float = 0, body: Float = 0, power: Float = 0
    private let low = Atomic<UInt32>(0), high = Atomic<UInt32>(0), blocks = Atomic<UInt32>(0), loud = Atomic<UInt32>(0)
    /// Громкость музыки за последнюю 0,1 с, дБ RMS, до места под голос. Читать можно из любого потока.
    var loudness: Double { 10 * log10(Double(Float(bitPattern: loud.load(ordering: .relaxed))) + 1e-12) }

    // Читает только главный поток. `history[0]` - самое свежее.
    @MainActor private(set) var history = [SIMD2<Float>](repeating: .zero, count: SoundLevel.count)
    @MainActor private(set) var now = SIMD2<Float>.zero
    /// На сколько шагов истории звук в наушниках отстаёт от того, что уже посчитано. По Bluetooth это заметно.
    @MainActor private(set) var delay: Float = 0
    @MainActor private var peak = SIMD2<Float>(repeating: 0.02), raw = SIMD2<Float>.zero, seen: UInt32 = 0, quiet = 0.0, checked = 1.0, rest = 0.0

    /// Зовётся из звукового потока: без блокировок и выделения памяти.
    func feed(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, frames: Int, rate: Double) {
        guard frames > 0 else { return }
        let a = Float(1 - exp(-2 * Double.pi * 150 / rate)), b = Float(1 - exp(-2 * Double.pi * 2200 / rate))
        var l: Float = 0, h: Float = 0, p: Float = 0
        for i in 0..<frames {
            let x = (left[i] + right[i]) * 0.5; p += (left[i] * left[i] + right[i] * right[i]) * 0.5
            bass += (x - bass) * a; body += (x - body) * b
            l += bass * bass; let t = x - body; h += t * t
        }
        keep(low, (l / Float(frames)).squareRoot()); keep(high, (h / Float(frames)).squareRoot())
        p /= Float(frames); if p.isFinite { power += (p - power) * Float(1 - exp(-Double(frames) / rate / 0.1)); loud.store(power.bitPattern, ordering: .relaxed) }
        blocks.add(1, ordering: .releasing)
    }
    private func keep(_ slot: borrowing Atomic<UInt32>, _ v: Float) {
        guard v.isFinite, v > Float(bitPattern: slot.load(ordering: .relaxed)) else { return }
        slot.store(v.bitPattern, ordering: .relaxed)
    }

    /// Один кадр. Удар подхватывается сразу, спадает плавно.
    @MainActor func advance(_ dt: Double) {
        let n = blocks.load(ordering: .acquiring)
        if n != seen {
            seen = n; quiet = 0
            raw = SIMD2(Float(bitPattern: low.exchange(0, ordering: .relaxed)), Float(bitPattern: high.exchange(0, ordering: .relaxed)))
        } else { quiet += dt; if quiet > 0.25 { raw = .zero } }
        // Пик забывается за десяток секунд, поэтому тихий и громкий трек двигают кольцо одинаково.
        peak = simd_max(simd_max(raw, peak * Float(exp(-dt / 12))), SIMD2(0.012, 0.003))
        let want = raw / peak, up = Float(1 - exp(-dt / 0.018)), down = SIMD2(Float(1 - exp(-dt / 0.16)), Float(1 - exp(-dt / 0.09)))
        for i in 0..<2 { now[i] += (want[i] - now[i]) * (want[i] > now[i] ? up : down[i]) }
        checked += dt; if checked > 1 { checked = 0; delay = Float(min(0.5, AVAudioSession.sharedInstance().outputLatency) * Self.rate) }
        rest += dt * Self.rate
        while rest >= 1 { rest -= 1; history.removeLast(); history.insert(now, at: 0) }
    }
}
