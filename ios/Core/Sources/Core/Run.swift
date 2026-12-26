import Foundation
import simd

/// Арка поперёк дороги. Бегун меняет музыку, когда пробегает сквозь неё.
public struct Gate: Identifiable, Sendable {
    /// Номер зависит от места и жанра: перекрасили дорогу - на ней стоят другие арки.
    public let id: Int, isRare: Bool, position: P2
    /// Направление дороги в радианах, арка стоит поперёк.
    public let direction: Double
    /// Ширина прохода в метрах: вся дорога с запасом.
    public let width: Double
    /// Жанр дороги, на которой стоит арка.
    public let genre: Genre
    /// Дорога под аркой, в свободном режиме её нет.
    let way: Int?
}

/// Редкая арка стоит в одном месте и исчезает по таймеру.
public struct Rare: Identifiable, Sendable {
    public internal(set) var gate: Gate
    public let born: Double, expires: Double
    /// Метры по дорогам от бегуна.
    public internal(set) var distance: Double
    /// Новичок успеет добежать. Недосягаемые на карте не показываем.
    public internal(set) var inReach = true
    public var id: Int { gate.id }
    /// Не меняется, когда улицу перекрасили.
    public var number: Int { gate.id / 8 }
    public var position: P2 { gate.position }
}

/// Развилка: куда ведут ответвления и какой там жанр.
public struct Fork: Identifiable, Sendable {
    public struct Exit: Sendable { public let at: P2, direction: Double; public internal(set) var genre: Genre; let way: Int }
    public let id: Int, position: P2
    public internal(set) var exits: [Exit]
}

/// Темп новичка: 8 минут на километр.
public let beginnerPace = 1000.0 / 480

/// Одна пробежка: арки на всех дорогах вокруг, проходы, жанры улиц.
public struct Run: Sendable {
    /// Запас вбок на ошибку GPS, метры с каждой стороны арки.
    static let slack = 7.0
    /// Дальше этого по дорогам редкие арки не показываем: около 5 минут бега новичка.
    public static let rareReach = 600.0
    /// Первая редкая арка через минуту, дальше каждые шесть.
    static func rareTime(_ n: Int) -> Double { 60 + Double(n) * 360 }
    /// С этой минуты редкие арки ведут обратно к старту.
    static let turnBack = 600.0
    /// Дальше этого от дорог включается свободный режим: арки появляются впереди по ходу бега.
    static let offPath = 25.0
    /// Метры между арками, можно менять на ходу.
    public static let spacings = 5.0...80, usualSpacing = 45.0

    public let start: P2
    public private(set) var spacing: Double
    public private(set) var gates: [Int: Gate] = [:]
    public private(set) var forks: [Fork] = []
    public private(set) var rares: [Rare] = []
    /// Все пройденные арки по порядку.
    public private(set) var passed: [(gate: Gate, at: Double)] = []
    /// Дороги с арками, раскрашенные по жанрам.
    public private(set) var lanes: [Lane] = []
    /// Жанр, который звучит: выбранный или последней пройденной арки.
    public var genre: Genre
    public private(set) var distance = 0.0, moving = 0.0, elapsed = 0.0
    public private(set) var trail: [P2] = []

    private(set) var network: PathNetwork
    private var fromStart: Reach, paint: Paint
    private let seed: UInt64
    private var cells: [SIMD2<Int>: Set<Int>] = [:], loose: [Int: Double] = [:], looseCount = 0, looseFrom = 0.0
    /// Дороги, на которых арки уже стоят, и место, вокруг которого их ставили.
    private var laid: Set<Int> = [], center: P2
    private var gone: [(gate: Gate, at: Double)] = [], random: SeededRandom, spawned = 0, checked = -10.0
    private var last: P2?

    /// На карте только жанры набора, улица старта получает первый из них.
    public init(network: PathNetwork, seed: UInt64, start: P2, genres: GenreSet, spacing: Double = Run.usualSpacing) {
        self.network = network; self.seed = seed; self.start = start; self.spacing = spacing; center = start; genre = genres.first
        random = SeededRandom(seed ^ 0xA11CE); paint = Paint(genres); fromStart = network.reach(from: start)
        color(); grow(around: start)
    }

