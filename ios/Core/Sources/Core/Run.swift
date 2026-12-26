import Foundation
import simd

public struct Pickup: Identifiable, Sendable {
    public enum Kind: Sendable, Equatable { case note, record, rare(RareSound) }
    public let id: Int, kind: Kind, position: P2
    /// Редкая нота очков не даёт: пропустил, значит ничего не потерял в ступенях.
    public var value: Int { switch kind { case .note: 1; case .record: 4; case .rare: 0 } }
}

/// Голос, который редкая нота добавляет в трек до конца пробежки.
public enum RareSound: Int, CaseIterable, Sendable { case bells, strings, horn
    public var name: String { switch self { case .bells: "Колокола"; case .strings: "Струны"; case .horn: "Рог" } }
}

/// Редкая нота лежит в одном месте и исчезает по таймеру.
public struct Rare: Identifiable, Sendable {
    public let pickup: Pickup, sound: RareSound, born: Double, expires: Double
    /// Метры по дорожкам от бегуна.
    public internal(set) var distance: Double
    /// Новичок успеет добежать. Недосягаемую на карте не показываем.
    public internal(set) var inReach = true
    public var id: Int { pickup.id }
    public var position: P2 { pickup.position }
}

/// Темп новичка: 8 минут на километр.
public let beginnerPace = 1000.0 / 480

/// Ступени трека. Каждая добавляет звук и остаётся до конца пробежки.
/// Пороги рассчитаны на новичка: «Пульс» в первую минуту, «Полный газ» около 20-й.
public struct Stage: Sendable {
    public let name: String, need: Int
    public static let all: [Stage] = [
        .init(name: "Воздух", need: 0), .init(name: "Пульс", need: 3), .init(name: "Щелчки", need: 11),
        .init(name: "Бас", need: 22), .init(name: "Хлопки", need: 34), .init(name: "Аккорды", need: 47),
        .init(name: "Прямая бочка", need: 62), .init(name: "Арпеджио", need: 78), .init(name: "Рейв-бас", need: 96),
        .init(name: "Мелодия", need: 117), .init(name: "Полный газ", need: 140),
    ]
    /// После «Полного газа» трек поднимается ещё три раза. Третий подъём - финал.
    public static let lift = 16, lifts = 3
    public static func level(_ score: Int) -> Int { all.lastIndex { score >= $0.need } ?? 0 }
    public static func lift(_ score: Int) -> Int { min(lifts, max(0, score - all.last!.need) / lift) }
    /// Имя того, что звучит сейчас.
    public static func title(_ score: Int) -> String {
        switch lift(score) { case 0: all[level(score)].name; case 1: "Выше"; case 2: "Ещё выше"; default: "Финал" }
    }
    /// Что откроется следующим и сколько очков осталось.
    public static func next(_ score: Int) -> (name: String, left: Int)? {
        let l = level(score)
        if l + 1 < all.count { return (all[l + 1].name, all[l + 1].need - score) }
        guard lift(score) < lifts else { return nil }
        let need = all[l].need + (lift(score) + 1) * lift
        return (title(need), need - score)
    }
    /// 0...1 внутри текущей ступени.
    public static func fraction(_ score: Int) -> Double {
        let l = level(score)
        guard l + 1 < all.count else { return lift(score) == lifts ? 1 : Double((score - all[l].need) % lift) / Double(lift) }
        return Double(score - all[l].need) / Double(all[l + 1].need - all[l].need)
    }
}

/// Одна пробежка: ноты на дорожках, сбор, счёт.
public struct Run: Sendable {
    /// Радиус сбора. Обогнуть коляску или пробежать по краю дорожки можно, нота всё равно твоя.
    public static let reach = 6.0
    /// Дальше этого по дорожкам редкую ноту не показываем: около 5 минут бега новичка.
    public static let rareReach = 600.0
    /// Когда появляются редкие ноты, секунды от старта.
    static let rareTimes = [60.0, 600, 1020]
    /// С этой минуты редкие ноты ведут обратно к старту.
    static let turnBack = 600.0
    /// Собранная нота возвращается через это время, чтобы второй круг у озера не был пустым.
    static let regrow = 180.0

    public let start: P2
    public private(set) var pickups: [Int: Pickup] = [:]
    public private(set) var rares: [Rare] = []
    /// Голоса собранных редких нот.
    public private(set) var sounds: [RareSound] = []
    public private(set) var score = 0, notes = 0, records = 0
    public private(set) var distance = 0.0, moving = 0.0, elapsed = 0.0
    public private(set) var trail: [(p: P2, level: Int)] = []
    private let network: PathNetwork, spots: [P2], fromStart: Reach
    private var gone: [(note: Pickup, at: Double)] = [], random: SeededRandom, spawned = 0, checked = -10.0
    private var last: P2?
    public var level: Int { Stage.level(score) }

