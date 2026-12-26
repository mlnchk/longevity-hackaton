import Core
import SwiftUI

/// Пробежка: сверху камера, снизу панель. Панель чёрная, пока идём, и цвета жанра, пока бежим.
struct RunView: View {
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var map = MapCamera()
    /// На сколько палец сдвинул панель вниз.
    @State private var pull: CGFloat = 0
    var body: some View {
        GeometryReader { box in
            let safe = box.safeAreaInsets, height = box.size.height + safe.top + safe.bottom, level = m.panel.level
            // Кадр камеры 3:4 виден целиком, внизу панель занимает всё остальное.
            let lens = box.size.width * 4 / 3, full = height - max(58, safe.top)
            let sizes: [Panel.Level: CGFloat] = [.low: max(height - lens, 250 + safe.bottom), .mid: height * 0.542, .top: full]
            let shown = m.panel.locked ? full : min(full, max(sizes[.low]!, sizes[level]! - pull)), low = level == .low
            ZStack(alignment: .top) {
                night
                // Панель выше - кадр виден на всю ширину, а сверху и снизу срезан поровну: дорога остаётся в середине.
                if m.canSee { WorldView(model: m, lens: m.lens).frame(height: lens).offset(y: min(0, max(height * 0.46, height - shown) - lens) / 2).animation(move, value: level).opacity(m.lens == .live ? 1 : 0).animation(.easeOut(duration: 0.25), value: m.lens) }
                ZStack(alignment: .top) {
                    GameMap(mode: .run, camera: map, bottom: full - shown, top: 0, asleep: shown < sizes[.low]! + 1)
                        .overlay(alignment: .bottom) { MapTools(map: map, program: level == .top).padding(.bottom, full - shown + max(24, safe.bottom)) }
                        .opacity(shown < sizes[.low]! + 1 ? 0 : 1)
                    PanelHead(low: low, pull: $pull) { end in
                        let want = sizes[level]! - end, next = Panel.Level.allCases.min { abs(sizes[$0]! - want) < abs(sizes[$1]! - want) }!
                        withAnimation(move) { m.pull(to: next); pull = 0 }
                    }.frame(height: low ? sizes[.low]! : nil, alignment: .top)
                }
                .frame(height: full, alignment: .top).background(night)
                .clipShape(.rect(topLeadingRadius: Corner.panel, topTrailingRadius: Corner.panel)).offset(y: height - shown).animation(move, value: level)
                VStack(spacing: Gap.edge) {
                    if level != .top { RunCapsule().frame(width: 290) }
                    // Когда карта почти во весь экран, сообщения ложатся под цифры панели.
                    Messages().padding(.top, level == .top ? 130 : 0).frame(maxWidth: .infinity)
                        .background(alignment: .top) { if m.lens == .live, level != .top { StartTag() } }
                }.padding(.horizontal, Gap.edge).padding(.top, max(62, safe.top))
                Flash(count: m.flash.count, color: m.flash.genre.color).id(m.flash.count)
            }.frame(height: height).ignoresSafeArea()
        }.foregroundStyle(.white).statusBarHidden()
    }
    /// «Уменьшение движения»: панель сразу стоит на месте.
    private var move: Animation? { calm ? nil : .spring(response: 0.35, dampingFraction: 0.86) }
}

