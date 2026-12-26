import Foundation
import simd

/// Инструмент в воротах. Темп бега после ворот пишет его партию.
public enum Instrument: Int, CaseIterable, Sendable {
    case pulse = 1, clicks, bass, claps, chords, kick, arp, rave, lead, full
    public var name: String {
        switch self {
        case .pulse, .kick: "Бочка"; case .clicks: "Тарелки"; case .claps: "Хлопки"; case .bass, .rave: "Бас"
        case .chords: "Аккорды"; case .arp: "Арпеджио"; case .lead: "Мелодия"; case .full: "Полный газ"
        }
    }
    /// Что ворота предлагают: по одному инструменту на каждое место в составе трека.
    public static let band: [Instrument] = [.kick, .clicks, .claps, .bass, .chords, .arp, .lead]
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
    /// `instrument` и `genre` - из первых ворот на этой дороге. Инструмента нет, если ворот на ней не нашлось.
    public struct Exit: Sendable { public let at: P2, direction: Double; public internal(set) var genre: Genre, instrument: Instrument?, gate: Int?; let way: Int, forward: Bool }
    public let id: Int, position: P2
    public internal(set) var exits: [Exit]
    /// Кусок маршрута, с которого к развилке подбегают. `nil` вне маршрута.
    var from: Int? = nil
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
    /// Маршрут для сравнения. С ним ворота стоят только на нём, остальные улицы пустые.
    public private(set) var loop: Loop?
    /// Повороты маршрута для указателей.
    public private(set) var turns: [Turn] = []
    /// Вся дорога одного жанра: в режиме «Движение» она музыку не меняет. Места ворот и инструменты те же.
    public var only: Genre? { didSet { if only != oldValue { repaint() } } }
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
    public private(set) var genre = Genre.garageRock
    public private(set) var score = 0
    public private(set) var distance = 0.0, moving = 0.0, elapsed = 0.0
    public private(set) var trail: [(p: P2, level: Int)] = []
    public var level: Int { Stage.level(score) }

    private var network: PathNetwork, fromStart: Reach, playable: [Way] = []
    private let seed: UInt64
    private var cells: [SIMD2<Int>: Set<Int>] = [:], loose: [Int: Double] = [:], looseCount = 0
    private var gone: [(gate: Gate, at: Double)] = [], random: SeededRandom, spawned = 0, checked = -10.0
    private var stageGenres: [Genre] = [], split: (street: Int?, first: Int)?
    private var last: P2?

    public init(network: PathNetwork, seed: UInt64, start: P2, test: Bool = false, loop: Loop? = nil) {
        self.network = network; self.loop = loop; self.seed = seed; self.start = start; self.test = test; random = SeededRandom(seed ^ 0xA11CE)
        fromStart = network.reach(from: start); layOut(keeping: []); scatterRares()
        if let l = loop?.legs.first { genre = l.genre } else if let w = nearestWay(start) { genre = paint(w, start) }
        stageGenres = [genre]
    }

    /// Дорожки догрузились или бегун ушёл в новый район. Счёт, голоса и след остаются.
    public mutating func adopt(_ n: PathNetwork, loop l: Loop? = nil) {
        if let l { loop = l; rares = []; spawned = 0 }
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
        if let loop { for g in loop.gates(only: only).plain { put(g) }; lanes = loop.legs.map { Lane(points: $0.points, genre: only ?? $0.genre) }; forks = loop.forks(only: only); turns = loop.turns; return }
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
        handOut(keeping: Set(seen.map(\.id)))
    }
    /// Тихая улица упирается в крупную: на самом перекрёстке ворот нет.
    private func calm(_ p: P2, _ w: Way) -> Bool { w.kind == .path || network.nearest(p, in: network.majors, within: 12) == nil }
    private mutating func stand(_ w: Way, _ p: P2) {
        // Номер зависит от места, а не от порядка: при догрузке карты те же ворота остаются теми же.
        put(Gate(id: w.id * 4096 + Int(abs(p.x * 3 + p.y * 7)) % 4096, kind: .plain, position: p, direction: heading(w, p), width: Self.width(w), genre: paint(w, p), instrument: Instrument.band[0]))
    }
    /// Перекрашивает маршрут на ходу. Пройденные ворота остаются пройденными.
    private mutating func repaint() {
        guard let loop else { return }
        let shift = only == nil ? -500_000 : 500_000, all = loop.gates(only: only), taken = Set(gone.map { $0.gate.id % 500_000 })
        gates = [:]; cells = [:]; for g in all.plain where !taken.contains(g.id % 500_000) { put(g) }
        gone = gone.compactMap { x in all.plain.first { $0.id == x.gate.id + shift || $0.id == x.gate.id }.map { ($0, x.at) } }
        rares = all.rare.filter { r in rares.contains { $0.sound == r.sound } }
        lanes = loop.legs.map { Lane(points: $0.points, genre: only ?? $0.genre) }; forks = loop.forks(only: only)
        if let only { genre = only } else if let last { genre = loop.legs[loop.nearest(last).leg].genre }
    }
    /// Ближайший поворот маршрута впереди по ходу бега.
    public func turn(ahead p: P2, look: Double, within reach: Double = 60) -> Turn? {
        turns.filter { t in let v = t.position - p, d = simd_length(v); return d < reach && cos(t.incoming - look) > 0.5 && (d < 6 || simd_dot(v, P2(cos(look), sin(look))) > 0.7 * d) }.min { simd_distance($0.position, p) < simd_distance($1.position, p) }
    }
    /// Бегун ушёл с маршрута: путь по дорогам до ближайшей его точки. `nil`, пока он на маршруте.
    public func wayBack(from p: P2) -> [P2]? {
        guard let near = loop?.nearest(p), near.distance > 35 else { return nil }
        let way = network.reach(from: p), line = way.route(to: near.point); return line.isEmpty || (way.distance(to: near.point) ?? .infinity) > near.distance * 5 + 150 ? [p, near.point] : line
    }
    private func heading(_ w: Way, _ p: P2) -> Double { network.nearest(p, in: [w], within: 5)?.direction ?? 0 }
    private static func width(_ w: Way) -> Double { switch w.kind { case .path: 7; case .tertiary: 11; default: 9 } }

