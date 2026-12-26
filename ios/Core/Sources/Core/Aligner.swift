import Foundation
import simd

/// Совмещает мир ARKit с картой.
///
/// ARKit точен на метрах, но не знает, где север и где он на карте. Компас врёт на 5-60 градусов, GPS - на несколько
/// метров, зато человек почти всегда идёт вдоль дорожки. Поэтому пробуем приложить пройденный след к каждой дорожке
/// рядом в обе стороны, а ещё - идти мимо дорожек, и сравниваем, как варианты сходятся с GPS, курсом и компасом.
/// Ворота показываем, когда один вариант явно лучше остальных: до этого `ready` ложно.
/// Показанному потом не верим на слово: его судят те же данные, что и новые варианты, и проигравшее меняется.
public struct Aligner: Sendable {
    /// Мир AR на карте: точка AR `pivot` лежит в `at`, поворот `angle`.
    struct Fit: Sendable { var angle: Double, at: P2; var cost = 0.0, spread = 1.0, onPath = false }
    private struct Fix {
        var ar: P2, map: P2, accuracy: Double, seen: Bool, n: Double, course: Double?, heading: Double, at: Double, time: Double
        /// Повторные точки одного источника точнее его не делают: общая ошибка от усреднения не тает.
        var weight: Double { 1 / (accuracy * accuracy) }
    }
    private struct Edge { let a: P2, dir: P2, length: Double, angle: Double, loose: Double, handicap: Double }

    // Чем меряем уверенность.
    /// Насколько (в логарифме) лучший вариант правдоподобнее следующего, который поставил бы ворота в другое место.
    static let margin = 1.2
    /// Неуверенность поворота, при которой ворота в 15 м съезжают меньше чем на 2 м.
    static let steady = 7.5 * .pi / 180
    /// Показанное хуже лучшего варианта настолько, что держаться за него нельзя.
    static let wrong = 2.0
    /// Дальше этого от компаса поворот подозрителен: на улице компас телефона врал не больше чем на 10°.
    static let odd: Double = 25 * .pi / 180

    private var trail: [P2] = [], fixes: [Fix] = [], edges: [Edge] = [], edgesAt: P2?
    private var travelled = 0.0, clock = 0.0, lastAR: P2?, solvedAt = -1.0
    /// Поворот с прошлого раза: ARKit терял место, но север мы уже знаем.
    private var known: Double?
    private var guess: P2?, goal: Fit?, sure = false
    /// Где началось сомнение в показанном и сколько раз подряд оно подтвердилось.
    private var doubt: (from: Double, count: Int)?
    /// Поворот мира AR по компасу телефона: по каждому метру пути сумма единичных векторов и их число.
    private var compass: [(at: Double, sum: P2, n: Double)] = []
    private var pivot = P2.zero

    /// То, что видно на экране. До `ready` это только догадка.
    public private(set) var angle = 0.0, shift = P2.zero
    /// Совмещению можно верить: ворота стоят на своих местах.
    public private(set) var ready = false
    /// Растёт, когда ошибка нашлась уже после показа: мир не доворачиваем, ворота собираются заново.
    public private(set) var epoch = 0
    /// Сколько уже известно, 0...1. Растёт, пока человек идёт.
    public private(set) var progress = 0.0
    /// Для журнала: неуверенность поворота в градусах и отрыв лучшего варианта.
    public private(set) var spread = 180.0, lead = 0.0
    /// Последняя точка GPS, которую услышало совмещение, и её номер. Для журнала.
    public private(set) var heard: (count: Int, map: P2, accuracy: Double, course: Double?, seen: Bool) = (0, .zero, 0, nil, false)
    /// Во сколько (в логарифме) показанное хуже лучшего варианта. Для журнала.
    public private(set) var worse = 0.0
    public init() {}

