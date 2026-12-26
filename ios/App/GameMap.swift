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
    @ObservationIgnored private var glide = P2.zero
    @ObservationIgnored private var time = 0.0
    @ObservationIgnored private var placed = false
    /// Наклон: карта сжата по вертикали, а предметы стоят прямо.
    static let tilt = 0.74

    func tick(_ now: Double, target: P2, course: Double?, focus f: CGPoint, scale s: Double) {
        let dt = min(0.1, max(0, now - time)); time = now; focus = f
        if !placed || simd_distance(target, center) > 3000 { center = target; scale = s; placed = true }
        if follow {
            center += (target - center) * (1 - exp(-dt * 6))
            if let course { up += angleDiff(course, up) * (1 - exp(-dt * 1.6)) }
        } else {
            center += glide * dt; glide *= exp(-dt * 4)
        }
    }
    func recenter() { follow = true; glide = .zero }
    /// Метры карты -> точки экрана.
    var transform: CGAffineTransform {
        let a = .pi / 2 - up, c = cos(a) * scale, s = sin(a) * scale
        // Поворот так, чтобы `up` смотрел вверх, ось y вниз и сжатие по вертикали.
        let m = CGAffineTransform(a: c, b: -s * Self.tilt, c: -s, d: -c * Self.tilt, tx: 0, ty: 0), p = CGPoint(x: center.x, y: center.y).applying(m)
        return CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: focus.x - p.x, ty: focus.y - p.y)
    }
    func world(_ p: CGPoint) -> P2 { let q = p.applying(transform.inverted()); return P2(q.x, q.y) }

    func pan(by d: CGPoint) { follow = false; glide = .zero; center -= world(CGPoint(x: focus.x + d.x, y: focus.y + d.y)) - center }
    func fling(_ v: CGPoint) { glide = (center - world(CGPoint(x: focus.x + v.x, y: focus.y + v.y))) * 0.8 }
    func zoom(by k: Double, at p: CGPoint) {
        let was = world(p); scale = min(9, max(0.5, scale * k))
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
    struct House { let points: [CGPoint], box: CGRect, height: Double }
    let water: [Shape], calm: [Shape], big: [Shape], houses: [House], trees: [(p: CGPoint, r: Double)]
    private(set) var lanes: [(shape: Shape, genre: Genre)] = []
    private var laneKey = ""

    let version: Int

    init(_ n: PathNetwork, version v: Int) {
        version = v
        func shape(_ pts: [P2], closed: Bool = false) -> Shape { var p = Path(); p.addLines(pts.map { CGPoint(x: $0.x, y: $0.y) }); if closed { p.closeSubpath() }; return Shape(path: p, box: p.boundingRect) }
        water = n.water.map { shape($0, closed: true) }; calm = n.ways.map { shape($0.points) }; big = n.majors.map { shape($0.points) }
        var r = SeededRandom(11)
        houses = n.buildings.map { b in
            var pts = b.map { CGPoint(x: $0.x, y: $0.y) }; if pts.first == pts.last { pts.removeLast() }
            // Обход против часовой стрелки: по нему видно, какие стены смотрят на нас.
            let area = pts.indices.reduce(0.0) { let a = pts[$1], b = pts[($1 + 1) % pts.count]; return $0 + a.x * b.y - b.x * a.y }
            return House(points: area < 0 ? pts.reversed() : pts, box: shape(b).box, height: 5 + r.unit() * 6)
        }
        // Деревья для вида: рядом с дорожками, но не на них, не в воде и не в домах.
        var spots: [(p: CGPoint, r: Double)] = []
        for w in n.ways where w.kind == .path && w.length > 25 {
            for q in w.points.enumerated() where q.offset % 2 == 0 {
                let p = q.element + P2(r.unit() - 0.5, r.unit() - 0.5) * 46, c = CGPoint(x: p.x, y: p.y)
                if spots.count < 700, n.snap(p, within: 7) == nil, !water.contains(where: { $0.box.contains(c) && $0.path.contains(c) }), !houses.contains(where: { $0.box.insetBy(dx: -4, dy: -4).contains(c) }) { spots.append((c, 2.6 + r.unit() * 2)) }
            }
        }
        trees = spots
    }
    func paint(_ run: Run) {
        let key = "\(run.lanes.count) \(run.start) \(run.test)"; guard key != laneKey else { return }; laneKey = key
        lanes = run.lanes.map { l in var p = Path(); p.addLines(l.points.map { CGPoint(x: $0.x, y: $0.y) }); return (Shape(path: p, box: p.boundingRect), l.genre) }
    }
}

