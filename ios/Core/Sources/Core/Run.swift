import Foundation
import simd

/// Арка поперёк дороги. Бегун меняет музыку, когда пробегает сквозь неё.
public struct Gate: Identifiable, Sendable {
    /// Номер зависит от места и жанра: сменился жанр - это другая арка.
    public let id: Int, position: P2
    /// Направление дороги в радианах, арка стоит поперёк.
    public let direction: Double
    /// Ширина прохода в метрах: вся дорога с запасом.
    public let width: Double
    /// Жанр за аркой. У сюрприза он настоящий и нужен музыке, показывать его нельзя.
    public let genre: Genre
    public var surprise = false
    /// Номер зоны за аркой.
    public var leadsTo = 0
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
        /// За выходом арка-сюрприз: жанр не показываем.
        public var surprise = false
        /// За выходом почти на одном расстоянии арки разных жанров: какая встретится, решит следующий поворот. Жанр не обещаем.
        public let mixed: Bool
        let way: Int
    }
    public let id: Int, position: P2, exits: [Exit]
}

/// Темп новичка: 8 минут на километр.
public let beginnerPace = 1000.0 / 480

/// Одна пробежка: арки на горизонте, проходы, путь.
///
/// Арка встаёт на каждой дороге там, где до неё ровно шаг по кратчайшему пути, поэтому куда бы бегун ни свернул,
/// одна его ждёт. Прошёл любую - остальные исчезают, и новый горизонт считается от этого места.
/// Кто кружит внутри горизонта, получает новый, поближе.
public struct Run: Sendable {
    /// Запас вбок на ошибку GPS, метры с каждой стороны арки. Арка одна на сотни метров, пропустить её обиднее, чем засчитать лишнюю.
    static let slack = 12.0
    /// Дальше этого от дорог включается свободный режим: арка стоит впереди по ходу бега.
    static let offPath = 25.0
    /// Арки, разница до которых меньше этой, для бегуна одинаково далеко.
    static let close = 30.0
    /// Метры между арками, можно менять на ходу. Первая от старта вдвое ближе.
    public static let spacings = 60.0...500, usualSpacing = 300.0

    public let start: P2
    public private(set) var spacing: Double
    /// Арки на границе зоны, где бегун.
    public var rim: [Gate] { gates.values.sorted { $0.id < $1.id } }
    /// Остальные открытые стыки зон.
    public private(set) var joints: [P2] = []
    /// Последнее открытие тумана: номер и откуда он отступает.
    public private(set) var opened: (version: Int, from: P2)?
    /// Все арки, которые сейчас стоят.
    public private(set) var gates: [Int: Gate] = [:]
    /// Арка, к которой бегун бежит сейчас. Не меняется, пока он к ней бежит.
    public private(set) var ahead: Ahead?
    /// Метры по дорогам от бегуна до каждой арки. Арки, до которой не дойти, здесь нет.
    public private(set) var far: [Int: Double] = [:]
    /// Метры после прошлой арки или от старта.
    public private(set) var sinceArch = 0.0
    /// Все пройденные арки по порядку.
    public private(set) var passed: [(gate: Gate, at: Double)] = []
    /// Дороги, раскрашенные по ближайшей арке.
    public private(set) var lanes: [Lane] = []
    /// Растёт, когда арки или цвета дорог сменились.
    public private(set) var layout = 0
    /// Жанр, который звучит: выбранный или последней пройденной арки.
    public var genre: Genre
    public private(set) var distance = 0.0, moving = 0.0, elapsed = 0.0
    public private(set) var trail: [P2] = []

    private(set) var network: PathNetwork
    private var genres: GenreSet, crossways: [Joint]
    /// Через сколько метров после прошлой арки ждём следующую.
    private var goal: Double
    /// Откуда и на сколько метров отложен горизонт.
    private var center: (p: P2, reach: Double)
    /// Расстояния по дорогам до каждой арки.
    private var fields: [Int: Field] = [:]
    private var last: P2?, course: Double?, stepped = 0.0, checked = (at: P2.zero, off: 0.0), relaid = -1000.0