    private static func rot(_ p: P2, _ a: Double) -> P2 { P2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)) }
    public func toMap(_ ar: P2) -> P2 { Self.rot(ar, angle) + shift }
    public func toAR(_ map: P2) -> P2 { Self.rot(map - shift, -angle) }

    // MARK: входные данные

    /// Кадр ARKit. Скачок положения значит, что ARKit потерял мир и начал заново.
    public mutating func moved(to ar: P2, dt: Double) {
        clock += dt
        if let l = lastAR {
            let d = simd_distance(ar, l)
            // После скачка мир мог и повернуться, поэтому компас слушаем заново.
            if d > 3 { compass = []; restart(at: toMap(l), ar: ar) } else { travelled += d }
        }
        lastAR = ar
        if trail.last.map({ simd_distance($0, ar) >= 0.5 }) ?? true { trail.append(ar); if trail.count > 90 { trail.removeFirst() } }
        if travelled - solvedAt > 0.9, !fixes.isEmpty { solve() }
        guard ready, let g = goal else { return }
        // Мелкие поправки ползут так медленно, что на ходу их не видно.
        let here = toMap(ar), there = g.at + Self.rot(ar - pivot, g.angle), turn = angleDiff(g.angle, angle), off = there - here, d = simd_length(off)
        angle += max(-0.012 * dt, min(0.012 * dt, turn))
        shift = here + (d > 1e-6 ? off / d * min(d, 0.25 * dt) : .zero) - Self.rot(ar, angle)
    }
    /// Камера отдыхала, а бегун ушёл дальше. Поворот прежний, место берём с карты и подтверждаем заново.
    public mutating func resume(at map: P2, ar: P2) { if ready || known != nil { restart(at: map, ar: ar) }; lastAR = ar }
    private mutating func restart(at map: P2, ar: P2) {
        if ready { known = angle; epoch += 1 }
        trail = []; fixes = []; goal = nil; ready = false; travelled = 0; solvedAt = 0; progress = 0; guess = map; doubt = nil
        angle = known ?? angle; shift = map - Self.rot(ar, angle)
    }
    /// Где бегун по мнению карты. Пока совмещения нет, это только догадка для стрелок.
    public mutating func seed(at map: P2) {
        guard !ready, let ar = lastAR else { return }
        guess = map; angle = goal?.angle ?? known ?? 0; shift = map - Self.rot(ar, angle)
    }

    /// Компас телефона: на сколько повёрнут мир AR, если ему верить. Север самого ARKit бывает неверен на все 100°.
    public mutating func north(_ offset: Double) {
        let v = P2(cos(offset), sin(offset))
        if let l = compass.last, travelled - l.at < 1 { let k = min(1, 40 / l.n); compass[compass.count - 1] = (l.at, l.sum * k + v, l.n * k + 1); return }
        compass.append((travelled, v, 1)); compass.removeAll { travelled - $0.at > 40 }
        // Мир ARKit повернулся на ходу: прежний след и точки сняты в другом мире и только мешают.
        let now = Self.mean(compass.filter { travelled - $0.at < 6 }), old = Self.mean(compass.filter { travelled - $0.at >= 7 })
        if compass.count > 14, let now, let old, abs(angleDiff(now, old)) > 0.28 {
            compass.removeAll { travelled - $0.at >= 6 }; trail.removeFirst(max(0, trail.count - 12)); fixes.removeAll { travelled - $0.at > 6 }; known = nil
        }
    }
    private static func mean(_ v: [(at: Double, sum: P2, n: Double)]) -> Double? {
        let n = v.reduce(0) { $0 + $1.n }, m = v.reduce(P2.zero) { $0 + $1.sum }; return n >= 4 && simd_length(m) > n * 0.5 ? atan2(m.y, m.x) : nil
    }
    private var north: Double? { Self.mean(compass) }

    /// Точка GPS в метрах карты. `seen` - место узнала камера по домам вокруг, а не спутники.
    public mutating func fix(_ gps: P2, accuracy: Double, course: Double?, network: PathNetwork?, seen: Bool = false) {
        heard = (heard.count + 1, gps, accuracy, course, seen)
        guard let ar = lastAR, accuracy < 65 else { return }
        // Направление хода в мире AR за последние пару метров: с ним сравниваем курс GPS.
        let back = trail.last { simd_distance($0, ar) > 1.5 }, heading = back.map { atan2(ar.y - $0.y, ar.x - $0.x) } ?? 0
        // Стоим: точки усредняем, иначе стоянка перевесит весь путь. Точки спутников и камеры не смешиваем: они расходятся на 10 м.
        if let i = fixes.lastIndex(where: { $0.seen == seen }), i >= fixes.count - 2, simd_distance(fixes[i].ar, ar) < 0.8 {
            var l = fixes[i]; let w = 1 / (accuracy * accuracy), W = l.weight * l.n
            l.map += (gps - l.map) * (w / (W + w)); l.accuracy = ((l.n + 1) / (W + w)).squareRoot(); l.n = min(20, l.n + 1); l.time = clock; fixes[i] = l
        } else { fixes.append(Fix(ar: ar, map: gps, accuracy: accuracy, seen: seen, n: 1, course: back == nil ? nil : course, heading: heading, at: travelled, time: clock)) }
        fixes.removeAll { travelled - $0.at > 60 }; if fixes.count > 60 { fixes.removeFirst() }
        look(around: gps, reach: max(25, accuracy * 1.5), network)
        solve()
    }

    // MARK: варианты

    private mutating func look(around p: P2, reach: Double, _ net: PathNetwork?) {
        guard let net else { edges = []; edgesAt = nil; return }
        if let e = edgesAt, simd_distance(e, p) < 15 { return }
        edgesAt = p; edges = []
        let r = reach + 60
        // Осевая большой улицы ничего не говорит о том, где бежит человек: он на тротуаре.
        for w in net.ways where w.kind != .major {
            // На улице идут по краю, на дорожке - почти посередине.
            let (loose, handicap): (Double, Double) = switch w.kind { case .path, .steps, .crossing: (1.3, 0); case .street: (2.2, 0.4); default: (3, 0.9) }
            for (a, b) in zip(w.points, w.points.dropFirst()) {
                let d = b - a, l = simd_length(d); guard l > 0.05 else { continue }
                let u = d / l, q = a + u * min(l, max(0, simd_dot(p - a, u))); guard simd_distance(q, p) < r else { continue }
                edges.append(Edge(a: a, dir: u, length: l, angle: atan2(u.y, u.x), loose: loose, handicap: handicap))
            }
        }
    }

    private mutating func solve() {
        guard let ar = lastAR, trail.count >= 4, let f = fixes.last else { return }
        pivot = ar; solvedAt = travelled
        // Точки следа через метр у бегуна и через два дальше: длинный прямой хвост ничего нового не говорит.
        var pts: [(p: P2, t: P2)] = [], i = trail.count - 1
        while i >= 0, pts.count < 32 {
            let a = trail[max(0, i - 2)], b = trail[min(trail.count - 1, i + 2)], d = b - a, l = simd_length(d)
            if l > 0.4 { pts.append((trail[i], d / l)) }
            i -= pts.count < 12 ? 2 : 4
        }
        guard pts.count >= 2 else { return }
        let span = simd_distance(trail.first!, ar), length = min(travelled, Double(trail.count) * 0.5)
        // Где бегун сейчас, если верить только GPS.
        let W = fixes.reduce(0) { $0 + $1.weight }
        var starts: [Fit] = []
        if let k = known, let n = north, abs(angleDiff(k, n)) > 0.7 { known = nil }
        for a in [goal?.angle, known, north ?? 0].compactMap({ $0 }) {
            let c = fixes.reduce(P2.zero) { $0 + ($1.map + Self.rot(ar - $1.ar, a)) * ($1.weight) } / W
            starts.append(Fit(angle: a, at: c))
        }
        // Поворот прямо из смещения GPS.
        if let o = fixes.first, simd_distance(o.ar, f.ar) > 4 { let g = f.map - o.map, t = f.ar - o.ar; starts.append(Fit(angle: atan2(g.y, g.x) - atan2(t.y, t.x), at: starts[0].at)) }
        let free = starts
        let walk = pts[0].t, back = pts[min(pts.count - 1, 4)].p, chord = ar - back, ahead = simd_length(chord) > 1.5 ? chord / simd_length(chord) : walk
        for e in edges {
            for flip in [0.0, .pi] {
                let a = e.angle + flip - atan2(ahead.y, ahead.x)
                let c = fixes.reduce(P2.zero) { $0 + ($1.map + Self.rot(ar - $1.ar, a)) * ($1.weight) } / W
                let q = e.a + e.dir * min(e.length, max(0, simd_dot(c - e.a, e.dir)))
                guard simd_distance(q, c) < max(12, f.accuracy * 1.6) else { continue }
                if starts.contains(where: { abs(angleDiff($0.angle, a)) < 0.12 && simd_distance($0.at, q) < 1.5 }) { continue }
                starts.append(Fit(angle: a, at: q))
            }
        }
        if starts.count > 40 { let c = starts[0].at; starts = Array(starts.prefix(free.count)) + starts.dropFirst(free.count).sorted { simd_distance($0.at, c) < simd_distance($1.at, c) }.prefix(40 - free.count) }
        var fits = starts.map { refine($0, pts, paths: true) } + free.map { refine($0, pts, paths: false) }
        fits.sort { $0.cost < $1.cost }
        let best = fits[0]
        // Соперник - вариант, при котором ворота стояли бы заметно иначе.
        let side = Self.rot(ahead, best.angle), across = P2(-side.y, side.x)
        let rival = fits.first { abs(angleDiff($0.angle, best.angle)) > 0.17 || abs(simd_dot($0.at - best.at, across)) > 5 }
        lead = (rival?.cost ?? best.cost + 20) - best.cost; spread = best.spread * 180 / .pi
        // Показанное судим теми же данными. Мелкий отступ доедет сам, поэтому место берём без придирки к паре метров.
        if ready { let s = Fit(angle: angle, at: toMap(ar)); worse = max(0, min(refine(s, pts, paths: true, steps: 0).cost, refine(s, pts, paths: false, steps: 0).cost) - best.cost) } else { worse = 0 }
        judge(best, across: across, span: span, length: length)
    }

    /// Уверены ли мы и что делать с тем, что уже показано.
    private mutating func judge(_ best: Fit, across: P2, span: Double, length: Double) {
        // Чем дольше человек идёт, тем меньше просим: совсем без ворот хуже, чем с воротами на полосу в стороне.
        let ease = max(0, min(1, (length - 12) / 14)), need = Self.margin * (1 - ease), steady = Self.steady * (1 + ease)
        // Камера узнала место: ждать подтверждения дорожкой незачем.
        let anchored = fixes.suffix(6).filter(\.seen).count >= 3
        // Компас спорит с лучшим вариантом: на первых шагах он бывает прав, поэтому ждём большего отрыва или пути.
        let argued = north.map { abs(angleDiff(best.angle, $0)) > Self.odd } ?? false
        sure = span > 2.8 && best.spread < steady && lead > (argued && length < 14 ? 6 : need) && (best.onPath || length > (anchored ? 6 : 14)) || length > 32 && best.spread < 0.3
        if ready {
            goal = goal ?? best
            guard let ar = lastAR else { return }
            let off = best.at - toMap(ar), far = max(abs(simd_dot(off, across)), simd_length(off) / 3), turn = abs(angleDiff(best.angle, angle))
            // Мимо дорожек место знает только GPS: ради его метров мир не пересобираем.
            guard far > (best.onPath || anchored ? 3 : 8) || turn > 8 * .pi / 180 else { doubt = nil; if sure { goal = best }; return }
            // Показанное ненамного хуже лучшего: это спор двух дорожек, а не ошибка.
            guard worse > Self.wrong, best.spread < 0.2 else { doubt = nil; return }
            // Одна странная точка GPS мир не сдвигает: ошибка должна держаться, пока человек идёт.
            let d = doubt ?? (travelled, 0); doubt = (d.from, d.count + 1)
            let against = !argued && (north.map { abs(angleDiff(angle, $0)) > Self.odd } ?? false)
            if travelled - d.from > (against || worse > 4 * Self.wrong ? 3 : 7), d.count >= 4, lead > 0.7 { angle = best.angle; shift = best.at - Self.rot(ar, angle); goal = best; doubt = nil; epoch += 1 }
        } else {
            goal = best
            progress = max(progress, min(0.95, 0.5 * min(1, span / 5) + 0.25 * min(1, Self.steady / max(best.spread, 0.01)) + 0.25 * min(1, max(0, lead) / Self.margin)))
            if sure, let ar = lastAR { angle = best.angle; shift = best.at - Self.rot(ar, angle); ready = true; progress = 1; doubt = nil }
        }
    }

    /// Прикладывает след к дорожкам и GPS, начиная с `f`: поворот вокруг бегуна и его место на карте.
    private func refine(_ start: Fit, _ pts: [(p: P2, t: P2)], paths: Bool, steps: Int = 5) -> Fit {
        var f = start
        let W = fixes.reduce(0) { $0 + $1.weight }
        let ma = fixes.reduce(P2.zero) { $0 + $1.ar * ($1.weight) } / W, mm = fixes.reduce(P2.zero) { $0 + $1.map * ($1.weight) } / W
        let acc = (Double(fixes.count) / W).squareRoot(), far = 1 / pow(max(2.5, acc * 0.7), 2)
        // GPS плывёт медленно: за несколько секунд его смещение почти верно, за минуту ошибка как у отдельной точки.
        let T = max(1, clock - fixes[0].time + 1), base = max(1, min(0.3 * acc * T.squareRoot(), 1.2 * acc)), rel = 6 / (base * base)
        var H = simd_double3x3(), cost = 0.0, seen = 0.0
        for step in 0...steps {
            H = simd_double3x3(0); var g = SIMD3<Double>.zero; cost = 0; seen = 0
            func add(_ j: SIMD3<Double>, _ r: Double, _ w: Double, pull: Double = 1) { cost += 0.5 * w * r * r; let w = w * pull; g += j * (w * r); H += simd_double3x3(j * (w * j.x), j * (w * j.y), j * (w * j.z)) }
            // На дорожке поворот задаёт она сама, а курс и компас только выбирают между вариантами: иначе лживый компас тянет на себя.
            let pull = paths ? 0.05 : 1.0
            // Модель: карта = R(angle)(ar - pivot) + at. Остаток r = модель - измерение.
            func turned(_ p: P2) -> (m: P2, d: P2) { let v = Self.rot(p - pivot, f.angle); return (v + f.at, P2(-v.y, v.x)) }
            let c = turned(ma), r0 = c.m - mm
            add([c.d.x, 1, 0], r0.x, far); add([c.d.y, 0, 1], r0.y, far)
            if fixes.count > 1 { for x in fixes { let q = turned(x.ar), r = q.m - c.m - (x.map - mm), d = q.d - c.d; let w = rel * x.weight / W; add([d.x, 0, 0], r.x, w); add([d.y, 0, 0], r.y, w) } }
            // Курс GPS: на ходу верен градусов до двадцати.
            var k = 0.0; for x in fixes.suffix(8) where x.course != nil { k += 1 }
            for x in fixes.suffix(8) { if let v = x.course { let r = angleDiff(x.heading + f.angle, v), s = 0.3, w = min(1, 2.5 / k) / (s * s) / (1 + r * r / 0.6); add([1, 0, 0], r, w, pull: pull) } }
            // Компас: на 10-20 градусов врёт запросто, на 60 - бывает, задом наперёд - почти никогда.
            // Показанный поворот здесь не участвует: иначе ошибка подтверждала бы сама себя.
            do { let r = angleDiff(f.angle, north ?? 0), v = north == nil ? 0.35 : 0.25, q = north == nil ? 0.15 : 0.5, w = 2 / (v * v + r * r) + 2 * q; H[0][0] += w * 0.05; g.x += w * r * 0.05; cost += log(1 + r * r / (v * v)) + q * r * r }
            if let known, !ready { let r = angleDiff(f.angle, known), s = 0.09; add([1, 0, 0], r, 1 / (s * s) / (1 + r * r / 0.05)) }
            if paths {
                // След вдоль дорожки: общий отступ вбок дешёвый, а расхождение по направлению дорогое.
                var hits: [(j: SIMD3<Double>, r: Double, w: Double, loose: Double)] = [], miss = 0.0
                for x in pts {
                    let q = turned(x.p), t = Self.rot(x.t, f.angle); var best = 6.5, hit: (P2, Edge, Double)?
                    for e in edges {
                        let u = simd_dot(q.m - e.a, e.dir), s = min(e.length, max(0, u)), n = P2(-e.dir.y, e.dir.x), d = simd_dot(q.m - e.a, n)
                        let gap = abs(u - s), turn = abs(simd_dot(t, n)), v = (d * d + gap * gap).squareRoot() + 4 * turn + e.handicap
                        if v < best { best = v; hit = (simd_dot(t, e.dir) < 0 ? -n : n, e, simd_dot(t, e.dir) < 0 ? -d : d) }
                    }
                    guard let (n, e, d) = hit else { miss += 1; continue }
                    hits.append(([simd_dot(q.d, n), n.x, n.y], d, 1, e.loose))
                }
                let each = 0.5
                if !hits.isEmpty {
                    let N = Double(hits.count); var j0 = SIMD3<Double>.zero, e0 = 0.0, loose = 0.0
                    for h in hits { j0 += h.j / N; e0 += h.r / N; loose += h.loose / N }
                    add(j0, e0, 1 / (loose * loose))
                    for h in hits { let r = h.r - e0, s = 0.15 + 0.1 * h.loose; add(h.j - j0, r, each / (s * s) / (1 + r * r / 1.5)) }
                }
                cost += miss * 0.6 + 0.12 * hits.reduce(0) { $0 + ($1.loose - 1.3) } / Double(max(1, hits.count)); seen = Double(hits.count) / Double(pts.count)
            } else { cost += 2.4 + 0.2 * Double(pts.count) }
            if step == steps { break }
            var A = H; for i in 0..<3 { A[i][i] += 1e-6 }
            let d = A.inverse * g; f.angle -= max(-0.35, min(0.35, d.x)); f.at -= P2(d.y, d.z)
        }
        f.cost = cost; f.onPath = seen > 0.5; f.angle = atan2(sin(f.angle), cos(f.angle))
        let inv = H.inverse; f.spread = inv[0][0] > 0 ? inv[0][0].squareRoot() : 9
        return f
    }
}

