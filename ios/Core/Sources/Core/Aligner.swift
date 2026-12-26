import Foundation
import simd

/// Совмещает мир ARKit с картой.
///
/// ARKit точен на метрах, но не знает, где север и где он на карте (компас врёт на 5-15 градусов).
/// GPS знает место, но с ошибкой в несколько метров. Бегун при этом почти всегда на дорожке, поэтому
/// каждую точку GPS притягиваем к дорожке, а потом ищем поворот и сдвиг, при которых след ARKit
/// лучше всего ложится на эти точки.
public struct Aligner: Sendable {
    private struct Sample { let ar: P2, map: P2, w: Double, at: Double }
    private var samples: [Sample] = []
    private var travelled = 0.0, lastAR: P2?
    private var goalAngle = 0.0, goalShift = P2.zero
    /// Поворот, который уже узнали: от него отталкиваемся, когда след начинается заново.
    private var known = 0.0
    public private(set) var angle = 0.0, shift = P2.zero
    public private(set) var ready = false
    public private(set) var way: Int?
    public init() {}

    private static func rot(_ p: P2, _ a: Double) -> P2 { P2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)) }
    public func toMap(_ ar: P2) -> P2 { Self.rot(ar, angle) + shift }
    public func toAR(_ map: P2) -> P2 { Self.rot(map - shift, -angle) }

    /// Кадр ARKit. Скачок положения значит, что ARKit потерял мир и начал заново.
    public mutating func moved(to ar: P2, dt: Double) {
        if let l = lastAR {
            let d = simd_distance(ar, l)
            if d > 3 {
                // Место на карте остаётся прежним, ворота не пропадают, следующие точки GPS всё уточнят.
                restart(at: toMap(l), ar: ar)
            } else { travelled += d }
        }
        lastAR = ar
        guard ready else { return }
        // Подтягиваем плавно, чтобы ноты не прыгали на глазах.
        let here = toMap(ar), k = 1 - exp(-dt / 1.5)
        angle += angleDiff(goalAngle, angle) * k
        let target = Self.rot(ar, goalAngle) + goalShift
        shift = here + (target - here) * k - Self.rot(ar, angle)
    }

    /// Камера отдыхала, а бегун бежал дальше. Поворот прежний, место берём с карты.
    public mutating func resume(at map: P2, ar: P2) { if ready { restart(at: map, ar: ar) }; lastAR = ar }
    private mutating func restart(at map: P2, ar: P2) { samples = []; known = goalAngle; angle = goalAngle; shift = map - Self.rot(ar, angle); goalShift = shift }

    /// Первое грубое совмещение: бегун стоит в `map`, поворот берём с компаса ARKit.
    public mutating func seed(at map: P2) {
        guard !ready, let ar = lastAR else { return }
        goalShift = map - Self.rot(ar, goalAngle); angle = goalAngle; shift = goalShift; ready = true
    }

    /// Точка GPS в метрах карты.
    public mutating func fix(_ gps: P2, accuracy: Double, course: Double?, network: PathNetwork?) {
        guard let ar = lastAR, accuracy < 65 else { return }
        var q = gps
        // Дорожку выбираем по уже сглаженной позиции: одиночный выброс GPS не перекинет на соседнюю.
        let guess = ready ? gps * 0.4 + (Self.rot(ar, goalAngle) + goalShift) * 0.6 : gps
        if let s = network?.snap(guess, course: course, prefer: way, within: max(8, min(18, accuracy * 2))) { q = s.point * 0.7 + gps * 0.3; way = s.way } else { way = nil }
        samples.append(Sample(ar: ar, map: q, w: 1 / max(9, accuracy * accuracy), at: travelled))
        samples.removeAll { travelled - $0.at > 90 }
        if samples.count > 150 { samples.removeFirst(samples.count - 150) }
        solve()
        if !ready { angle = goalAngle; shift = goalShift; ready = true }
    }

    private mutating func solve() {
        var W = 0.0, ca = P2.zero, cm = P2.zero
        let ws = samples.map { $0.w * exp(-(travelled - $0.at) / 45) }
        for (s, w) in zip(samples, ws) { W += w; ca += s.ar * w; cm += s.map * w }
        ca /= W; cm /= W
        var c = 0.0, s = 0.0
        for (p, w) in zip(samples, ws) {
            let a = p.ar - ca, m = p.map - cm
            c += w * simd_dot(a, m); s += w * (a.x * m.y - a.y * m.x)
        }
        // Компасу верим с разбросом около 12 градусов: пока след короткий, поворот почти не трогаем.
        goalAngle = atan2(s + sin(known) / 0.044, c + cos(known) / 0.044)
        goalShift = cm - Self.rot(ca, goalAngle)
    }
}
