import Core
import simd
import SwiftUI

/// Характер кольца: складки, толщина, наклон прядей и краски. Funk повторяет янтарное кольцо из камеры.
struct RingLook {
    /// Сколько складок и какой глубины. `peak` больше 1 - острые шипы, меньше 1 - пухлые дольки с узкими бороздами.
    var folds: Double, depth: Double, peak: Double
    /// Толщина в долях радиуса, наклон прядей в радианах, скорость, с которой ползут складки.
    var thick: Double, slant: Double, drift: Double
    /// Плотность: от 0,9 кольцо сплошное, у 0,4 остаются отдельные струны.
    var strand: Double
    var groove: SIMD3<Double>, main: SIMD3<Double>, edge: SIMD3<Double>

    static let plain = RingLook(folds: 7, depth: 0.3, peak: 0.6, thick: 0.13, slant: 0.32, drift: 0.25, strand: 1.3, groove: [0.5, 0.3, 0.04], main: [1, 0.78, 0.15], edge: [1, 0.97, 0.8])
    /// Насколько прядь поднята над бороздой, 0...1.
    func crest(_ a: Double, _ t: Double) -> Double {
        let h = 0.5 + 0.5 * cos(folds * a - drift * t)
        return peak >= 1 ? pow(h, peak) : 1 - pow(1 - h, 1 / peak)
    }
}
extension Taste {
    var look: RingLook {
        switch self {
        // Скрученный жгут из широких складок.
        case .funk: RingLook(folds: 7, depth: 0.62, peak: 0.6, thick: 0.25, slant: 0.42, drift: 0.35, strand: 1.3, groove: [0.62, 0.16, 0], main: [1, 0.58, 0.02], edge: [1, 0.96, 0.72])
        // Бусы: круглые глянцевые дольки.
        case .hyperpop: RingLook(folds: 13, depth: 0.7, peak: 0.42, thick: 0.23, slant: 0.02, drift: 0.8, strand: 1.35, groove: [0.5, 0.02, 0.4], main: [1, 0.36, 0.78], edge: [1, 0.9, 0.98])
        // Пила из острых зубьев.
        case .rock: RingLook(folds: 17, depth: 0.82, peak: 2.4, thick: 0.34, slant: -0.24, drift: -0.5, strand: 1.2, groove: [0.4, 0, 0.02], main: [1, 0.2, 0.14], edge: [1, 0.84, 0.74])
        // Натянутые струны, длинные и редкие.
        case .orchestral: RingLook(folds: 3, depth: 0.55, peak: 1.2, thick: 0.27, slant: 1.5, drift: 0.22, strand: 0.34, groove: [0.1, 0.3, 0.75], main: [0.34, 0.72, 1], edge: [0.92, 0.98, 1])
        // Волны сёрфа: пологий накат и редкий гребень.
        case .garage: RingLook(folds: 5, depth: 0.78, peak: 1.5, thick: 0.34, slant: 0.85, drift: 0.6, strand: 0.85, groove: [0.1, 0.36, 0.08], main: [0.55, 0.88, 0.2], edge: [0.97, 1, 0.78])
        }
    }
    var color: Color { let c = look.main; return Color(red: c.x, green: c.y, blue: c.z) }
}

/// Величина на пружине: новую цель принимает на ходу, без рывка.
struct Spring {
    var value: Double, velocity = 0.0, goal: Double
    let response: Double, damping: Double
    init(_ v: Double, response: Double = 0.35, damping: Double = 1) { value = v; goal = v; self.response = response; self.damping = damping }
    mutating func advance(_ dt: Double) {
        let w = 2 * Double.pi / response; var left = min(0.1, dt)
        while left > 0 { let h = min(left, 1.0 / 240); velocity += (w * w * (goal - value) - 2 * damping * w * velocity) * h; value += velocity * h; left -= h }
    }
}

