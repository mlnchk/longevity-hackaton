import Core
import simd
import SwiftUI

/// Кольцо знакомства говорит на языке арок: тот же край жанра, плоский цвет и чёрные прорези вместо светотени.
struct RingLook {
    /// Сколько складок и на сколько впадина ниже гребня, в долях радиуса.
    var folds: Double, depth: Double
    /// Дырка в долях радиуса. Наклон прорези в радианах, `nil` - прорезей нет. Скорость, с которой ползут складки.
    var hole: Double, slant: Double?, drift: Double
    var main: SIMD3<Double>, bed: SIMD3<Double>
    /// Профиль складки: `x` 0 - гребень, 0.5 - впадина.
    var rise: (Double) -> Double

    static let plain = RingLook(folds: 7, depth: 0.07, hole: 0.8, slant: 0.2, drift: 0.25, main: rgb(sunPaint), bed: [0.3, 0.2, 0.02], rise: petal)
    static func petal(_ x: Double) -> Double { abs(cos(x * .pi)) }
    static func rgb(_ c: UIColor) -> SIMD3<Double> { var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; c.getRed(&r, green: &g, blue: &b, alpha: &a); return [r, g, b] }
    /// Положение на складке, 0..<1.
    func fold(_ a: Double, _ t: Double) -> Double { let x = (folds * a - drift * t) / (2 * .pi); return x - x.rounded(.down) }
}
private let sunPaint = UIColor(red: 1, green: 0.78, blue: 0.15, alpha: 1)
extension Genre {
    /// Складок и глубины столько же, сколько у кольца этого жанра на карте (`Look.shape`), цвета оттуда же.
    static let ringLooks: [Genre: RingLook] = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.ringLook) })
    private var ringLook: RingLook {
        let main = RingLook.rgb(look.tint), bed = RingLook.rgb(look.bed), funk = self == .funk
        switch look.shape {
        case .petals(let n): return RingLook(folds: Double(n), depth: 0.2, hole: 0.6, slant: funk ? 0.32 : 0, drift: funk ? 0.35 : 0.9, main: main, bed: bed, rise: RingLook.petal)
        case .spikes(let n): return RingLook(folds: Double(n), depth: 0.32, hole: 0.55, slant: nil, drift: 0.12, main: main, bed: bed) { x in
            // Стороны шипа прямые, поэтому радиус вдоль них меняется не равномерно.
            let low = 0.68, all = Double.pi / Double(n), a = min(x, 1 - x) * 2 * all; return (low * sin(all) / (sin(a) + low * sin(all - a)) - low) / (1 - low)
        }
        case .teeth(let n): return RingLook(folds: Double(n), depth: 0.13, hole: 0.6, slant: nil, drift: 2.4, main: main, bed: bed) { min(1, max(0, 0.5 + 0.85 * cos($0 * 2 * .pi))) }
        case .rope: return RingLook(folds: 12, depth: 0.05, hole: 0.6, slant: 0.5, drift: 0.22, main: main, bed: bed, rise: RingLook.petal)
        }
    }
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
    private var mix = [Spring](repeating: Spring(0, response: 0.42), count: Genre.allCases.count + 1), last = 0.0, tornAt = -10.0
    private(set) var time = 0.0
    /// Яркость ещё не горящей части. На выборе жанра цвет должен быть виден сразу.
    var dim = 0.1
    var taste: Genre? { didSet { for i in mix.indices { mix[i].goal = i == (taste.map { Genre.allCases.firstIndex(of: $0)! + 1 } ?? 0) ? 1 : 0 } } }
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
        let all = [RingLook.plain] + Genre.allCases.map { Genre.ringLooks[$0]! }, w = mix.map { max(0, $0.value) }, sum = max(0.001, w.reduce(0, +))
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
    /// На шаге и разрыве кольцо выходит за рамку, иначе его обрезает ровной линией.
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
        func blend(_ k: (RingLook) -> Double) -> Double { looks.reduce(0) { $0 + k($1.0) * $1.1 } }
        func tint(_ k: (RingLook) -> SIMD3<Double>) -> SIMD3<Double> { looks.reduce(.zero) { $0 + k($1.0) * $1.1 } }
        func color(_ c: SIMD3<Double>) -> Color { Color(red: min(1, max(0, c.x)), green: min(1, max(0, c.y)), blue: min(1, max(0, c.z))) }
        // Запас по краям: на шаге и разрыве кольцо растёт.
        let room = max(20, min(size.width, size.height) / 2 - Self.halo), radius = room * 0.86 * (1 + (calm ? 0 : 0.055 * pulse + 0.03 * sound.low) + 0.16 * torn)
        // Чем дольше человек двигается, тем толще кольцо. Вокруг карты оно тоньше.
        let hole = radius * (1 - (1 - blend(\.hole)) * (0.75 + 0.25 * motion.body.value) * (1 - 0.3 * show) * (1 - 0.35 * torn)), deep = calm ? 1 : 1 + 0.25 * pulse + 0.5 * sound.low

        // Кольцо приседает вместе с человеком: ниже, шире и площе.
        g.translateBy(x: size.width / 2, y: size.height / 2 + room * 0.2 * squash)
        g.scaleBy(x: 1 + 0.09 * squash, y: 1 - 0.34 * squash)

        if let map, show > 0.02 { draw(map, &g, hole - 6, show) }

        // Кольцо привязано к сторонам света, пока человек крутится: он смотрит вверх экрана, а мир едет вокруг.
        // Углы здесь от верха экрана по часовой стрелке.
        let spin = map.map { ($0.facing - .pi / 2) * show } ?? 0
        func at(_ a: Double, _ d: Double) -> CGPoint { CGPoint(x: d * sin(a), y: -d * cos(a)) }
        var ring = Path(); let n = 720
        ring.addLines((0..<n).map { i in
            let a = Double(i) / Double(n) * 2 * .pi, down = looks.reduce(0.0) { $0 + $1.0.depth * (1 - $1.0.rise($1.0.fold(a - spin, t))) * $1.1 }
            return at(a, radius * (1 - down * deep))
        }); ring.closeSubpath(); ring.addEllipse(in: CGRect(x: -hole, y: -hole, width: hole * 2, height: hole * 2))
        // Две плоские краски: тёмная подложка жанра и его цвет там, где кольцо уже горит. На шаге цвет светлее.
        let main = tint(\.main), bed = tint(\.bed), fill = FillStyle(eoFill: true)
        g.fill(ring, with: .color(color(bed + (main - bed) * max(0, motion.dim - 0.1))), style: fill)
        var lit = g; if let pie = burning(map, show, radius * 1.3) { lit.clip(to: pie) }
        lit.fill(ring, with: .color(color(main + (SIMD3(repeating: 1) - main) * min(0.35, max(0, calm ? 0 : 0.3 * pulse)))), style: fill)
        // Прорези по бороздам, как чёрная обводка у колец на карте. Разрыв раздвигает их: остаются лепестки.
        for (k, w) in looks {
            // Прорезь кончается ровно во впадине. При разрыве она выпрямляется, и лепесток остаётся целым.
            var cuts = Path(); let slant = (k.slant ?? 0) * (1 - torn), line = radius * ((k.slant == nil ? 0 : 0.035) + torn * 2.6 / k.folds) * w, end = radius * (torn > 0.02 ? 1.1 : 1 - k.depth * deep) + line * 0.6
            guard line > 0.3 else { continue }
            for i in 0..<Int(k.folds) {
                let a = (2 * .pi * (Double(i) + 0.5) + k.drift * t) / k.folds + spin
                cuts.move(to: at(a - slant, hole * (0.98 - 0.1 * torn))); cuts.addQuadCurve(to: at(a, end), control: at(a - slant * 0.75, (hole + end) / 2))
            }
            g.stroke(cuts, with: .color(night), lineWidth: line)
        }
    }

    /// Какая часть кольца горит: на шагах оно замыкается сверху по часовой стрелке, на повороте - где уже смотрели. `nil` - всё.
    private func burning(_ map: Around?, _ show: Double, _ r: Double) -> Path? {
        var from = 0.0, to = 2 * .pi * min(1, max(0, motion.lit.value))
        if let map, show > 0.5, let seen = map.seen {
            let half = (seen.upperBound - seen.lowerBound) / 2 + 0.42, mid = map.facing - (seen.lowerBound + seen.upperBound) / 2; from = mid - half; to = mid + half
        }
        guard to - from < 2 * .pi * 0.995 else { return nil }
        var pie = Path(); pie.move(to: .zero); for i in 0...60 { let a = from + (to - from) * Double(i) / 60; pie.addLine(to: CGPoint(x: r * sin(a), y: -r * cos(a))) }; pie.closeSubpath(); return pie
    }

    /// Настоящие дороги вокруг, сверху экрана то, что впереди.
    private func draw(_ m: Around, _ g: inout GraphicsContext, _ radius: Double, _ show: Double) {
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
        g.fill(Path(ellipseIn: CGRect(x: e.x - 15, y: e.y - 15, width: 30, height: 30)), with: .color(.white.opacity(show))); g.stroke(Path(ellipseIn: CGRect(x: e.x - 9, y: e.y - 9, width: 18, height: 18)), with: .color((goal.color == .white ? night : goal.color).opacity(show)), lineWidth: 5)
    }
}
