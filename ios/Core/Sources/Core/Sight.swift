import Foundation
import simd

/// Видно ли арку или голограмму с места бегуна. Видно - в камере стоит она сама, не видно - обелиск на её месте.
///
/// Камера о домах не знает, поэтому судим по карте: над дорогой домов нет, и арку видно, если вся прямая до неё лежит на дороге.
/// Вход и выход разнесены, и новое мнение должно продержаться, иначе у границы всё мигало бы от дрожания GPS.
public struct Sight: Sendable {
    /// Метры по дороге, ближе которых арка видна всегда.
    public static let always = 25.0
    /// Дальше этого по прямой её не разглядеть: с какого расстояния появляется и с какого пропадает.
    static let near = 105.0, far = 115.0
    /// Столько секунд держится новое мнение, прежде чем ему поверить: показать арку можно сразу, прятать спешить незачем.
    static let show = 0.3, hide = 1.5

    public private(set) var clear = false
    private var looked = false, doubt: Double?
    public init() {}

    /// `road` - метры до арки по дороге, `nil`, если дороги к ней нет.
    public mutating func look(at g: Gate, from p: P2, road: Double?, on net: PathNetwork, time: Double) {
        let close = road.map { $0 < Self.always } ?? false; settle(close || Self.open(g, from: p, road: road, net, loose: clear), at: time, close: close)
    }
    /// Голограмма стоит в стороне от дороги: видно её, если видна дорога напротив неё.
    public mutating func look(at h: Hologram, from p: P2, on net: PathNetwork, time: Double) {
        let close = simd_distance(p, h.position) < 15, foot = net.nearest(h.position, in: net.playable, within: 25)?.point ?? h.position
        settle(close || Self.straight(foot, from: p, net, within: 6 + (clear ? 2.5 : 0)), at: time, close: close)
    }
    private mutating func settle(_ now: Bool, at time: Double, close: Bool) {
        if !looked || close { looked = true; clear = now; doubt = nil; return }
        guard now != clear else { doubt = nil; return }
        if let d = doubt { if time - d >= (now ? Self.show : Self.hide) { clear = now; doubt = nil } } else { doubt = time }
    }
    private static func open(_ g: Gate, from p: P2, road: Double?, _ net: PathNetwork, loose: Bool) -> Bool {
        let d = simd_distance(p, g.position); guard d < (loose ? far : near) else { return false }
        // В свободном режиме арка стоит впереди на открытом месте.
        guard g.onRoad else { return true }
        // Дорога заметно длиннее прямой, значит, она где-то свернула.
        guard let road, road < d * (loose ? 1.1 : 1.05) + (loose ? 12 : 8) else { return false }
        return straight(g.position, from: p, net, within: min(6, g.width / 2) + (loose ? 2.5 : 0))
    }
    /// Вся ли прямая до места на дороге лежит на дороге. Бегун сам на ней, а сбоку от неё только ошибка GPS.
    private static func straight(_ to: P2, from p: P2, _ net: PathNetwork, within r: Double) -> Bool {
        net.covers(net.nearest(p, in: net.playable, within: 15)?.point ?? p, to, within: r)
    }
}

extension PathNetwork {
    /// Вся ли прямая `a`-`b` не дальше `r` метров от какой-нибудь дороги.
    func covers(_ a: P2, _ b: P2, within r: Double) -> Bool {
        let lo = simd_min(a, b) - r, hi = simd_max(a, b) + r, beside = segments.lazy.map { (nodes[$0.a], nodes[$0.b]) }.filter { x, y in all(simd_max(x, y) .>= lo) && all(simd_min(x, y) .<= hi) }
        let roads = Array(beside), n = max(1, Int((simd_distance(a, b) / 2.5).rounded(.up)))
        return (0...n).allSatisfy { i in
            let p = a + (b - a) * (Double(i) / Double(n))
            return roads.contains { x, y in let s = y - x, l = simd_length_squared(s), q = l > 1e-9 ? x + s * min(1, max(0, simd_dot(p - x, s) / l)) : x; return simd_distance_squared(p, q) < r * r }
        }
    }
}