    /// На карте только жанры набора, музыка начинается с первого из них.
    public init(network: PathNetwork, seed: UInt64, start: P2, genres: GenreSet, spacing: Double = Run.usualSpacing) {
        self.network = network; self.start = start; self.spacing = spacing; self.genres = genres; genre = genres.first
        crossways = Joint.all(network); goal = spacing / 2; center = (start, spacing / 2)
        // Каждый день цвета на тех же улицах другие.
        shuffle = Int(seed % 5); lay(from: start, reach: goal); look(start)
    }
    private let shuffle: Int
    /// К этому метру арка должна быть на любой дороге. С запасом до полутора шагов: на резком повороте курс узнаём не сразу.
    private var limit: Double { goal + spacing * 0.4 }
    /// Если до арки он добежит позже этого, он кружит: пора ставить новые.
    private var late: Double { goal + spacing * Self.patience }
    private static let patience = 0.35, pause = 40.0, nearest = 0.25, net = 1.0
    /// Две арки не ближе этого.
    private var gap: Double { min(40, spacing * 0.4) }

    /// Дороги догрузились или бегун ушёл в новый район. Арки, которые стоят, остаются на месте.
    public mutating func adopt(_ n: PathNetwork) {
        let p = last ?? start; network = n; crossways = Joint.all(n)
        let keep = gates.values.filter { g in g.onRoad ? n.foot(g.position, course: g.direction, within: 6) != nil : ahead?.gate.id == g.id && ahead!.closing && simd_distance(g.position, p) < 150 }
        if keep.contains(where: \.onRoad) { lay(from: center.p, reach: center.reach, keep: keep) } else { lay(from: p, reach: max(spacing / 3, goal - sinceArch), keep: keep) }
        look(p)
    }
    /// Новый шаг действует сразу.
    public mutating func space(_ metres: Double) {
        let m = min(Self.spacings.upperBound, max(Self.spacings.lowerBound, metres)); guard m != spacing else { return }
        spacing = m; goal = last == nil ? m / 2 : m; sinceArch = 0; lay(from: last ?? start, reach: goal); look(last ?? start)
    }
    /// Набор жанров сменился: арки стоят где стояли, жанр меняют только лишние. `under` теперь звучит.
    public mutating func pick(_ set: GenreSet, under: Genre? = nil) {
        let added = set.list.filter { !genres.contains($0) }; genres = set; if let under { genre = under }
        let p = last ?? start, all = gates.values.sorted { ($0.onRoad ? simd_distance($0.position, p) : 0, $0.id) < ($1.onRoad ? simd_distance($1.position, p) : 0, $1.id) }
        var kept = all.filter { set.contains($0.genre) }, free = all.filter { !set.contains($0.genre) }
        // Новому жанру нужны свои арки: берём ближние у тех, кому досталось больше равной доли.
        for g in added { for _ in 0..<max(1, all.count / set.list.count) where !free.contains(where: { $0.genre == g }) {
            let count = Dictionary(grouping: kept, by: \.genre).mapValues(\.count); guard let i = kept.firstIndex(where: { count[$0.genre]! * set.list.count > all.count && !added.contains($0.genre) }) else { break }
            free.append(kept.remove(at: i))
        } }
        let new = color(free, near: kept); fields = [:]; gates = [:]; for g in kept + new { put(g) }
        paint(); look(p)
    }
    /// Жанр, который ждёт впереди.
    public var underfoot: Genre { ahead?.gate.genre ?? genres.first }

    // MARK: горизонт

