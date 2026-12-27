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
/// Шаги считает сам: шагомер телефона отстаёт на несколько секунд, а остановку надо слышать сразу.
/// Без акселерометра темп берётся у шагомера, без шагомера - из скорости.
public struct MovementMeter: Sendable {
    public private(set) var movement = Movement()
    private var clock = 0.0, shaken = -10.0
    // Шаги: момент последнего удара стопы и промежутки между ударами.
    private var up = 0.0, mean = 0.0, swing = 0.0, above = false, lastStep = -10.0, gaps: [Double] = []
    /// Размах движений за треть секунды и за секунду, в g².
    private var now = 0.0, power = 0.0
    /// Сколько секунд нет движения и сколько оно уже длится, если шаги не слышны.
    private var still = 0.0, going = 0.0
    private var quick = 0.0, calm = 0.0
    /// Последний уверенный бег: темп и сила тряски. По нему видно, что шаг пропущен, а не что человек пошёл.
    private var solid: (cadence: Double, force: Double)?
    /// Сколько секунд шаги похожи на ходьбу, хотя только что был бег.
    private var slowing = 0.0, mapped = false
    /// Бег трясёт телефон сильнее ходьбы, g. И столько секунд ходьбы нужно, чтобы поверить, что бег кончился.
    static let hard = 0.35, patience = 2.5
    private var fake: (cadence: Double, broken: Bool)?

    public init() {}

    /// Дев-меню: вместо датчиков темп с ползунка, шагов в минуту. `nil` - снова слушать датчики.
    public mutating func simulate(cadence: Double?, broken: Bool = false) { fake = cadence.map { ($0, broken) } }

    /// Откуда взят темп: ползунок, шаги по акселерометру, шагомер телефона или скорость по карте.
    public enum Source: String, Sendable { case none, slider, steps, phone, speed }
    public private(set) var source = Source.none

    /// Насколько горячей делает музыку темп.
    public static func energy(cadence c: Double) -> Double { c <= 0 ? 0 : min(1, max(0.08, (c - 75) / 110)) }

    /// Ускорение тела без силы тяжести, в g, и куда сейчас тянет сила тяжести.
    /// Шаги слышны только вверх-вниз. Просто сила рывка не годится: в беге она растёт и при ударе, и в полёте,
    /// а левый и правый шаг разные, поэтому счёт выходил то вдвое больше, то вдвое меньше.
    public mutating func shake(_ x: Double, _ y: Double, _ z: Double, gravity g: SIMD3<Double> = [0, -1, 0], dt: Double) {
        guard dt > 0, x.isFinite, y.isFinite, z.isFinite else { return }
        let a2 = x * x + y * y + z * z, weight = (g * g).sum().squareRoot()
        clock += dt; shaken = clock
        now += (a2 - now) * (1 - exp(-dt / 0.35)); power += (a2 - power) * (1 - exp(-dt / 1.2))
        let lift = weight > 0.1 ? -(x * g.x + y * g.y + z * g.z) / weight : 0
        up += (lift - up) * (1 - exp(-dt / 0.05)); mean += (up - mean) * (1 - exp(-dt / 0.35))
        let v = up - mean; swing += (v * v - swing) * (1 - exp(-dt / 0.8))
        // Один шаг - одно качание снизу вверх. Чаще 240 в минуту человек не шагает.
        let size = max(0.03, swing.squareRoot())
        if v > size * 0.3, !above, clock - lastStep > 0.24 {
            above = true; let gap = clock - lastStep; lastStep = clock
            if gap < 1.3 { gaps.append(gap); if gaps.count > 12 { gaps.removeFirst() } } else { gaps = [] }
        } else if v < -size * 0.3 { above = false }
    }
    /// Темп по последним шагам. Пропущенный или лишний удар не сбивает: берётся середина.
    private var steps: Double? {
        guard gaps.count >= 2 else { return nil }
        let last = gaps.suffix(6), mid = last.sorted()[last.count / 2], near = last.filter { abs($0 / mid - 1) < 0.3 }
        return 60 * Double(near.count) / near.reduce(0, +)
    }

