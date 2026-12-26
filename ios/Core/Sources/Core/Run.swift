import Foundation
import simd

/// Арка поперёк дороги на границе двух зон. Бегун меняет музыку, когда пробегает сквозь неё.
public struct Gate: Identifiable, Sendable {
    /// С двух сторон у арки разные номера: туда и обратно она ведёт в разные зоны.
    public let id: Int, position: P2
    /// Куда бегут сквозь неё, в радианах: из зоны бегуна в соседнюю.
    public let direction: Double
    /// Ширина прохода в метрах: вся дорога с запасом.
    public let width: Double
    /// Жанр за аркой. У сюрприза он настоящий и нужен музыке, показывать его нельзя.
    public let genre: Genre
    public let surprise: Bool
    /// Номер зоны за аркой.
    public let leadsTo: Int
    /// Арка внутри зоны: жанр тот же, вступает соло.
    public var solo = false
    /// Арка в переулке. Издали на карте это точка, а не кольцо.
    public var side = false
    /// Насколько дальняя полоса или тротуар отстоят вбок от середины арки.
    var reach = 0.0
    /// Стоит на дороге. В свободном режиме арка стоит просто впереди.
    var onRoad: Bool { id >= 0 }
}

/// Арка, к которой бегун бежит.
public struct Ahead: Sendable {
    public let gate: Gate
    /// Метры по дороге.
    public let distance: Double
    /// Бежит именно к ней. Стоит, свернул или бежит обратно - нет.
    public let closing: Bool
}

/// Развилка: куда ведут ответвления, какая там арка и сколько до неё. Выходов без арки в списке нет.
public struct Fork: Identifiable, Sendable {
    public struct Exit: Sendable {
        public let at: P2, direction: Double, genre: Genre, distance: Double
        /// Там арка-сюрприз: жанр не показываем.
        public let surprise: Bool
        let way: Int
    }
    public let id: Int, position: P2, exits: [Exit]
}

/// Темп новичка: 8 минут на километр.
public let beginnerPace = 1000.0 / 480

/// Одна пробежка по постоянному миру: зона, где бегун, арки на её границе, туман, проходы, путь.
///
/// Мир намечен заранее и не меняется. Прошёл арку - попал в соседнюю зону, играет её жанр, и туман открывает её соседей.
/// Вдали от дорог мира нет: одна арка встаёт впереди по ходу.
public struct Run: Sendable {
    /// Запас вбок на ошибку GPS, метры с каждой стороны арки.
    static let slack = 12.0
    /// Дальше этого от дорог включается свободный режим.
    static let offPath = 25.0
    /// Пройденная арка молчит, пока бегун не отошёл на столько метров.
    static let rest = 40.0
    /// Сколько метров вокруг открывает туман.
    static let view = 600.0
    /// На сколько метров вперёд по дороге показывает стрелка.
    static let lead = 25.0
    /// С этого номера идут арки-соло.
    static let solo = 1_000_000
    /// Секунды в чужой зоне, после которых жанр меняется без арки.
    static let quiet = 5.0
    /// Метры поперёк зоны. Новый размер действует со следующего старта.
    public static let spacings = 100.0...500, usualSpacing = 330.0