    /// Ставит арки на всех дорогах в `reach` метрах от точки. Те, что остаются, загораживают дорогу: за ними новые не нужны.
    private mutating func lay(from p: P2, reach: Double, keep: [Gate] = [], promises: [Promise] = []) {
        center = (p, reach); gates = [:]; fields = [:]; for g in keep { put(g) }
        defer { paint() }
        guard let foot = network.foot(p, within: 60) else { return }
        let clear = min(gap, reach * 0.6); var new: [Gate] = []
        // Второй и третий круг ищут дороги, на которых арка не поместилась или встала слишком близко к соседней: там она чуть дальше.
        for round in 0..<3 {
            let field = Field(network, from: [foot], reach: reach + 160, walls: (keep + new).filter(\.onRoad).flatMap(feet))
            let spots = field.ring(reach, network, slip: round == 0 ? min(60, reach * 0.4) : 120) { q, way in
                calm(q, way) && simd_distance(q, p) > clear && (round == 0 || !(keep + new).contains { simd_distance($0.position, q) < gap })
            }
            // Дорожка и улица рядом делят одну арку, и достаётся она дорожке. Дворы и тупики в последнюю очередь.
            let sorted = spots.sorted { a, b in
                if a.dead != b.dead { return b.dead }
                let x = network.kinds[a.foot.way] == .path, y = network.kinds[b.foot.way] == .path; if x != y { return x }
                return (a.at, a.foot.point.x, a.foot.point.y) < (b.at, b.foot.point.x, b.foot.point.y)
            }
            let count = new.count
            for s in sorted where !(keep + new).contains(where: { simd_distance($0.position, s.foot.point) < gap }) && !(s.dead && !new.isEmpty && reach > 60) { new.append(gate(s.foot.point, s.direction, s.foot.way, .funk)) }
            if new.count == count, round > 0 { break }
        }
        for g in honour(promises, new, keep: keep) { put(g) }
    }
    /// Обещание: на дороге впереди или за выходом развилки ждёт арка этого жанра.
    private struct Promise { let gate: Gate, goal: Foot, total: Double, from: Foot, leaving: (n: Int, m: Int, length: Double)? }
    /// Что бегун уже видит: арка впереди и жанры на указателях ближних развилок.
    private func promises(_ foot: Foot) -> [Promise] {
        var out: [Promise] = []
        func add(_ g: Gate, _ total: Double, _ leaving: (Int, Int, Double)?) { if g.onRoad, let goal = feet(g).first { out.append(Promise(gate: g, goal: goal, total: total, from: foot, leaving: leaving)) } }
        if let a = ahead { add(a.gate, a.distance, nil) }
        for (j, _) in crossways.map({ ($0, simd_distance($0.position, foot.point)) }).filter({ $0.1 < 90 }).sorted(by: { $0.1 < $1.1 }) { for x in j.exits {
            let all = arches(j.node, x.via, x.length); if let g = all.first, !Self.mixed(all) { add(g.gate, g.distance, (j.node, x.via, x.length)) }
        } }
        return out
    }
    /// Раздаёт жанры новым аркам так, чтобы обещания сбылись: новая арка на пути к обещанной берёт её жанр, а если новой на пути нет, обещанная остаётся стоять.
    private func honour(_ promises: [Promise], _ new: [Gate], keep: [Gate]) -> [Gate] {
        let far = promises.isEmpty ? [] : new.map { Field(network, from: feet($0), reach: spacing * 2.5) }
        var genre: [Int: Genre] = [:], back: [Gate] = []
        for q in promises {
            let on = new.indices.compactMap { i -> (d: Double, i: Int)? in
                let d = q.leaving.map { far[i].distance(leaving: $0.n, to: $0.m, $0.length) ?? .infinity } ?? far[i].distance(to: q.from)
                return d + far[i].distance(to: q.goal) < q.total + 12 ? (d, i) : nil
            }.min { $0 < $1 }
            if let i = on?.i { genre[i] = genre[i] ?? q.gate.genre } else if !(keep + new + back).contains(where: { simd_distance($0.position, q.gate.position) < 14 }) { back.append(q.gate) }
        }
        let sure = back + genre.sorted { $0.key < $1.key }.map { Self.dye(new[$0.key], $0.value) }
        return sure + color(new.indices.filter { genre[$0] == nil }.map { new[$0] }, near: sure + keep, at: course.flatMap { joint(last ?? start, $0, spacing * 0.7) })
    }
    private static func dye(_ g: Gate, _ q: Genre) -> Gate { Gate(id: g.id - g.id % 8 + q.rawValue, position: g.position, direction: g.direction, width: g.width, genre: q) }
    /// На переходе, лестнице, перекрёстке и у шоссе арки не место.
    private func calm(_ p: P2, _ way: Int, _ room: Double = 9) -> Bool {
        switch network.kinds[way] { case .path: break; case .street, .road, .tertiary: if network.nearest(p, in: network.majors, within: 12) != nil { return false }; default: return false }
        return !network.crossroads.contains { simd_distance_squared($0, p) < room * room }
    }
    private func gate(_ p: P2, _ direction: Double, _ way: Int, _ g: Genre) -> Gate { Gate(id: Self.number(p) + g.rawValue, position: p, direction: direction, width: network.kinds[way] == .path ? 7 : network.kinds[way] == .tertiary ? 11 : 9, genre: g) }
    private static func number(_ p: P2) -> Int { ((Int((p.x * 2).rounded()) + 1 << 20) << 21 | (Int((p.y * 2).rounded()) + 1 << 20)) * 8 }
    private func feet(_ g: Gate) -> [Foot] {
        let all = network.feet(g.position, direction: g.direction, half: g.width / 2 + 5); return all.isEmpty ? network.foot(g.position, within: 8).map { [$0] } ?? [] : all
    }
    private mutating func put(_ g: Gate) { gates[g.id] = g; if g.onRoad { fields[g.id] = Field(network, from: feet(g), reach: spacing * 2.5 + 200) } }