/// Живое состояние кольца. Экран читает его каждый кадр, поэтому SwiftUI за ним не следит.
@MainActor final class RingMotion {
    var pulse = Spring(0, response: 0.32, damping: 0.55), squash = Spring(0, response: 0.16), lit = Spring(1, response: 0.3), body = Spring(0, response: 0.5), radar = Spring(0, response: 0.6)
    private var mix = [Spring](repeating: Spring(0, response: 0.42), count: Taste.allCases.count + 1), last = 0.0, tornAt = -10.0
    private(set) var time = 0.0
    /// Яркость ещё не горящей части. На выборе жанра цвет должен быть виден сразу.
    var dim = 0.1
    var taste: Taste? { didSet { for i in mix.indices { mix[i].goal = i == (taste.map { Taste.allCases.firstIndex(of: $0)! + 1 } ?? 0) ? 1 : 0 } } }
    init() { mix[0] = Spring(1, response: 0.42) }

    func step() { pulse.velocity += 7 }
    /// Кольцо рвётся на лепестки и собирается заново, как ворота, сквозь которые пробежали.
    func tear() { tornAt = time }
    var burst: Double { let t = (time - tornAt) / 0.9; return t < 0 || t > 1 ? 0 : t < 0.38 ? 1 - pow(1 - t / 0.38, 3) : pow(1 - (t - 0.38) / 0.62, 2) }

    func advance(to now: Double) {
        let dt = last == 0 ? 0 : min(0.1, now - last); last = now; time += dt
        pulse.advance(dt); squash.advance(dt); lit.advance(dt); body.advance(dt); radar.advance(dt); for i in mix.indices { mix[i].advance(dt) }
    }
    var looks: [(RingLook, Double)] {
        let all = [RingLook.plain] + Taste.allCases.map(\.look), w = mix.map { max(0, $0.value) }, sum = max(0.001, w.reduce(0, +))
        return zip(all, w).compactMap { $1 / sum > 0.01 ? ($0, $1 / sum) : nil }
    }
}

/// Что видно внутри кольца: дороги вокруг человека. Углы - как на карте, против часовой стрелки от востока.
struct Around {
    var lanes: [(points: [P2], color: Color)], gates: [(at: P2, color: Color)]
    var goal: (at: P2, color: Color)?
    /// Куда смотрит телефон и какая дуга уже осмотрена. `nil` - видно всё.
    var facing: Double, seen: ClosedRange<Double>?
    static let reach = 170.0
}