    public let start: P2, spacing: Double
    /// Зона, где бегун. `nil`, пока дорог рядом нет.
    public private(set) var zone: Int?
    /// Арки на границе зоны бегуна, а без дорог одна впереди.
    public private(set) var gates: [Int: Gate] = [:]
    public var rim: [Gate] { gates.values.sorted { $0.id < $1.id } }
    /// Остальные открытые стыки зон.
    public private(set) var joints: [P2] = []
    /// Дороги по зонам вместе с закрытыми туманом.
    public private(set) var lanes: [Lane] = []
    /// Последнее открытие тумана: номер и откуда он отступает.
    public private(set) var opened: (version: Int, from: P2)?
    /// Растёт, когда меняются `lanes`, `rim` или `joints`.
    public private(set) var layout = 0
    /// Арка, к которой бегун бежит.
    public private(set) var ahead: Ahead?
    /// Ближайшая впереди арка, за которой другая зона: к ней музыка нарастает. `ahead` бывает и аркой-соло.
    public private(set) var drop: Ahead?
    /// Точка на пути к `ahead` в 25 м от бегуна: туда показывает стрелка. Ближе к арке - сама арка.
    public private(set) var toward: P2?
    /// Метры по дорогам от бегуна до каждой арки. Арки, до которой не дойти, здесь нет.
    public private(set) var far: [Int: Double] = [:]
    /// Метры после прошлой арки или от старта.
    public private(set) var sinceArch = 0.0
    /// Все пройденные арки со сменой жанра по порядку. Арки-соло отдельно.
    public private(set) var passed: [(gate: Gate, at: Double)] = [], solos: [(gate: Gate, at: Double)] = []
    /// Голограммы, которые сейчас стоят в мире, вместе с открытыми.
    public var holograms: [Hologram] { finds.places.map(\.now) }
    /// Ближайшая неоткрытая впереди, не дальше 45 м по дороге.
    public private(set) var hologram: HologramAhead?
    /// Сколько голограмм открыто за пробежку. (`opened` - это туман.)
    public var hologramsOpened: Int { revealed.count }
    private var revealed = Set<Int>(), finds: Holograms, paths: [Int: Field] = [:]
    static let sight = 45.0
    /// Жанр, который звучит.
    public var genre: Genre
    public private(set) var distance = 0.0, moving = 0.0, elapsed = 0.0
    public private(set) var trail: [P2] = []

    private(set) var network: PathNetwork, world = World()
    private let genres: GenreSet, seed: UInt64
    private var crossways: [Joint], fields: [Int: Field] = [:]
    /// Открытые зоны и зоны, где бегун уже был: сюрприз там раскрыт.
    private var open: Set<Int> = [], seen: Set<Int> = []
    /// Пройденная арка, от которой бегун ещё не отошёл, и чужая зона, где он оказался мимо арки.
    private var resting: (arch: Int, at: P2)?, strayed: (zone: Int, since: Double)?
    private var last: P2?, course: Double?, facing: Double?, stepped = -100.0, checked = (at: P2.zero, off: 0.0), loose = 0

    /// На карте только жанры набора, дорога под ногами - первого из них.
    public init(network: PathNetwork, seed: UInt64, start: P2, genres: GenreSet, spacing: Double = Run.usualSpacing) {
        self.network = network; self.start = start; self.spacing = min(Self.spacings.upperBound, max(Self.spacings.lowerBound, spacing)); self.genres = genres; self.seed = seed; genre = genres.first; finds = Holograms(seed: seed)
        crossways = Joint.all(network); settle(start)
    }
    /// Дороги догрузились или бегун ушёл в новый район. Всё намеченное остаётся, зоны только добавляются.
    public mutating func adopt(_ n: PathNetwork) {
        network = n; crossways = Joint.all(n); settle(last ?? start)
    }

    // MARK: зоны

