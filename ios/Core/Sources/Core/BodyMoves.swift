import Foundation
import simd

/// Отсчёт датчиков телефона в его осях, как их отдаёт CoreMotion: ускорения в g, повороты в рад/с.
public struct MotionSample: Sendable {
    public var t: Double, push: SIMD3<Double>, gravity: SIMD3<Double>, spin: SIMD3<Double>
    public init(t: Double, push: SIMD3<Double>, gravity: SIMD3<Double>, spin: SIMD3<Double>) { self.t = t; self.push = push; self.gravity = gravity; self.spin = spin }
    /// Ускорение вверх, g. Акселерометр iPhone в покое показывает саму гравитацию, поэтому рывок вверх он видит со знаком «вниз».
    var lift: Double { simd_dot(push, simd_normalize(gravity)) }
    /// Поворот вокруг вертикали, против часовой стрелки, если смотреть сверху. От наклона телефона не зависит.
    var turn: Double { -simd_dot(spin, simd_normalize(gravity)) }

    // Строка записи: по таким файлам пороги потом сверяют с живым человеком.
    public static let header = "t,push_x,push_y,push_z,gravity_x,gravity_y,gravity_z,spin_x,spin_y,spin_z"
    public var csv: String { ([t] + [push, gravity, spin].flatMap { [$0.x, $0.y, $0.z] }).map { String(format: "%.4f", $0) }.joined(separator: ",") }
    public init?(csv: String) {
        let v = csv.split(separator: ",").compactMap { Double($0) }
        guard v.count == 10 else { return nil }
        self.init(t: v[0], push: [v[1], v[2], v[3]], gravity: [v[4], v[5], v[6]], spin: [v[7], v[8], v[9]])
    }
}

/// Шаги на месте. Отвечает в тот же миг, а не через секунды, как шагомер системы.
public struct StepCounter: Sendable {
    public private(set) var count = 0
    /// Шагов в минуту по последним шагам, 0, пока их мало.
    public private(set) var cadence = 0.0
    /// Сколько секунд человек шагает. Пауза время не сбрасывает, но и не добавляет.
    public private(set) var walked = 0.0
    private var base = 0.0, smooth = (0.0, 0.0), peak = 0.0, strength = 0.0, armed = true, last = -10.0, before: Double?, gaps: [Double] = []
    public init() {}

    /// `true`, когда нога только что встала.
    public mutating func feed(_ s: MotionSample) -> Bool {
        guard let was = before else { before = s.t; base = s.lift; return false }
        let dt = min(0.1, s.t - was); guard dt > 0 else { return false }
        before = s.t
        base += (s.lift - base) * (1 - exp(-dt * 4.4))
        let k = 1 - exp(-dt * 28); smooth.0 += (s.lift - base - smooth.0) * k; smooth.1 += (smooth.0 - smooth.1) * k
        let v = smooth.1
        if s.t - last < 1.2 { walked += dt }
        strength *= exp(-dt / 3); peak = max(peak, v)
        if v < 0 { if peak > 0 { strength = max(strength, peak) }; peak = 0; armed = true }
        // После ударов пяткой и носком волна двоится: следующий шаг ждём не раньше, чем он возможен.
        guard armed, v > max(0.05, strength * 0.4), s.t - last > max(0.28, cadence > 0 ? 36 / cadence : 0) else { return false }
        armed = false; count += 1
        let gap = s.t - last; last = s.t
        if gap > 1.2 { gaps = []; cadence = 0 } else { gaps = (gaps + [gap]).suffix(10); if gaps.count >= 4 { cadence = 60 / middle(gaps) } }
        return true
    }
    /// Шаг, отстуканный пальцем по экрану.
    public mutating func tap(at t: Double) {
        count += 1; let gap = t - last; last = t
        // Датчиков нет: время шагов считаем сами.
        if t - (before ?? -10) > 0.5, gap <= 1.2 { walked += gap }
        if gap > 1.2 { gaps = []; cadence = 0 } else if gap > 0.2 { gaps = (gaps + [gap]).suffix(10); if gaps.count >= 4 { cadence = 60 / middle(gaps) } }
    }
}

/// Среднее без крайних: левая и правая нога бьют не поровну, а случайный пропуск не должен сбить темп.
private func middle(_ v: [Double]) -> Double { let s = v.sorted().dropFirst(v.count / 4).dropLast(v.count / 4); return s.reduce(0, +) / Double(s.count) }

/// Приседания: телефон опустился на десятки сантиметров и вернулся. Шаг качает его только на несколько.
public struct SquatCounter: Sendable {
    private enum Phase { case standing, down, up, settling }
    public private(set) var count = 0
    /// Насколько человек присел прямо сейчас, метры.
    public private(set) var depth = 0.0
    /// Приседание идёт: выбор ещё не закончен.
    public var moving: Bool { phase == .up || phase == .down && depth > 0.08 }
    private var phase = Phase.standing, v = 0.0, low = 0.0, top = 0.0, early = 0.0, since = 0.0, quiet = 0.0, before: Double?, pose = SIMD3<Double>(0, 0, -1)
    /// Меньше - это не присед, а взмах рукой или шаг.
    static let need = 0.13
    public init() {}

