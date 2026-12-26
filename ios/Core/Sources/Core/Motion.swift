import Foundation
import simd

/// Бежит человек, идёт или стоит, и насколько бодрым должен быть трек.
public struct Drive: Sendable {
    public enum Gait: Sendable { case standing, walking, running }
    public private(set) var gait = Gait.walking
    /// 0 - стоянка, трек стихает. 0,5 - шаг, трек спокойнее. 1 - бег.
    public private(set) var effort = 0.5
    /// Темп музыки, ударов в минуту.
    public private(set) var bpm = 118.0
    private var still = 0.0, slow = 0.0, fast = 0.0
    public init() {}

    /// Короткие провалы скорости не считаются: GPS ошибается, а бегун притормаживает на повороте.
    public mutating func update(speed: Double, cadence: Double, dt: Double) {
        still = speed < 0.5 ? still + dt : 0
        slow = speed < 1.6 ? slow + dt : 0
        fast = speed > 1.75 ? fast + dt : 0
        if still > 5 { gait = .standing }
        else if fast > 1.5 { gait = .running }
        else if slow > 4 && gait == .running || speed > 0.7 && gait == .standing { gait = .walking }
        let goal: (effort: Double, bpm: Double) = switch gait {
        case .standing: (0, 100)
        case .walking: (0.5, min(130, max(105, cadence > 0 ? cadence * 1.1 : 118)))
        case .running: (1, min(188, max(145, cadence > 0 ? cadence : 160)))
        }
        effort += (goal.effort - effort) * (1 - exp(-dt / 1.2)); if gait == .standing, effort < 0.03 { effort = 0 }
        bpm += (goal.bpm - bpm) * (1 - exp(-dt / 2))
    }
}

/// Где бегун, когда камера выключена и телефон в кармане: GPS, притянутый к дорожкам.
/// Если GPS пропал или слишком грубый (дом, тоннель), двигаемся по шагам, чтобы музыка не вставала.
public struct GroundTrack: Sendable {
    public private(set) var position: P2, speed = 0.0, course: Double?
    /// Ошибка последней точки в метрах, `nil`, пока точек не было.
    public private(set) var accuracy: Double?
    /// Куда смотрит телефон по компасу. Нужно, только пока ведут шаги.
    public var facing: Double?
    /// Сейчас позиция считается по шагам.
    public private(set) var bySteps = false
    private var goal: P2, way: Int?, lastFix: (p: P2, at: Double)?, clock = 0.0
    public init(at p: P2) { position = p; goal = p }
    private var blind: Bool { lastFix.map { clock - $0.at > 8 } ?? true || (accuracy ?? 99) > 25 }

    /// `speed` от приёмника точнее, чем разница двух точек. `nil`, если приёмник её не знает.
    public mutating func fix(_ p: P2, accuracy a: Double, speed v: Double?, course c: Double?, network: PathNetwork?) {
        accuracy = a
        guard a < 50 else { return }
        // Грубая точка не спорит с шагами, пока мы внутри её круга ошибки.
        if bySteps, a > 25, simd_distance(p, goal) < a * 1.5 { lastFix = (p, clock); return }
        if let v { speed = v } else if a <= 25, let l = lastFix, clock - l.at > 0.2 { speed += (min(6, simd_distance(p, l.p) / (clock - l.at)) - speed) * 0.4 }
        lastFix = (p, clock); course = c ?? course
        let s = network?.snap(p, course: speed > 1 ? c : nil, prefer: way, within: max(12, min(25, a * 1.5)))
        way = s?.way
        // Стоим: дрожание GPS не должно собирать ноты и накручивать метры.
        if speed < 0.5, simd_distance(p, goal) < max(12, a * 1.5) { return }
        goal = s?.point ?? p
    }
    /// `cadence` - свежий каденс от шагомера, 0, если данных нет.
    public mutating func advance(_ dt: Double, cadence: Double = 0) {
        clock += dt
        bySteps = blind && cadence > 60
        if bySteps {
            speed = cadence / 60 * (cadence > 140 ? 0.8 : 0.65)
            let c = facing ?? course ?? .pi / 2; course = c
            goal += P2(cos(c), sin(c)) * speed * dt
        } else if blind { speed *= exp(-dt) }
        position += (goal - position) * (1 - exp(-dt * 1.5))
    }
}
