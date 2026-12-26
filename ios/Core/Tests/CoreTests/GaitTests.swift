import Foundation
import Testing
@testable import Core

/// Человек держит телефон перед собой: руки сглаживают удары, левый и правый шаг разной силы. Шагомер и GPS ещё молчат, как в первые секунды пробежки.
private func felt(_ cadence: Double, running: Bool, uneven: Double, soft: Double, tilt: Double = 0, speed: Double = 0, seconds: Double = 5) -> Movement {
    var m = MovementMeter(), phase = 0.0, left = false, y = 0.0, random = SeededRandom(7), gap = 60 / cadence
    for _ in 0..<Int(seconds * 50) {
        phase += 0.02 / gap; if phase >= 1 { phase -= 1; left.toggle(); gap = 60 / cadence * (0.97 + 0.06 * random.unit()) }
        // Бег: опора и полёт, в полёте ускорение равно силе тяжести. Ходьба: плавное качание.
        let wave = running ? (phase < 0.65 ? .pi / 1.3 * sin(.pi * phase / 0.65) : 0) - 1 : 0.35 * sin(2 * .pi * phase)
        y += (wave * (left ? 1 + uneven : 1 - uneven) - y) * (1 - exp(-0.02 / soft))
        m.shake(0.02, y * cos(tilt), y * sin(tilt), gravity: [0, -cos(tilt), -sin(tilt)], dt: 0.02); m.update(speed: speed, cadence: 0, dt: 0.02)
    }
    return m.movement
}

@Test(arguments: [150.0, 160, 170, 180], [0.0, 0.15, 0.3]) func runningWithThePhoneInHandIsRunningWithinFiveSeconds(cadence: Double, uneven: Double) {
    for soft in [0.01, 0.05, 0.1] { for tilt in [0.0, 0.8] {
        let m = felt(cadence, running: true, uneven: uneven, soft: soft, tilt: tilt)
        #expect(m.gait == .running && abs(m.cadence - cadence) < 8, "сглаживание \(soft), наклон \(tilt): \(m.cadence)")
    } }
}

@Test(arguments: [95.0, 110, 122], [0.0, 0.15, 0.3]) func walkingWithThePhoneInHandStaysWalking(cadence: Double, uneven: Double) {
    for soft in [0.01, 0.05, 0.1] {
        let m = felt(cadence, running: false, uneven: uneven, soft: soft, speed: 1.4)
        #expect(m.gait == .walking && abs(m.cadence - cadence) < 8, "сглаживание \(soft): \(m.cadence)")
    }
}
