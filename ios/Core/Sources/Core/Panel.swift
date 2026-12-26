import Foundation
import simd

/// Как бегун держит телефон: смотрит сквозь него вперёд или опустил.
/// Решение принимается по гравитации, а не по повороту: оно не зависит от того, куда человек бежит.
public struct Grip: Sendable {
    public enum Hold: Sendable { case raised, lowered }
    /// Поднял: задняя камера смотрит не ниже 28° под горизонт. Опустил: ниже 42°. Между ними ничего не меняется.
    static let raise = -28.0, lower = -42.0
    /// Столько секунд новое положение должно продержаться. Мах руки на бегу короче.
    static let dwell = 0.5
    public private(set) var hold: Hold?
    private var smooth: SIMD3<Double>?, wait = 0.0
    public init() {}

    /// `gravity` в осях телефона: y к верхнему краю, z из экрана к лицу. Возвращает новое положение, когда оно устоялось.
    public mutating func update(gravity: SIMD3<Double>, dt: Double) -> Hold? {
        let g = smooth.map { $0 + (gravity - $0) * (1 - exp(-dt / 0.25)) } ?? gravity; smooth = g
        let n = max(1e-6, simd_length(g)), tilt = asin(max(-1, min(1, g.z / n))) * 180 / .pi, upright = -g.y / n
        // Телефон в опущенной руке или в кармане лежит боком или вниз головой: это тоже «опустил».
        let now: Hold? = tilt < Self.lower || upright < 0.35 ? .lowered : tilt > Self.raise && tilt < 45 && upright > 0.6 ? .raised : nil
        guard let now, now != hold else { wait = 0; return nil }
        wait += dt
        guard wait >= Self.dwell else { return nil }
        wait = 0; hold = now; return now
    }
}

/// Панель с картой поверх камеры. Карта видна всегда: половиной экрана или почти целиком.
public struct Panel: Sendable {
    public enum Level: Int, CaseIterable, Sendable { case mid, top }
    public private(set) var level: Level
    /// Камеры нет или она остывает: играем по карте, опускать панель незачем.
    public private(set) var locked = false
    public init(_ level: Level = .mid) { self.level = level }

    /// Бегун потянул сам. Его выбор держится, пока он не сменит положение телефона.
    public mutating func pull(to l: Level) { if !locked { level = l } }
    /// Телефон подняли - видна дорога, опустили - видна карта.
    public mutating func held(_ h: Grip.Hold) { if !locked { level = h == .raised ? .mid : .top } }
    public mutating func lock(_ on: Bool) { locked = on; if on { level = .top } }
}