    private mutating func settle(_ p: P2) {
        world.grow(network, from: p, size: spacing, genres: genres, first: genre, seed: seed)
        if zone == nil, let f = network.foot(p, within: 60), let z = world.zone(f, network) { seen.insert(z); zone = z }
        if let z = zone { open.formUnion(around(p, z)) }
        finds.grow(network, arches: world.arches.map(\.position) + world.solos.map(\.position), start: start); paths = [:]
        gather(); look(p)
    }
    /// Бегун в другой зоне: через арку или мимо.
    private mutating func enter(_ z: Int, at p: P2) {
        zone = z; seen.insert(z); genre = world.zones[z].genre; strayed = nil
        let new = around(p, z).subtracting(open); if !new.isEmpty { open.formUnion(new); opened = ((opened?.version ?? 0) + 1, p) }
        gather()
    }
    /// Туман отступает на 600 м: зоны, у которых ближе есть хоть одна дорога, и все соседи.
    private func around(_ p: P2, _ z: Int) -> Set<Int> {
        var out = Set([z] + world.neighbours(z)); let r = Self.view
        for x in world.pieces where !out.contains(x.zone) { for (a, b) in zip(x.points, x.points.dropFirst()) {
            if min(a.x, b.x) - r > p.x || max(a.x, b.x) + r < p.x || min(a.y, b.y) - r > p.y || max(a.y, b.y) + r < p.y { continue }
            let ab = b - a, q = a + ab * min(1, max(0, simd_dot(p - a, ab) / max(1e-9, simd_length_squared(ab)))); if simd_distance(p, q) < r { out.insert(x.zone); break }
        } }
        return out
    }
    private func hidden(_ z: Int) -> Bool { world.zones[z].surprise && !seen.contains(z) }
    /// Собирает то, что видно: дороги, арки вокруг зоны бегуна и дальние стыки.
    private mutating func gather() {
        layout += 1; lanes = world.pieces.map { Lane(points: $0.points, genre: open.contains($0.zone) && !hidden($0.zone) ? world.zones[$0.zone].genre : nil, zone: $0.zone, open: open.contains($0.zone)) } + world.scraps.map { Lane(points: $0, genre: nil, zone: -1, open: false) }
        gates = gates.filter { !$0.value.onRoad }; fields = [:]; guard let zone else { joints = []; return }
        let rim = world.border[zone].map { world.arches[$0] }
        joints = world.arches.filter { a in a.a != zone && a.b != zone && (open.contains(a.a) || open.contains(a.b)) }.map(\.position)
        let feet = rim.map { a in a.spans.compactMap { network.foot(on: $0.span, $0.t) } }
        for (i, a) in rim.enumerated() {
            let to = a.beyond(zone), g = Gate(id: a.id * 2 + (a.a == zone ? 0 : 1), position: a.position, direction: a.a == zone ? a.direction : angleDiff(a.direction + .pi, 0), width: a.width, genre: world.zones[to].genre, surprise: hidden(to), leadsTo: to, side: a.side, reach: a.reach)
            // Расстояния только внутри зоны: сквозь чужие арки дороги нет.
            gates[g.id] = g; if !feet[i].isEmpty { fields[g.id] = Field(network, from: feet[i], reach: spacing * 4, walls: feet.enumerated().filter { $0.offset != i }.flatMap(\.element)) }
        }
        for (i, x) in world.solos.enumerated() where x.zone == zone {
            let g = Gate(id: Self.solo + i * 2, position: x.position, direction: x.direction, width: x.width, genre: world.zones[zone].genre, surprise: false, leadsTo: zone, solo: true)
            gates[g.id] = g; if let f = network.foot(on: x.span, x.t) { fields[g.id] = Field(network, from: [f], reach: spacing * 4, walls: feet.flatMap { $0 }) }
        }
    }

    // MARK: голограммы

    public func isOpen(_ hologram: Int) -> Bool { revealed.contains(hologram) }
    /// Бегун навёл камеру. `false`, если такой нет или она уже открыта.
    @discardableResult public mutating func open(_ id: Int) -> Bool {
        guard holograms.contains(where: { $0.id == id }), revealed.insert(id).inserted else { return false }
        finds.open(id, at: distance); if hologram?.hologram.id == id { hologram = nil }; return true
    }
    /// Голограмма впереди. За спиной и на соседней улице не в счёт: метры считаются по дороге в ту сторону, куда бежит бегун.
    private mutating func spot(_ p: P2, _ foot: Foot?, _ course: Double?) {
        var best: HologramAhead?; defer { hologram = best }; guard let foot, let course else { return }
        let ab = network.nodes[foot.b] - network.nodes[foot.a], along = cos(angleDiff(atan2(ab.y, ab.x), course)); guard abs(along) > 0.3 else { return }
        for (k, x) in finds.places.enumerated() where simd_distance(x.road, p) < Self.sight && !revealed.contains(x.now.id) {
            if paths[k] == nil { paths[k] = network.foot(x.road, within: 3).map { Field(network, from: [$0], reach: Self.sight * 2) } }
            guard let w = paths[k]?.ways(from: foot) else { continue }; let d = along > 0 ? w.b : w.a; guard d <= Self.sight, d < best?.distance ?? .infinity else { continue }
            let v = x.now.position - p, left = cos(course) * v.y - sin(course) * v.x
            best = HologramAhead(hologram: x.now, distance: d, side: abs(left) < 2 ? .ahead : left > 0 ? .left : .right)
        }
    }