/// Верх панели на любом уровне: что впереди или сколько ещё бежать. За него панель и тянут, карта под ним двигается сама.
struct PanelHead: View {
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm
    let low: Bool
    @Binding var pull: CGFloat
    let drop: (CGFloat) -> Void
    /// Сбрасывается и тогда, когда жест оборвала система.
    @GestureState private var touching = false
    var body: some View {
        let run = m.racing, leg = m.coach?.leg?.kind == .run
        VStack(alignment: .leading, spacing: low ? 14 : 2) {
            Capsule().frame(width: 36, height: 5).opacity(m.panel.locked ? 0 : 0.5).frame(maxWidth: .infinity)
            HStack(alignment: .top, spacing: Gap.small) {
                if leg { RunClock(big: false).opacity(low ? 0 : 1).overlay(alignment: .topLeading) { if low { Text(m.coach?.waiting == true ? "Пауза" : "Бежим").font(.big(38)).fixedSize() } } } else { NextGate() }
                Spacer(minLength: 0)
                if low, !leg { Pointer() }
                if !low { ModeSwitch() }
                StopButton()
            }
            if low {
                if leg { RunClock(big: true) }
                HStack(spacing: Gap.edge) { if !leg { Totals() }; Spacer(minLength: 0); ModeSwitch() }
                if let c = m.coach, !leg { PlanBar(program: c.program, done: c.progress).frame(height: 16) }
                Layers()
            }
        }
        .padding(.horizontal, Gap.side).padding(.top, 8).padding(.bottom, Gap.edge).frame(maxWidth: .infinity, maxHeight: low ? .infinity : nil, alignment: .top)
        .foregroundStyle(run ? night : .white).tint(run ? night : .white)
        .background { ZStack { if low { night }; m.genre.color.scaleEffect(y: run ? 1 : 0, anchor: .bottom).animation(calm ? .easeOut(duration: 0.2) : .easeOut(duration: run ? 0.35 : 0.5), value: run).animation(.easeOut(duration: 0.35), value: m.genre) } }
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global).updating($touching) { _, on, _ in on = true }.onChanged { v in if !m.panel.locked { pull = v.translation.height } }.onEnded { v in if !m.panel.locked { drop(v.predictedEndTranslation.height) } })
        .onChange(of: touching) { m.pulling = touching && !m.panel.locked; if !touching, pull != 0 { drop(pull) } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("шапка")
        .accessibilityAdjustableAction { d in m.pull(to: Panel.Level(rawValue: m.panel.level.rawValue + (d == .increment ? 1 : -1)) ?? m.panel.level) }
    }
}
/// Сколько метров до ближайших ворот и что они дадут.
struct NextGate: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place
        VStack(alignment: .leading, spacing: -4) {
            Text(m.ahead.map { "\(Int($0.distance)) м" } ?? "Вперёд").font(.big(66)).tracking(-2.6).monospacedDigit()
            Text(m.ahead == nil ? "арки появятся впереди" : m.gift).font(.text(24))
        }.lineLimit(1).minimumScaleFactor(0.6).shadow(color: m.racing || m.panel.level == .low ? .clear : night, radius: 5).accessibilityElement(children: .combine)
    }
}
/// Стрелка к ближайшим воротам: внизу карты нет, а дорогу знать надо.
struct Pointer: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place
        if let a = m.ahead {
            Image(systemName: "arrow.up").font(.text(26, .black)).rotationEffect(.radians(m.bearing(to: a.gate.position))).foregroundStyle(m.racing ? m.genre.color : night).frame(width: 56, height: 56)
                .background(m.racing ? night : a.gate.isRare ? rareTint : a.gate.genre.color, in: .circle).accessibilityHidden(true)
        }
    }
}
struct StopButton: View {
    @Environment(RunModel.self) private var m
    @State private var sure = false
    var body: some View {
        Button { if sure { m.finish() } else { sure = true; Task { try? await Task.sleep(for: .seconds(3)); sure = false } } } label: {
            Group { if sure { Text("Точно?").font(.text(18, .heavy)).padding(.horizontal, Gap.wide) } else { Image(systemName: "stop.fill").font(.text(22, .bold)) } }
                .foregroundStyle(sure ? night : .white).frame(minWidth: 56, minHeight: 56).background(sure ? Color.white : key, in: .capsule).contentShape(.capsule)
        }.buttonStyle(.plain).fixedSize().accessibilityLabel(sure ? "Точно закончить?" : "Финиш")
    }
}
/// Сколько ещё бежать. Это читают на бегу, поэтому цифры во всю панель.
struct RunClock: View {
    @Environment(RunModel.self) private var m
    let big: Bool
    var body: some View {
        if let c = m.coach, let leg = c.leg {
            let left = countdown(c.left.rounded(.up)), part = min(1, c.spent / leg.seconds)
            VStack(alignment: .leading, spacing: big ? 8 : 0) {
                if !big { Text(c.waiting ? "Пауза" : "Бежим").font(.text(24)) }
                Text(left).font(.big(big ? 148 : 66)).tracking(big ? -8.9 : -2.6).monospacedDigit().frame(height: big ? 112 : 66)
                if big { Capsule().fill(night.opacity(0.28)).frame(height: 12).overlay(alignment: .leading) { GeometryReader { b in Capsule().fill(night).frame(width: b.size.width * (1 - part)) } } }
            }.lineLimit(1).accessibilityElement(children: .combine)
        }
    }
}
/// Время, путь и темп словом.
struct Totals: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Gap.small) { Text(countdown(Double(m.seconds))); Text(km(m.run?.distance ?? 0)) }.font(.big(22)).monospacedDigit()
            Text(m.bySteps ? "GPS слабый, по шагам" : pace).font(.text(17)).opacity(0.8)
        }.lineLimit(1).minimumScaleFactor(0.7).accessibilityElement(children: .combine)
    }
    private var pace: String {
        if m.movement.gait != .standing { if m.movement.trend == .rising { return "разгон" }; if m.movement.trend == .falling { return "спад" } }
        return switch m.movement.gait { case .standing: "стоишь"; case .walking: "идёшь"; case .running: "бежишь" }
    }
}
/// Режимы музыки. На бегу - только номера, имя появляется сообщением.
struct ModeSwitch: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        HStack(spacing: 2) {
            ForEach(MusicMode.allCases, id: \.self) { x in
                Button { m.mode = x } label: { Text("\(x.rawValue)").font(.big(21)).foregroundStyle(x == m.mode ? night : .white).frame(width: 44, height: 48).background(x == m.mode ? Color.white : .clear, in: .capsule).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel("Режим \(x.rawValue), \(x.title)").accessibilityAddTraits(x == m.mode ? .isSelected : [])
            }
        }.padding(4).background(key, in: .capsule)
    }
}
/// Три слоя трека: какие слышны и насколько громко.
struct Layers: View {
    @Environment(RunModel.self) private var m
    private static let names = ["Ударные", "Бас", "Мелодия"]
    var body: some View {
        let run = m.racing, on = run ? night : m.genre.color, ink = run ? m.genre.color : night
        HStack(spacing: Gap.tight) {
            ForEach(0..<3) { i in
                let loud = level(i), lit = loud > 0.08
                Text(Self.names[i]).font(.text(17, .bold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(lit ? ink : run ? night.opacity(0.55) : quiet).frame(maxWidth: .infinity, minHeight: 44)
                    .background { ZStack { if lit { on.opacity(0.45 + 0.55 * min(1, loud)) } else { RoundedRectangle(cornerRadius: Corner.slot).stroke(run ? night.opacity(0.3) : Color(uiColor: hex(0x3A3D46)), lineWidth: 2) } } }.clipShape(.rect(cornerRadius: Corner.slot))
            }
        }.animation(.easeOut(duration: 0.25), value: (0..<3).map { level($0) > 0.08 }).accessibilityElement().accessibilityLabel("Звучат").accessibilityValue((0..<3).filter { level($0) > 0.08 }.map { Self.names[$0] }.joined(separator: ", "))
    }
    /// Простой бит вместо полного тоже считается ударными.
    private func level(_ i: Int) -> Double { guard let l = m.music?.levels, i < l.count else { return 0 }; return i == 0 && l.count > 3 ? max(l[0], l[3]) : l[i] }
}
extension Gate { var symbol: String { if case .rare(let s) = kind { s.icon } else { instrument.icon } } }

/// Капсула поверх камеры: программа, а в свободном беге время и путь.
struct RunCapsule: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place, t = text
        HStack(spacing: Gap.small) { Text(t.0).font(.big(22)); Text(t.1).font(.text(19)) }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.white)
            .padding(.horizontal, Gap.wide).frame(maxWidth: .infinity, minHeight: 52).background(night, in: .capsule).accessibilityElement(children: .combine)
    }
    private var text: (String, String) {
        guard let c = m.coach else { return (countdown(Double(m.seconds)), km(m.run?.distance ?? 0)) }
        guard let leg = c.leg else { return ("Готово", "программа пройдена") }
        if c.waiting { return ("Пауза", "время ждёт") }
        if let s = c.start { return (leg.kind.verb, "бег с арки, \(Int(s.metres)) м") }
        let left = countdown(c.left.rounded(.up))
        return (leg.kind.verb, c.next.map { ($0.kind == .run ? "бег через " : "шаг через ") + left } ?? "до конца \(left)")
    }
}
/// Короткие сообщения и причина, по которой ворот не видно.
struct Messages: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        VStack(spacing: Gap.small) {
            if let c = m.caption { Caption(title: c.title, note: c.note, run: c.run).transition(.scale(scale: 0.9).combined(with: .opacity)) }
            else if let t = m.toast { Text(t).font(.big(22)).multilineTextAlignment(.center).padding(.horizontal, 20).padding(.vertical, Gap.edge).background(night, in: .rect(cornerRadius: 26)).transition(.scale(scale: 0.9).combined(with: .opacity)) }
            if let h = m.hint { Text(h).font(.text(17, .bold)).multilineTextAlignment(.center).foregroundStyle(night).padding(.horizontal, Gap.wide).padding(.vertical, Gap.small).background(.white, in: .rect(cornerRadius: Corner.button)) }
        }.animation(.spring(duration: 0.35), value: m.toast).animation(.spring(duration: 0.35), value: m.caption?.title).allowsHitTesting(false)
    }
}
/// Низ карты: атрибуция, возврат к бегуну, выбранные ворота, а на полном экране ещё и программа.
struct MapTools: View {
    @Environment(RunModel.self) private var m
    let map: MapCamera
    var program = false
    var body: some View {
        @Bindable var m = m
        VStack(spacing: Gap.small) {
            HStack(alignment: .bottom) { Credit(); Spacer(); if !map.follow { Button { map.recenter() } label: { Round(icon: "location.fill") }.accessibilityLabel("Вернуться ко мне") } }
            if m.target != nil { TargetCard() }
            #if DEBUG
            if m.isDemo { HStack { Text("\(Int(m.demoSpeed)) км/ч").monospacedDigit().frame(width: 66, alignment: .leading); Slider(value: $m.demoSpeed, in: 0...16, step: 1).tint(.white).accessibilityLabel("Скорость симуляции") }.font(.text(17, .medium)).padding(.horizontal, Gap.edge).background(night, in: .capsule) }
            #endif
            if program { RunCapsule().frame(maxWidth: 370) }
        }.padding(.horizontal, Gap.edge)
    }
}
/// Вспышка по краям экрана: ворота пройдены.
struct Flash: View {
    let count: Int, color: Color
    @State private var glow = 1.0
    var body: some View {
        RoundedRectangle(cornerRadius: 56).stroke(color, lineWidth: 46).blur(radius: 14).opacity(count == 0 ? 0 : glow).ignoresSafeArea().allowsHitTesting(false)
            .onAppear { withAnimation(.easeOut(duration: 0.7)) { glow = 0 } }
    }
}
func km(_ d: Double) -> String { d < 1000 ? "\(Int(d)) м" : String(format: "%.2f км", d / 1000).replacingOccurrences(of: ".", with: ",") }
