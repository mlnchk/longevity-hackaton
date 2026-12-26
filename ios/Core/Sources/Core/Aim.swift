import Foundation

/// Наведение камеры на закрытую голограмму: подержал её у середины кадра - открылась.
/// Телефон на бегу трясётся, поэтому промах на миг не сбрасывает набранное, а понемногу его съедает.
public struct Aim: Sendable {
    /// Угол от середины кадра, радианы, и метры до голограммы.
    public static let cone = 12 * Double.pi / 180, reach = 30.0
    /// Столько секунд держать и столько уходит на полный сброс, когда камеру отвели.
    public static let hold = 0.6, drain = 0.3
    /// Голограмма у обочины и так почти впереди. На бегу камера должна смотреть на неё точнее, чем направлен сам бег: угол не больше такой доли.
    public static let turned = 0.6
    /// Закрытая голограмма в кадре. `aside` - угол между бегом и направлением на неё, `nil`, если бегун стоит.
    public struct Seen: Sendable {
        public let id: Int, angle: Double, distance: Double, aside: Double?
        public init(id: Int, angle: Double, distance: Double, aside: Double? = nil) { self.id = id; self.angle = angle; self.distance = distance; self.aside = aside }
        var cone: Double { min(Aim.cone, aside.map { $0 * Aim.turned } ?? .infinity) }
    }
    /// На что наводят и сколько набрано, 0...1.
    public private(set) var target: Int?, progress = 0.0
    public init() {}

    /// Кадр. Возвращает голограмму, которая открылась в этом кадре.
    public mutating func look(at seen: [Seen], dt: Double) -> Int? {
        // Начатую держим чуть мягче, чтобы на краю конуса кольцо не дёргалось.
        let near = seen.filter { $0.distance < Self.reach && $0.angle < $0.cone * ($0.id == target ? 1.2 : 1) }
        // Кадр мог задержаться: за одну задержку голограмма не открывается.
        let dt = min(max(dt, 0), 0.1)
        guard let best = near.first(where: { $0.id == target }) ?? near.min(by: { $0.angle < $1.angle }) else {
            progress = max(0, progress - dt / Self.drain); if progress == 0 { target = nil }; return nil
        }
        if best.id != target { target = best.id; progress = 0 }
        progress = min(1, progress + dt / Self.hold)
        guard progress >= 1 - 1e-9 else { return nil }
        target = nil; progress = 0; return best.id
    }
}