    // MARK: развилки

    /// Все арки, до которых добегают, если уйти с развилки на дорогу через её следующую точку и не возвращаться. Ближние первыми.
    func arches(leaving n: P2, via m: P2) -> [(gate: Gate, distance: Double)] {
        guard let a = network.node[n], let b = network.node[m] else { return [] }; return arches(a, b, simd_distance(n, m))
    }
    private func arches(_ n: Int, _ m: Int, _ length: Double) -> [(gate: Gate, distance: Double)] {
        fields.compactMap { id, f in gates[id]!.solo ? nil : f.distance(leaving: n, to: m, length).map { (gates[id]!, $0) } }.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }
    }
    private func fork(_ j: Joint) -> Fork? {
        // За аркой чужая зона: её выходы ведут уже к другим аркам.
        guard zone != nil, world.zone(node: network.nodes[j.node]) == zone else { return nil }
        let e = j.exits.compactMap { x in arches(j.node, x.via, x.length).first.map { Fork.Exit(at: x.at, direction: x.direction, genre: $0.gate.genre, distance: $0.distance, surprise: $0.gate.surprise, way: x.way) } }
        return e.count > 1 ? Fork(id: j.id, position: j.position, exits: e) : nil
    }
    /// Все развилки в зоне бегуна, с которых видно хотя бы две арки.
    public var forks: [Fork] { crossways.compactMap(fork) }
    /// Ближайшая развилка впереди на дороге, по которой бегут. Соседние дороги не в счёт.
    public func fork(ahead p: P2, look: Double, within reach: Double = 70) -> Fork? {
        // За аркой другая зона, её выходы покажем, когда бегун туда попадёт.
        let reach = drop.map { $0.closing ? min(reach, $0.distance) : reach } ?? reach
        guard let mine = network.nearest(p, in: network.playable, course: look, within: 20) else { return nil }
        // По тротуару вдоль улицы: её развилки тоже мои.
        let side = Set(crossways.filter { simd_distance($0.position, p) < reach + 10 }.flatMap { $0.exits.map(\.way) }), ways = Set([mine.way] + network.playable.filter { side.contains($0.id) }.compactMap { network.nearest(p, in: [$0], within: mine.distance + 12) }.filter { abs(cos(angleDiff($0.direction, mine.direction))) > 0.9 }.map(\.way))
        return crossways.filter { f in
            let v = f.position - p, d = simd_length(v)
            return d < reach && f.exits.contains { ways.contains($0.way) } && (d < 10 || simd_dot(v, P2(cos(look), sin(look))) > 0.4 * d)
        }.min { simd_distance($0.position, p) < simd_distance($1.position, p) }.flatMap(fork)
    }

    public static func point(_ pts: [P2], at s: Double) -> P2 {
        var left = max(0, s)
        for (a, b) in zip(pts, pts.dropFirst()) { let d = simd_distance(a, b); if left <= d, d > 0 { return a + (b - a) * (left / d) }; left -= d }
        return pts.last ?? .zero
    }

    // MARK: бег

    /// Возвращает арку, пройденную за этот шаг. `facing` - куда смотрит камера или компас: по нему выбираем арку впереди, пока бегун стоит или только тронулся.
    public mutating func move(to p: P2, dt: Double, facing look: Double? = nil) -> [Gate] {
        elapsed += dt; facing = look
        let from = last ?? p, jump = simd_distance(p, from)
        // Телепорт больше 12 м/с: это поправка координат, а не бег.
        if last != nil, jump < 12 * max(dt, 0.03) { distance += jump; sinceArch += jump; if jump / max(dt, 0.001) > 0.6 { moving += dt } }
        last = p
        if trail.last.map({ simd_distance($0, p) > 3 }) ?? true { if !trail.isEmpty { stepped = elapsed }; trail.append(p); course = heading ?? course }
        if let r = resting, simd_distance(r.at, p) > Self.rest { resting = nil }
        if jump > 0, jump < 25, let g = crossed(from, p) {
            passed.append((g, elapsed)); sinceArch = 0; ahead = nil; drop = nil; resting = (g.id >> 1, g.position)
            if g.solo { passed.removeLast(); solos.append((g, elapsed)); self.look(p); return [g] }
            if g.onRoad { enter(g.leadsTo, at: g.position) } else { genre = g.genre; gates[g.id] = nil; layout += 1 }
            self.look(p); return [g]
        }
        if simd_distance(p, checked.at) > 3 { check(p); finds.renew(p, at: distance) }
        stray(p); self.look(p); return []
    }
    private func crossed(_ from: P2, _ p: P2) -> Gate? {
        // Куда бегун бежит последние метры: мелкое дрожание GPS через линию арки проходом не считается.
        let run = p - trail[max(0, trail.count - 3)], way = simd_length(run) > 1 ? simd_normalize(run) : simd_normalize(p - from)
        return gates.values.filter { g in
            let u = P2(cos(g.direction), sin(g.direction)), a = simd_dot(from - g.position, u), b = simd_dot(p - g.position, u)
            guard g.id >> 1 != resting?.arch, a * b <= 0, a != b, g.solo ? abs(simd_dot(way, u)) > 0.4 : simd_dot(way, u) > 0.4 else { return false }
            let c = from + (p - from) * (a / (a - b)) - g.position
            let side = abs(c.x * u.y - c.y * u.x); guard side < g.width / 2 + g.reach + Self.slack * (g.onRoad ? 1 : 2) else { return false }
            // Арка на соседней дороге рядом: по своей бегун остаётся в той же зоне.
            guard g.onRoad, !g.solo, let f = network.foot(p + way * 6, course: atan2(way.y, way.x), within: Self.offPath), let z = world.zone(f, network) else { return true }
            return z != zone
        }.min { simd_distance($0.position, p) < simd_distance($1.position, p) }
    }
    /// Срезал дворами или прыгнул GPS: через несколько секунд в чужой зоне жанр меняется тихо, без арки.
    private mutating func stray(_ p: P2) {
        guard resting.map({ simd_distance($0.at, p) > Self.offPath }) ?? true, let f = network.foot(p, course: course, within: Self.offPath), let z = world.zone(f, network) else { return }
        guard z != zone else { strayed = nil; return }
        guard strayed?.zone == z else { strayed = (z, elapsed); if zone == nil { enter(z, at: p) }; return }
        if elapsed - strayed!.since >= Self.quiet { enter(z, at: p) }
    }
    /// Все арки ближе `radius` метров.
    public func near(_ p: P2, radius: Double) -> [Gate] { gates.values.filter { simd_distance_squared($0.position, p) < radius * radius } }

    /// Арка, к которой бегун бежит: ближайшая по дороге, если не разворачиваться. Та, что за спиной, годится, только если впереди нет ни одной.
    private mutating func look(_ p: P2) {
        let going = elapsed - stepped < 4 && course != nil, course = going ? course : facing ?? course; var best: (cost: Double, x: Ahead, toward: P2)?, change: (cost: Double, x: Ahead)?; far = [:]
        func offer(_ x: Ahead, _ behind: Bool, _ toward: @autoclosure () -> P2) {
            far[x.gate.id] = x.distance; guard x.gate.id >> 1 != resting?.arch else { return }
            let c = x.distance + (behind ? 1e5 : 0) - (x.gate.id == ahead?.gate.id ? 15 : 0); if !x.gate.solo, c < change?.cost ?? .infinity { change = (c, x) }
            if (c, x.gate.id) < (best?.cost ?? .infinity, best?.x.gate.id ?? 0) { best = (c, x, toward()) }
        }
        let foot = network.foot(p, course: course, within: 60); spot(p, foot.flatMap { $0.off < Self.offPath ? $0 : nil }, course)
        if let foot {
            let ab = network.nodes[foot.b] - network.nodes[foot.a], along = course.map { cos(angleDiff(atan2(ab.y, ab.x), $0)) } ?? 0, off = foot.off > Self.offPath ? foot.off : 0
            for (id, f) in fields {
                // Метры, если бежать к `b` и если к `a`.
                let w = f.ways(from: foot); guard min(w.a, w.b).isFinite else { continue }
                let on = along > 0.3 ? w.b : along < -0.3 ? w.a : min(w.a, w.b), behind = !on.isFinite || abs(along) > 0.3 && on > min(w.a, w.b) + 2 * spacing
                offer(Ahead(gate: gates[id]!, distance: (behind ? min(w.a, w.b) : on) + off, closing: going && off == 0 && !behind && abs(along) > 0.3), behind,
                      simd_distance(p, gates[id]!.position) < Self.lead ? gates[id]!.position : f.point(from: foot, toA: behind || abs(along) <= 0.3 ? w.a < w.b : along < 0, lead: Self.lead, network))
            }
        }
        for g in gates.values where !g.onRoad {
            let v = g.position - p, d = simd_length(v), toward = course.map { cos(angleDiff(atan2(v.y, v.x), $0)) } ?? 0
            offer(Ahead(gate: g, distance: d, closing: going && toward > 0.5), toward < 0, g.position)
        }
        ahead = best?.x; drop = change?.x; toward = best?.toward
    }
    /// Раз в три метра: не убежал ли бегун от дорог.
    private mutating func check(_ p: P2) {
        let off = network.foot(p, within: Self.offPath) == nil; checked = (p, off ? checked.off + simd_distance(p, checked.at) : 0)
        let l = gates.values.first { !$0.onRoad }
        if off, checked.off > 40 || fields.isEmpty {
            // Арка свободного режима стоит впереди и переезжает, только когда бегун от неё свернул.
            if let l { let v = l.position - p; if simd_length(v) < 25 { return }; if let c = course, cos(angleDiff(atan2(v.y, v.x), c)) > 0.7 { return } }
            // Шаг уже пробежал, а арку всё не поймал, например в доме с плохим GPS: ставим почти под ноги.
            let goal = passed.isEmpty ? spacing / 2 : spacing; free(p, sinceArch < goal ? max(60, goal - sinceArch) : 30)
        } else if let l, !off { gates[l.id] = nil; layout += 1 }
    }
    /// Свободный режим: одна арка впереди по ходу бега.
    private mutating func free(_ p: P2, _ far: Double) {
        guard let c = course, elapsed - stepped < 4 else { return }
        var q = p + P2(cos(c), sin(c)) * far
        // Крупная дорога рядом: отодвигаем арку на ту сторону, где бегун.
        if let road = network.nearest(q, in: network.majors, within: 14) {
            var side = P2(-sin(road.direction), cos(road.direction)); if simd_dot(p - road.point, side) < 0 { side = -side }
            q = road.point + side * 14
        }
        for g in gates.values where !g.onRoad { gates[g.id] = nil }
        loose += 1; let others = genres.list.filter { $0 != genre }, g = others.isEmpty ? genre : others[passed.count % others.count]
        gates[-2 * loose] = Gate(id: -2 * loose, position: q, direction: c, width: 10, genre: g, surprise: false, leadsTo: -1); layout += 1
    }
}
