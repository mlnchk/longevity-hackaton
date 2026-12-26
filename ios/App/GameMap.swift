import Core
import simd
import SwiftUI

/// Куда смотрит карта. Меняется каждый кадр, поэтому интерфейс следит только за `follow`.
@MainActor @Observable final class MapCamera {
    /// Карта едет за бегуном. Выключается, когда её двигают пальцем.
    var follow = true
    @ObservationIgnored var center = P2.zero
    /// Точек экрана на метр.
    @ObservationIgnored var scale = 3.0
    /// Какое направление смотрит вверх экрана.
    @ObservationIgnored var up = Double.pi / 2
    @ObservationIgnored var focus = CGPoint.zero
    @ObservationIgnored var size = CGSize.zero
    @ObservationIgnored var art: MapArt?
    @ObservationIgnored var trail: (count: Int, box: CGRect)?
    @ObservationIgnored private var glide = P2.zero
    @ObservationIgnored private var time = 0.0
    @ObservationIgnored private var placed = false
    /// Масштаб выбрал человек: сам он больше не меняется, пока карту не вернут кнопкой.
    @ObservationIgnored private var pinched = false

    func tick(_ now: Double, target: P2, course: Double?, focus f: CGPoint, scale s: Double) {
        let dt = min(0.1, max(0, now - time)); time = now; focus = f
        if !placed || simd_distance(target, center) > 3000 { center = target; scale = s; placed = true }
        if follow, !pinched { scale *= exp(log(s / scale) * (1 - exp(-dt * 1.2))) }
        if follow {
            center += (target - center) * (1 - exp(-dt * 6))
            if let course { up += angleDiff(course, up) * (1 - exp(-dt * 1.6)) }
        } else {
            center += glide * dt; glide *= exp(-dt * 4)
        }
    }
    func recenter() { follow = true; pinched = false; glide = .zero }
    /// Метры карты -> точки экрана.
    var transform: CGAffineTransform {
        let a = .pi / 2 - up, c = cos(a) * scale, s = sin(a) * scale
        // Поворот так, чтобы `up` смотрел вверх, а ось y вниз.
        let m = CGAffineTransform(a: c, b: -s, c: -s, d: -c, tx: 0, ty: 0), p = CGPoint(x: center.x, y: center.y).applying(m)
        return CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: focus.x - p.x, ty: focus.y - p.y)
    }
    func world(_ p: CGPoint) -> P2 { let q = p.applying(transform.inverted()); return P2(q.x, q.y) }

    func pan(by d: CGPoint) { follow = false; glide = .zero; center -= world(CGPoint(x: focus.x + d.x, y: focus.y + d.y)) - center }
    func fling(_ v: CGPoint) { glide = (center - world(CGPoint(x: focus.x + v.x, y: focus.y + v.y))) * 0.8 }
    func zoom(by k: Double, at p: CGPoint) {
        pinched = true; let was = world(p); scale = min(9, max(0.5, scale * k))
        if !follow { center += was - world(p) }
    }
}