    /// `cadence` - шагомер телефона, 0, если он молчит. `speed` - скорость по карте, м/с.
    /// `activity` - идёт человек или бежит по мнению iOS. И шагомер, и она отстают на несколько секунд, поэтому свои шаги главнее.
    public mutating func update(speed: Double, cadence phone: Double, activity: Drive.Gait? = nil, dt: Double) {
        guard dt > 0, speed.isFinite, phone.isFinite else { return }
        let felt = clock - shaken < 1 && shaken >= 0
        if !felt { clock += dt }
        var pace = 0.0, even = 1.0, body: Double?
        if let f = fake { source = .slider; pace = f.cadence < 40 ? 0 : f.cadence; even = f.broken ? 0.2 : 1; if f.broken { movement.steadiness = min(movement.steadiness, 0.6) } }
        else if felt {
            source = .steps
            // Два пропущенных шага и тишина - остановка. Короткая заминка в один шаг музыку не роняет.
            let usual = gaps.isEmpty ? 0.5 : gaps.sorted()[gaps.count / 2], silent = clock - lastStep
            let stopped = silent > max(0.85, usual * 2.2) && now.squareRoot() < max(0.07, power.squareRoot() * 0.6)
            if movement.gait != .standing, !stopped { pace = steps ?? movement.cadence }
            else if movement.gait == .standing, silent < 0.8, gaps.count >= 2, now.squareRoot() > 0.08 { pace = steps ?? 0 }
            if stopped { gaps = [] }
            // Телефон несут так ровно, что ударов не видно: верим шагомеру вместе со скоростью, но не сразу.
            if pace == 0, phone > 0, speed > 0.7 { going += dt; if going > 2.5 { pace = phone; source = .phone } } else { going = 0 }
            let force = power.squareRoot(), hard = force > max(Self.hard, (solid?.force ?? 0) * 0.55)
            // Телефон в качающейся руке даёт один удар на два шага, на поясе бывает два на шаг.
            // Бег пополам не делим: сразу после старта шагомер ещё помнит ходьбу и показывает около ста.
            if pace > 0, phone > 60 {
                if abs(pace * 2 / phone - 1) < 0.2, pace < 70 || hard { pace *= 2 } else if abs(pace / 2 / phone - 1) < 0.2, pace > 190 || !hard { pace /= 2 }
            }
            // Удар одной ноги слабее и потерялся: темп упал ровно вдвое, а трясёт как на бегу.
            if hard, pace > 60, pace < 105, solid.map({ abs(pace * 2 / $0.cadence - 1) < 0.2 }) ?? (activity == .running) { pace *= 2 }
            // Сбитый шаг путает счёт: темп берём у шагомера. Но если он спорит с тряской, он отстал.
            if pace > 0, phone > 60, movement.steadiness < 0.6 {
                if hard == (phone > 134) { pace = phone; source = .phone } else if hard { pace = solid?.cadence ?? pace }
            }
            // По карте человек бежит, а шаги не сошлись: верим карте. Уходит не на той же скорости, иначе темп мигает.
            mapped = pace > 0 && pace < 126 && speed > (mapped ? 1.9 : 2.3)
            if mapped { pace = phone > 134 ? phone : min(180, 110 + speed * 18); source = phone > 134 ? .phone : .speed }
            if source == .steps, pace > 134, hard {
                let k = 1 - exp(-dt / 2), was = solid ?? (pace, force); solid = (was.cadence + (pace - was.cadence) * k, was.force + (force - was.force) * k)
            }
            // На ходьбу переходит не сразу, остановку слышно сразу.
            if movement.gait == .running, pace > 0, pace <= 126 { slowing += dt; if slowing < Self.patience { pace = movement.cadence } else { solid = nil } } else { slowing = 0 }
            body = min(1, max(0, (power.squareRoot() - 0.08) / 1.1))
            if gaps.count >= 6 {
                // Пропущенный удар даёт двойной промежуток: сравниваем с серединой, а не со средним.
                let miss = gaps.map { abs($0 / usual - 1) }.reduce(0, +) / Double(gaps.count)
                // Порог подобран по пробежке: обычный бег не считается сбитым.
                even = 1 - min(1, max(0, (miss - 0.06) / 0.12))
            }
        } else {
            still = speed < 0.4 && phone == 0 ? still + dt : 0; source = phone > 0 ? .phone : .speed
            pace = still > 1.2 || speed < 0.4 && movement.gait == .standing ? 0 : phone > 0 ? phone : speed < 0.4 ? movement.cadence : min(186, max(90, 60 + speed * 46))
        }

        movement.gait = pace <= 0 ? .standing : pace > (movement.gait == .running ? 126 : 134) ? .running : .walking
        movement.cadence = pace
        var goal = Self.energy(cadence: pace)
        // Чем резче движения для такого темпа, тем горячее.
        if let body, pace > 0 { goal = min(1, max(0.08, goal + min(0.05, max(-0.02, (body - goal * 0.9) * 0.3)))) }
        movement.energy += (goal - movement.energy) * (1 - exp(-dt / (pace <= 0 ? 0.3 : 0.45)))
        quick += (goal - quick) * (1 - exp(-dt / 0.7)); calm += (goal - calm) * (1 - exp(-dt / 4))
        let d = quick - calm
        switch movement.trend {
        case .even: if d > 0.13 { movement.trend = .rising } else if d < -0.13 { movement.trend = .falling }
        case .rising: if d < 0.05 { movement.trend = .even }
        case .falling: if d > -0.05 { movement.trend = .even }
        }
        movement.steadiness += (even - movement.steadiness) * (1 - exp(-dt / 1.2))
    }
}
