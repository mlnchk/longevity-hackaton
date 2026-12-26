import Foundation

/// Как человек движется прямо сейчас.
public struct Movement: Sendable, Equatable {
    public enum Trend: Sendable { case even, rising, falling }
    public var gait: Drive.Gait
    /// Шагов в минуту, 0, если данных нет.
    public var cadence: Double
    /// Резкость движений: 0 - стоит, около 0,3 - идёт, 1 - бежит изо всех сил.
    public var energy: Double
    /// Разгоняется или замедляется.
    public var trend: Trend
    /// Ровность шага: 1 - как метроном, меньше 0,5 - шаг сбился.
    public var steadiness: Double
    public init(gait: Drive.Gait = .standing, cadence: Double = 0, energy: Double = 0, trend: Trend = .even, steadiness: Double = 1) {
        self.gait = gait; self.cadence = cadence; self.energy = energy; self.trend = trend; self.steadiness = steadiness
    }
}

/// Собирает `Movement` из датчиков: `shake` на каждый отсчёт акселерометра, `update` на каждый шаг игры.
/// Без акселерометра резкость берётся из скорости, а шаг считается ровным.
public struct MovementMeter: Sendable {
    public private(set) var movement = Movement()
    private var drive = Drive(), clock = 0.0, power = 0.0, shaken = -10.0
    // Шаги: момент последнего удара стопы и промежутки между ударами.
    private var slow = 0.0, above = false, lastStep = -10.0, gaps: [Double] = [], top = 0.0
    private var quick = 0.0, calm = 0.0, started = false

    private var fake: (cadence: Double, broken: Bool)?

    public init() {}

    /// Дев-меню: вместо датчиков темп с ползунка, шагов в минуту. `nil` - снова слушать датчики.
    public mutating func simulate(cadence: Double?, broken: Bool = false) { fake = cadence.map { ($0, broken) } }

    /// Ускорение тела без силы тяжести, в g.
    public mutating func shake(_ x: Double, _ y: Double, _ z: Double, dt: Double) {
        guard dt > 0, x.isFinite, y.isFinite, z.isFinite else { return }
        let a = (x * x + y * y + z * z).squareRoot()
        clock += dt; shaken = clock
        power += (a * a - power) * (1 - exp(-dt / 1.2))
        slow += (a - slow) * (1 - exp(-dt / 0.8)); top = max(a, top * exp(-dt / 2))
        // Удар стопы - заметный пик над средним. Чаще 240 в минуту человек не шагает.
        let line = slow + (top - slow) * 0.35
        if a > line, !above, top > 0.12, clock - lastStep > 0.24 {
            above = true; let gap = clock - lastStep; lastStep = clock
            if gap < 1.6 { gaps.append(gap); if gaps.count > 12 { gaps.removeFirst() } } else { gaps = [] }
        } else if a < slow { above = false }
    }

    /// `standing`, `walking` или `running` решает `Drive`: короткие провалы GPS его не сбивают.
    public mutating func update(speed: Double, cadence: Double, dt: Double) {
        guard dt > 0, speed.isFinite else { return }
        if let f = fake {
            let c = f.cadence < 40 ? 0 : f.cadence, goal = c == 0 ? 0 : min(1, max(0.1, (c - 75) / 110))
            movement.gait = c == 0 ? .standing : c < 132 ? .walking : .running
            movement.trend = goal - movement.energy > 0.1 ? .rising : goal - movement.energy < -0.1 ? .falling : .even
            movement.cadence = c; movement.energy += (goal - movement.energy) * (1 - exp(-dt / 0.8))
            movement.steadiness += ((f.broken ? 0.2 : 1) - movement.steadiness) * (1 - exp(-dt / 0.6)); return
        }
        drive.update(speed: speed, cadence: cadence, dt: dt); movement.gait = drive.gait; movement.cadence = cadence
        let felt = clock - shaken < 1 && shaken >= 0
        if !felt { clock += dt }
        // Идёт - около 0,25 g, бежит - около 1 g и больше.
        let goal = drive.gait == .standing ? 0 : felt ? min(1, max(0, (power.squareRoot() - 0.08) / 1.1)) : min(1, speed / (beginnerPace * 1.35))
        movement.energy += (goal - movement.energy) * (1 - exp(-dt / 1.5))
        if !started { started = true; quick = speed; calm = speed }
        quick += (speed - quick) * (1 - exp(-dt / 1.2)); calm += (speed - calm) * (1 - exp(-dt / 5))
        let d = (quick - calm) / beginnerPace
        switch movement.trend {
        case .even: if d > 0.16 { movement.trend = .rising } else if d < -0.16 { movement.trend = .falling }
        case .rising: if d < 0.06 { movement.trend = .even }
        case .falling: if d > -0.06 { movement.trend = .even }
        }
        var even = 1.0
        if felt, drive.gait != .standing, gaps.count >= 5 {
            // Пропущенный удар даёт двойной промежуток: сравниваем с серединой, а не со средним.
            let mid = gaps.sorted()[gaps.count / 2], miss = gaps.map { abs($0 / mid - 1) }.reduce(0, +) / Double(gaps.count)
            // Разброс промежутков до 15 % - обычный бег, от 40 % - шаг сбился.
            even = 1 - min(1, max(0, (miss - 0.06) / 0.12))
        }
        movement.steadiness += (even - movement.steadiness) * (1 - exp(-dt / 1.5))
    }
}