    public static func point(_ pts: [P2], at s: Double) -> P2 {
        var left = max(0, s)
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
                    at[n, default: []].append(.init(at: q, direction: atan2(d.y, d.x), genre: paint(w, q), instrument: nil, gate: nil, way: w.id, forward: s > walked)); place[n] = p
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

    // MARK: инструменты

    /// Раздаёт инструменты так, чтобы соседние ворота и дороги одной развилки предлагали разное. Одинаковая карта и день дают одинаковую раздачу.
    private mutating func handOut(keeping fixed: Set<Int>) {
        let ways = Dictionary(playable.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var along: [Int: [(s: Double, id: Int)]] = [:], links: [Int: Set<Int>] = [:]
        for g in gates.values where g.id > 0 { if let w = ways[g.id / 4096] { along[w.id, default: []].append((Self.along(w.points, g.position), g.id)) } }
        for k in along.keys { along[k]!.sort { ($0.s, $0.id) < ($1.s, $1.id) } }
        func join(_ a: Int, _ b: Int) { if a != b { links[a, default: []].insert(b); links[b, default: []].insert(a) } }
        for l in along.values { for (a, b) in zip(l, l.dropFirst()) { join(a.id, b.id) } }
        // Первые ворота в обе стороны от каждого узла и на каждой дороге развилки.
        var links2: [Int: [(way: Way, index: Int)]] = [:]
        for w in playable { for (i, n) in w.nodes.enumerated() { links2[n, default: []].append((w, i)) } }
        func first(_ w: Way, from s: Double, forward: Bool) -> Int? {
            var w = w, s = s, forward = forward, left = 160.0
            for _ in 0..<4 {
                let l = along[w.id] ?? []
                if let g = forward ? l.first(where: { $0.s > s }) : l.last(where: { $0.s < s }) { return abs(g.s - s) < left ? g.id : nil }
                left -= forward ? w.length - s : s; guard left > 0 else { return nil }
                // Дорога кончилась: смотрим туда, где продолжение прямее всего.
                let p = w.points, end = forward ? p.count - 1 : 0, u = simd_normalize(p[end] - p[forward ? end - 1 : 1] + P2(1e-9, 0))
                var best: (way: Way, index: Int, forward: Bool, straight: Double)?
                for l in links2[w.nodes[end]] ?? [] { for f in [true, false] {
                    let n = l.index + (f ? 1 : -1); guard l.way.points.indices.contains(n), l.way.id != w.id else { continue }
                    let k = simd_dot(simd_normalize(l.way.points[n] - l.way.points[l.index] + P2(1e-9, 0)), u); if k > (best?.straight ?? 0.3) { best = (l.way, l.index, f, k) }
                } }
                guard let b = best else { return nil }
                w = b.way; forward = b.forward; s = Self.along(w.points, w.points[b.index]) + (forward ? -0.01 : 0.01)
            }
            return nil
        }
        for i in forks.indices {
            for k in forks[i].exits.indices { let e = forks[i].exits[k]; if let w = ways[e.way] { forks[i].exits[k].gate = first(w, from: Self.along(w.points, forks[i].position), forward: e.forward) } }
            let ids = forks[i].exits.compactMap(\.gate); for a in ids { for b in ids { join(a, b) } }
        }
        for w in playable { for forward in [true, false] { if let l = along[w.id], let a = forward ? l.last : l.first, let b = first(w, from: a.s, forward: forward) { join(a.id, b) } } }

        let order = gates.keys.filter { $0 > 0 }.sorted { (links[$0]?.count ?? 0, $1) > (links[$1]?.count ?? 0, $0) }
        var given: [Int: Instrument] = [:]; for id in fixed { given[id] = gates[id]?.instrument }
        for _ in 0..<3 { for id in order where !fixed.contains(id) {
            let g = gates[id]!, near = near(g.position, radius: spacing * 2.5).filter { $0.id != id && !$0.isRare }, next = links[id] ?? []
            var cost = [Double](repeating: 0, count: Instrument.band.count), r = SeededRandom(seed ^ UInt64(bitPattern: Int64(id)))
            for k in cost.indices { cost[k] = r.unit() * 0.3 }
            func add(_ x: Int, _ c: Double) { if let i = given[x], let k = Instrument.band.firstIndex(of: i) { cost[k] += c } }
            for x in next { add(x, 100); for y in links[x] ?? [] where y != id && !next.contains(y) { add(y, 1) } }
            for x in near { add(x.id, 0.5 * spacing / max(5, simd_distance(x.position, g.position))) }
            given[id] = Instrument.band[cost.indices.min { cost[$0] < cost[$1] }!]
        } }
        for (id, i) in given { gates[id]?.instrument = i }
        for i in forks.indices { for k in forks[i].exits.indices { if let g = forks[i].exits[k].gate.flatMap({ gates[$0] }) { forks[i].exits[k].instrument = g.instrument; forks[i].exits[k].genre = g.genre } } }
    }
    /// Метры от начала линии до ближайшей к `p` точки на ней.
    private static func along(_ pts: [P2], _ p: P2) -> Double {
        var best = (d: Double.infinity, s: 0.0), walked = 0.0
        for (a, b) in zip(pts, pts.dropFirst()) {
            let ab = b - a, l = simd_length(ab); guard l > 1e-9 else { continue }
            let t = min(1, max(0, simd_dot(p - a, ab) / (l * l))), d = simd_distance(p, a + ab * t); if d < best.d { best = (d, walked + l * t) }; walked += l
        }
        return best.s
    }

    /// Обычные ворота впереди по ходу и метры до них.
    public func ahead(of p: P2, look: Double, within reach: Double = 90) -> [(id: Int, metres: Double)] {
        near(p, radius: reach).filter { !$0.isRare && simd_dot($0.position - p, P2(cos(look), sin(look))) > 0.5 * simd_distance($0.position, p) }.map { ($0.id, simd_distance($0.position, p)) }
    }
    /// Ближайшая развилка впереди на дороге, по которой бегут. Соседние дороги не в счёт.
    public func fork(ahead p: P2, look: Double, within reach: Double = 70) -> Fork? {
        if let loop {
            let near = loop.nearest(p); guard near.distance < 25 else { return nil }
            // Развилку видит только тот, кто к ней подбегает: на ветках она уже позади. Дорога перед ней может изгибаться,
            // поэтому считаем метры по дороге, а не направление на развилку.
            return forks.first { f in
                if simd_distance(f.position, p) < 10 { return true }
                guard near.leg == f.from else { return false }
                let l = loop.legs[near.leg], line = l.role == .home ? l.points.reversed() : l.points, s = Self.along(line, near.point), d = Self.point(line, at: s + 6) - Self.point(line, at: s - 3)
                return l.length - s < reach && simd_dot(d, P2(cos(look), sin(look))) > 0
            }
        }
        guard let way = network.nearest(p, in: playable, course: look, within: 20)?.way else { return nil }
        return forks.filter { f in
            let v = f.position - p, d = simd_length(v)
            return d < reach && f.exits.contains { $0.way == way } && (d < 10 || simd_dot(v, P2(cos(look), sin(look))) > 0.4 * d)
        }.min { simd_distance($0.position, p) < simd_distance($1.position, p) }
    }

    // MARK: жанры

    /// Жанры, которые тестовая раскладка собирает рядом со стартом.
    static let sampler: [Genre] = [.garageRock, .hyperpop, .industrialRock]
    /// Вдали от дорожек жанр меняется сам, чтобы трек не застрял в одном.
    private var looseGenre: Genre { Genre.allCases[(Genre.allCases.firstIndex(of: stageGenres.first ?? .garageRock)! + Int(distance / (test ? 50 : 250))) % Genre.allCases.count] }
    private func nearestWay(_ p: P2) -> Way? { network.nearest(p, in: playable, within: 60).flatMap { s in playable.first { $0.id == s.way } } }
    private func isSplit(_ w: Way) -> Bool { split.map { $0.street == nil || $0.street == network.genres.street[w.id] } ?? false }
    /// Жанр в точке дорожки. В тестовой раскладке ближайшая улица может быть поделена на отрезки по 45 м.
    private func paint(_ w: Way, _ p: P2) -> Genre {
        if isSplit(w), let split, let d = fromStart.distance(to: p), d < 400 { return Self.sampler[(split.first + Int(d / 45)) % Self.sampler.count] }
        return network.genres.byWay[w.id] ?? .garageRock
    }
    /// Делим ближайшую улицу, только если в двух минутах от старта нет трёх жанров из `sampler`. Она коротка - делим и соседние.
    private mutating func chooseSplit() {
        split = nil
        guard test, let home = nearestWay(start) else { return }
        let ways = Dictionary(playable.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), close = network.spots.filter { s in ways[s.way] != nil && (fromStart.distance(to: s) ?? .infinity) < Self.testReach }
        func enough() -> Bool { var m: [Genre: Int] = [:]; for s in close { m[paint(ways[s.way]!, s.p), default: 0] += 20 }; return Self.sampler.allSatisfy { m[$0, default: 0] >= 80 } }
        let first = Self.sampler.firstIndex(of: network.genres.byWay[home.id] ?? .garageRock) ?? 0
        if !enough() { split = (network.genres.street[home.id], first) }
        if !enough() { split = (nil, first) }
    }
    private func lanes(of w: Way) -> [Lane] {
        guard isSplit(w) else { return [Lane(points: w.points, genre: network.genres.byWay[w.id] ?? .garageRock)] }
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
        while let g = gone.first, elapsed - g.at > regrow { put(g.gate); gone.removeFirst() }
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
            take(g.id)
            score = test ? score + max(1, Stage.next(score)?.left ?? 1) : score + 1
            while stageGenres.count <= level { stageGenres.append(g.genre) }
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
        guard loop == nil else { return }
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
        looseCount += 1; put(Gate(id: -looseCount, kind: .plain, position: q, direction: atan2(dir.y, dir.x), width: 10, genre: looseGenre, instrument: Instrument.band[(looseCount * 3 + Int(seed % 7)) % Instrument.band.count])); loose[-looseCount] = elapsed
    }

    // MARK: редкие ворота

    private mutating func addRare(at p: P2, distance: Double) {
        guard let w = nearestWay(p) else { return }
        let sound = RareSound.allCases[spawned % RareSound.allCases.count]
        // Обычные ворота вплотную к редким мешали бы их разглядеть.
        for g in near(p, radius: test ? 8 : 18) where !g.isRare { take(g.id) }
        let gate = Gate(id: Int.max / 2 + spawned, kind: .rare(sound), position: p, direction: heading(w, p), width: Self.width(w), genre: paint(w, p), instrument: .full)
        rares.append(Rare(gate: gate, sound: sound, born: elapsed, expires: elapsed + 480 + random.unit() * 240, distance: distance))
        spawned += 1
    }
    /// Тестовая раскладка: до трёх редких ворот примерно в 50, 95 и 140 м от старта.
    private mutating func scatterRares() {
        if let loop { if spawned == 0 { rares = loop.gates(only: only).rare; spawned = rares.count; if fromStart.distance(to: loop.start) != nil { place(from: fromStart) } }; return }
        guard test, spawned == 0 else { return }
        let calm = Set(playable.map(\.id))
        var free = network.spots.compactMap { s in fromStart.distance(to: s).flatMap { calm.contains(s.way) && (35...Self.testReach).contains($0) ? (p: s.p, d: $0) : nil } }
        for want in [50.0, 95, 140] {
            guard let best = free.min(by: { abs($0.d - want) < abs($1.d - want) }) else { return }
            addRare(at: best.p, distance: best.d); free.removeAll { simd_distance($0.p, best.p) < 35 }
        }
    }
    /// Метры до редких ворот и успеет ли к ним бегун.
    private mutating func place(from field: Reach) {
        for i in rares.indices {
            let d = field.distance(to: rares[i].position) ?? .infinity
            rares[i].distance = d
            // Запас в 40 м, чтобы ворота на границе не мигали.
            rares[i].inReach = d <= Self.rareReach - (rares[i].inReach ? 0 : 40) && d <= (rares[i].expires - elapsed) * beginnerPace
        }
    }
    private mutating func updateRares(at p: P2) {
        let due = !test && loop == nil && spawned < Self.rareTimes.count && elapsed >= Self.rareTimes[spawned]
        guard due || !rares.isEmpty else { return }
        rares.removeAll { $0.expires <= elapsed }
        let field = network.reach(from: p); place(from: field)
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