/// Карта-игра: дорожки цветом жанра, ворота стоят поперёк них, редкие ворота с таймером видны и за краем экрана.
struct GameMap: View {
    enum Mode { case home, run, trail }
    let mode: Mode, camera: MapCamera
    /// Сколько места снизу и сверху занимают панели.
    var bottom: CGFloat = 0, top: CGFloat = 0
    @Environment(RunModel.self) private var m

    var body: some View {
        // Состояние кадра живёт в `camera`, а не в @State: замыкание Canvas видит @State устаревшим,
        // и на стоянке карта оставалась пустой.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: false)) { t in
            Canvas(rendersAsynchronously: false) { g, s in
                advance(t.date.timeIntervalSinceReferenceDate, s); draw(&g, s, t.date.timeIntervalSinceReferenceDate)
            }
        }
        .background(Self.grass)
        .overlay { if mode != .trail { MapTouch(camera: camera) { m.select(hit($0)) } } }
        // Часы и заряд читаются на светлой карте.
        .overlay(alignment: .top) { if mode != .trail { LinearGradient(colors: [night.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom).frame(height: 66).allowsHitTesting(false) } }
        .accessibilityElement().accessibilityLabel("Карта с воротами вокруг").accessibilityValue("ворот рядом: \(m.run?.near(m.place, radius: 150).count ?? 0)")
    }

    static let grass = Color(red: 0.80, green: 0.88, blue: 0.70)
    private static let deep = Color(red: 0.36, green: 0.70, blue: 0.93), shore = Color(red: 0.95, green: 0.92, blue: 0.78), roadEdge = Color(red: 0.62, green: 0.66, blue: 0.62)
    private static let wall = Color(red: 0.70, green: 0.63, blue: 0.58), roof = Color(red: 0.93, green: 0.89, blue: 0.84), ink = Color(red: 0.07, green: 0.08, blue: 0.11)

    private var size: CGSize { camera.size }
    private func advance(_ now: Double, _ s: CGSize) {
        camera.size = s; if camera.art?.version != m.mapVersion { camera.art = MapArt(m.network, version: m.mapVersion) }
        if mode == .trail, let run = m.run {
            let xs = run.trail.map(\.p.x), ys = run.trail.map(\.p.y), a = P2(xs.min() ?? 0, ys.min() ?? 0), b = P2(xs.max() ?? 0, ys.max() ?? 0), d = b - a
            camera.center = (a + b) / 2; camera.up = .pi / 2; camera.focus = CGPoint(x: size.width / 2, y: size.height / 2)
            camera.scale = min(5, 0.82 * min(size.width / max(30, d.x), size.height / max(30, d.y * MapCamera.tilt))); return
        }
        let moving = m.phase == .running && m.speed > 0.7, clear = size.height - top - bottom
        camera.tick(now, target: m.here, course: moving ? m.look : nil, focus: CGPoint(x: size.width / 2, y: top + clear * (mode == .home ? 0.5 : 0.66)), scale: mode == .home ? 1.7 : 3)
    }

    // MARK: предметы

