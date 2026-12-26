import Core
import SwiftUI

/// Пробежка: сверху камера, под ней карта, в самом низу всегда на одном месте пульт: метры и стрелка к арке, под ними время, путь, голос и стоп. Верх пульта чёрный, пока идём, и цвета жанра, пока бежим.
struct RunView: View {
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var map = MapCamera()
    /// На сколько палец сдвинул панель вниз.
    @State private var pull: CGFloat = 0
    @State private var bar: CGFloat = 190
    var body: some View {
        GeometryReader { box in
            let safe = box.safeAreaInsets, height = box.size.height + safe.top + safe.bottom, level = m.panel.level
            // Кадр камеры 3:4 на всю ширину, чуть больше половины экрана остаётся карте и полосе под ней.
            let lens = box.size.width * 4 / 3, full = height - max(58, safe.top)
            let sizes: [Panel.Level: CGFloat] = [.mid: height * 0.58, .top: full]
            let shown = m.panel.locked ? full : min(full, max(sizes[.mid]!, sizes[level]! - pull))
            ZStack(alignment: .top) {
                night
                // Сверху и снизу кадр срезан поровну: дорога остаётся в середине.
                if m.canSee { WorldView(model: m, lens: m.lens).frame(height: lens).offset(y: min(0, max(height * 0.4, height - shown) - lens) / 2).animation(move, value: level).opacity(m.lens == .live ? 1 : 0).animation(.easeOut(duration: 0.25), value: m.lens) }
                ZStack(alignment: .top) {
                    GameMap(mode: .run, camera: map, bottom: full - shown + bar, top: PanelGrip.height)
                        .overlay(alignment: .bottom) { MapTools(map: map).padding(.bottom, full - shown + bar + Gap.edge) }
                    if !m.panel.locked {
                        PanelGrip(pull: $pull) { end in
                            let want = sizes[level]! - end, next = Panel.Level.allCases.min { abs(sizes[$0]! - want) < abs(sizes[$1]! - want) }!
                            withAnimation(move) { m.pull(to: next); pull = 0 }
                        }
                    }
                }
                .frame(height: full, alignment: .top).background(night)
                .clipShape(.rect(topLeadingRadius: Corner.panel, topTrailingRadius: Corner.panel)).offset(y: height - shown).animation(move, value: level)
                RunBar(bottom: safe.bottom).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bar = $0 }.frame(maxHeight: .infinity, alignment: .bottom)
                // Когда карта почти во весь экран, сообщения ложатся под ручку.
                Messages().padding(.top, level == .top ? PanelGrip.height : 0).frame(maxWidth: .infinity).padding(.horizontal, Gap.edge).padding(.top, max(62, safe.top))
                Flash(count: m.flash.count, color: m.flash.genre.color).id(m.flash.count)
            }.frame(height: height).ignoresSafeArea()
        }.foregroundStyle(.white).statusBarHidden()
    }
    /// «Уменьшение движения»: панель сразу стоит на месте.
    private var move: Animation? { calm ? nil : .spring(response: 0.35, dampingFraction: 0.86) }
}
/// Ручка на верхнем краю карты: за неё тянут панель.
struct PanelGrip: View {
    static let height: CGFloat = 44
    @Environment(RunModel.self) private var m
    @Binding var pull: CGFloat
    let drop: (CGFloat) -> Void
    /// Сбрасывается и тогда, когда жест оборвала система.
    @GestureState private var touching = false
    var body: some View {
        Capsule().fill(.white).frame(width: 36, height: 5).padding(2).background(night, in: .capsule).padding(.top, 6)
            .frame(width: 200, height: Self.height, alignment: .top).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global).updating($touching) { _, on, _ in on = true }.onChanged { v in pull = v.translation.height }.onEnded { v in drop(v.predictedEndTranslation.height) })
            .onChange(of: touching) { m.pulling = touching; if !touching, pull != 0 { drop(pull) } }
            .accessibilityElement().accessibilityLabel("Map size").accessibilityIdentifier("panel")
            .accessibilityAdjustableAction { d in m.pull(to: d == .increment ? .top : .mid) }
    }
}
/// Стрелка к следующей арке на её же форме: край и цвет говорят, какой там жанр, поэтому слов нет.
struct GateArrow: View {
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm
    /// Угол копится без скачка через полный оборот.
    @State private var angle = 0.0
    var body: some View {
        let g = m.ahead?.gate
        ZStack {
            Circle().fill(night)
            if let g, !g.surprise { Edge(shape: g.genre.look.shape).fill(g.genre.color).padding(4) } else { Circle().fill(.white).padding(4) }
            Image(systemName: "arrow.up").font(.system(size: 33, weight: .black)).foregroundStyle(night).rotationEffect(.radians(-angle)).animation(calm ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: angle)
            if g?.surprise == true { Text("?").font(.big(17)).foregroundStyle(.white).frame(width: 26, height: 26).background(night, in: .circle).overlay(Circle().stroke(.white, lineWidth: 2)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing) }
        }.frame(width: 72, height: 72).onChange(of: m.turn, initial: true) { angle += remainder((m.turn ?? 0) - angle, 2 * .pi) }
    }
    private struct Edge: Shape {
        let shape: Look.Shape
        func path(in r: CGRect) -> Path { GameMap.outline(shape).applying(CGAffineTransform(translationX: r.midX, y: r.midY).scaledBy(x: r.width / 2, y: r.height / 2)) }
    }
}
/// Пустое поле слева внутри первой буквы. У крупной «1» оно заметное, и без поправки строки не стоят на одной линии.
enum Ink {
    static func left(_ t: String, _ f: UIFont) -> CGFloat {
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: String(t.prefix(1)), attributes: [.font: f]))
        return CTLineGetBoundsWithOptions(l, .useGlyphPathBounds).minX
    }
}
struct StopButton: View {
    @Environment(RunModel.self) private var m
    @State private var sure = false
    var body: some View {
        Button { if sure { m.finish() } else { sure = true; Task { try? await Task.sleep(for: .seconds(3)); sure = false } } } label: {
            Group { if sure { Text("Finish?").font(.text(18, .heavy)).padding(.horizontal, Gap.wide) } else { Image(systemName: "stop.fill").font(.text(22, .bold)) } }
                .foregroundStyle(sure ? night : .white).frame(minWidth: 56, minHeight: 56).background(sure ? Color.white : key, in: .capsule).contentShape(.capsule)
        }.buttonStyle(.plain).fixedSize().accessibilityLabel(sure ? "Finish the run?" : "Finish")
    }
}
/// Пульт внизу экрана: сколько метров до арки и куда бежать, под ними время, путь, голос и стоп. Стоит на месте, где бы ни была карта.
/// Долгое нажатие на метры открывает дев-меню, на время показывает и прячет кнопки темпа.
struct RunBar: View {
    let bottom: CGFloat
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        VStack(spacing: 0) {
            way
            HStack(spacing: Gap.small) { totals; VoiceButton(); StopButton() }.padding(.horizontal, Gap.side).padding(.top, Gap.edge).padding(.bottom, max(Gap.wide, bottom - 6)).background(night)
        }
        // Проверочный ряд висит над пультом поверх карты: место под него не выделяем, поэтому экран с ним и без него одинаковый.
        .overlay(alignment: .top) {
            if m.pacing { PaceRow(picked: m.simulated ? m.cadence : nil) { m.pace($0) }.padding(.horizontal, Gap.side).padding(.bottom, Gap.edge).alignmentGuide(.top) { $0[.bottom] }.transition(.opacity) }
        }
    }
    private var way: some View {
        let _ = m.place
        let run = m.racing, far = m.ahead.map { "\(Int($0.distance)) m" } ?? "Go!"
        return HStack(spacing: Gap.edge) {
            Text(far).font(.big(60)).tracking(-2.4).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).padding(.leading, -Ink.left(far, .monospacedDigitSystemFont(ofSize: 60, weight: .heavy)))
                .frame(maxWidth: .infinity, alignment: .leading)
            GateArrow()
        }
        .padding(.horizontal, Gap.side).padding(.vertical, Gap.small).foregroundStyle(run ? night : .white)
        .background { ZStack { night; m.genre.color.scaleEffect(y: run ? 1 : 0, anchor: .bottom).animation(calm ? .easeOut(duration: 0.2) : .easeOut(duration: run ? 0.35 : 0.5), value: run).animation(.easeOut(duration: 0.35), value: m.genre) } }
        .contentShape(.rect).simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in m.tuning = true })
        .accessibilityElement().accessibilityLabel(m.ahead.map { "\(Int($0.distance)) metres to " + ($0.gate.surprise ? "a surprise" : $0.gate.genre.title) } ?? "Arches pop up ahead")
    }
    private var totals: some View {
        let _ = m.place
        let time = countdown(Double(m.seconds)), path = km(m.run?.distance ?? 0) + (m.bySteps ? ", by steps" : "")
        return VStack(alignment: .leading, spacing: -2) {
            HStack(spacing: Gap.small) {
                Text(time).font(.big(32)).padding(.leading, -Ink.left(time, .monospacedDigitSystemFont(ofSize: 32, weight: .heavy)))
                // Темп из ключа запуска: кнопок не видно, но музыка идёт не от датчиков.
                if m.simulated, !m.pacing { Text("SIM \(Int(m.cadence))").font(.text(14, .heavy)).foregroundStyle(night).padding(.horizontal, 8).padding(.vertical, 3).background(sun, in: .capsule).accessibilityLabel("Simulated pace, \(Int(m.cadence)) steps per minute") }
            }
            Text(path).font(.text(19)).padding(.leading, -Ink.left(path, .monospacedDigitSystemFont(ofSize: 19, weight: .semibold)))
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).contentShape(.rect).simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in flip() })
            .accessibilityElement(children: .combine).accessibilityAction(named: m.pacing ? "Hide pace buttons" : "Show pace buttons") { flip() }
    }
    private func flip() { withAnimation(calm ? nil : .easeOut(duration: 0.2)) { m.pacing.toggle() }; UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
}
/// Короткие сообщения и причина, по которой арок не видно.
struct Messages: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        VStack(spacing: Gap.small) {
            if let t = m.toast { Text(t).font(.big(22)).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.vertical, Gap.edge).background(night, in: .rect(cornerRadius: 26)).transition(.scale(scale: 0.9).combined(with: .opacity)) }
            VoiceCaption()
            if let h = m.hint { Text(h).font(.text(17, .bold)).multilineTextAlignment(.center).foregroundStyle(night).padding(.horizontal, Gap.wide).padding(.vertical, Gap.small).background(.white, in: .rect(cornerRadius: Corner.button)) }
        }.animation(.spring(duration: 0.35), value: m.toast).allowsHitTesting(false)
    }
}
/// Низ карты: атрибуция, возврат к бегуну, выбранная арка.
struct MapTools: View {
    @Environment(RunModel.self) private var m
    let map: MapCamera
    var body: some View {
        @Bindable var m = m
        VStack(spacing: Gap.small) {
            HStack(alignment: .bottom) { Credit(); Spacer(); if !map.follow { Button { map.recenter() } label: { Round(icon: "location.fill") }.accessibilityLabel("Back to me") } }
            if m.target != nil { TargetCard() }
            #if DEBUG
            if m.isDemo { HStack { Text("\(Int(m.demoSpeed)) km/h").monospacedDigit().frame(width: 66, alignment: .leading); Slider(value: $m.demoSpeed, in: 0...16, step: 1).tint(.white).accessibilityLabel("Demo runner speed") }.font(.text(17, .medium)).padding(.horizontal, Gap.edge).background(night, in: .capsule) }
            #endif
        }.padding(.horizontal, Gap.edge)
    }
}
/// Вспышка по краям экрана: арка пройдена.
struct Flash: View {
    let count: Int, color: Color
    @State private var glow = 1.0
    var body: some View {
        RoundedRectangle(cornerRadius: 56).stroke(color, lineWidth: 46).blur(radius: 14).opacity(count == 0 ? 0 : glow).ignoresSafeArea().allowsHitTesting(false)
            .onAppear { withAnimation(.easeOut(duration: 0.7)) { glow = 0 } }
    }
}
func km(_ d: Double) -> String { d < 1000 ? "\(Int(d)) m" : String(format: "%.2f km", d / 1000) }
