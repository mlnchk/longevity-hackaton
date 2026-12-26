import Core
import SwiftUI

extension Program.Kind {
    var verb: String { self == .run ? "Бежим" : "Идём" }
    var icon: String { self == .run ? "figure.run" : "figure.walk" }
}
/// «1 минуту», «3 минуты», «5 минут», «30 секунд».
func span(_ s: Double) -> String {
    let whole = Int(s) % 60 == 0, n = whole ? Int(s) / 60 : Int(s), t = n % 100, o = n % 10, few = (2...4).contains(o) && !(12...14).contains(t), one = o == 1 && t != 11
    return "\(n) " + (whole ? one ? "минуту" : few ? "минуты" : "минут" : one ? "секунду" : few ? "секунды" : "секунд")
}
func minutes(_ s: Double) -> String { String(format: s.truncatingRemainder(dividingBy: 60) == 0 ? "%.0f мин" : "%.1f мин", s / 60).replacingOccurrences(of: ".", with: ",") }

/// Вся программа одной полосой: ходьба низкая, бег высокий и цвета жанра. Пройденное яркое.
struct PlanBar: View {
    let program: Program
    /// 0...1. `nil` на стартовом экране: программа показана целиком.
    var done: Double?
    var tint = Look.hyperpop.tint
    var body: some View {
        GeometryReader { box in
            let gap: CGFloat = 3, room = box.size.width - gap * CGFloat(program.legs.count - 1)
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(Array(program.legs.enumerated()), id: \.offset) { i, leg in
                    let before = program.legs.prefix(i).reduce(0) { $0 + $1.seconds }, part = done.map { min(1, max(0, ($0 * program.seconds - before) / leg.seconds)) } ?? 1, tint = leg.kind == .run ? Color(uiColor: tint) : Color.white
                    RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.32)).overlay(alignment: .leading) { GeometryReader { b in Rectangle().fill(tint).frame(width: b.size.width * part) } }.clipShape(.rect(cornerRadius: 4))
                        .frame(width: room * leg.seconds / program.seconds, height: box.size.height * (leg.kind == .run ? 1 : 0.45))
                }
            }.frame(maxHeight: .infinity, alignment: .bottom)
        }.accessibilityHidden(true)
    }
}
/// Ряд кнопок, выбрана одна.
struct Choice<T: Hashable>: View {
    let items: [(id: T, title: String, note: String)]
    @Binding var pick: T
    var body: some View {
        HStack(spacing: Gap.tight) {
            ForEach(items, id: \.id) { x in
                let on = x.id == pick
                Button { pick = x.id } label: {
                    VStack(spacing: 0) { Text(x.title).font(.text(17, .heavy)); Text(x.note).font(.text(17, .medium)).opacity(0.8) }
                        .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, Gap.tight).frame(maxWidth: .infinity, minHeight: 56).foregroundStyle(on ? night : .white).background(on ? .white : key, in: .rect(cornerRadius: Corner.button)).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
/// Программа до старта: свободный бег или план, его видно целиком.
struct PlanPicker: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        VStack(alignment: .leading, spacing: Gap.small) {
            Choice(items: [("", "Свободно", "без плана")] + Program.all.map { ($0.id, $0.name, minutes($0.seconds)) }, pick: Binding { m.plan?.id ?? "" } set: { id in m.plan = Program.all.first { $0.id == id } })
            if let p = m.plan { PlanBar(program: p).frame(height: 14).accessibilityElement().accessibilityLabel(p.about) }
        }
    }
}
/// Режим музыки до старта: имя и одна строка о том, что ей управляет.
struct ModePicker: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        @Bindable var m = m
        VStack(alignment: .leading, spacing: Gap.small) {
            Choice(items: MusicMode.allCases.map { ($0, "\($0.rawValue)", $0.title) }, pick: $m.mode)
            Text(m.mode.about + (m.mode == .motion ? ". Жанр: \(m.taste.title)" : "")).font(.text(17, .medium)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
        }
    }
}
/// Крупная надпись при смене отрезка.
struct Caption: View {
    @Environment(RunModel.self) private var m
    let title: String, note: String?, run: Bool
    var body: some View {
        VStack(spacing: 2) { Text(title).font(.big(38)).minimumScaleFactor(0.6).lineLimit(1); if let note { Text(note).font(.text(24)) } }
            .foregroundStyle(run ? night : .white).frame(maxWidth: .infinity).padding(.horizontal, Gap.wide).padding(.vertical, Gap.wide).background(run ? m.genre.color : night, in: .rect(cornerRadius: Corner.panel))
    }
}
/// Метка над воротами, с которых начнётся бег. Стоит в кадре по углу до ворот, у края показывает, куда повернуть.
struct StartTag: View {
    @Environment(RunModel.self) private var m
    /// Тангенс половины угла камеры по ширине кадра 3:4.
    private static let view = 0.48
    var body: some View {
        let _ = m.place
        GeometryReader { box in
            if let at = m.startSpot, m.caption == nil, m.toast == nil {
                let b = m.bearing(to: at), w = box.size.width, x = abs(b) < 1.3 ? w / 2 * (1 + tan(b) / Self.view) : b > 0 ? w * 2 : -w, inside = min(w - 84, max(84, x))
                VStack(spacing: 0) {
                    HStack(spacing: Gap.tight) { if x < 40 { Image(systemName: "arrow.left") }; Image(systemName: "figure.run"); Text("Старт бега"); if x > w - 40 { Image(systemName: "arrow.right") } }.font(.text(19, .heavy)).padding(.horizontal, Gap.edge).padding(.vertical, Gap.small).background(.white, in: .capsule)
                    if x == inside { Image(systemName: "arrowtriangle.down.fill").font(.text(17)).foregroundStyle(.white).offset(y: -3) }
                }.foregroundStyle(night).fixedSize().position(x: inside, y: 26).animation(.linear(duration: 0.12), value: inside)
            }
        }.frame(height: 60).allowsHitTesting(false).accessibilityHidden(true)
    }
}