    /// Значок над воротами растёт с масштабом, но на бегу всегда заметен.
    private var side: Double { min(42, max(11, 11 * camera.scale)) }
    private func lifted(_ p: P2, _ t: CGAffineTransform) -> CGPoint { let q = CGPoint(x: p.x, y: p.y).applying(t); return CGPoint(x: q.x, y: q.y - side * 1.05) }
    /// Редкие ворота за краем экрана прижимаются к краю: видно, в какую сторону бежать.
    private func rareSpot(_ p: P2, _ t: CGAffineTransform) -> (at: CGPoint, outside: Bool) {
        let q = CGPoint(x: p.x, y: p.y).applying(t), box = CGRect(x: 44, y: top + 62, width: size.width - 88, height: max(80, size.height - top - bottom - 96))
        guard !box.contains(CGPoint(x: q.x, y: q.y - 34)) else { return (CGPoint(x: q.x, y: q.y - 34), false) }
        return (CGPoint(x: min(box.maxX, max(box.minX, q.x)), y: min(box.maxY, max(box.minY, q.y - 34))), true)
    }
    private func visible() -> [Gate] {
        let corner = camera.world(.zero), far = simd_distance(corner, camera.world(CGPoint(x: size.width, y: size.height))) / 2 + 60
        return m.run?.near(camera.world(CGPoint(x: size.width / 2, y: size.height / 2)), radius: min(1500, far)) ?? []
    }
    private func hit(_ p: CGPoint) -> Gate? {
        let t = camera.transform
        if let r = m.run?.visibleRares.map({ ($0.gate, rareSpot($0.position, t).at) }).min(by: { hypot($0.1.x - p.x, $0.1.y - p.y) < hypot($1.1.x - p.x, $1.1.y - p.y) }), hypot(r.1.x - p.x, r.1.y - p.y) < 44 { return r.0 }
        let near = visible().filter { !$0.isRare }.map { ($0, lifted($0.position, t)) }.min { hypot($0.1.x - p.x, $0.1.y - p.y) < hypot($1.1.x - p.x, $1.1.y - p.y) }
        return near.flatMap { hypot($0.1.x - p.x, $0.1.y - p.y) < 34 ? $0.0 : nil }
    }

    // MARK: рисование