struct RingView: View {
    let motion: RingMotion
    /// Уровень звука и карта берутся в момент кадра.
    let level: () -> (low: Double, high: Double), around: () -> Around?
    @Environment(\.accessibilityReduceMotion) private var calm
    /// Свет выходит за рамку, иначе его обрезает ровной линией.
    private static let halo: CGFloat = 70
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / (calm ? 30 : 60))) { line in
            Canvas { g, size in
                motion.advance(to: line.date.timeIntervalSinceReferenceDate)
                draw(&g, size)
            }.padding(-Self.halo)
        }
    }

    private func draw(_ g: inout GraphicsContext, _ size: CGSize) {
        let sound = level(), looks = motion.looks, map = around(), show = motion.radar.value, t = calm ? 0 : motion.time
        let pulse = motion.pulse.value, torn = calm ? 0 : motion.burst, squash = min(1, max(-0.15, motion.squash.value)) * (calm ? 0.35 : 1)
        // Запас по краям: на шаге и разрыве кольцо растёт.
        let room = max(20, min(size.width, size.height) / 2 - Self.halo), radius = room * (0.68 + 0.04 * show) * (1 + (calm ? 0 : 0.055 * pulse + 0.02 * sound.low) + 0.2 * torn)
        func blend(_ k: (RingLook) -> Double) -> Double { looks.reduce(0) { $0 + k($1.0) * $1.1 } }
        func tint(_ k: (RingLook) -> SIMD3<Double>) -> SIMD3<Double> { looks.reduce(.zero) { $0 + k($1.0) * $1.1 } }
        let body = 0.75 + 0.25 * motion.body.value, thick = blend(\.thick) * radius * body * (1 + (calm ? 0 : 0.22 * pulse + 0.16 * sound.low)) * (1 - 0.3 * show), slant = blend(\.slant), strand = blend(\.strand), depth = blend(\.depth)
        let groove = tint(\.groove), main = tint(\.main), edge = tint(\.edge), glow = 0.94 + 0.12 * sound.low + 0.25 * pulse
        func color(_ c: SIMD3<Double>, _ a: Double = 1) -> Color { Color(red: min(1, max(0, c.x)), green: min(1, max(0, c.y)), blue: min(1, max(0, c.z))).opacity(max(0, a)) }

        // Кольцо приседает вместе с человеком: ниже, шире и площе.
        g.translateBy(x: size.width / 2, y: size.height / 2 + room * 0.2 * squash)
        g.scaleBy(x: 1 + 0.09 * squash, y: 1 - 0.34 * squash)

        if let map, show > 0.02 { draw(map, &g, radius - thick * 0.75, show, main) }

        // Свет вокруг.
        g.drawLayer { l in
            l.addFilter(.blur(radius: thick * 0.75)); l.opacity = (0.34 + 0.2 * pulse + 0.14 * sound.low) * (1 - 0.6 * torn) * (0.35 + 0.65 * max(motion.dim, motion.lit.value))
            l.stroke(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)), with: .color(color(main)), lineWidth: thick * 1.7)
        }

        let count = 168, gap = 2 * Double.pi / Double(count), solid = min(1, max(0, (strand - 0.4) / 0.5))
        // Кольцо привязано к сторонам света, пока человек крутится: он смотрит вверх экрана, а мир едет вокруг.
        let spin = map.map { ($0.facing - .pi / 2) * show } ?? 0
        let dim = motion.dim
        struct Rib { var a = 0.0, crest = 0.0, size = 0.0 }
        let ribs = (0...count + 1).map { i -> Rib in
            let a = Double(i) * gap + .pi, own = a - spin; var crest = 0.0
            for (k, w) in looks { crest += k.crest(own, t) * w }
            if !calm { crest += 0.07 * sound.high * sin(own * 24 + t * 9) }
            crest = min(1, max(0, crest))
            // Разрыв съедает кольцо от борозд к гребням: остаются лепестки.
            return Rib(a: a, crest: crest, size: thick * max(0, 1 - depth + depth * crest - torn * 0.75))
        }
        func at(_ r: Rib, _ k: Double) -> CGPoint { let d = radius + r.size * cos(k * .pi), b = r.a + slant * (k - 0.5); return CGPoint(x: d * sin(b), y: -d * cos(b)) }
        for i in 0...count {
            let r = ribs[i], n = ribs[i + 1]
            guard r.size > 0.4 || n.size > 0.4 else { continue }
            let lit = light(r.a, map, show), h = r.crest, base = h < 0.5 ? groove + (main - groove) * (h / 0.5) : main + (edge - main) * ((h - 0.5) * 0.7)
            // Поперёк свет падает сверху снаружи: кольцо кажется круглым.
            func tone(_ k: Double) -> Color { color((k < 1 ? groove * (0.5 * (1 - k)) + base * k : base + (edge - base) * (k - 1)) * glow * (dim + 0.06 + (0.94 - dim) * lit), 1) }
            let across = Gradient(stops: [.init(color: tone(0.42), location: 0), .init(color: tone(0.95), location: 0.2), .init(color: tone(1.28), location: 0.36), .init(color: tone(0.85), location: 0.66), .init(color: tone(0.3), location: 1)])
            let shade = GraphicsContext.Shading.linearGradient(across, startPoint: at(r, 0), endPoint: at(r, 1))
            if solid > 0.01 {
                // Чуть заходит на соседнюю прядь, чтобы не было щелей.
                let over = Rib(a: n.a + gap * 0.25, crest: n.crest, size: n.size)
                var p = Path(); p.move(to: at(r, 0)); for k in 1...6 { p.addLine(to: at(r, Double(k) / 6)) }; for k in 0...6 { p.addLine(to: at(over, 1 - Double(k) / 6)) }; p.closeSubpath()
                var layer = g; layer.opacity = solid; layer.fill(p, with: shade)
            }
            if i % 2 == 0 || solid < 0.99 {
                // Светлые нити вдоль прядей.
                var p = Path(); p.move(to: at(r, 0.05)); for k in 1...8 { p.addLine(to: at(r, 0.05 + 0.88 * Double(k) / 8)) }
                let bright = color(edge, (0.16 + 0.44 * h) * (dim + (1 - dim) * lit))
                if solid > 0.01, i % 2 == 0 { var l = g; l.opacity = solid; l.stroke(p, with: .color(bright), lineWidth: 1.1) }
                if solid < 0.99 { var l = g; l.opacity = 1 - solid; l.stroke(p, with: shade, lineWidth: 1.5) }
            }
        }
    }

    /// Насколько горит прядь: на шагах кольцо замыкается сверху по часовой стрелке, на повороте - где уже смотрели.
    private func light(_ a: Double, _ map: Around?, _ show: Double) -> Double {
        let turn = (a / (2 * .pi)).truncatingRemainder(dividingBy: 1), lit = min(1, max(0, (motion.lit.value * 1.03 - turn) / 0.03 + (motion.lit.value >= 0.995 ? 1 : 0)))
        guard let map, show > 0.5, let seen = map.seen else { return lit }
        return sees(map.facing - a, seen, map.facing) ? 1 : 0.12
    }
    private func sees(_ world: Double, _ seen: ClosedRange<Double>, _ facing: Double) -> Bool {
        let mid = (seen.lowerBound + seen.upperBound) / 2, half = (seen.upperBound - seen.lowerBound) / 2 + 0.42
        return half >= .pi || abs(angleDiff(world, mid)) < half
    }

    /// Настоящие дороги вокруг, сверху экрана то, что впереди.
    private func draw(_ m: Around, _ g: inout GraphicsContext, _ radius: Double, _ show: Double, _ main: SIMD3<Double>) {
        let k = radius / Around.reach, c = cos(.pi / 2 - m.facing), s = sin(.pi / 2 - m.facing)
        func put(_ p: P2) -> CGPoint { CGPoint(x: (p.x * c - p.y * s) * k, y: -(p.x * s + p.y * c) * k) }
        g.drawLayer { l in
            l.opacity = show
            l.clip(to: Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)))
            if let seen = m.seen {
                let half = (seen.upperBound - seen.lowerBound) / 2 + 0.42, mid = (seen.lowerBound + seen.upperBound) / 2 - m.facing
                if half < .pi {
                    var pie = Path(); pie.move(to: .zero)
                    for i in 0...40 { let a = mid - half + 2 * half * Double(i) / 40; pie.addLine(to: CGPoint(x: -sin(a) * radius * 1.1, y: -cos(a) * radius * 1.1)) }
                    pie.closeSubpath(); l.clip(to: pie)
                }
            }
            // Луч взгляда.
            var beam = Path(); beam.move(to: .zero); beam.addArc(center: .zero, radius: radius, startAngle: .radians(-.pi / 2 - 0.42), endAngle: .radians(-.pi / 2 + 0.42), clockwise: false); beam.closeSubpath()
            l.fill(beam, with: .radialGradient(Gradient(colors: [.white.opacity(0.2), .white.opacity(0)]), center: .zero, startRadius: 0, endRadius: radius))
            for lane in m.lanes { var p = Path(); p.addLines(lane.points.map(put)); l.stroke(p, with: .color(lane.color), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)) }
            for gate in m.gates { let q = put(gate.at); l.fill(Path(ellipseIn: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10)), with: .color(.white)); l.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(gate.color)) }
        }
        // Человек.
        g.fill(Path(ellipseIn: CGRect(x: -9, y: -9, width: 18, height: 18)), with: .color(.white.opacity(show))); g.fill(Path(ellipseIn: CGRect(x: -6, y: -6, width: 12, height: 12)), with: .color(sun.opacity(show)))
        guard let goal = m.goal else { return }
        // Первые ворота: кружок на своём месте, а если они дальше края, стрелка у края.
        let q = put(goal.at), d = hypot(q.x, q.y), far = d > radius - 20, f = far ? (radius - 24) / max(1, d) : 1, e = CGPoint(x: q.x * f, y: q.y * f)
        if d > 34 { var way = Path(); way.move(to: CGPoint(x: e.x * 16 / hypot(e.x, e.y), y: e.y * 16 / hypot(e.x, e.y))); way.addLine(to: e); g.stroke(way, with: .color(.white.opacity(0.85 * show)), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [2, 8])) }
        g.fill(Path(ellipseIn: CGRect(x: e.x - 15, y: e.y - 15, width: 30, height: 30)), with: .color(.white.opacity(show))); g.stroke(Path(ellipseIn: CGRect(x: e.x - 9, y: e.y - 9, width: 18, height: 18)), with: .color(goal.color.opacity(show)), lineWidth: 5)
    }
}