    /// Дороги догрузились или бегун ушёл в новый район. Цвета улиц, пройденное и след остаются.
    public mutating func adopt(_ n: PathNetwork) {
        // Арки, которые бегун уже видит, не двигаем.
        let p = last ?? start, seen = near(p, radius: 150).filter { !$0.isRare && loose[$0.id] == nil }
        network = n; fromStart = n.reach(from: start); clear(); color()
        for g in seen where nearestWay(g.position) != nil { put(g) }
        grow(around: p)
        // Только что пройденные не должны вырасти заново под ногами.
        for g in gone { for x in near(g.gate.position, radius: min(20, spacing * 0.45)) where !x.isRare { take(x.id) } }
    }
    /// Новый шаг между арками действует сразу.
    public mutating func space(_ metres: Double) {
        let m = min(Self.spacings.upperBound, max(Self.spacings.lowerBound, metres)); guard m != spacing else { return }
        spacing = m; gone = []; clear(); grow(around: last ?? start)
    }
    /// Набор жанров сменился: лишние улицы и арки перекрашены, остальные прежние. `under` - жанр дороги под ногами, он и звучит.
    public mutating func pick(_ set: GenreSet, under: Genre? = nil) {
        paint.pick(set, under: under, here: nearestWay(last ?? start)?.id, network); looseFrom = distance; if let under { genre = under }
        lanes = network.playable.map { Lane(points: $0.points, genre: paint.genre($0.id)) }
        for i in forks.indices { for k in forks[i].exits.indices { forks[i].exits[k].genre = paint.genre(forks[i].exits[k].way) } }
        // Арка стоит где стояла, а жанр берёт у своей дороги. Без дороги меняется, если её жанр убрали или бегун выбрал новый.
        func dyed(_ g: Gate) -> Gate {
            let new = g.way.map { paint.genre($0) } ?? under ?? (set.contains(g.genre) ? g.genre : looseGenre)
            return Gate(id: g.id - g.id % 8 + (g.id < 0 ? -1 : 1) * new.rawValue, isRare: g.isRare, position: g.position, direction: g.direction, width: g.width, genre: new, way: g.way)
        }
        let all = gates.values.map { (dyed($0), loose[$0.id]) }; gates = [:]; cells = [:]; loose = [:]
        for (g, born) in all { put(g); if let born { loose[g.id] = born } }
        gone = gone.map { (dyed($0.gate), $0.at) }; for i in rares.indices { rares[i].gate = dyed(rares[i].gate) }
    }
    /// Жанр дороги под ногами.
    public var underfoot: Genre { nearestWay(last ?? start).map { paint.genre($0.id) } ?? looseGenre }

    // MARK: раскладка

