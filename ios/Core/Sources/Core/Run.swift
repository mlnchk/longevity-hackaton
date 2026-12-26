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
        .init(name: "Воздух", need: 0), .init(name: "Пульс", need: 3), .init(name: "Щелчки", need: 14),
        .init(name: "Бас", need: 29), .init(name: "Хлопки", need: 46), .init(name: "Аккорды", need: 65),
        .init(name: "Прямая бочка", need: 86), .init(name: "Арпеджио", need: 108), .init(name: "Рейв-бас", need: 132),
        .init(name: "Мелодия", need: 159), .init(name: "Полный газ", need: 188),
    ]
    /// После «Полного газа» трек поднимается ещё три раза. Третий подъём - финал.
    public static let lift = 18, lifts = 3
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
    public static let reach = 8.0
    /// Дальше этого по дорожкам редкую ноту не показываем: около 5 минут бега новичка.
    public static let rareReach = 600.0
    /// Когда появляются редкие ноты, секунды от старта.
    static let rareTimes = [60.0, 600, 1020]
    /// С этой минуты редкие ноты ведут обратно к старту.
    static let turnBack = 600.0
    /// Собранная нота возвращается через это время, чтобы второй круг у озера не был пустым.
    static let regrow = 90.0
    /// Дальше этого от дорожек включается свободный режим: ноты появляются впереди по ходу бега.
    static let offPath = 25.0

    /// Тестовая раскладка: редкие ноты в двух минутах ходьбы от старта.
    static let testReach = 150.0
    /// В тестовой раскладке нота стоит столько очков, чтобы все ступени открылись за эти две минуты.
    static let testGain = 24

    public let start: P2, test: Bool
    public private(set) var pickups: [Int: Pickup] = [:]
    public private(set) var rares: [Rare] = []
    /// Голоса собранных редких нот.
    public private(set) var sounds: [RareSound] = []
    public private(set) var score = 0, notes = 0, records = 0
    public private(set) var distance = 0.0, moving = 0.0, elapsed = 0.0
    public private(set) var trail: [(p: P2, level: Int)] = []
    private var network: PathNetwork, fromStart: Reach, playable: [Way] = []
    private let seed: UInt64
    private var cells: [SIMD2<Int>: Set<Int>] = [:], loose: [Int: Double] = [:], looseCount = 0
    private var gone: [(note: Pickup, at: Double)] = [], random: SeededRandom, spawned = 0, checked = -10.0
    private var last: P2?
    public var level: Int { Stage.level(score) }

    public init(network: PathNetwork, seed: UInt64, start: P2, test: Bool = false) {
        self.network = network; self.seed = seed; self.start = start; self.test = test; random = SeededRandom(seed ^ 0xA11CE)
        fromStart = network.reach(from: start); layOut(); scatterRares()
    }

    /// Дорожки догрузились или бегун ушёл в новый район. Счёт, голоса и след остаются.
    public mutating func adopt(_ n: PathNetwork) {
        network = n; fromStart = n.reach(from: start); pickups = [:]; cells = [:]; loose = [:]; layOut()
        // Только что собранное не должно вырасти заново под ногами.
        for g in gone { for p in near(g.note.position, radius: 9) where pickups[p.id] != nil { take(p.id) } }
        scatterRares()
    }

    private mutating func layOut() {
        playable = network.playable(near: start)
        var taken: [SIMD2<Int>: [(p: P2, way: Int)]] = [:]
        for w in playable {
            var r = SeededRandom(seed ^ UInt64(bitPattern: Int64(w.id)))
            // Фразы по 4-7 нот через 12 м с короткой паузой: пусто на тихих улицах не бывает.
            var s = min(3 + r.unit() * 9, w.length / 2), k = 0
            while s < w.length - 2, k < 1000 {
                let n = 4 + Int(r.unit() * 4)
                for i in 0..<n where s < w.length - 2 {
                    let p = Self.point(w.points, at: s), c = Self.cell(p), big = i == n - 1 && r.unit() < 0.3 && !test
                    // Параллельные дорожки и улицы не должны давать двойной ряд нот.
                    let crowded = Self.around(c).contains { taken[$0]?.contains { let d = simd_distance($0.p, p); return d < ($0.way == w.id ? 8 : 10) } ?? false }
                    // Тихая улица упирается в крупную: на самом перекрёстке ноты нет.
                    let traffic = w.kind != .path && network.nearest(p, in: network.majors, within: 10) != nil
                    if simd_distance(p, start) > 14, !crowded, !traffic { put(Pickup(id: w.id * 1000 + k, kind: big ? .record : .note, position: p)); taken[c, default: []].append((p, w.id)) }
                    k += 1; s += 12
                }
                s += 8
            }
        }
    }
    private static func cell(_ p: P2) -> SIMD2<Int> { SIMD2(Int((p.x / 25).rounded(.down)), Int((p.y / 25).rounded(.down))) }
    private static func around(_ c: SIMD2<Int>) -> [SIMD2<Int>] { (-1...1).flatMap { x in (-1...1).map { c &+ SIMD2(x, $0) } } }
    private mutating func put(_ p: Pickup) { pickups[p.id] = p; cells[Self.cell(p.position), default: []].insert(p.id) }
    private mutating func take(_ id: Int) { if let p = pickups.removeValue(forKey: id) { cells[Self.cell(p.position)]?.remove(id) }; loose[id] = nil }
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
        while let g = gone.first, elapsed - g.at > Self.regrow { put(g.note); gone.removeFirst() }
        if elapsed - checked > 2 { checked = elapsed; updateRares(at: p) }

        roam(at: p)

        let close = { (q: P2) in simd_distance_squared(q, p) < Self.reach * Self.reach }
        var got = near(p, radius: Self.reach * 1.5).filter { close($0.position) || loose[$0.id] != nil }.filter { pickups[$0.id] != nil }.sorted { $0.id < $1.id }
        for g in got { if loose[g.id] == nil { gone.append((g, elapsed)) }; take(g.id); score += g.value * (test ? Self.testGain : 1); if g.kind == .note { notes += 1 } else { records += 1 } }
        for r in rares where r.expires > elapsed && close(r.position) { got.append(r.pickup); sounds.append(r.sound) }
        rares.removeAll { r in r.expires <= elapsed || got.contains { $0.id == r.id } }
        return got
    }
    /// Редкие ноты, до которых бегун успевает.
    public var visibleRares: [Rare] { rares.filter(\.inReach) }
    /// Всё, что видно вокруг точки, вместе с редкими нотами.
    public func near(_ p: P2, radius: Double) -> [Pickup] {
        let a = Self.cell(p - P2(radius, radius)), b = Self.cell(p + P2(radius, radius)), inside = { (q: P2) in simd_distance_squared(q, p) < radius * radius }
        var out = visibleRares.map(\.pickup).filter { inside($0.position) }
        for x in a.x...b.x { for y in a.y...b.y { for id in cells[SIMD2(x, y)] ?? [] { if let k = pickups[id], inside(k.position) { out.append(k) } } } }
        return out
    }

    /// Свободный режим. Вдали от дорожек держим впереди цепочку нот, она поворачивает вместе с бегуном.
    private mutating func roam(at p: P2) {
        for (id, born) in loose where elapsed - born > 60 { take(id) }
        guard trail.count > 2, network.nearest(p, in: playable, within: Self.offPath) == nil else { return }
        let d = p - trail[max(0, trail.count - 5)].p
        guard simd_length(d) > 5 else { return }
        let dir = simd_normalize(d)
        let ahead = near(p, radius: 60).filter { let v = $0.position - p; return simd_dot(v, dir) > 0.7 * simd_length(v) }.map { simd_distance($0.position, p) }.max() ?? 5
        guard ahead < 45 else { return }
        var q = p + dir * (ahead + 15)
        // Крупная дорога рядом: отодвигаем ноту на ту сторону, где бегун.
        if let road = network.nearest(q, in: network.majors, within: 14) {
            var side = P2(-sin(road.direction), cos(road.direction)); if simd_dot(p - road.point, side) < 0 { side = -side }
            q = road.point + side * 14
        }
        guard !near(q, radius: 6).contains(where: { _ in true }) else { return }
        looseCount += 1; put(Pickup(id: -looseCount, kind: looseCount % 18 == 0 ? .record : .note, position: q)); loose[-looseCount] = elapsed
    }

    private mutating func addRare(at p: P2, distance: Double) {
        let sound = RareSound.allCases[spawned % RareSound.allCases.count]
        rares.append(Rare(pickup: Pickup(id: 1_000_000 + spawned, kind: .rare(sound), position: p), sound: sound, born: elapsed, expires: elapsed + 480 + random.unit() * 240, distance: distance))
        spawned += 1
    }
    /// Тестовая раскладка: до трёх редких нот примерно в 50, 95 и 140 м от старта.
    private mutating func scatterRares() {
        guard test, spawned == 0 else { return }
        let calm = Set(playable.map(\.id))
        var free = network.spots.compactMap { s in fromStart.distance(to: s).flatMap { calm.contains(s.way) && (35...Self.testReach).contains($0) ? (p: s.p, d: $0) : nil } }
        for want in [50.0, 95, 140] {
            guard let best = free.min(by: { abs($0.d - want) < abs($1.d - want) }) else { return }
            addRare(at: best.p, distance: best.d); free.removeAll { simd_distance($0.p, best.p) < 35 }
        }
    }

    private mutating func updateRares(at p: P2) {
        let due = !test && spawned < Self.rareTimes.count && elapsed >= Self.rareTimes[spawned]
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
        let calm = Set(playable.map(\.id))
        var found: [(p: P2, d: Double, home: Double)] = network.spots.compactMap { s in
            let q = s.p
            guard calm.contains(s.way), let d = field.distance(to: s), d >= (back ? 150 : 250), d <= Self.rareReach - 60, !rares.contains(where: { simd_distance($0.position, q) < 150 }) else { return nil }
            return (q, d, fromStart.distance(to: s) ?? .infinity)
        }
        // Некуда положить: попробуем снова, когда бегун сдвинется.
        guard !found.isEmpty else { return }
        if back { found.sort { $0.home < $1.home }; found = Array(found.prefix(max(1, found.count / 5))) }
        let f = found[Int(random.unit() * Double(found.count))]
        addRare(at: f.p, distance: f.d)
    }
}
