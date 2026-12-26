import Core
import SwiftUI

/// Минуты и секунды на километр: «5:42 /km».
func paceText(_ s: Double) -> String { let t = Int(s.rounded()); return String(format: "%d:%02d /km", t / 60, t % 60) }

/// Пробежка столбиками: один от арки до арки. Шире - дольше, выше - быстрее, цвет жанра. Подписан только самый быстрый.
/// Сыгранное яркое, остальное тёмное, а пока запись не трогали, ярко всё. Нажатие переносит в начало отрезка, палец по графику ведёт запись.
struct PaceChart: View {
    static let height: CGFloat = 76, label: CGFloat = 24
    let sections: [RunLog.Section], time: Double
    /// Палец поставил запись на эту секунду.
    var seek: (Double) -> Void = { _ in }, touch: (Bool) -> Void = { _ in }
    @State private var held = false
    var body: some View {
        GeometryReader { box in
            let c = PaceBars(sections, width: box.size.width, height: Self.height), best = RunLog.fastest(sections)
            ZStack(alignment: .topLeading) {
                ForEach(c.bars.indices, id: \.self) { i in
                    let b = c.bars[i], s = sections[i], part = time > 0 ? min(1, max(0, (time - s.start) / max(0.01, s.duration))) : 1
                    Rectangle().fill(s.genre.color.opacity(0.45)).overlay(alignment: .leading) { Rectangle().fill(s.genre.color).frame(width: b.width * part) }
                        .frame(width: b.width, height: b.height).clipShape(.rect(cornerRadius: min(8, b.width / 2 - 0.5, b.height / 2)))
                        .offset(x: b.x, y: Self.label + Self.height - b.height)
                }
                Capsule().fill(.white).frame(width: 5, height: Self.height + 10).offset(x: c.x(at: time) - 2.5, y: Self.label - 5)
                if let best, let pace = sections[best].pace {
                    Text(paceText(pace)).font(.text(15, .bold)).monospacedDigit().fixedSize().frame(width: 76)
                        .offset(x: min(box.size.width - 76, max(0, c.bars[best].x + c.bars[best].width / 2 - 38)), y: -2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if !held { held = true; touch(true) }
                    if abs(v.translation.width) > 6 { seek(c.time(at: v.location.x)) }
                }
                .onEnded { v in
                    if abs(v.translation.width) <= 6, let i = c.bar(at: v.location.x) { seek(sections[i].start) }
                    held = false; touch(false)
                })
        }.frame(height: Self.label + Self.height + 5)
    }
}
