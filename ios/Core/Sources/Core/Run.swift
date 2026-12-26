import Foundation
import simd

/// Что лежит в воротах. Номер совпадает со ступенью трека, которую этот инструмент открывает.
public enum Instrument: Int, CaseIterable, Sendable {
    case pulse = 1, clicks, bass, claps, chords, kick, arp, rave, lead, full
    public var name: String { Stage.all[rawValue].name }
}

/// Ворота поперёк дороги. Бегун собирает то, что внутри, когда пробегает сквозь них.
public struct Gate: Identifiable, Sendable {
    public enum Kind: Sendable, Equatable { case plain, rare(RareSound) }
    public let id: Int, kind: Kind, position: P2
    /// Направление дороги в радианах, ворота стоят поперёк.
    public let direction: Double
    /// Ширина прохода в метрах: вся дорога с запасом.
    public let width: Double
    /// Жанр дорожки, на которой стоят ворота.
    public let genre: Genre
    public internal(set) var instrument: Instrument
    public var isRare: Bool { kind != .plain }
}

/// Голос, который редкие ворота добавляют в трек до конца пробежки.
public enum RareSound: Int, CaseIterable, Sendable { case bells, strings, horn
    public var name: String { switch self { case .bells: "Колокола"; case .strings: "Струны"; case .horn: "Рог" } }
}

/// Редкие ворота стоят в одном месте и исчезают по таймеру.
public struct Rare: Identifiable, Sendable {
    public let gate: Gate, sound: RareSound, born: Double, expires: Double
    /// Метры по дорожкам от бегуна.
    public internal(set) var distance: Double
    /// Новичок успеет добежать. Недосягаемые на карте не показываем.
    public internal(set) var inReach = true
    public var id: Int { gate.id }
    public var position: P2 { gate.position }
}

/// Развилка: куда ведут ответвления и какой там жанр.
public struct Fork: Identifiable, Sendable {
    public struct Exit: Sendable { public let at: P2, direction: Double, genre: Genre }
    public let id: Int, position: P2, exits: [Exit]
}

/// Темп новичка: 8 минут на километр.
public let beginnerPace = 1000.0 / 480

/// Ступени трека. Каждая добавляет звук и остаётся до конца пробежки. `need` - сколько ворот пройти.
/// Пороги рассчитаны на новичка: «Пульс» в первую минуту, «Полный газ» около 20-й.
public struct Stage: Sendable {
    public let name: String, need: Int
    public static let all: [Stage] = [
        .init(name: "Воздух", need: 0), .init(name: "Пульс", need: 1), .init(name: "Щелчки", need: 4),
        .init(name: "Бас", need: 7), .init(name: "Хлопки", need: 11), .init(name: "Аккорды", need: 16),
        .init(name: "Прямая бочка", need: 21), .init(name: "Арпеджио", need: 27), .init(name: "Рейв-бас", need: 33),
        .init(name: "Мелодия", need: 40), .init(name: "Полный газ", need: 47),
    ]
    /// После «Полного газа» трек поднимается ещё три раза. Третий подъём - финал.
    public static let lift = 5, lifts = 3
    public static func level(_ score: Int) -> Int { all.lastIndex { score >= $0.need } ?? 0 }
    public static func lift(_ score: Int) -> Int { min(lifts, max(0, score - all.last!.need) / lift) }
    /// Имя того, что звучит сейчас.
    public static func title(_ score: Int) -> String {
        switch lift(score) { case 0: all[level(score)].name; case 1: "Выше"; case 2: "Ещё выше"; default: "Финал" }
    }
    /// Что откроется следующим и сколько ворот осталось.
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

/// Одна пробежка: ворота на дорожках, проходы, счёт.
public struct Run: Sendable {
    /// Запас вбок на ошибку GPS, метры с каждой стороны ворот.
    static let slack = 7.0
    /// Дальше этого по дорожкам редкие ворота не показываем: около 5 минут бега новичка.
    public static let rareReach = 600.0
    /// Когда появляются редкие ворота, секунды от старта.
    static let rareTimes = [60.0, 600, 1020]
    /// С этой минуты редкие ворота ведут обратно к старту.
    static let turnBack = 600.0
    /// Пройденные ворота возвращаются через это время, чтобы второй круг у озера не был пустым.
    var regrow: Double { test ? 20 : 90 }
    /// Дальше этого от дорожек включается свободный режим: ворота появляются впереди по ходу бега.
    static let offPath = 25.0
    /// Тестовая раскладка: редкие ворота в двух минутах ходьбы от старта.
    static let testReach = 150.0