    /// Раздаёт жанры. За каждым выходом ближайшей развилки `j` все арки одного жанра, а у соседних выходов разного: тогда указатель не врёт, что бы ни было дальше.
    /// Остальным: чем позже расходятся дороги к двум аркам, тем важнее, чтобы жанры были разными.
    private func color(_ free: [Gate], near fixed: [Gate], at j: Joint? = nil) -> [Gate] {
        guard !free.isEmpty else { return [] }
        let all = free + fixed, paths = all.map { g in g.onRoad ? feet(g) : [] }, fields = paths.map { $0.isEmpty ? nil : Field(network, from: $0, reach: spacing * 2.5) }
        func bond(_ i: Int, _ j: Int) -> Double {
            let apart = min(1, 60 / max(1, simd_distance(all[i].position, all[j].position))); guard let f = fields[i], let q = paths[j].first else { return apart }
            let shared = max(0, 1 - f.distance(to: q) / (2 * max(60, center.reach))); return 4 * shared * shared + apart
        }
        let bonds = free.indices.map { i in all.indices.map { i == $0 ? 0 : bond(i, $0) } }
        var pick: [Genre?] = free.map { _ in nil } + fixed.map(\.genre); let list = genres.list
        func best(_ i: Int) -> Genre {
            func cost(_ k: Int) -> Double { let g = list[k]; return all.indices.reduce(0.0) { $0 + (pick[$1] == g && $1 != i ? bonds[i][$1] + 0.15 : 0) } + (g == genre ? 0.05 : 0) + 0.01 * Double((k + shuffle + passed.count) % list.count) }
            return list[list.indices.min { cost($0) < cost($1) }!]
        }
        var loose = Array(free.indices)
        if let j {
            let p = last ?? start, home = atan2(p.y - j.position.y, p.x - j.position.x)
            var tone: [Int: Genre] = [:], near: [Int: Double] = [:], exit: [Int: Int] = [:]
            for i in all.indices { guard let f = fields[i] else { continue }
                let far = j.exits.indices.compactMap { k in f.distance(leaving: j.node, to: j.exits[k].via, j.exits[k].length).map { (d: $0, k: k) } }
                if let x = far.min(by: { $0 < $1 }) { exit[i] = x.k; near[x.k] = min(near[x.k] ?? .infinity, x.d) }
            }
            // Уже обещанный жанр сильнее. Дорога, по которой прибежали, выбирает последней.
            for i in fixed.indices { if let k = exit[free.count + i], tone[k] == nil { tone[k] = fixed[i].genre } }
            func back(_ k: Int) -> Bool { abs(angleDiff(j.exits[k].direction, home)) < 0.7 }
            for k in near.keys.sorted(by: { (back($0) ? 1 : 0, near[$0]!, $0) < (back($1) ? 1 : 0, near[$1]!, $1) }) where tone[k] == nil {
                func cost(_ n: Int) -> Double { Double(tone.filter { $0.value == list[n] }.reduce(0) { $0 + (back($1.key) ? 1 : 3) }) + (list[n] == genre ? 0.5 : 0) + 0.01 * Double((n + shuffle + passed.count) % list.count) }
                tone[k] = list[list.indices.min { cost($0) < cost($1) }!]
            }
            for i in free.indices { if let k = exit[i] { pick[i] = tone[k] } }; loose = free.indices.filter { pick[$0] == nil }
        }
        for _ in 0..<4 { for i in loose { pick[i] = best(i) } }
        return free.enumerated().map { i, g in Gate(id: g.onRoad ? g.id - g.id % 8 + pick[i]!.rawValue : -(8 + pick[i]!.rawValue), position: g.position, direction: g.direction, width: g.width, genre: pick[i]!) }
    }
    /// Красит дороги: каждое место в жанр арки, до которой оттуда ближе.
    private mutating func paint() {
        layout += 1; let all = gates.values.filter(\.onRoad).sorted { $0.id < $1.id }; var roots: [Foot] = [], owner: [Genre] = []
        for g in all { for f in feet(g) { roots.append(f); owner.append(g.genre) } }
        let field = Field(network, from: roots), usual = genres.first
        func genre(_ r: Int) -> Genre { r < 0 ? usual : owner[r] }
        var on: [Int: [Int]] = [:]; for (k, f) in roots.enumerated() { on[f.way, default: []].append(k) }
        lanes = network.playable.flatMap { w -> [Lane] in
            guard let line = network.line[w.id], line.count == w.points.count else { return [] }
            var out: [Lane] = [], points = [w.points[0]], now = genre(field.root[line[0]])
            func turn(_ p: P2, _ g: Genre) { guard g != now else { return }; points.append(p); if points.count > 1 { out.append(Lane(points: points, genre: now, zone: 0, open: true)) }; points = [p]; now = g }
            for k in 1..<line.count {
                let a = line[k - 1], b = line[k], p = w.points[k - 1], q = w.points[k], l = simd_distance(p, q)
                var knots = [(t: 0.0, d: field.dist[a], r: field.root[a])]
                knots += (on[w.id] ?? []).compactMap { i in let f = roots[i]; return (f.a, f.b) == (a, b) ? (f.t, 0, i) : (f.b, f.a) == (a, b) ? (f.length - f.t, 0, i) : nil }.sorted { $0.t < $1.t }
                knots.append((l, field.dist[b], field.root[b]))
                for (x, y) in zip(knots, knots.dropFirst()) where genre(x.r) != genre(y.r) && y.r >= 0 && x.r >= 0 { let t = min(y.t, max(x.t, (x.t + y.t + y.d - x.d) / 2)); turn(p + (q - p) * (l > 0 ? t / l : 0), genre(y.r)) }
                points.append(q)
            }
            return out + [Lane(points: points, genre: now, zone: 0, open: true)]
        }
    }