/// Ворота, к которым бегун уже подошёл, прибиты к миру AR: поправки совмещения их больше не двигают.
/// Отпускает их только `epoch`, когда нашлась явная ошибка и ворота всё равно собираются заново.
public struct Pins: Sendable {
    public struct Place: Sendable, Equatable { public let at: P2, angle: Double }
    /// Ближе этого ворота больше не едут, м.
    public static let reach = 15.0
    private var held: [Int: Place] = [:], epoch = 0
    public init() {}
    /// Где рисовать предмет карты в мире AR. `me` - бегун там же.
    public mutating func place(_ id: Int, at p: P2, direction: Double, me: P2, by al: Aligner) -> Place {
        if al.epoch != epoch { epoch = al.epoch; held = [:] }
        if let h = held[id] { return h }
        let now = Place(at: al.toAR(p), angle: direction - al.angle)
        if simd_distance(now.at, me) < Self.reach { held[id] = now }
        return now
    }
    /// Ворота ушли из вида: дальше их место снова считает совмещение.
    public mutating func forget(except ids: Set<Int>) { held = held.filter { ids.contains($0.key) } }
}

/// Плавно ведёт нарисованное к верному месту. Поправка в 1° на 100 м - это почти 2 м, рывком такое видно.
public struct Glide: Sendable {
    /// За столько секунд остаётся треть пути до места.
    static let ease = 0.8
    private var shown: [Int: Pins.Place] = [:]
    public init() {}
    /// Где рисовать сейчас. `nil` - верное место слишком далеко от нарисованного: везти на глазах у бегуна нельзя,
    /// предмет пусть погаснет и соберётся заново.
    public mutating func move(_ id: Int, to goal: Pins.Place, me: P2, dt: Double) -> Pins.Place? {
        guard let old = shown[id] else { shown[id] = goal; return goal }
        let off = goal.at - old.at
        guard simd_length(off) < max(3, 0.12 * simd_distance(goal.at, me)) else { shown[id] = nil; return nil }
        let k = 1 - exp(-max(0, dt) / Self.ease), now = Pins.Place(at: old.at + off * k, angle: old.angle + angleDiff(goal.angle, old.angle) * k)
        shown[id] = now; return now
    }
    public mutating func forget(except ids: Set<Int>) { shown = shown.filter { ids.contains($0.key) } }
}