    public let start: P2, test: Bool
    /// Метры между воротами. В тестовой раскладке чаще, и каждые открывают новую ступень.
    var spacing: Double { test ? 14 : 44 }
    public private(set) var gates: [Int: Gate] = [:]
    public private(set) var forks: [Fork] = []
    public private(set) var rares: [Rare] = []
    /// Голоса пройденных редких ворот.
    public private(set) var sounds: [RareSound] = []
    /// Все пройденные ворота по порядку: что взял, в каком жанре и когда.
    public private(set) var passed: [(gate: Gate, at: Double)] = []
    /// Дорожки с воротами, раскрашенные по жанрам.
    public private(set) var lanes: [Lane] = []
    /// Жанр каждой ступени: тот, на чьей дорожке она открылась. Индекс - уровень ступени.
    /// Ещё не открытые ступени получают жанр дорожки, на которой бегун сейчас.
    public var genres: [Genre] { Stage.all.indices.map { $0 < stageGenres.count ? stageGenres[$0] : genre } }
    /// Жанр последних пройденных ворот, а до первых - дорожки у старта.
    public private(set) var genre = Genre.lofi
    public private(set) var score = 0
    public private(set) var distance = 0.0, moving = 0.0, elapsed = 0.0
    public private(set) var trail: [(p: P2, level: Int)] = []
    public var level: Int { Stage.level(score) }
    /// Что лежит в следующих обычных воротах.
    public var nextInstrument: Instrument { Instrument(rawValue: min(level + 1, Instrument.full.rawValue))! }

    private var network: PathNetwork, fromStart: Reach, playable: [Way] = []
    private let seed: UInt64
    private var cells: [SIMD2<Int>: Set<Int>] = [:], loose: [Int: Double] = [:], looseCount = 0
    private var gone: [(gate: Gate, at: Double)] = [], random: SeededRandom, spawned = 0, checked = -10.0
    private var stageGenres: [Genre] = [], split: (street: Int?, first: Int)?
    private var last: P2?

    public init(network: PathNetwork, seed: UInt64, start: P2, test: Bool = false) {
        self.network = network; self.seed = seed; self.start = start; self.test = test; random = SeededRandom(seed ^ 0xA11CE)
        fromStart = network.reach(from: start); layOut(keeping: []); scatterRares()
        if let w = nearestWay(start) { genre = paint(w, start) }
        stageGenres = [genre]
    }

    /// Дорожки догрузились или бегун ушёл в новый район. Счёт, голоса и след остаются.
    public mutating func adopt(_ n: PathNetwork) {
        // Ворота, которые бегун уже видит, не двигаем.
        let seen = last.map { near($0, radius: 150).filter { g in !g.isRare && loose[g.id] == nil } } ?? []
        network = n; fromStart = n.reach(from: start); gates = [:]; cells = [:]; loose = [:]; layOut(keeping: seen)
        // Только что пройденные не должны вырасти заново под ногами.
        for g in gone { for x in near(g.gate.position, radius: 20) where gates[x.id] != nil { take(x.id) } }
        scatterRares()
    }

    // MARK: раскладка