    private func draw(_ g: inout GraphicsContext, _ s: CGSize, _ time: Double) {
        guard let run = m.run, let art = camera.art else { return }
        art.paint(run)
        let t = camera.transform, k = camera.scale, view = CGRect(origin: .zero, size: s).insetBy(dx: -40, dy: -60).applying(t.inverted())
        func gather(_ shapes: [MapArt.Shape]) -> Path { var p = Path(); for x in shapes where x.box.insetBy(dx: -1, dy: -1).intersects(view) { p.addPath(x.path) }; return p }
        func line(_ w: Double) -> StrokeStyle { StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
        // Земля рисуется в метрах: наклон сам сжимает и дорожки.
        var land = g; land.concatenate(t)
        let lake = gather(art.water); land.stroke(lake, with: .color(Self.shore), style: line(9)); land.fill(lake, with: .color(Self.deep))
        let roads = gather(art.calm), big = gather(art.big)
        land.stroke(big, with: .color(Self.roadEdge), style: line(12)); land.stroke(big, with: .color(Color(white: 0.86)), style: line(10))
        land.stroke(roads, with: .color(Self.roadEdge), style: line(max(5.5, 4 / k))); land.stroke(roads, with: .color(.white), style: line(max(4.4, 2.6 / k)))
        for q in Genre.allCases { land.stroke(gather(art.lanes.filter { $0.genre == q }.map(\.shape)), with: .color(q.color.opacity(0.62)), style: line(max(3, 2.6 / k))) }

        // Пройденное и путь к выбранным воротам.
        var parts: [(level: Int, path: Path)] = [], prev: P2?
        for p in run.trail {
            let q = CGPoint(x: p.p.x, y: p.p.y), jump = prev.map { simd_distance($0, p.p) > 40 } ?? true
            if parts.last?.level != p.level || jump { var n = Path(); n.move(to: jump ? q : CGPoint(x: prev!.x, y: prev!.y)); parts.append((p.level, n)) }
            parts[parts.count - 1].path.addLine(to: q); prev = p.p
        }
        for p in parts { land.stroke(p.path, with: .color(Self.ink), style: line(max(3.4, 7 / k))) }
        for p in parts { land.stroke(p.path, with: .color(heat(p.level)), style: line(max(2, 4 / k))) }
        if mode == .trail { return }
        if let target = m.target {
            var p = Path(); p.addLines(target.route.map { CGPoint(x: $0.x, y: $0.y) }); let w = max(2.6, 7 / k)
            land.stroke(p, with: .color(.white), style: line(w * 1.7))
            land.stroke(p, with: .color(Self.ink), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: [w * 0.01, w * 1.9], dashPhase: -(time * w * 2).truncatingRemainder(dividingBy: w * 1.91)))
        }

        // Деревья и дома стоят прямо.
        if k > 0.9 {
            for tree in art.trees where view.contains(tree.p) {
                let q = tree.p.applying(t), r = tree.r * k
                g.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r * 0.5, width: r * 2, height: r)), with: .color(.black.opacity(0.14)))
                g.fill(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r * 2.1, width: r * 2, height: r * 2)), with: .color(Color(red: 0.36, green: 0.62, blue: 0.36)))
                g.fill(Path(ellipseIn: CGRect(x: q.x - r * 0.75, y: q.y - r * 2, width: r * 1.2, height: r * 1.2)), with: .color(Color(red: 0.48, green: 0.73, blue: 0.43)))
            }
        }
        for h in art.houses.filter({ $0.box.intersects(view) }).map({ h in (h, h.points.map { $0.applying(t) }) }).sorted(by: { ($0.1.map(\.y).max() ?? 0) < ($1.1.map(\.y).max() ?? 0) }) {
            let up = min(h.0.height, 9) * k * 0.55, pts = h.1; var walls = Path(), top = Path()
            for i in pts.indices { let a = pts[i], b = pts[(i + 1) % pts.count]; if b.x > a.x { walls.addLines([a, b, CGPoint(x: b.x, y: b.y - up), CGPoint(x: a.x, y: a.y - up)]); walls.closeSubpath() } }
            top.addLines(pts.map { CGPoint(x: $0.x, y: $0.y - up) }); top.closeSubpath()
            g.fill(walls, with: .color(Self.wall)); g.fill(top, with: .color(Self.roof)); g.stroke(top, with: .color(Self.wall), lineWidth: 1)
        }
        items(&g, run, t, time)
        for r in run.visibleRares { rare(&g, r, run.elapsed, t, time) }
        player(&g, t, time)
    }

    private func items(_ g: inout GraphicsContext, _ run: Run, _ t: CGAffineTransform, _ time: Double) {
        let d = side, k = camera.scale, beat = m.phase == .running ? pow(1 - m.beat(), 2) : 0
        var icons: [Instrument: GraphicsContext.ResolvedImage] = [:]
        for (gate, q) in visible().filter({ !$0.isRare }).map({ ($0, lifted($0.position, t)) }).sorted(by: { $0.1.y < $1.1.y }) {
            let chosen = m.target?.gate.id == gate.id, color = gate.genre.color
            // Арка: два столба на краях дороги и перекладина, всё в масштабе карты.
            let half = max(gate.width / 2, 9 / k), side = P2(-sin(gate.direction), cos(gate.direction)) * half, l = gate.position + side, r = gate.position - side
            let a = CGPoint(x: l.x, y: l.y).applying(t), b = CGPoint(x: r.x, y: r.y).applying(t), up = d * 0.75
            var arch = Path(); arch.addLines([a, CGPoint(x: a.x, y: a.y - up), CGPoint(x: b.x, y: b.y - up), b])
            let w = max(2.5, d * 0.14)
            g.stroke(arch, with: .color(.white), style: StrokeStyle(lineWidth: w + 3, lineCap: .round, lineJoin: .round)); g.stroke(arch, with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
            let z = d * (chosen ? 1.35 : 1) * (1 + 0.1 * beat), box = CGRect(x: q.x - z / 2, y: q.y - z / 2, width: z, height: z), disc = Path(ellipseIn: box)
            g.fill(disc, with: .color(color)); g.stroke(disc, with: .color(.white), lineWidth: max(1.5, d * 0.08))
            if d > 16 {
                let icon = icons[gate.instrument] ?? { var i = g.resolve(Image(systemName: gate.instrument.icon)); i.shading = .color(.white); icons[gate.instrument] = i; return i }()
                let n = icon.size, f = z * 0.56 / max(n.width, n.height); g.draw(icon, in: CGRect(x: q.x - n.width * f / 2, y: q.y - n.height * f / 2, width: n.width * f, height: n.height * f))
            }
            if chosen { g.stroke(Path(ellipseIn: box.insetBy(dx: -5, dy: -5)), with: .color(Self.ink), lineWidth: 3.5) }
        }
        // Стрелки на развилках: у ближних ещё и подпись жанра. Поверх ворот, иначе её не прочесть.
        if k > 1.6 {
            for f in run.forks where simd_distance(f.position, m.here) < 220 {
                let close = m.phase == .running && simd_distance(f.position, m.here) < 45 && Set(f.exits.map(\.genre)).count > 1
                for e in f.exits {
                    let a = CGPoint(x: f.position.x, y: f.position.y).applying(t), b = CGPoint(x: e.at.x, y: e.at.y).applying(t), turn = atan2(b.y - a.y, b.x - a.x), z = close ? 1.35 : 0.8
                    var p = Path(); p.addLines([CGPoint(x: 11, y: 0), CGPoint(x: -7, y: 9), CGPoint(x: -3, y: 0), CGPoint(x: -7, y: -9)]); p.closeSubpath()
                    let arrow = p.applying(CGAffineTransform(scaleX: z, y: z)).applying(CGAffineTransform(rotationAngle: turn)).applying(CGAffineTransform(translationX: b.x, y: b.y))
                    g.stroke(arrow, with: .color(.white), style: StrokeStyle(lineWidth: 5, lineJoin: .round)); g.fill(arrow, with: .color(e.genre.color))
                    if close {
                        let label = g.resolve(Text(e.genre.title).font(.system(size: 15, weight: .heavy)).foregroundStyle(.white)), n = label.measure(in: CGSize(width: 200, height: 40)), c = CGPoint(x: b.x + cos(turn) * (n.width / 2 + 24), y: b.y + sin(turn) * 26)
                        g.fill(Path(roundedRect: CGRect(x: c.x - n.width / 2 - 8, y: c.y - 13, width: n.width + 16, height: 26), cornerRadius: 13), with: .color(e.genre.color)); g.draw(label, at: c)
                    }
                }
            }
        }
    }
    private func player(_ g: inout GraphicsContext, _ t: CGAffineTransform, _ time: Double) {
        let q = CGPoint(x: m.here.x, y: m.here.y).applying(t), pulse = (time * 0.8).truncatingRemainder(dividingBy: 1), r = 8 * camera.scale * (0.3 + 0.7 * pulse)
        g.stroke(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r * MapCamera.tilt, width: r * 2, height: r * 2 * MapCamera.tilt)), with: .color(Self.ink.opacity(1 - pulse)), lineWidth: 3)
        let up = CGPoint(x: m.here.x + cos(m.look), y: m.here.y + sin(m.look)).applying(t), a = atan2(up.y - q.y, up.x - q.x)
        var arrow = Path(); arrow.move(to: CGPoint(x: 23, y: 0)); arrow.addLine(to: CGPoint(x: -15, y: 16)); arrow.addLine(to: CGPoint(x: -7, y: 0)); arrow.addLine(to: CGPoint(x: -15, y: -16)); arrow.closeSubpath()
        let p = arrow.applying(CGAffineTransform(rotationAngle: a)).applying(CGAffineTransform(translationX: q.x, y: q.y))
        g.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: 8, lineJoin: .round)); g.fill(p, with: .color(Self.ink)); g.stroke(p, with: .color(Self.ink), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
    }
    private func rare(_ g: inout GraphicsContext, _ r: Rare, _ elapsed: Double, _ t: CGAffineTransform, _ time: Double) {
        let spot = rareSpot(r.position, t), q = spot.at, ground = CGPoint(x: r.position.x, y: r.position.y).applying(t), left = r.expires - elapsed, urgent = left < 120
        if !spot.outside {
            g.fill(Path(ellipseIn: CGRect(x: ground.x - 13, y: ground.y - 6, width: 26, height: 12)), with: .color(.black.opacity(0.3)))
            var rays = Path(); for i in 0..<8 { let a = Double(i) * .pi / 4 + time * 0.5; rays.move(to: q); rays.addLine(to: CGPoint(x: q.x + cos(a - 0.14) * 46, y: q.y + sin(a - 0.14) * 46)); rays.addLine(to: CGPoint(x: q.x + cos(a + 0.14) * 46, y: q.y + sin(a + 0.14) * 46)); rays.closeSubpath() }
            g.fill(rays, with: .color(rareTint.opacity(0.35)))
        } else {
            // Клюв смотрит туда, где ворота на самом деле.
            let a = atan2(ground.y - 34 - q.y, ground.x - q.x); var beak = Path(); beak.move(to: CGPoint(x: 38, y: 0)); beak.addLine(to: CGPoint(x: 20, y: 14)); beak.addLine(to: CGPoint(x: 20, y: -14)); beak.closeSubpath()
            g.fill(beak.applying(CGAffineTransform(rotationAngle: a)).applying(CGAffineTransform(translationX: q.x, y: q.y)), with: .color(rareTint))
        }
        let box = CGRect(x: q.x - 25, y: q.y - 25, width: 50, height: 50)
        g.fill(Path(ellipseIn: box), with: .color(rareTint)); g.stroke(Path(ellipseIn: box), with: .color(.white.opacity(0.4)), lineWidth: 5)
        var ring = Path(); ring.addArc(center: q, radius: 25, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * max(0, left / (r.expires - r.born))), clockwise: false)
        g.stroke(ring, with: .color(.white), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        var icon = g.resolve(Image(systemName: r.sound.icon)); icon.shading = .color(.white); let f = 25 / max(icon.size.width, icon.size.height)
        g.draw(icon, in: CGRect(x: q.x - icon.size.width * f / 2, y: q.y - icon.size.height * f / 2, width: icon.size.width * f, height: icon.size.height * f))
        let text = g.resolve(Text(countdown(left)).font(.system(size: 18, weight: .heavy)).monospacedDigit().foregroundStyle(.white)), n = text.measure(in: CGSize(width: 200, height: 60)), pill = CGRect(x: q.x - n.width / 2 - 9, y: q.y - 53, width: n.width + 18, height: 26)
        g.fill(Path(roundedRect: pill, cornerRadius: 13), with: .color(urgent ? Color(red: 0.85, green: 0.1, blue: 0.1) : Self.ink)); g.draw(text, at: CGPoint(x: pill.midX, y: pill.midY))
        if m.target?.gate.id == r.id { g.stroke(Path(ellipseIn: box.insetBy(dx: -6, dy: -6)), with: .color(Self.ink), lineWidth: 4) }
    }
}
extension Instrument {
    var icon: String {
        switch self {
        case .pulse: "heart.fill"; case .clicks: "metronome.fill"; case .bass: "speaker.wave.3.fill"; case .claps: "hands.clap.fill"; case .chords: "pianokeys"
        case .kick: "circle.circle.fill"; case .arp: "waveform"; case .rave: "bolt.fill"; case .lead: "music.note"; case .full: "flame.fill"
        }
    }
}
extension RareSound { var icon: String { switch self { case .bells: "bell.fill"; case .strings: "guitars.fill"; case .horn: "horn.fill" } } }
