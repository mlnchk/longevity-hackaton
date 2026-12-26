import Core
import simd
import SwiftUI

/// Куда смотрит карта. Меняется каждый кадр, поэтому интерфейс следит только за `follow`.
///
/// Поведений два. На главном экране север вверху, на бегу вверху курс. Тронули пальцем - карта стоит как поставили;
/// на бегу через `rest` секунд она возвращается к бегуну сама, на главном экране - по кнопке.
@MainActor @Observable final class MapCamera {
    private(set) var follow = true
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
    /// Когда карту трогали последний раз и лежит ли на ней палец.
    @ObservationIgnored private var touched = 0.0
    @ObservationIgnored private var held = false
    /// Курс берём из пути, а не из компаса и не из скорости: прицеп едет в шести метрах позади бегуна, и вверх смотрит
    /// линия от него к бегуну. На стоянке она не крутится, на повороте доворачивается плавно.
    @ObservationIgnored private var hitch: P2?
    @ObservationIgnored private var course = Double.pi / 2
    private static let rod = 6.0, rest = 8.0

    /// `heading` - куда бегун смотрит на старте, `nil` - север вверху.
    func tick(_ now: Double, target: P2, heading: Double?, focus f: CGPoint, scale s: Double) {
        let dt = min(0.1, max(0, now - time)); time = now; focus = f
        if let heading { ride(target, heading) }
        if heading != nil, !follow, !held, now - touched > Self.rest { recenter() }
        if !placed || follow && simd_distance(target, center) > 3000 { center = target; scale = s; up = heading == nil ? .pi / 2 : course; placed = true }
        if follow {
            scale *= exp(log(s / scale) * (1 - exp(-dt * 1.2))); center += (target - center) * (1 - exp(-dt * 6))
            up += angleDiff(heading == nil ? .pi / 2 : course, up) * (1 - exp(-dt * 2.5))
        } else {
            center += glide * dt; glide *= exp(-dt * 4)
        }
    }
    private func ride(_ p: P2, _ heading: Double) {
        guard let h = hitch else { course = heading; hitch = p - P2(cos(heading), sin(heading)) * Self.rod; return }
        let d = p - h, l = simd_length(d)
        // Скачок GPS о направлении ничего не говорит.
        if l > 50 { hitch = p - P2(cos(course), sin(course)) * Self.rod } else if l > Self.rod { course = atan2(d.y, d.x); hitch = p - d / l * Self.rod }
    }
    func recenter() { follow = true; held = false; glide = .zero }
    /// Метры карты -> точки экрана.
    var transform: CGAffineTransform {
        let a = .pi / 2 - up, c = cos(a) * scale, s = sin(a) * scale
        // Поворот так, чтобы `up` смотрел вверх, а ось y вниз.
        let m = CGAffineTransform(a: c, b: -s, c: -s, d: -c, tx: 0, ty: 0), p = CGPoint(x: center.x, y: center.y).applying(m)
        return CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: focus.x - p.x, ty: focus.y - p.y)
    }
    func world(_ p: CGPoint) -> P2 { let q = p.applying(transform.inverted()); return P2(q.x, q.y) }

    /// Палец лёг на карту или ушёл с неё.
    func touch(_ down: Bool) { held = down; touched = time; if down { glide = .zero; if follow { follow = false } } }
    func pan(by d: CGPoint) { center -= world(CGPoint(x: focus.x + d.x, y: focus.y + d.y)) - center }
    func fling(_ v: CGPoint) { glide = (center - world(CGPoint(x: focus.x + v.x, y: focus.y + v.y))) * 0.8 }
    func zoom(by k: Double, at p: CGPoint) { let was = world(p); scale = min(9, max(0.35, scale * k)); center += was - world(p) }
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
            hold(g); if g.state == .changed { camera.pan(by: g.translation(in: g.view)); g.setTranslation(.zero, in: g.view) }
            if g.state == .ended { camera.fling(g.velocity(in: g.view)) }
        }
        @objc func pinch(_ g: UIPinchGestureRecognizer) { hold(g); if g.state == .changed { camera.zoom(by: g.scale, at: g.location(in: g.view)); g.scale = 1 } }
        private func hold(_ g: UIGestureRecognizer) { switch g.state { case .began: camera.touch(true); case .ended, .cancelled, .failed: camera.touch(false); default: break } }
        @objc func tap(_ g: UITapGestureRecognizer) { onTap(g.location(in: g.view)) }
        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { !(a is UITapGestureRecognizer) && !(b is UITapGestureRecognizer) }
    }
}