/// Пальцы: двигать, масштабировать, нажать.
struct MapTouch: UIViewRepresentable {
    let camera: MapCamera, tap: (CGPoint) -> Void
    func makeCoordinator() -> Hands { Hands(camera) }
    func makeUIView(context: Context) -> UIView {
        let v = UIView(), h = context.coordinator; v.isMultipleTouchEnabled = true
        let pan = UIPanGestureRecognizer(target: h, action: #selector(Hands.pan)), pinch = UIPinchGestureRecognizer(target: h, action: #selector(Hands.pinch))
        for g in [pan, pinch, UITapGestureRecognizer(target: h, action: #selector(Hands.tap))] { g.delegate = h; v.addGestureRecognizer(g) }
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.onTap = tap }
    @MainActor final class Hands: NSObject, UIGestureRecognizerDelegate {
        let camera: MapCamera; var onTap: (CGPoint) -> Void = { _ in }
        init(_ c: MapCamera) { camera = c }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            if g.state == .changed { camera.pan(by: g.translation(in: g.view)); g.setTranslation(.zero, in: g.view) }
            if g.state == .ended { camera.fling(g.velocity(in: g.view)) }
        }
        @objc func pinch(_ g: UIPinchGestureRecognizer) { if g.state == .changed { camera.zoom(by: g.scale, at: g.location(in: g.view)); g.scale = 1 } }
        @objc func tap(_ g: UITapGestureRecognizer) { onTap(g.location(in: g.view)) }
        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { !(a is UITapGestureRecognizer) && !(b is UITapGestureRecognizer) }
    }
}

/// Неподвижная часть карты, готовая к рисованию. Собирается один раз на загруженный участок.
@MainActor final class MapArt {
    struct Shape { let path: Path, box: CGRect }
    let water: [Shape], streets: [Shape]
    let lanes: [(shape: Shape, genre: Genre)], version: Int

    /// `v` растёт и тогда, когда дороги перекрасили.
    init(_ n: PathNetwork, _ run: Run?, version v: Int) {
        version = v
        func shape(_ pts: [P2], closed: Bool = false) -> Shape { var p = Path(); p.addLines(pts.map { CGPoint(x: $0.x, y: $0.y) }); if closed { p.closeSubpath() }; return Shape(path: p, box: p.boundingRect) }
        water = n.water.map { shape($0, closed: true) }; streets = (n.ways.map(\.points) + n.majors.map(\.points)).map { shape($0) }
        lanes = (run?.lanes ?? []).compactMap { l in l.genre.map { (shape(l.points), $0) } }
    }
}

/// Карта-игра: дороги цветом ближайшей арки, арки кольцами с метрами до них.
struct GameMap: View {
    enum Mode { case home, run, trail }
    let mode: Mode, camera: MapCamera
    /// Сколько места снизу и сверху занимают панели.
    var bottom: CGFloat = 0, top: CGFloat = 0
    /// Карту не видно: кадры не рисуем.
    var asleep = false
    @Environment(RunModel.self) private var m

    var body: some View {
        // Состояние кадра живёт в `camera`, а не в @State: замыкание Canvas видит @State устаревшим,
        // и на стоянке карта оставалась пустой.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: asleep)) { t in
            Canvas(rendersAsynchronously: false) { g, s in
                advance(t.date.timeIntervalSinceReferenceDate, s); draw(&g, s, t.date.timeIntervalSinceReferenceDate)
            }
        }
        .background(Land.ground)
        .overlay { if mode != .trail { MapTouch(camera: camera) { m.select(hit($0)) } } }
        // Часы и заряд читаются на светлой карте.
        .overlay(alignment: .top) { if mode == .home { LinearGradient(colors: [night.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 66).allowsHitTesting(false) } }
        .accessibilityElement().accessibilityLabel("Map with arches around you").accessibilityValue(m.run.map { r in r.gates.values.compactMap { g in r.far[g.id].map { "\(g.genre.title), \(Int($0)) metres" } }.joined(separator: "; ") } ?? "")
    }

    private var size: CGSize { camera.size }
    private func advance(_ now: Double, _ s: CGSize) {
        camera.size = s; if camera.art?.version != m.mapVersion { camera.art = MapArt(m.network, m.run, version: m.mapVersion) }
        if mode == .trail {
            let pts = m.finished.points
            if camera.trail?.count != pts.count {
                let xs = pts.map(\.position.x), ys = pts.map(\.position.y), a = P2(xs.min() ?? 0, ys.min() ?? 0), b = P2(xs.max() ?? 0, ys.max() ?? 0)
                camera.trail = (pts.count, CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
            }
            let box = camera.trail!.box, d = P2(box.width, box.height)
            camera.center = P2(box.midX, box.midY) + shift; camera.up = .pi / 2; camera.focus = CGPoint(x: size.width / 2, y: size.height / 2)
            camera.scale = min(5, 0.8 * min(size.width / max(30, d.x), size.height / max(30, d.y))); return
        }
        let moving = m.phase == .running && m.speed > 0.7, clear = size.height - top - bottom
        camera.tick(now, target: m.here, course: moving ? m.look : nil, focus: CGPoint(x: size.width / 2, y: top + clear * (mode == .home ? 0.5 : 0.79)), scale: scale(clear))
    }

    /// До арки сотни метров, поэтому карта сама отдаляется, чтобы она была видна, и приближается вместе с ней.
    private func scale(_ clear: Double) -> Double {
        let half = size.width / 2 - 34
        guard mode == .run, let a = m.ahead else { return min(1.9, max(0.8, min(half, clear / 2 - 40) / max(60, m.run?.gates.values.map { simd_distance($0.position, m.here) }.max() ?? 150))) }
        return min(2.6, max(0.8, (clear * 0.79 - 60) / max(60, simd_distance(a.gate.position, m.here))))
    }

    // MARK: предметы

    /// Всё на карте чуть меньше, когда она отдалена.
    private var zoom: Double { min(1, max(0.42, camera.scale / 3)) }
    private func spot(_ p: P2, _ t: CGAffineTransform) -> CGPoint { CGPoint(x: p.x, y: p.y).applying(t) }
    /// Арка за краем экрана прижимается к краю: видно, в какую сторону бежать.
    private func edge(_ p: P2, _ t: CGAffineTransform) -> (at: CGPoint, outside: Bool) {
        let q = spot(p, t), box = CGRect(x: 48, y: top + 96, width: size.width - 96, height: max(80, size.height - top - bottom - 230))
        return box.contains(q) ? (q, false) : (CGPoint(x: min(box.maxX, max(box.minX, q.x)), y: min(box.maxY, max(box.minY, q.y))), true)
    }
    private func visible() -> [Gate] {
        let corner = camera.world(.zero), far = simd_distance(corner, camera.world(CGPoint(x: size.width, y: size.height))) / 2 + 60
        return m.run?.near(camera.world(CGPoint(x: size.width / 2, y: size.height / 2)), radius: min(1500, far)) ?? []
    }
    private func hit(_ p: CGPoint) -> Gate? {
        let t = camera.transform
        if let g = m.phase == .running ? m.ahead?.gate : nil { let q = edge(g.position, t).at; if hypot(q.x - p.x, q.y - p.y) < 44 { return g } }
        let near = visible().map { ($0, spot($0.position, t)) }.min { hypot($0.1.x - p.x, $0.1.y - p.y) < hypot($1.1.x - p.x, $1.1.y - p.y) }
        return near.flatMap { hypot($0.1.x - p.x, $0.1.y - p.y) < 40 ? $0.0 : nil }
    }

    // MARK: рисование

    private func draw(_ g: inout GraphicsContext, _ s: CGSize, _ time: Double) {
        guard let run = m.run, let art = camera.art else { return }
        let t = camera.transform, k = camera.scale, view = CGRect(origin: .zero, size: s).insetBy(dx: -40, dy: -60).applying(t.inverted())
        func gather(_ shapes: [MapArt.Shape]) -> Path { var p = Path(); for x in shapes where x.box.insetBy(dx: -1, dy: -1).intersects(view) { p.addPath(x.path) }; return p }
        func line(_ w: Double) -> StrokeStyle { StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
        // Земля рисуется в метрах, толщина линий - в точках экрана.
        var land = g; land.concatenate(t); let z = zoom
        land.fill(gather(art.water), with: .color(Land.water)); land.stroke(gather(art.streets), with: .color(Land.street), style: line(5 * z / k))
        let lanes = Genre.allCases.map { q in (look: q.look, path: gather(art.lanes.filter { $0.genre == q }.map(\.shape))) }
        if mode == .trail { finished(&g, land, t, k); return }
        for l in lanes { land.stroke(l.path, with: .color(night), style: line(20 * z / k)) }
        for l in lanes { land.stroke(l.path, with: .color(Color(uiColor: l.look.bed)), style: line(15 * z / k)) }
        for l in lanes { land.stroke(l.path, with: .color(Color(uiColor: l.look.tint)), style: line(8 * z / k)) }

        // Пройденное и путь к выбранным воротам.
        var past = Path(), prev: P2?
        for p in run.trail { let q = CGPoint(x: p.x, y: p.y); if prev.map({ simd_distance($0, p) > 40 }) ?? true { past.move(to: q) } else { past.addLine(to: q) }; prev = p }
        land.stroke(past, with: .color(night), style: line(9 / k)); land.stroke(past, with: .color(.white), style: line(5 / k))
        // Белый пунктир ведёт к выбранной арке.
        if let way = m.target?.route {
            var p = Path(); p.addLines(way.map { CGPoint(x: $0.x, y: $0.y) }); let w = 5 / k
            land.stroke(p, with: .color(night), style: line(w * 2)); land.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: [w * 0.01, w * 1.9], dashPhase: -(time * w * 2).truncatingRemainder(dividingBy: w * 1.91)))
        }
        forks(&g, run, t); rings(&g, run, t)
        player(&g, t, time, at: m.here, look: m.look)
    }

    /// Кольцо жанра: внутри видно дорогу. Обводка чёрная.
    private func ring(_ g: inout GraphicsContext, at c: CGPoint, radius r: Double, look: Look, tint: Color? = nil, edge: Double = 3.5) {
        let tint = tint ?? Color(uiColor: look.tint), hole = Path(ellipseIn: CGRect(x: c.x - r / 2, y: c.y - r / 2, width: r, height: r))
        var p = Self.outline(look.shape).applying(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: r, y: r))
        g.stroke(p, with: .color(night), style: StrokeStyle(lineWidth: edge * 2, lineJoin: .round)); p.addPath(hole); g.fill(p, with: .color(tint), style: FillStyle(eoFill: true))
        if case .rope = look.shape {
            var cuts = Path(); for i in 0..<12 { let a = Double(i) * .pi / 6; cuts.move(to: CGPoint(x: c.x + cos(a) * r * 0.52, y: c.y + sin(a) * r * 0.52)); cuts.addLine(to: CGPoint(x: c.x + cos(a + 0.5) * r * 0.97, y: c.y + sin(a + 0.5) * r * 0.97)) }
            g.stroke(cuts, with: .color(night), lineWidth: max(1.2, r * 0.07))
        }
        g.stroke(hole, with: .color(night), lineWidth: edge)
    }
    /// Контур кольца радиусом 1.
    static func outline(_ s: Look.Shape) -> Path {
        let n = 240
        func wave(_ count: Int, _ depth: Double, _ f: (Double) -> Double) -> Path {
            var p = Path(); p.addLines((0..<n).map { i in let a = Double(i) / Double(n) * 2 * .pi - .pi / 2, r = 1 - depth * f((Double(i) / Double(n) * Double(count)).truncatingRemainder(dividingBy: 1)); return CGPoint(x: cos(a) * r, y: sin(a) * r) }); p.closeSubpath(); return p
        }
        switch s {
        case .petals(let c): return wave(c, 0.2) { 1 - abs(cos($0 * .pi)) }
        case .teeth(let c): return wave(c, 0.13) { 0.5 - 0.5 * cos($0 * 2 * .pi) }
        case .spikes(let c):
            var p = Path(); p.addLines((0..<c * 2).map { i in let a = Double(i) / Double(c) * .pi - .pi / 2, r = i % 2 == 0 ? 1 : 0.68; return CGPoint(x: cos(a) * r, y: sin(a) * r) }); p.closeSubpath(); return p
        case .rope: return Path(ellipseIn: CGRect(x: -0.94, y: -0.94, width: 1.88, height: 1.88))
        }
    }
    /// Подпись-капсула. Не уходит за край экрана.
    private func tag(_ g: inout GraphicsContext, _ t: Text, at c: CGPoint, tint: Color, height h: Double = 40, size: Double = 19) {
        let label = g.resolve(t.font(.text(size, .heavy)).foregroundStyle(night)), w = label.measure(in: CGSize(width: 260, height: h)).width + 32, x = min(self.size.width - w / 2 - 10, max(w / 2 + 10, c.x))
        let box = CGRect(x: x - w / 2, y: c.y - h / 2, width: w, height: h), pill = Path(roundedRect: box, cornerRadius: h / 2)
        g.stroke(pill, with: .color(night), lineWidth: 6); g.fill(pill, with: .color(tint)); g.draw(label, at: CGPoint(x: box.midX, y: box.midY))
    }
    /// Арки крупные, под каждой метры по дороге. Та, к которой бегут, видна и за краем экрана.
    private func rings(_ g: inout GraphicsContext, _ run: Run, _ t: CGAffineTransform) {
        let running = m.phase == .running, beat = running ? pow(1 - m.beat(), 2) : 0, next = running ? m.ahead?.gate.id : nil
        for gate in visible() where gate.id != next { mark(gate, spot(gate.position, t), false) }
        guard let gate = next.flatMap({ run.gates[$0] }) else { return }
        let place = edge(gate.position, t), to = spot(gate.position, t), r = 34.0
        if place.outside {
            // Клюв смотрит туда, где арка на самом деле.
            var beak = Path(); beak.addLines([CGPoint(x: r + 20, y: 0), CGPoint(x: r + 3, y: 13), CGPoint(x: r + 3, y: -13)]); beak.closeSubpath()
            beak = beak.applying(CGAffineTransform(rotationAngle: atan2(to.y - place.at.y, to.x - place.at.x))).applying(CGAffineTransform(translationX: place.at.x, y: place.at.y))
            g.stroke(beak, with: .color(night), style: StrokeStyle(lineWidth: 6, lineJoin: .round)); g.fill(beak, with: .color(gate.genre.color))
        }
        mark(gate, place.at, true)
        func mark(_ gate: Gate, _ q: CGPoint, _ big: Bool) {
            let chosen = m.target?.gate.id == gate.id, r = big ? 34 * (1 + 0.08 * beat) : 24.0
            ring(&g, at: q, radius: r, look: gate.genre.look)
            if chosen { g.stroke(Path(ellipseIn: CGRect(x: q.x - r - 6, y: q.y - r - 6, width: r * 2 + 12, height: r * 2 + 12)), with: .color(.white), lineWidth: 4) }
            if let d = run.far[gate.id] { tag(&g, Text("\(Int(d)) m").monospacedDigit(), at: CGPoint(x: q.x, y: q.y + r + 24), tint: big ? .white : gate.genre.color, height: 32, size: 17) }
        }
    }
    /// Развилка впереди: на каждой дороге кольцо, а если жанры разные, то и подпись.
    private func forks(_ g: inout GraphicsContext, _ run: Run, _ t: CGAffineTransform) {
        guard m.phase == .running, let f = m.fork, camera.scale > 1.3 else { return }
        let to = f.position - m.here, a = spot(f.position, t), mixed = Set(f.exits.map(\.genre)).count > 1
        for e in f.exits {
            // Дорога, по которой прибежали, подписи не требует.
            if simd_length(to) > 6, abs(angleDiff(e.direction, atan2(-to.y, -to.x))) < 0.7 { continue }
            // Жанр решит следующий поворот: арки и так видны на карте.
            if e.mixed { continue }
            let b = spot(e.at, t), d = P2(b.x - a.x, b.y - a.y), u = d / max(1, simd_length(d)), c = CGPoint(x: a.x + u.x * 46, y: a.y + u.y * 46), side = u.x < -0.25 ? -1.0 : 1
            ring(&g, at: c, radius: 27, look: e.genre.look)
            if mixed { tag(&g, Text(e.genre.title), at: CGPoint(x: c.x + side * 96, y: c.y + (u.y > 0.5 ? 22 : -22)), tint: e.genre.color) }
        }
    }
    /// Прошлая пробежка могла начаться от другой нулевой точки карты.
    private var shift: P2 { m.network.projection.meters(m.finished.origin) }
    /// Итог: весь путь бледный, прослушанная часть яркая, бегун стоит там, где звучала эта секунда.
    private func finished(_ g: inout GraphicsContext, _ land: GraphicsContext, _ t: CGAffineTransform, _ k: Double) {
        let log = m.finished, now = m.playback?.now ?? 0, move = shift
        guard let here = log.position(at: now), let i = log.index(at: now) else { return }
        // Пока запись не трогали, виден весь путь в цвет.
        let upTo = m.playback == nil || now == 0 ? log.points.count : i + 1
        func line(_ w: Double) -> StrokeStyle { StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
        var all = Path(), parts: [(genre: Genre, path: Path)] = [], prev: P2?
        for (n, p) in log.points.enumerated() {
            let q = CGPoint(x: p.position.x + move.x, y: p.position.y + move.y), last = prev.map { CGPoint(x: $0.x + move.x, y: $0.y + move.y) }, jump = prev.map { simd_distance($0, p.position) > 40 } ?? true
            if jump { all.move(to: q) } else { all.addLine(to: q) }
            if n < upTo {
                if parts.last?.genre != p.genre || jump { var x = Path(); x.move(to: jump ? q : last!); parts.append((p.genre, x)) }
                parts[parts.count - 1].path.addLine(to: q)
            }
            prev = p.position
        }
        func bed(_ w: Double, _ c: Color) { land.stroke(all, with: .color(c), style: line(w / k)) }
        bed(20, night); bed(15, Land.street)
        for p in parts { land.stroke(p.path, with: .color(Color(uiColor: p.genre.look.bed)), style: line(15 / k)) }
        for p in parts { land.stroke(p.path, with: .color(p.genre.color), style: line(8 / k)) }
        // Чёрная точка - финиш, белая - старт, кольцо - место в треке.
        for (p, dot) in [(log.points.first!, Color.white), (log.points.last!, night)] {
            let q = spot(p.position + move, t), box = CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18)
            g.stroke(Path(ellipseIn: box), with: .color(dot == .white ? night : .white), lineWidth: 8); g.fill(Path(ellipseIn: box), with: .color(dot))
        }
        if m.playback != nil { ring(&g, at: spot(here + move, t), radius: 44, look: log.points[i].genre.look, edge: 4) }
    }
    private func player(_ g: inout GraphicsContext, _ t: CGAffineTransform, _ time: Double, at p: P2, look: Double) {
        let q = spot(p, t), up = spot(p + P2(cos(look), sin(look)), t), box = CGRect(x: q.x - 17, y: q.y - 17, width: 34, height: 34)
        g.stroke(Path(ellipseIn: box), with: .color(night), lineWidth: 8); g.fill(Path(ellipseIn: box), with: .color(.white))
        var arrow = Path(); arrow.addLines([CGPoint(x: 11, y: 0), CGPoint(x: -8, y: 9), CGPoint(x: -4, y: 0), CGPoint(x: -8, y: -9)]); arrow.closeSubpath()
        g.fill(arrow.applying(CGAffineTransform(rotationAngle: atan2(up.y - q.y, up.x - q.x))).applying(CGAffineTransform(translationX: q.x, y: q.y)), with: .color(night))
    }
}