    private mutating func layOut(keeping seen: [Gate]) {
        playable = network.playable(near: start)
        chooseSplit(); lanes = playable.flatMap(lanes(of:)); forks = findForks()
        let gap = spacing, first = test ? 12.0 : 22, corners = forks.map(\.position)
        for g in seen where nearestWay(g.position) != nil { put(g) }
        // Мешают только ворота на том же ходу: соседняя параллельная улица получает свои.
        func free(_ p: P2, _ w: Way, _ gap: Double) -> Bool {
            let a = heading(w, p), u = P2(cos(a), sin(a))
            return !near(p, radius: gap).contains { g in let v = g.position - p; return !g.isRare && (abs(v.x * u.y - v.y * u.x) < 10 || simd_length(v) < (test ? 10 : 15)) }
        }
        let ways = Dictionary(playable.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // Первые ворота в 20-30 м от старта в каждую сторону.
        if network.nearest(start, in: playable, within: 60) != nil {
            for s in network.spots { if let w = ways[s.way], let d = fromStart.distance(to: s), d >= first, d <= first + 20, simd_distance(s.p, start) > first * 0.7, free(s.p, w, gap * 0.6), calm(s.p, w) { stand(w, s.p) } }
        }
        for w in playable where w.length > 8 {
            var r = SeededRandom(seed ^ UInt64(bitPattern: Int64(w.id))), s = min(4 + r.unit() * 10, w.length / 2)
            while s < w.length - 3 {
                let p = Self.point(w.points, at: s)
                if simd_distance(p, start) > first * 0.7, calm(p, w), free(p, w, gap * 0.95), !corners.contains(where: { simd_distance_squared($0, p) < (test ? 25 : 81) }) { stand(w, p); s += gap } else { s += 4 }
            }
        }
    }
    /// Тихая улица упирается в крупную: на самом перекрёстке ворот нет.
    private func calm(_ p: P2, _ w: Way) -> Bool { w.kind == .path || network.nearest(p, in: network.majors, within: 12) == nil }
    private mutating func stand(_ w: Way, _ p: P2) {
        // Номер зависит от места, а не от порядка: при догрузке карты те же ворота остаются теми же.
        put(Gate(id: w.id * 4096 + Int(abs(p.x * 3 + p.y * 7)) % 4096, kind: .plain, position: p, direction: heading(w, p), width: Self.width(w), genre: paint(w, p), instrument: nextInstrument))
    }
    private func heading(_ w: Way, _ p: P2) -> Double { network.nearest(p, in: [w], within: 5)?.direction ?? 0 }
    private static func width(_ w: Way) -> Double { switch w.kind { case .path: 7; case .tertiary: 11; default: 9 } }

    static func point(_ pts: [P2], at s: Double) -> P2 {
        var left = s
        for (a, b) in zip(pts, pts.dropFirst()) { let d = simd_distance(a, b); if left <= d, d > 0 { return a + (b - a) * (left / d) }; left -= d }
        return pts.last ?? .zero
    }
    private static func cell(_ p: P2) -> SIMD2<Int> { SIMD2(Int((p.x / 25).rounded(.down)), Int((p.y / 25).rounded(.down))) }
    private mutating func put(_ g: Gate) { gates[g.id] = g; cells[Self.cell(g.position), default: []].insert(g.id) }
    private mutating func take(_ id: Int) { if let g = gates.removeValue(forKey: id) { cells[Self.cell(g.position)]?.remove(id) }; loose[id] = nil }

    /// Развилки: места, где сходятся три и больше заметных направления.
    private func findForks() -> [Fork] {
        var at: [Int: [Fork.Exit]] = [:], place: [Int: P2] = [:]
        for w in playable where w.length > 12 {
            var walked = 0.0
            for k in w.points.indices {
                if k > 0 { walked += simd_distance(w.points[k - 1], w.points[k]) }
                let n = w.nodes[k], p = w.points[k]
                for s in [walked + 9, walked - 9] where s > 0 && s < w.length {
                    let q = Self.point(w.points, at: s), d = q - p
                    at[n, default: []].append(.init(at: q, direction: atan2(d.y, d.x), genre: paint(w, q))); place[n] = p
                }
            }
        }
        var out: [Fork] = []
        for n in at.keys.sorted() {
            guard let p = place[n], at[n]!.count > 2, !out.contains(where: { simd_distance($0.position, p) < 16 }) else { continue }
            var exits: [Fork.Exit] = []
            for e in at[n]! where !exits.contains(where: { abs(angleDiff($0.direction, e.direction)) < 0.6 }) { exits.append(e) }
            if exits.count > 2 { out.append(Fork(id: n, position: p, exits: exits)) }
        }
        return out
    }

    // MARK: жанры

    /// Вдали от дорожек жанр меняется сам, чтобы трек не застрял в одном.
    private var looseGenre: Genre { Genre.allCases[(Genre.allCases.firstIndex(of: stageGenres.first ?? .lofi)! + Int(distance / (test ? 50 : 250))) % Genre.allCases.count] }
    private func nearestWay(_ p: P2) -> Way? { network.nearest(p, in: playable, within: 60).flatMap { s in playable.first { $0.id == s.way } } }
    private func isSplit(_ w: Way) -> Bool { split.map { $0.street == nil || $0.street == network.genres.street[w.id] } ?? false }
    /// Жанр в точке дорожки. В тестовой раскладке ближайшая улица может быть поделена на отрезки по 45 м.
    private func paint(_ w: Way, _ p: P2) -> Genre {
        if isSplit(w), let split, let d = fromStart.distance(to: p), d < 400 { return Genre.allCases[(split.first + Int(d / 45)) % Genre.allCases.count] }
        return network.genres.byWay[w.id] ?? .lofi
    }
    /// Делим ближайшую улицу, только если в двух минутах от старта нет всех трёх жанров. Она коротка - делим и соседние.
    private mutating func chooseSplit() {
        split = nil
        guard test, let home = nearestWay(start) else { return }
        let ways = Dictionary(playable.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), close = network.spots.filter { s in ways[s.way] != nil && (fromStart.distance(to: s) ?? .infinity) < Self.testReach }
        func enough() -> Bool { var m: [Genre: Int] = [:]; for s in close { m[paint(ways[s.way]!, s.p), default: 0] += 20 }; return Genre.allCases.allSatisfy { m[$0, default: 0] >= 80 } }
        let first = Genre.allCases.firstIndex(of: network.genres.byWay[home.id] ?? .lofi)!
        if !enough() { split = (network.genres.street[home.id], first) }
        if !enough() { split = (nil, first) }
    }
    private func lanes(of w: Way) -> [Lane] {
        guard isSplit(w) else { return [Lane(points: w.points, genre: network.genres.byWay[w.id] ?? .lofi)] }
        var out: [Lane] = [], line = [w.points[0]], now = paint(w, w.points[0])
        for s in stride(from: 5.0, to: w.length + 5, by: 5) {
            let p = Self.point(w.points, at: min(s, w.length)), g = paint(w, p); line.append(p)
            if g != now { out.append(Lane(points: line, genre: now)); line = [p]; now = g }
        }
        return line.count > 1 ? out + [Lane(points: line, genre: now)] : out
    }

    // MARK: бег

    /// Возвращает ворота, пройденные за этот шаг.
    public mutating func move(to p: P2, dt: Double) -> [Gate] {
        elapsed += dt
        let from = last ?? p, jump = simd_distance(p, from)
        // Телепорт больше 12 м/с: это поправка координат, а не бег.
        if last != nil, jump < 12 * max(dt, 0.03) { distance += jump; if jump / max(dt, 0.001) > 0.6 { moving += dt } }
        last = p
        if trail.last.map({ simd_distance($0.p, p) > 3 }) ?? true { trail.append((p, level)) }
        while let g = gone.first, elapsed - g.at > regrow { var x = g.gate; x.instrument = nextInstrument; put(x); gone.removeFirst() }
        if elapsed - checked > 2 { checked = elapsed; updateRares(at: p) }
        roam(at: p)
        guard jump > 0, jump < 25 else { return [] }

        // Куда бегун бежит последние метры: мелкое дрожание GPS через линию ворот проходом не считается.
        let run = p - trail[max(0, trail.count - 3)].p, way = simd_length(run) > 1 ? simd_normalize(run) : simd_normalize(p - from)
        let got = near(p, radius: 30 + jump).filter { g in
            let u = P2(cos(g.direction), sin(g.direction)), a = simd_dot(from - g.position, u), b = simd_dot(p - g.position, u)
            guard a * b <= 0, a != b, abs(simd_dot(way, u)) > 0.4 else { return false }
            let c = from + (p - from) * (a / (a - b)) - g.position
            return abs(c.x * u.y - c.y * u.x) < g.width / 2 + Self.slack * (loose[g.id] == nil ? 1 : 2)
        }.sorted { $0.id < $1.id }
        for g in got {
            passed.append((g, elapsed)); genre = g.genre
            if case .rare(let s) = g.kind { sounds.append(s); rares.removeAll { $0.id == g.id }; if !test { continue } }
            if loose[g.id] == nil, !g.isRare { gone.append((g, elapsed)) }
            take(g.id); let was = level
            score = test ? score + max(1, Stage.next(score)?.left ?? 1) : score + 1
            while stageGenres.count <= level { stageGenres.append(g.genre) }
            if level != was { let next = nextInstrument; for id in gates.keys { gates[id]!.instrument = next } }
        }
        return got
    }
    /// Редкие ворота, до которых бегун успевает.
    public var visibleRares: [Rare] { rares.filter(\.inReach) }
    /// Все видимые ворота вокруг точки, вместе с редкими.
    public func near(_ p: P2, radius: Double) -> [Gate] {
        let a = Self.cell(p - P2(radius, radius)), b = Self.cell(p + P2(radius, radius)), inside = { (q: P2) in simd_distance_squared(q, p) < radius * radius }
        var out = visibleRares.map(\.gate).filter { inside($0.position) }
        for x in a.x...b.x { for y in a.y...b.y { for id in cells[SIMD2(x, y)] ?? [] { if let g = gates[id], inside(g.position) { out.append(g) } } } }
        return out
    }

    /// Свободный режим. Вдали от дорожек держим впереди двое ворот, они поворачивают вместе с бегуном.
    private mutating func roam(at p: P2) {
        for (id, born) in loose where elapsed - born > 90 { take(id) }
        guard trail.count > 2, network.nearest(p, in: playable, within: Self.offPath) == nil else { return }
        let d = p - trail[max(0, trail.count - 5)].p
        guard simd_length(d) > 5 else { return }
        let dir = simd_normalize(d)
        let ahead = near(p, radius: spacing * 2.2).filter { let v = $0.position - p; return simd_dot(v, dir) > 0.8 * simd_length(v) }.map { simd_distance($0.position, p) }.max() ?? (test ? -2 : -25)
        guard ahead < spacing else { return }
        var q = p + dir * (ahead + spacing * 1.15)
        // Крупная дорога рядом: отодвигаем ворота на ту сторону, где бегун.
        if let road = network.nearest(q, in: network.majors, within: 14) {
            var side = P2(-sin(road.direction), cos(road.direction)); if simd_dot(p - road.point, side) < 0 { side = -side }
            q = road.point + side * 14
        }
        guard near(q, radius: 10).isEmpty else { return }
        looseCount += 1; put(Gate(id: -looseCount, kind: .plain, position: q, direction: atan2(dir.y, dir.x), width: 10, genre: looseGenre, instrument: nextInstrument)); loose[-looseCount] = elapsed
    }

    // MARK: редкие ворота

    private mutating func addRare(at p: P2, distance: Double) {
        guard let w = nearestWay(p) else { return }
        let sound = RareSound.allCases[spawned % RareSound.allCases.count]
        // Обычные ворота вплотную к редким мешали бы их разглядеть.
        for g in near(p, radius: test ? 8 : 18) where !g.isRare { take(g.id) }
        let gate = Gate(id: Int.max / 2 + spawned, kind: .rare(sound), position: p, direction: heading(w, p), width: Self.width(w), genre: paint(w, p), instrument: nextInstrument)
        rares.append(Rare(gate: gate, sound: sound, born: elapsed, expires: elapsed + 480 + random.unit() * 240, distance: distance))
        spawned += 1
    }
    /// Тестовая раскладка: до трёх редких ворот примерно в 50, 95 и 140 м от старта.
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
        rares.removeAll { $0.expires <= elapsed }
        let field = network.reach(from: p)
        for i in rares.indices {
            let d = field.distance(to: rares[i].position) ?? .infinity
            rares[i].distance = d
            // Запас в 40 м, чтобы ворота на границе не мигали.
            rares[i].inReach = d <= Self.rareReach - (rares[i].inReach ? 0 : 40) && d <= (rares[i].expires - elapsed) * beginnerPace
        }
        guard due else { return }
        let back = elapsed >= Self.turnBack, calm = Set(playable.map(\.id))
        var found: [(p: P2, d: Double, home: Double)] = network.spots.compactMap { s in
            guard calm.contains(s.way), let d = field.distance(to: s), d >= (back ? 150 : 250), d <= Self.rareReach - 60, !rares.contains(where: { simd_distance($0.position, s.p) < 150 }) else { return nil }
            return (s.p, d, fromStart.distance(to: s) ?? .infinity)
        }
        // Некуда поставить: попробуем снова, когда бегун сдвинется.
        guard !found.isEmpty else { return }
        if back { found.sort { $0.home < $1.home }; found = Array(found.prefix(max(1, found.count / 5))) }
        let f = found[Int(random.unit() * Double(found.count))]
        addRare(at: f.p, distance: f.d)
    }
}