/// Неподвижная часть карты, готовая к рисованию. Собирается заново, только когда догрузились дороги или отступил туман.
@MainActor final class MapArt {
    struct Shape { let path: Path, box: CGRect }
    /// Открытая зона. Без жанра - сюрприз.
    struct Zone { let id: Int, genre: Genre?, shape: Shape }
    let water: [Shape], streets: [Shape], zones: [Zone], version: Int, opened: Int, start: P2?
    /// Зоны, которые туман отдаёт сейчас, и то, что лежало на их месте: у сюрприза это белые дороги.
    let fresh: [Zone], under: [Zone], from: P2, reach: Double
    /// Время первого кадра: от него отступает туман.
    var born: Double?
    static let retreat = 0.8

    init(_ n: PathNetwork, _ run: Run?, version v: Int, was: MapArt?) {
        version = v; opened = run?.opened?.version ?? 0; start = run?.start
        func shape(_ lines: [[P2]], closed: Bool = false) -> Shape { var p = Path(); for l in lines { p.addLines(l.map { CGPoint(x: $0.x, y: $0.y) }); if closed { p.closeSubpath() } }; return Shape(path: p, box: p.boundingRect) }
        if let was, was.version == v { water = was.water; streets = was.streets } else { water = n.water.map { shape([$0], closed: true) }; streets = (n.ways.map(\.points) + n.majors.map(\.points)).map { shape([$0]) } }
        let open = Dictionary(grouping: (run?.lanes ?? []).filter(\.open), by: \.zone).sorted { $0.key < $1.key }.map { Zone(id: $0.key, genre: $0.value[0].genre, shape: shape($0.value.map(\.points))) }
        // Туман отступает только посреди пробежки. На главном экране и при догрузке дорог карта просто другая.
        guard let was, let o = run?.opened, was.start == start, o.version > was.opened || !was.fresh.isEmpty else { zones = open; fresh = []; under = []; from = .zero; reach = 0; return }
        // Карту пересобрали, пока туман ещё уходит, например догрузились дороги: он уходит дальше с того же места.
        let same = { (a: Zone, b: Zone) in a.id == b.id && a.genre == b.genre }, going = o.version == was.opened, old = going ? was.zones + was.under : was.zones + was.fresh
        if going { born = was.born }
        let new = open.filter { z in !old.contains { same($0, z) } }
        zones = open.filter { z in old.contains { same($0, z) } }; fresh = new; under = old.filter { z in new.contains { $0.id == z.id } }; from = o.from
        reach = new.flatMap { z in [z.shape.box.minX, z.shape.box.maxX].flatMap { x in [z.shape.box.minY, z.shape.box.maxY].map { simd_distance(P2(x, $0), o.from) } } }.max() ?? 0
    }
    /// Сколько тумана уже ушло, 0...1.
    func gone(_ now: Double) -> Double { fresh.isEmpty ? 1 : min(1, max(0, (now - (born ?? now)) / Self.retreat)) }
}