    public init(network: PathNetwork, seed: UInt64, start: P2) {
        self.network = network; self.start = start; random = SeededRandom(seed ^ 0xA11CE)
        let home = network.reach(from: start); fromStart = home
        var taken: [P2] = [], spots: [P2] = []
        for w in network.playable {
            var r = SeededRandom(seed ^ UInt64(bitPattern: Int64(w.id)))
            // Фразы по 3-6 нот через 11 м, между фразами пауза. У старта пауз нет, чтобы первый звук открылся сразу.
            var s = min(4 + r.unit() * 14, w.length / 2)
            while s < w.length - 2 {
                let n = 3 + Int(r.unit() * 4)
                for k in 0..<n where s < w.length - 2 {
                    let p = Self.point(w.points, at: s)
                    if simd_distance(p, start) > 14, !taken.contains(where: { simd_distance($0, p) < 8 }) {
                        let big = k == n - 1 && r.unit() < 0.16
                        let id = pickups.count
                        pickups[id] = Pickup(id: id, kind: big ? .record : .note, position: p); taken.append(p)
                    }
                    s += 11
                }
                if (home.distance(to: Self.point(w.points, at: s)) ?? .infinity) > 150 { s += 12 + r.unit() * 25 }
            }
            for s in stride(from: 5, to: w.length, by: 20) { spots.append(Self.point(w.points, at: s)) }
        }
        self.spots = spots
    }
    static func point(_ pts: [P2], at s: Double) -> P2 {
        var left = s
        for (a, b) in zip(pts, pts.dropFirst()) { let d = simd_distance(a, b); if left <= d, d > 0 { return a + (b - a) * (left / d) }; left -= d }
        return pts.last ?? .zero
    }

    /// Возвращает собранное за этот шаг.
    public mutating func move(to p: P2, dt: Double) -> [Pickup] {
        elapsed += dt
        if let l = last {
            let d = simd_distance(p, l)
            // Телепорт больше 12 м/с: это поправка координат, а не бег.
            if d < 12 * max(dt, 0.03) { distance += d; if d / max(dt, 0.001) > 0.6 { moving += dt } }
        }
        last = p
        if trail.last.map({ simd_distance($0.p, p) > 3 }) ?? true { trail.append((p, level)) }
        while let g = gone.first, elapsed - g.at > Self.regrow { pickups[g.note.id] = g.note; gone.removeFirst() }
        if elapsed - checked > 2 { checked = elapsed; updateRares(at: p) }

        let close = { (q: P2) in simd_distance_squared(q, p) < Self.reach * Self.reach }
        var got = pickups.values.filter { close($0.position) }.sorted { $0.id < $1.id }
        for g in got { pickups[g.id] = nil; gone.append((g, elapsed)); score += g.value; if g.kind == .note { notes += 1 } else { records += 1 } }
        for r in rares where r.expires > elapsed && close(r.position) { got.append(r.pickup); sounds.append(r.sound) }
        rares.removeAll { r in r.expires <= elapsed || got.contains { $0.id == r.id } }
        return got
    }
    /// Редкие ноты, до которых бегун успевает.
    public var visibleRares: [Rare] { rares.filter(\.inReach) }
    /// Всё, что видно вокруг точки, вместе с редкими нотами.
    public func near(_ p: P2, radius: Double) -> [Pickup] {
        (Array(pickups.values) + visibleRares.map(\.pickup)).filter { simd_distance_squared($0.position, p) < radius * radius }
    }

    private mutating func updateRares(at p: P2) {
        let due = spawned < Self.rareTimes.count && elapsed >= Self.rareTimes[spawned]
        guard due || !rares.isEmpty else { return }
        let field = network.reach(from: p)
        for i in rares.indices {
            let d = field.distance(to: rares[i].position) ?? .infinity
            rares[i].distance = d
            // Запас в 40 м, чтобы нота на границе не мигала.
            rares[i].inReach = d <= Self.rareReach - (rares[i].inReach ? 0 : 40) && d <= (rares[i].expires - elapsed) * beginnerPace
        }
        guard due else { return }
        let back = elapsed >= Self.turnBack
        var found: [(p: P2, d: Double, home: Double)] = spots.compactMap { q in
            guard let d = field.distance(to: q), d >= (back ? 150 : 250), d <= Self.rareReach - 60, !rares.contains(where: { simd_distance($0.position, q) < 150 }) else { return nil }
            return (q, d, fromStart.distance(to: q) ?? .infinity)
        }
        // Некуда положить: попробуем снова, когда бегун сдвинется.
        guard !found.isEmpty else { return }
        if back { found.sort { $0.home < $1.home }; found = Array(found.prefix(max(1, found.count / 5))) }
        let f = found[Int(random.unit() * Double(found.count))], sound = RareSound.allCases[spawned % RareSound.allCases.count]
        rares.append(Rare(pickup: Pickup(id: 1_000_000 + spawned, kind: .rare(sound), position: f.p), sound: sound, born: elapsed, expires: elapsed + 480 + random.unit() * 240, distance: f.d))
        spawned += 1
    }
}
