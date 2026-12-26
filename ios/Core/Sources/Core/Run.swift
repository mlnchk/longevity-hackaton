import Foundation
import simd

public struct Pickup: Identifiable, Sendable {
    public enum Kind: Sendable { case note, record }
    public let id: Int, kind: Kind, position: P2
    public var value: Int { kind == .note ? 1 : 6 }
}

/// Ступени трека. Каждая добавляет звук и остаётся до конца пробежки.
public struct Stage: Sendable {
    public let name: String, need: Int
    public static let all: [Stage] = [
        .init(name: "Воздух", need: 0), .init(name: "Пульс", need: 3), .init(name: "Щелчки", need: 7),
        .init(name: "Бас", need: 12), .init(name: "Хлопки", need: 18), .init(name: "Аккорды", need: 25),
        .init(name: "Прямая бочка", need: 33), .init(name: "Арпеджио", need: 42), .init(name: "Рейв-бас", need: 52),
        .init(name: "Мелодия", need: 63), .init(name: "Полный газ", need: 75),
    ]
    /// После последней ступени каждые столько очков тональность поднимается.
    public static let lift = 25
    public static func level(_ score: Int) -> Int { all.lastIndex { score >= $0.need } ?? 0 }
    /// 0...1 внутри текущей ступени.
    public static func fraction(_ score: Int) -> Double {
        let l = level(score)
        guard l + 1 < all.count else { return Double((score - all[l].need) % lift) / Double(lift) }
        return Double(score - all[l].need) / Double(all[l + 1].need - all[l].need)
    }
}

/// Одна пробежка: ноты на дорожках, сбор, счёт.
public struct Run: Sendable {
    /// Радиус сбора. Обогнуть коляску или пробежать по краю дорожки можно, нота всё равно твоя.
    public static let reach = 6.0

    public private(set) var pickups: [Int: Pickup] = [:]
    public private(set) var score = 0, notes = 0, records = 0
    public private(set) var distance = 0.0, moving = 0.0
    public private(set) var trail: [(p: P2, level: Int)] = []
    private var last: P2?
    public var level: Int { Stage.level(score) }

    public init(network: PathNetwork, seed: UInt64, start: P2) {
        var taken: [P2] = []
        for w in network.playable {
            var r = SeededRandom(seed ^ UInt64(bitPattern: Int64(w.id)))
            // Фразы по 3-6 нот через 11 м, между фразами пауза.
            var s = 4 + r.unit() * 14
            while s < w.length - 2 {
                let n = 3 + Int(r.unit() * 4)
                for k in 0..<n where s < w.length - 2 {
                    let p = Self.point(w.points, at: s)
                    if simd_distance(p, start) > 14, !taken.contains(where: { simd_distance($0, p) < 8 }) {
                        let rare = k == n - 1 && r.unit() < 0.16
                        let id = pickups.count
                        pickups[id] = Pickup(id: id, kind: rare ? .record : .note, position: p); taken.append(p)
                    }
                    s += 11
                }
                s += 12 + r.unit() * 25
            }
        }
    }
    static func point(_ pts: [P2], at s: Double) -> P2 {
        var left = s
        for (a, b) in zip(pts, pts.dropFirst()) { let d = simd_distance(a, b); if left <= d, d > 0 { return a + (b - a) * (left / d) }; left -= d }
        return pts.last ?? .zero
    }

    /// Возвращает собранное за этот шаг.
    public mutating func move(to p: P2, dt: Double) -> [Pickup] {
        if let l = last {
            let d = simd_distance(p, l)
            // Телепорт больше 12 м/с: это поправка координат, а не бег.
            if d < 12 * max(dt, 0.03) { distance += d; if d / max(dt, 0.001) > 0.6 { moving += dt } }
        }
        last = p
        if trail.last.map({ simd_distance($0.p, p) > 3 }) ?? true { trail.append((p, level)) }
        let got = pickups.values.filter { simd_distance_squared($0.position, p) < Self.reach * Self.reach }.sorted { $0.id < $1.id }
        for g in got { pickups[g.id] = nil; score += g.value; if g.kind == .note { notes += 1 } else { records += 1 } }
        return got
    }
    public func near(_ p: P2, radius: Double) -> [Pickup] { pickups.values.filter { simd_distance_squared($0.position, p) < radius * radius } }
}
