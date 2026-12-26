import Core
import SwiftUI

/// Край кнопки повторяет край арки своего жанра. Складки одного размера у любой кнопки: шире кнопка - больше складок.
struct GenreShape: Shape {
    let genre: Genre
    /// Насколько складки выросли от нажатия, 0...1.
    var swell: CGFloat = 0
    var animatableData: CGFloat { get { swell } set { swell = newValue } }

    /// Длина и глубина складки в точках и её профиль: 0 - впадина, 1 - гребень, гребень посередине.
    private var fold: (length: CGFloat, depth: CGFloat, rise: (CGFloat) -> CGFloat) {
        switch genre {
        case .funk: (30, 5.5, { 0.5 - 0.5 * cos($0 * 2 * .pi) })
        case .hyperpop: (18, 5.5, { pow(sin($0 * .pi), 0.7) })
        case .industrialRock: (12.5, 6.5, { 1 - abs($0 * 2 - 1) })
        // Виток каната: долго поднимается и мягко ныряет под следующий.
        case .orchestral: (17, 3.2, { let t = $0 < 0.72 ? $0 / 0.72 : (1 - $0) / 0.28; return t * t * (3 - 2 * t) })
        case .garageRock: (8, 3, { min(1, max(0, 0.5 - 0.85 * cos($0 * 2 * .pi))) })
        }
    }
    func path(in box: CGRect) -> Path {
        let f = fold, inset: CGFloat = 3.5, r = max(1, min(box.width, box.height) / 2 - inset), side = max(0, box.width - inset * 2 - r * 2), wall = max(0, box.height - inset * 2 - r * 2)
        let arc = r * .pi / 2, around = 2 * (side + wall) + 4 * arc, count = max(2, (around / f.length / 2).rounded()) * 2, steps = genre == .industrialRock ? 2 : 16, depth = f.depth * (1 + 0.55 * swell)
        // Складок чётное число, чтобы низ повторял верх. У шипа только вершина и впадина: стороны остаются прямыми и на закруглении.
        // Точка тела кнопки и направление наружу в `s` точках от середины верхнего края.
        func edge(_ s: CGFloat) -> (CGPoint, CGVector) {
            var s = s + side / 2; if s >= around { s -= around }
            let a = CGPoint(x: box.midX - side / 2, y: box.midY - wall / 2), b = CGPoint(x: box.midX + side / 2, y: box.midY + wall / 2)
            for (line, from, turn) in [(side, CGPoint(x: a.x, y: a.y), 0.0), (wall, CGPoint(x: b.x, y: a.y), 1), (side, CGPoint(x: b.x, y: b.y), 2), (wall, CGPoint(x: a.x, y: b.y), 3)] {
                let t = turn * .pi / 2, along = CGVector(dx: cos(t), dy: sin(t)), out = CGVector(dx: sin(t), dy: -cos(t))
                if s <= line { return (CGPoint(x: from.x + along.dx * s + out.dx * r, y: from.y + along.dy * s + out.dy * r), out) }
                s -= line
                if s <= arc { let q = t + s / r, o = CGVector(dx: sin(q), dy: -cos(q)); return (CGPoint(x: from.x + along.dx * line + o.dx * r, y: from.y + along.dy * line + o.dy * r), o) }
                s -= arc
            }
            return edge(0)
        }
        var p = Path()
        for i in 0..<Int(count) * steps {
            // Первый гребень ровно посередине сверху: рисунок симметричен и замыкается без шва.
            let u = CGFloat(i) / CGFloat(steps), k = f.rise((u + 0.5).truncatingRemainder(dividingBy: 1)), (at, out) = edge(u / count * around), d = depth * (k - 0.5)
            let q = CGPoint(x: at.x + out.dx * d, y: at.y + out.dy * d); if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath(); return p
    }
}

/// Кнопка жанра: на главном экране, на бегу и в знакомстве одна и та же.
struct GenreChip: View {
    @Environment(\.accessibilityReduceMotion) private var calm
    let genre: Genre, title: String, on: Bool, ink: Color, fill: Color
    /// Значок у невыбранной. У выбранной всегда галочка.
    var off = "plus", offInk: Color?
    /// Звучит прямо сейчас: вместо галочки волна.
    var playing = false
    /// Сколько раз кнопка отказала. Каждый отказ - короткая дрожь.
    var refused = 0
    var font = Font.text(19, .heavy)
    let tap: () -> Void
    var body: some View {
        Button(action: tap) {
            HStack(spacing: 5) { Image(systemName: playing ? "waveform" : on ? "checkmark" : off).font(.system(size: 13, weight: .black)).frame(width: 15).foregroundStyle(on || playing ? ink : offInk ?? ink); Text(title).font(font).lineLimit(1).fixedSize() }
                .foregroundStyle(ink).padding(.leading, 13).padding(.trailing, 17).frame(minHeight: 50)
        }.buttonStyle(Fold(genre: genre, fill: fill, calm: calm)).modifier(Shake(times: calm ? 0 : CGFloat(refused))).animation(.linear(duration: 0.28), value: refused)
            .accessibilityLabel(title).accessibilityValue(playing ? "Playing now" : "").accessibilityAddTraits(on ? .isSelected : [])
    }
    private struct Shake: GeometryEffect {
        var times: CGFloat
        var animatableData: CGFloat { get { times } set { times = newValue } }
        func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: 5 * sin(times * 6 * .pi), y: 0)) }
    }
    /// Под пальцем складки вырастают и тут же садятся обратно.
    private struct Fold: ButtonStyle {
        let genre: Genre, fill: Color, calm: Bool
        func makeBody(configuration c: Configuration) -> some View {
            c.label.background(GenreShape(genre: genre, swell: c.isPressed && !calm ? 1 : 0).fill(fill)).contentShape(.rect).opacity(c.isPressed && calm ? 0.75 : 1)
                .animation(calm ? nil : c.isPressed ? .easeOut(duration: 0.08) : .spring(duration: 0.22, bounce: 0.45), value: c.isPressed)
        }
    }
}