    /// `true`, когда человек почти встал.
    public mutating func feed(_ s: MotionSample) -> Bool {
        guard let was = before else { before = s.t; return false }
        let dt = min(0.1, s.t - was); guard dt > 0 else { return false }
        before = s.t; since += dt
        // Скорость слегка тянется к нулю, иначе ошибка датчика копится. В полном покое она ноль, но посреди медленного приседа датчик тоже на миг затихает.
        v += s.lift * 9.81 * dt; v *= exp(-dt / 1.8)
        quiet = abs(s.lift) < 0.02 && simd_length(s.spin) < 0.3 ? quiet + dt : 0
        if quiet > 0.45 { v = 0 }
        let up = simd_normalize(s.gravity)
        // Телефон перевернули: это рука, а не ноги.
        if phase == .down || phase == .up, simd_dot(up, pose) < 0.6 { rest(); return false }
        switch phase {
        case .standing:
            early = v < 0 ? min(0.08, early - v * dt) : 0
            if v < -0.12 { phase = .down; since = 0; depth = early; pose = up }
        case .down:
            depth = max(0, depth - v * dt)
            if v > 0.05 || v == 0 { if depth >= Self.need, since > 0.25 { phase = .up; since = 0; low = depth; top = 0 } else { rest() } }
            else if since > 4 { rest() }
        case .up:
            depth = max(0, depth - max(-0.1, v) * dt); top = max(top, v)
            // Присел ещё глубже после остановки.
            if v < -0.2, top < 0.15 { phase = .down }
            else if top > 0.15, depth < low * 0.5, v < top * 0.6 { count += 1; phase = .settling; since = 0; return true }
            else if since > 5 { rest() }
        case .settling:
            depth *= exp(-dt * 8)
            if v < 0.03 || since > 0.7 { rest() }
        }
        return false
    }
    private mutating func rest() { phase = .standing; v = 0; depth = 0; early = 0; since = 0 }
}

/// Поворот вокруг себя. Считает пройденную дугу: покачивание туда-сюда круга не даёт.
public struct TurnMeter: Sendable {
    /// Куда повернулись с начала, радианы против часовой стрелки.
    public private(set) var angle = 0.0
    public private(set) var least = 0.0, most = 0.0
    private var before: Double?
    /// Люди не докручивают последние градусы, поэтому круг засчитывается чуть раньше.
    static let full = 2 * Double.pi * 0.94
    public var progress: Double { min(1, (most - least) / Self.full) }
    public var done: Bool { progress >= 1 }
    public init() {}
    public mutating func feed(_ s: MotionSample) {
        guard let was = before else { before = s.t; return }
        let dt = min(0.1, s.t - was); before = s.t
        // Дрожание руки и уход гироскопа поворотом не считаются.
        guard dt > 0, abs(s.turn) > 0.04 else { return }
        turn(by: s.turn * dt)
    }
    /// Поворот пальцем по экрану.
    public mutating func turn(by a: Double) { angle += a; least = min(least, angle); most = max(most, angle) }
}

/// Обычная скорость бега, м/с, по шагу на месте. Это только первая догадка: на улице игра быстро выучит настоящую.
public func usualPace(cadence: Double) -> Double { beginnerPace * (0.88 + 0.24 * min(1, max(0, (cadence - 100) / 70))) }

/// Репетиция: движения без человека, для тестов и симулятора. Телефон в руке, датчик слегка врёт.
public struct Rehearsal: Sendable {
    public enum Move: Sendable {
        case still(Double), steps(Double, cadence: Double, power: Double = 0.25), squat(Double = 2, depth: Double = 0.4), turn(Double, turns: Double)
        var seconds: Double { switch self { case .still(let s), .steps(let s, _, _), .squat(let s, _), .turn(let s, _): s } }
    }
    public let samples: [MotionSample]
    public init(_ moves: [Move], from start: Double = 0, bias: Double = 0.006, seed: UInt64 = 1) {
        var r = SeededRandom(seed), out: [MotionSample] = [], t = start
        // Экран к лицу, верх телефона чуть от себя.
        let down = simd_normalize(SIMD3<Double>(0.05, -0.75, -0.62))
        for m in moves {
            let n = Int(m.seconds * 100)
            for i in 0..<n {
                let s = Double(i) / 100; var lift = 0.0, turn = 0.0
                switch m {
                case .still: break
                case .steps(_, let c, let p):
                    // Удар ногой с отзвуком, левая и правая немного разные.
                    let w = 2 * Double.pi * c / 60 * s; lift = p * (sin(w) + 0.45 * sin(2 * w + 0.7) + 0.2 * sin(w / 2))
                case .squat(let long, let d): let w = 2 * Double.pi / long; lift = -d / 2 * w * w * cos(w * s) / 9.81
                case .turn(let long, let k): turn = k * 2 * Double.pi / long * (1 - cos(2 * Double.pi * s / long))
                }
                let noise = SIMD3(r.unit() - 0.5, r.unit() - 0.5, r.unit() - 0.5)
                out.append(MotionSample(t: t, push: down * (lift + bias) + noise * 0.02, gravity: down, spin: -down * turn + noise * 0.03)); t += 0.01
            }
        }
        samples = out
    }
}