/// Карта-игра: открытые зоны цветом своего жанра, остальное в тумане. Кольца - арки на границе зоны бегуна, точки - остальные открытые стыки.
struct GameMap: View {
    enum Mode { case home, run, trail }
    let mode: Mode, camera: MapCamera
    /// Сколько места снизу и сверху занимают панели.
    var bottom: CGFloat = 0, top: CGFloat = 0
    /// Карту не видно: кадры не рисуем.
    var asleep = false
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm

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
        .accessibilityElement().accessibilityLabel("Map with arches around you").accessibilityValue(m.run.map { r in r.rim.map { g in "\(g.surprise ? "Surprise" : g.solo ? "\(g.genre.title) solo" : g.genre.title), \(Int(r.far[g.id] ?? simd_distance(g.position, m.here))) metres" }.joined(separator: "; ") } ?? "")
    }

    private var size: CGSize { camera.size }
    private func advance(_ now: Double, _ s: CGSize) {
        camera.size = s; if camera.art?.version != m.mapVersion || camera.art?.opened != m.run?.opened?.version ?? 0 { camera.art = MapArt(m.network, m.run, version: m.mapVersion, was: camera.art) }
        if let a = camera.art, a.born == nil { a.born = now }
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
        let clear = size.height - top - bottom
        camera.tick(now, target: m.here, heading: mode == .run ? m.look : nil, focus: CGPoint(x: size.width / 2, y: top + clear * (mode == .home ? 0.5 : 0.79)), scale: scale(clear))
    }

    /// На главном экране видны все арки вокруг, на бегу - та, к которой бежим: карта приближается вместе с ней.
    private func scale(_ clear: Double) -> Double {
        let half = size.width / 2 - 34, rim = m.run?.rim ?? [], far = rim.map { simd_distance($0.position, m.here) }
        guard mode == .run, let d = m.ahead.map({ simd_distance($0.gate.position, m.here) }) ?? far.min() else { return min(1.9, max(0.8, min(half, clear / 2 - 40) / max(60, far.max() ?? 150))) }
        return min(2.6, max(0.8, (clear * 0.79 - 60) / max(60, d)))
    }

    // MARK: предметы

    /// Всё на карте чуть меньше, когда она отдалена.
    private var zoom: Double { min(1, max(0.42, camera.scale / 3)) }
    private func spot(_ p: P2, _ t: CGAffineTransform) -> CGPoint { CGPoint(x: p.x, y: p.y).applying(t) }
    private func hit(_ p: CGPoint) -> Gate? {
        let t = camera.transform, near = (m.run?.rim ?? []).map { ($0, spot($0.position, t)) }.min { hypot($0.1.x - p.x, $0.1.y - p.y) < hypot($1.1.x - p.x, $1.1.y - p.y) }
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
        land.fill(gather(art.water), with: .color(Land.water))
        if mode == .trail { land.stroke(gather(art.streets), with: .color(Land.street), style: line(5 * z / k)); finished(&g, land, t, k); return }
        // Под туманом дороги едва видны.
        land.stroke(gather(art.streets), with: .color(Land.street.opacity(0.6)), style: line(3.5 * z / k))
        // Открыто почти всё вокруг. Зона бегуна и соседние с ней в полную толщину, дальние тоньше: иначе карта рябит и не видно, куда бежать.
        let close = Set(run.rim.map(\.leadsTo) + [run.zone ?? -1])
        func roads(_ zones: [MapArt.Zone], on land: GraphicsContext) {
            for (part, w) in [(zones.filter { !close.contains($0.id) }, 0.55), (zones.filter { close.contains($0.id) }, 1.0)] {
                let sets = ([nil] + Genre.allCases.map { $0 }).map { q in (tint: q?.color ?? .white, bed: q.map { Color(uiColor: $0.look.bed) } ?? Self.veil, path: gather(part.filter { $0.genre == q }.map(\.shape))) }.filter { !$0.path.isEmpty }
                for l in sets { land.stroke(l.path, with: .color(night), style: line(20 * w * z / k)) }
                for l in sets { land.stroke(l.path, with: .color(l.bed), style: line(15 * w * z / k)) }
                for l in sets { land.stroke(l.path, with: .color(l.tint), style: line(8 * w * z / k)) }
            }
        }
        // Круг растёт до дальнего угла экрана, а не до края зоны: иначе всё видимое открылось бы за пару кадров.
        let corner = [view.minX, view.maxX].flatMap { x in [view.minY, view.maxY].map { simd_distance(P2(x, $0), art.from) } }.max() ?? 0
        let gone = art.gone(time), clear = calm || gone >= 1 ? Double.infinity : min(art.reach, corner) * (1 - pow(1 - gone, 1.6))
        roads(art.zones + (gone < 1 ? art.under : []), on: land)
        if !art.fresh.isEmpty {
            // Туман уходит кругом от пройденной арки. При «Уменьшении движения» дороги просто проступают.
            var out = land; if calm { out.opacity = gone } else if clear < .infinity { out.clip(to: Path(ellipseIn: CGRect(x: art.from.x - clear, y: art.from.y - clear, width: clear * 2, height: clear * 2))) }
            roads(art.fresh, on: out)
        }

        // Пройденное и путь к выбранным воротам.
        var past = Path(), prev: P2?
        for p in run.trail { let q = CGPoint(x: p.x, y: p.y); if prev.map({ simd_distance($0, p) > 40 }) ?? true { past.move(to: q) } else { past.addLine(to: q) }; prev = p }
        // След тёмный: белые на карте только дороги сюрприза и пунктир к выбранной арке.
        land.stroke(past, with: .color(quiet), style: line(7 / k)); land.stroke(past, with: .color(night), style: line(4 / k))
        // Белый пунктир ведёт к выбранной арке.
        if let way = m.target?.route {
            var p = Path(); p.addLines(way.map { CGPoint(x: $0.x, y: $0.y) }); let w = 5 / k
            land.stroke(p, with: .color(night), style: line(w * 2)); land.stroke(p, with: .color(.white), style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round, dash: [w * 0.01, w * 1.9], dashPhase: -(time * w * 2).truncatingRemainder(dividingBy: w * 1.91)))
        }
        marks(&g, run, t) { p in clear == .infinity ? (calm ? gone : 1) : min(1, max(0, (clear - simd_distance(p, art.from)) / 40)) }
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
    /// Полотно под белой дорогой сюрприза.
    private static let veil = Color(uiColor: hex(0x6A6C7A))
    /// Сюрприз: белая звезда с вопросом. Жанр по ней не узнать.
    private static let star: Path = {
        var p = Path(); p.addLines((0..<240).map { i in let a = Double(i) / 240 * 2 * .pi, r = 0.66 + 0.4 * pow(0.5 + 0.5 * cos(5 * a), 1.8); return CGPoint(x: sin(a) * r, y: -cos(a) * r) }); p.closeSubpath(); return p
    }()
    private func surprise(_ g: inout GraphicsContext, at c: CGPoint, radius r: Double) {
        let r = r * 1.12, p = Self.star.applying(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: r, y: r))
        g.stroke(p, with: .color(night), style: StrokeStyle(lineWidth: 7, lineJoin: .round)); g.fill(p, with: .color(.white))
        g.draw(Text("?").font(.big(r * 1.05, .black)).foregroundStyle(night), at: CGPoint(x: c.x, y: c.y + r * 0.02))
    }
    /// Арки на границе зоны и точки остальных открытых стыков. Подписей нет: метры в шапке панели. `shown` - насколько предмет вышел из тумана.
    private func marks(_ g: inout GraphicsContext, _ run: Run, _ t: CGAffineTransform, _ shown: (P2) -> Double) {
        let screen = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40), next = m.phase == .running ? m.ahead?.gate.id : nil
        for j in run.joints {
            let q = spot(j, t), r = 5 * max(0.6, zoom) * shown(j); guard r > 0.5, screen.contains(q) else { continue }
            let dot = Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)); g.stroke(dot, with: .color(night), lineWidth: 5); g.fill(dot, with: .color(quiet))
        }
        // Та, к которой бегут, крупнее, поверх остальных и качается в такт.
        func rank(_ g: Gate) -> Int { g.id == next ? 2 : g.surprise ? 1 : 0 }
        let small = 23 * min(1, max(0.7, camera.scale / 1.4))
        for gate in run.rim.sorted(by: { (rank($0), $0.id) < (rank($1), $1.id) }) {
            let q = spot(gate.position, t), big = gate.id == next, r = (big ? 32 * (1 + 0.08 * pow(1 - m.beat(), 2)) : small) * (gate.solo ? 0.7 : 1) * shown(gate.position)
            guard r > 2, screen.contains(q) else { continue }
            // Дальняя арка в переулке - точка, кольцо станет, когда до неё останется 150 м.
            if gate.side, !big, m.target?.gate.id != gate.id, simd_distance(gate.position, m.here) > 150 {
                let r = 5 * max(0.6, zoom) * shown(gate.position), dot = Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)); g.stroke(dot, with: .color(night), lineWidth: 5); g.fill(dot, with: .color(quiet)); continue
            }
            if gate.surprise { surprise(&g, at: q, radius: r) } else { ring(&g, at: q, radius: r, look: gate.genre.look, edge: gate.solo ? 2.5 : 3.5) }
            if m.target?.gate.id == gate.id { g.stroke(Path(ellipseIn: CGRect(x: q.x - r - 6, y: q.y - r - 6, width: r * 2 + 12, height: r * 2 + 12)), with: .color(.white), lineWidth: 4) }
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