    private mutating func clear() { gates = [:]; cells = [:]; loose = [:]; laid = [] }
    private mutating func color() {
        paint.lay(network, here: nearestWay(last ?? start)?.id); lanes = network.playable.map { Lane(points: $0.points, genre: paint.genre($0.id)) }; forks = findForks()
    }
    /// Арки встают на дороги вокруг бегуна, по мере бега - на следующие. Частых нужно меньше: дальше двухсот метров их не видно.
    private mutating func grow(around c: P2) {
        center = c; let reach = spacing < 15 ? 220.0 : 420
        // Дорожка и улица рядом делят одни ворота, и достаются они дорожке. Длинные дороги первыми: на них ровный шаг важнее.
        let fresh = network.stretches.indices.filter { !laid.contains($0) && network.stretches[$0].touches(c, reach) }.sorted { a, b in
            let x = network.stretches[a], y = network.stretches[b]; return x.quiet != y.quiet ? x.quiet : x.length != y.length ? x.length > y.length : a < b
        }
        for i in fresh { laid.insert(i); lay(network.stretches[i]) }
    }
    /// Между двумя перекрёстками всегда есть хотя бы одна арка, поэтому поворот в любую сторону приводит к ней.
    private mutating func lay(_ w: Stretch) {
        guard w.length > 12 else { return }
        let n = max(1, Int((w.length / spacing).rounded())), slot = w.length / Double(n), edge = min(9, spacing * 0.2, w.length * 0.35)
        for i in 0..<n {
            let middle = (Double(i) + 0.5) * slot
            // Место занято или рядом шоссе: сдвигаемся вдоль дороги, но не дальше своего отрезка.
            for shift in [0, 0.15, -0.15, 0.3, -0.3, 0.45, -0.45] {
                let s = middle + shift * slot; guard s >= edge, s <= w.length - edge else { continue }
                let (p, direction, way) = w.at(s); guard calm(p, way), free(p, direction) else { continue }
                let g = paint.genre(way); put(Gate(id: Self.number(p) + g.rawValue, isRare: false, position: p, direction: direction, width: width(way), genre: g, way: way)); break
            }
        }
    }
    private static func number(_ p: P2) -> Int { ((Int((p.x * 2).rounded()) + 1 << 20) << 21 | (Int((p.y * 2).rounded()) + 1 << 20)) * 8 }
    /// Мешают только арки на том же ходу: соседняя параллельная улица получает свои.
    private func free(_ p: P2, _ direction: Double) -> Bool {
        let u = P2(cos(direction), sin(direction)), gap = min(22, spacing * 0.5)
        return !near(p, radius: gap).contains { g in let v = g.position - p; return g.isRare || abs(v.x * u.y - v.y * u.x) < 10 || simd_length(v) < min(15, gap) }
    }
    /// Тихая улица упирается в крупную: на самом перекрёстке арки нет.
    private func calm(_ p: P2, _ way: Int) -> Bool { network.kinds[way] == .path || network.nearest(p, in: network.majors, within: 12) == nil }
    private func width(_ way: Int) -> Double { switch network.kinds[way] { case .path: 7; case .tertiary: 11; default: 9 } }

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
        for w in network.playable where w.length > 12 {
            var walked = 0.0
            for k in w.points.indices {
                if k > 0 { walked += simd_distance(w.points[k - 1], w.points[k]) }
                let n = w.nodes[k], p = w.points[k]
                for s in [walked + 9, walked - 9] where s > 0 && s < w.length {
                    let q = Self.point(w.points, at: s), d = q - p
                    at[n, default: []].append(.init(at: q, direction: atan2(d.y, d.x), genre: paint.genre(w.id), way: w.id)); place[n] = p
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
    /// Ближайшая развилка впереди на дороге, по которой бегут. Соседние дороги не в счёт.
    public func fork(ahead p: P2, look: Double, within reach: Double = 70) -> Fork? {
        guard let way = network.nearest(p, in: network.playable, course: look, within: 20)?.way else { return nil }
        return forks.filter { f in
            let v = f.position - p, d = simd_length(v)
            return d < reach && f.exits.contains { $0.way == way } && (d < 10 || simd_dot(v, P2(cos(look), sin(look))) > 0.4 * d)
        }.min { simd_distance($0.position, p) < simd_distance($1.position, p) }
    }
    private func nearestWay(_ p: P2) -> Way? { network.nearest(p, in: network.playable, within: 60).flatMap { s in network.playable.first { $0.id == s.way } } }
    /// Вдали от дорог жанр меняется сам, чтобы трек не застрял в одном.
    private var looseGenre: Genre { paint.genres[Int((distance - looseFrom) / 250) % paint.genres.count] }

    // MARK: бег

    /// Возвращает арки, пройденные за этот шаг.
    public mutating func move(to p: P2, dt: Double) -> [Gate] {
        elapsed += dt
        let from = last ?? p, jump = simd_distance(p, from)
        // Телепорт больше 12 м/с: это поправка координат, а не бег.
        if last != nil, jump < 12 * max(dt, 0.03) { distance += jump; if jump / max(dt, 0.001) > 0.6 { moving += dt } }
        last = p
        if trail.last.map({ simd_distance($0, p) > 3 }) ?? true { trail.append(p) }
        if simd_distance(p, center) > 60 { grow(around: p) }
        // Пройденные арки возвращаются, чтобы второй круг не был пустым, но не под ногами.
        let regrow = min(90, max(15, spacing * 2)), back = gone.filter { elapsed - $0.at > regrow && simd_distance($0.gate.position, p) > 8 }
        if !back.isEmpty { let ids = Set(back.map(\.gate.id)); gone.removeAll { ids.contains($0.gate.id) }; for g in back { put(g.gate) } }
        if elapsed - checked > 2 { checked = elapsed; updateRares(at: p) }
        roam(at: p)
        guard jump > 0, jump < 25 else { return [] }

        // Куда бегун бежит последние метры: мелкое дрожание GPS через линию арки проходом не считается.
        let run = p - trail[max(0, trail.count - 3)], way = simd_length(run) > 1 ? simd_normalize(run) : simd_normalize(p - from)
        let got = near(p, radius: 30 + jump).filter { g in
            let u = P2(cos(g.direction), sin(g.direction)), a = simd_dot(from - g.position, u), b = simd_dot(p - g.position, u)
            guard a * b <= 0, a != b, abs(simd_dot(way, u)) > 0.4 else { return false }
            let c = from + (p - from) * (a / (a - b)) - g.position
            return abs(c.x * u.y - c.y * u.x) < g.width / 2 + Self.slack * (loose[g.id] == nil ? 1 : 2)
        }.sorted { $0.id < $1.id }
        for g in got {
            passed.append((g, elapsed)); genre = g.genre
            if g.isRare { rares.removeAll { $0.id == g.id }; continue }
            if loose[g.id] == nil { gone.append((g, elapsed)) }
            take(g.id)
        }
        return got
    }
    /// Редкие арки, до которых бегун успевает.
    public var visibleRares: [Rare] { rares.filter(\.inReach) }
    /// Все видимые арки вокруг точки, вместе с редкими.
    public func near(_ p: P2, radius: Double) -> [Gate] {
        let a = Self.cell(p - P2(radius, radius)), b = Self.cell(p + P2(radius, radius)), inside = { (q: P2) in simd_distance_squared(q, p) < radius * radius }
        var out = visibleRares.map(\.gate).filter { inside($0.position) }
        for x in a.x...b.x { for y in a.y...b.y { for id in cells[SIMD2(x, y)] ?? [] { if let g = gates[id], inside(g.position) { out.append(g) } } } }
        return out
    }

    /// Свободный режим. Вдали от дорог держим впереди две арки, они поворачивают вместе с бегуном.
    private mutating func roam(at p: P2) {
        for (id, born) in loose where elapsed - born > 90 { take(id) }
        guard trail.count > 2, network.nearest(p, in: network.playable, within: Self.offPath) == nil else { return }
        let d = p - trail[max(0, trail.count - 5)]
        guard simd_length(d) > 5 else { return }
        let dir = simd_normalize(d)
        let ahead = near(p, radius: spacing * 2.2).filter { let v = $0.position - p; return simd_dot(v, dir) > 0.8 * simd_length(v) }.map { simd_distance($0.position, p) }.max() ?? -spacing * 0.55
        guard ahead < spacing else { return }
        var q = p + dir * (ahead + spacing * 1.15)
        // Крупная дорога рядом: отодвигаем арку на ту сторону, где бегун.
        if let road = network.nearest(q, in: network.majors, within: 14) {
            var side = P2(-sin(road.direction), cos(road.direction)); if simd_dot(p - road.point, side) < 0 { side = -side }
            q = road.point + side * 14
        }
        guard near(q, radius: min(10, spacing * 0.5)).isEmpty else { return }
        looseCount += 1; let g = looseGenre, id = -(looseCount * 8 + g.rawValue); put(Gate(id: id, isRare: false, position: q, direction: atan2(dir.y, dir.x), width: 10, genre: g, way: nil)); loose[id] = elapsed
    }

    // MARK: редкие арки

    /// Метры до редких арок и успеет ли к ним бегун.
    private mutating func place(from field: Reach, _ p: P2) {
        for i in rares.indices {
            // На карте бывают дорожки, не связанные с остальными. Арка в сорока метрах не пропадает из-за них.
            let straight = simd_distance(p, rares[i].position), d = min(field.distance(to: rares[i].position) ?? .infinity, straight < 40 ? straight : .infinity)
            rares[i].distance = d
            // Запас в 40 м, чтобы арка на границе не мигала.
            rares[i].inReach = d <= Self.rareReach - (rares[i].inReach ? 0 : 40) && d <= (rares[i].expires - elapsed) * beginnerPace
        }
    }
    private mutating func updateRares(at p: P2) {
        let due = elapsed >= Self.rareTime(spawned) && rares.count < 3
        guard due || !rares.isEmpty else { return }
        rares.removeAll { $0.expires <= elapsed }
        let field = network.reach(from: p); place(from: field, p)
        guard due else { return }
        let back = elapsed >= Self.turnBack
        var found: [(p: P2, d: Double, home: Double, way: Int)] = network.spots.compactMap { s in
            guard paint.of[s.way] != nil, let d = field.distance(to: s), d >= (back ? 150 : 250), d <= Self.rareReach - 60, !rares.contains(where: { simd_distance($0.position, s.p) < 150 }), !forks.contains(where: { simd_distance_squared($0.position, s.p) < 144 }) else { return nil }
            return (s.p, d, fromStart.distance(to: s) ?? .infinity, s.way)
        }
        // Некуда поставить: попробуем снова, когда бегун сдвинется.
        guard !found.isEmpty else { return }
        if back { found.sort { $0.home < $1.home }; found = Array(found.prefix(max(1, found.count / 5))) }
        let f = found[Int(random.unit() * Double(found.count))]
        // Обычные арки вплотную к редкой мешали бы её разглядеть.
        for g in near(f.p, radius: min(18, spacing * 0.4)) where !g.isRare { take(g.id) }
        let genre = paint.genre(f.way), gate = Gate(id: (1 << 61) + spawned * 8 + genre.rawValue, isRare: true, position: f.p, direction: network.nearest(f.p, in: network.playable.filter { $0.id == f.way }, within: 5)?.direction ?? 0, width: width(f.way), genre: genre, way: f.way)
        rares.append(Rare(gate: gate, born: elapsed, expires: elapsed + 480 + random.unit() * 240, distance: f.d)); spawned += 1
    }
}
