import Foundation
import Testing
@testable import Core

/// Человек держит телефон перед собой: руки сглаживают удары, левый и правый шаг разной силы. Шагомер и GPS ещё молчат, как в первые секунды пробежки.
private func felt(_ cadence: Double, running: Bool, uneven: Double, soft: Double, tilt: Double = 0, speed: Double = 0, phone: Double = 0, seconds: Double = 5, meter: MovementMeter = .init(), _ see: (MovementMeter) -> Void = { _ in }) -> Movement {
    var m = meter, phase = 0.0, left = false, y = 0.0, random = SeededRandom(7), gap = 60 / cadence
    for _ in 0..<Int(seconds * 50) {
        phase += 0.02 / gap; if phase >= 1 { phase -= 1; left.toggle(); gap = 60 / cadence * (0.97 + 0.06 * random.unit()) }
        // Бег: опора и полёт, в полёте ускорение равно силе тяжести. Ходьба: плавное качание.
        let wave = running ? (phase < 0.65 ? .pi / 1.3 * sin(.pi * phase / 0.65) : 0) - 1 : 0.35 * sin(2 * .pi * phase)
        y += (wave * (left ? 1 + uneven : 1 - uneven) - y) * (1 - exp(-0.02 / soft))
        m.shake(0.02, y * cos(tilt), y * sin(tilt), gravity: [0, -cos(tilt), -sin(tilt)], dt: 0.02); m.update(speed: speed, cadence: phone, dt: 0.02); see(m)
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

/// Пробежка 27 декабря: бежал около 170 шагов в минуту, а шагомер телефона отстал и ещё показывал около ста.
@Test(arguments: [100.0, 110, 123]) func pedometerThatLagsBehindDoesNotTurnARunIntoAWalk(phone: Double) {
    for speed in [2.0, 2.29, 2.31, 2.6] { for uneven in [0.0, 0.3] {
        var t = 0.0, walked = 0.0
        _ = felt(170, running: true, uneven: uneven, soft: 0.05, speed: speed, phone: phone, seconds: 30) { t += 0.02; if t > 5, $0.movement.gait != .running { walked += 0.02 } }
        #expect(walked == 0, "скорость \(speed), неровность \(uneven): \(walked) с ходьбы")
    } }
}
/// Удар одной ноги то и дело не слышен, шагомер и карта молчат.
@Test func missedFootDoesNotTurnARunIntoAWalk() {
    var m = MovementMeter(), t = 0.0, walked = 0.0
    while t < 40 {
        // После десяти секунд ровного бега каждые пять секунд три секунды слышно только левую ногу.
        let step = Int(t * 170 / 60), phase = (t * 170 / 60).truncatingRemainder(dividingBy: 1), deaf = t > 10 && t.truncatingRemainder(dividingBy: 5) < 3 && step % 2 == 1
        let y = deaf ? -0.7 : (phase < 0.65 ? .pi / 1.3 * sin(.pi * phase / 0.65) : 0) * 1.2 - 1
        m.shake(0.02, y, 0, dt: 0.02); m.update(speed: 2, cadence: 0, dt: 0.02); t += 0.02
        if t > 5, m.movement.gait != .running { walked += 0.02 }
    }
    #expect(walked == 0, "\(walked) с ходьбы")
}
@Test(arguments: [0.0, 170]) func walkingAfterARunIsHeardWithinSixSeconds(phone: Double) {
    // Шагомер, если он есть, ещё помнит бег.
    var m = MovementMeter(), t = 0.0, heard: Double?
    _ = felt(170, running: true, uneven: 0.15, soft: 0.05, speed: 2.4, seconds: 20) { m = $0 }
    _ = felt(105, running: false, uneven: 0.15, soft: 0.05, speed: 1.4, phone: phone, seconds: 12, meter: m) { t += 0.02; if heard == nil, $0.movement.gait == .walking { heard = t } }
    print("ЗАМЕР ходьба после бега, шагомер \(phone): \(heard ?? -1) с"); #expect(heard != nil && heard! > 2 && heard! < 6, "\(heard ?? -1) с")
}
@Test func steadyRunKeepsTheWholeBandPlaying() {
    // 165 шагов в минуту раньше попадали ровно на границу трусцы и бега.
    for c in [162.0, 165, 168] { for uneven in [0.0, 0.3] {
        var t = 0.0, low = 1.0, high = 0.0; _ = felt(c, running: true, uneven: uneven, soft: 0.05, speed: 2.3, seconds: 30) { t += 0.02; if t > 6 { low = min(low, $0.movement.energy); high = max(high, $0.movement.energy) } }
        #expect(high > 0.755 && low > 0.7, "\(c), неровность \(uneven): \(low)...\(high)")
    } }
}