    // MARK: развилки

    /// Все арки, до которых добегают, если уйти с развилки на дорогу через её следующую точку и не возвращаться. Ближние первыми.
    func arches(leaving n: P2, via m: P2) -> [(gate: Gate, distance: Double)] {
        guard let a = network.node[n], let b = network.node[m] else { return [] }; return arches(a, b, simd_distance(n, m))
    }
    private func arches(_ n: Int, _ m: Int, _ length: Double) -> [(gate: Gate, distance: Double)] {
        fields.compactMap { id, f in f.distance(leaving: n, to: m, length).map { (gates[id]!, $0) } }.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }
    }
    private static func mixed(_ all: [(gate: Gate, distance: Double)]) -> Bool { all.contains { $0.gate.genre != all[0].gate.genre && $0.distance < all[0].distance + close } }
    private func fork(_ j: Joint) -> Fork? {
        let e = j.exits.compactMap { x -> Fork.Exit? in
            let all = arches(j.node, x.via, x.length); guard let g = all.first else { return nil }
            return Fork.Exit(at: x.at, direction: x.direction, genre: g.gate.genre, distance: g.distance, mixed: Self.mixed(all), way: x.way)
        }
        return e.count > 1 ? Fork(id: j.id, position: j.position, exits: e) : nil
    }
    /// Все развилки, с которых видно хотя бы две арки.
    public var forks: [Fork] { crossways.compactMap(fork) }
    /// Ближайшая развилка впереди на дороге, по которой бегут. Соседние дороги не в счёт.
    public func fork(ahead p: P2, look: Double, within reach: Double = 70) -> Fork? {
        // За аркой горизонт сменится, обещать там нечего.
        let reach = ahead.map { $0.closing ? min(reach, $0.distance) : reach } ?? reach
        return joint(p, look, reach).flatMap(fork)
    }
    private func joint(_ p: P2, _ look: Double, _ reach: Double) -> Joint? {
        guard let way = network.nearest(p, in: network.playable, course: look, within: 20)?.way else { return nil }
        return crossways.filter { f in
            let v = f.position - p, d = simd_length(v)
            return d < reach && f.exits.contains { $0.way == way } && (d < 10 || simd_dot(v, P2(cos(look), sin(look))) > 0.4 * d)
        }.min { simd_distance($0.position, p) < simd_distance($1.position, p) }
    }

    public static func point(_ pts: [P2], at s: Double) -> P2 {
        var left = max(0, s)
        for (a, b) in zip(pts, pts.dropFirst()) { let d = simd_distance(a, b); if left <= d, d > 0 { return a + (b - a) * (left / d) }; left -= d }
        return pts.last ?? .zero
    }

    // MARK: бег

    /// Возвращает арку, пройденную за этот шаг.
    public mutating func move(to p: P2, dt: Double) -> [Gate] {
        elapsed += dt
        let from = last ?? p, jump = simd_distance(p, from)
        // Телепорт больше 12 м/с: это поправка координат, а не бег.
        if last != nil, jump < 12 * max(dt, 0.03) { distance += jump; sinceArch += jump; if jump / max(dt, 0.001) > 0.6 { moving += dt } }
        last = p
        if trail.last.map({ simd_distance($0, p) > 3 }) ?? true { trail.append(p); stepped = elapsed; course = heading ?? course }
        if jump > 0, jump < 25, let g = crossed(from, p) {
            passed.append((g, elapsed)); genre = g.genre; sinceArch = 0; goal = spacing; relaid = -1000; ahead = nil
            lay(from: p, reach: spacing); look(p); return [g]
        }
        if simd_distance(p, checked.at) > 3 { check(p) }
        look(p); return []
    }
    private func crossed(_ from: P2, _ p: P2) -> Gate? {
        // Куда бегун бежит последние метры: мелкое дрожание GPS через линию арки проходом не считается.
        let run = p - trail[max(0, trail.count - 3)], way = simd_length(run) > 1 ? simd_normalize(run) : simd_normalize(p - from)
        return gates.values.filter { g in
            let u = P2(cos(g.direction), sin(g.direction)), a = simd_dot(from - g.position, u), b = simd_dot(p - g.position, u)
            guard a * b <= 0, a != b, abs(simd_dot(way, u)) > 0.4 else { return false }
            let c = from + (p - from) * (a / (a - b)) - g.position
            return abs(c.x * u.y - c.y * u.x) < g.width / 2 + Self.slack * (g.onRoad ? 1 : 2)
        }.min { simd_distance($0.position, p) < simd_distance($1.position, p) }
    }
    /// Все арки ближе `radius` метров.
    public func near(_ p: P2, radius: Double) -> [Gate] { gates.values.filter { simd_distance_squared($0.position, p) < radius * radius } }

    /// Арка, к которой бегун бежит: ближайшая по дороге, если не разворачиваться.
    private mutating func look(_ p: P2) {
        let going = elapsed - stepped < 4 && course != nil; var best: (cost: Double, x: Ahead)?; far = [:]
        func offer(_ cost: Double, _ x: Ahead) { far[x.gate.id] = x.distance; let c = cost - (x.gate.id == ahead?.gate.id ? 15 : 0); if (c, x.gate.id) < (best?.cost ?? .infinity, best?.x.gate.id ?? 0) { best = (c, x) } }
        if let foot = network.foot(p, course: course, within: 60) {
            let ab = network.nodes[foot.b] - network.nodes[foot.a], along = course.map { cos(angleDiff(atan2(ab.y, ab.x), $0)) } ?? 0, off = foot.off > Self.offPath ? foot.off : 0
            for (id, f) in fields {
                let w = f.ways(from: foot), back = 80.0, a = w.a + (along > 0.3 ? back : 0), b = w.b + (along < -0.3 ? back : 0); guard min(w.a, w.b).isFinite else { continue }
                offer(min(a, b) + off, Ahead(gate: gates[id]!, distance: (a < b ? w.a : w.b) + off, closing: going && off == 0 && (a < b ? along < -0.3 : along > 0.3)))
            }
        }
        for g in gates.values where !g.onRoad {
            let v = g.position - p, d = simd_length(v), toward = course.map { cos(angleDiff(atan2(v.y, v.x), $0)) } ?? 0
            offer(d + (toward > 0.5 ? 0 : 80), Ahead(gate: g, distance: d, closing: going && toward > 0.5))
        }
        ahead = best?.x
    }
    /// Бежит ли он к арке, до которой добежит вовремя.
    private var promised: Bool { ahead.map { sinceArch + $0.distance + ($0.closing ? 0 : 40) <= late } ?? false }

    /// Раз в три метра: не кружит ли бегун внутри горизонта и не убежал ли от дорог.
    private mutating func check(_ p: P2) {
        let off = network.foot(p, within: Self.offPath) == nil; checked = (p, off ? checked.off + simd_distance(p, checked.at) : 0); look(p)
        let loose = gates.values.first { !$0.onRoad }
        if off, checked.off > 40 || fields.isEmpty {
            // Арка свободного режима стоит впереди и переезжает, только когда бегун от неё свернул.
            if let l = loose { let v = l.position - p; if simd_length(v) < 25 { return }; if let c = course, cos(angleDiff(atan2(v.y, v.x), c)) > 0.7 { return } }
            // Шаг уже пробежал, а арку всё не поймал, например в доме с плохим GPS: ставим почти под ноги.
            free(p, sinceArch < goal ? max(60, goal - sinceArch) : 30); return
        }
        if let l = loose, !(ahead?.gate.id == l.id && ahead!.closing) { gates[l.id] = nil; layout += 1; look(p) }
        guard let course, let foot = network.foot(p, course: course, within: 60) else { return }
        // Дальше этого рисковать нельзя: на каждой дороге впереди должна быть арка.
        if sinceArch >= goal * Self.net { close(p, Onward(network, foot, course: course)); return }
        guard sinceArch >= goal / 3, !promised, sinceArch > relaid + min(Self.pause, spacing / 5) else { return }
        // Новый горизонт поближе. Арки, до которых ещё добежать вовремя, стоят где стояли.
        relaid = sinceArch; lay(from: p, reach: max(spacing * Self.nearest, goal - sinceArch), keep: reachable(foot, late - sinceArch), promises: promises(foot)); look(p)
    }
    private func reachable(_ foot: Foot, _ metres: Double) -> [Gate] { gates.values.filter { g in fields[g.id].map { $0.distance(to: foot) <= metres } ?? false }.sorted { $0.id < $1.id } }
    /// Закрывает арками все дороги вперёд, чтобы без арки не пробежать дольше `limit`. Если и так закрыты, ничего не меняет.
    private mutating func close(_ p: P2, _ way: Onward) {
        let left = limit - sinceArch, all = gates.values.filter(\.onRoad).flatMap(feet)
        guard way.escapes(max(12, left), walls: all), sinceArch > relaid + 9, let foot = network.foot(p, course: course, within: 60) else { return }
        relaid = sinceArch; let keep = reachable(foot, max(30, left)), stand = keep.flatMap(feet); var new: [Gate] = []
        // Чем дальше арки, тем лучше, лишь бы ни одна дорога не вышла длиннее. В узле из коротких дорожек арки встают теснее.
        search: for (gap, room) in [(gap, 9.0), (min(gap, 14), 5.0)] {
            var start = max(20, left - 10)
            while true {
                new = []; var walls = stand
                way.cast(from: start, to: max(100, left), walls: stand) { q, a, w in
                    guard calm(q, w, room), !(keep + new).contains(where: { simd_distance($0.position, q) < gap }) else { return nil }
                    let g = gate(q, a, w, .funk), f = feet(g); new.append(g); walls += f; return f
                }
                if !way.escapes(left, walls: walls) { break search }
                if start <= 20 { break }; start = max(20, start - 15)
            }
        }
        // Ни одного подходящего места: арка просто впереди.
        guard !new.isEmpty else { if keep.isEmpty, !gates.values.contains(where: { !$0.onRoad }) { free(p, max(40, left - 10)) }; return }
        let next = keep + honour(promises(foot), new, keep: keep); gates = [:]; fields = [:]; for g in next { put(g) }; paint(); look(p)
    }
    /// Свободный режим: одна арка впереди по ходу бега.
    private mutating func free(_ p: P2, _ far: Double) {
        guard let c = course, elapsed - stepped < 4 else { return }
        let dir = P2(cos(c), sin(c)); var q = p + dir * far
        // Крупная дорога рядом: отодвигаем арку на ту сторону, где бегун.
        if let road = network.nearest(q, in: network.majors, within: 14) {
            var side = P2(-sin(road.direction), cos(road.direction)); if simd_dot(p - road.point, side) < 0 { side = -side }
            q = road.point + side * 14
        }
        for g in gates.values where !g.onRoad { gates[g.id] = nil }
        loose += 1; let g = color([Gate(id: -8, position: q, direction: c, width: 10, genre: .funk)], near: Array(gates.values))[0]
        put(Gate(id: -(loose * 8 + g.genre.rawValue), position: q, direction: c, width: 10, genre: g.genre)); layout += 1; look(p)
    }
    private var loose = 0
}
