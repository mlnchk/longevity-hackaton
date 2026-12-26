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

/// Вся программа одной полосой: ходьба низкая, бег высокий и жёлтый. Пройденное яркое.
struct PlanBar: View {
    let program: Program
    /// 0...1. `nil` на стартовом экране: программа показана целиком.
    var done: Double?
    var body: some View {
        GeometryReader { box in
            let gap: CGFloat = 3, room = box.size.width - gap * CGFloat(program.legs.count - 1)
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(Array(program.legs.enumerated()), id: \.offset) { i, leg in
                    let before = program.legs.prefix(i).reduce(0) { $0 + $1.seconds }, part = done.map { min(1, max(0, ($0 * program.seconds - before) / leg.seconds)) } ?? 1, tint = leg.kind == .run ? sun : Color.white
                    RoundedRectangle(cornerRadius: 4).fill(tint.opacity(0.32)).overlay(alignment: .leading) { GeometryReader { b in Rectangle().fill(tint).frame(width: b.size.width * part) } }.clipShape(.rect(cornerRadius: 4))
                        .frame(width: room * leg.seconds / program.seconds, height: box.size.height * (leg.kind == .run ? 1 : 0.45))
                }
            }.frame(maxHeight: .infinity, alignment: .bottom)
        }.accessibilityHidden(true)
    }
}
/// Выбор до старта: свободный бег или программа, её видно целиком.
struct PlanPicker: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        VStack(alignment: .leading, spacing: Gap.small) {
            HStack(spacing: Gap.tight) {
                ForEach([nil] + Program.all.map(Optional.some), id: \.?.id) { p in
                    let on = m.plan == p
                    Button { m.plan = p } label: {
                        VStack(spacing: 1) { Text(p?.name ?? "Свободно").font(.text(15, .bold)); Text(p.map { minutes($0.seconds) } ?? "без плана").font(.text(14, .medium)) }
                            .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, Gap.tight).frame(maxWidth: .infinity, minHeight: 50).foregroundStyle(on ? .black : .white).background(on ? .white : Faint.fill, in: .rect(cornerRadius: Corner.slot)).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if let p = m.plan { PlanBar(program: p).frame(height: 18); Text(p.about).font(.text(15, .medium)).lineLimit(1).minimumScaleFactor(0.8) }
        }
    }
}
/// Программа на бегу: что делаем, сколько осталось, что дальше.
struct PlanRow: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        if let c = m.coach {
            VStack(spacing: Gap.tight) {
                HStack(alignment: .center, spacing: Gap.small) {
                    if let leg = c.leg {
                        HStack(spacing: Gap.tight) { Image(systemName: leg.kind.icon); Text(leg.kind.verb); if !(c.left == 0) { Text(countdown(c.left.rounded(.up))).monospacedDigit() } }.font(.wide(21, .heavy)).foregroundStyle(leg.kind == .run ? sun : .white)
                        Spacer(minLength: 0); Text(next(c)).font(.text(17, .bold)).foregroundStyle(c.start == nil ? Faint.text : sun)
                    } else { Text("Программа пройдена").font(.wide(19, .heavy)); Spacer(minLength: 0) }
                }.lineLimit(1).minimumScaleFactor(0.7)
                PlanBar(program: c.program, done: c.progress).frame(minHeight: 14, maxHeight: 24)
            }.accessibilityElement(children: .combine)
        }
    }
    private func next(_ c: Coach) -> String {
        if c.waiting { return "Стоишь, время ждёт" }
        if let s = c.start { return "Бег с ворот, \(Int(s.metres)) м" }
        return c.next.map { "потом \($0.kind == .run ? "бег" : "шаг") \($0.seconds < 60 ? "\(Int($0.seconds)) с" : minutes($0.seconds))" } ?? "последний отрезок"
    }
}
/// Крупная надпись при смене отрезка.
struct Caption: View {
    let title: String, note: String?, run: Bool
    var body: some View {
        VStack(spacing: 2) { Text(title).font(.wide(32, .black)).minimumScaleFactor(0.6).lineLimit(1); if let note { Text(note).font(.text(19, .bold)) } }
            .foregroundStyle(run ? .black : .white).frame(maxWidth: .infinity).padding(.horizontal, Gap.wide).padding(.vertical, Gap.wide).background(run ? sun : night, in: .rect(cornerRadius: Corner.card))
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
                    HStack(spacing: Gap.tight) { if x < 40 { Image(systemName: "arrow.left") }; Image(systemName: "figure.run"); Text("Старт бега"); if x > w - 40 { Image(systemName: "arrow.right") } }.font(.text(18, .heavy)).padding(.horizontal, Gap.edge).padding(.vertical, Gap.small).background(sun, in: .capsule)
                    if x == inside { Image(systemName: "arrowtriangle.down.fill").font(.text(17)).foregroundStyle(sun).offset(y: -3) }
                }.foregroundStyle(.black).fixedSize().position(x: inside, y: 26).animation(.linear(duration: 0.12), value: inside)
            }
        }.frame(height: 60).allowsHitTesting(false).accessibilityHidden(true)
    }
}
