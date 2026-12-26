import Core
import SwiftUI

/// Пробежка: камера с воротами на весь экран, поверх неё панель с картой на трёх уровнях.
struct RunView: View {
    @Environment(RunModel.self) private var m
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var map = MapCamera()
    @State private var strip: CGFloat = 80
    @State private var head: CGFloat = 130
    /// На сколько палец сдвинул панель вниз.
    @State private var pull: CGFloat = 0
    var body: some View {
        GeometryReader { box in
            let safe = box.safeAreaInsets, height = box.size.height + box.safeAreaInsets.top + box.safeAreaInsets.bottom, level = m.panel.level
            let roof = safe.top + strip + Gap.small, full = height - roof
            // Кадр камеры 3:4 виден целиком, внизу панель занимает всё остальное.
            let lens = box.size.width * 4 / 3, room = height - lens - safe.bottom
            let sizes: [Panel.Level: CGFloat] = [.low: max(head, room) + safe.bottom, .mid: height * 0.54, .top: full]
            let shown = m.panel.locked ? full : min(full, max(sizes[.low]!, sizes[level]! - pull))
            ZStack(alignment: .top) {
                night
                // Панель выше - кадр виден на всю ширину, а сверху и снизу срезан поровну: дорога остаётся в середине.
                if m.canSee { WorldView(model: m, lens: m.lens).frame(height: lens).offset(y: min(0, max(height * 0.46, height - shown) - lens) / 2).animation(move, value: level).opacity(m.lens == .live ? 1 : 0).animation(.easeOut(duration: 0.25), value: m.lens) }
                VStack(spacing: 0) {
                    PanelHead(pull: $pull, room: level == .low ? room : nil) { end in
                        let want = sizes[level]! - end, next = Panel.Level.allCases.min { abs(sizes[$0]! - want) < abs(sizes[$1]! - want) }!
                        withAnimation(move) { m.pull(to: next); pull = 0 }
                    }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { head = $0 }
                    GameMap(mode: .run, camera: map, bottom: full - shown + safe.bottom + (m.isDemo ? 54 : 0), top: 0, asleep: shown < sizes[.low]! + 1)
                        .overlay(alignment: .bottom) { MapTools(map: map).padding(.bottom, full - shown + safe.bottom) }.clipped().opacity(shown < sizes[.low]! + 1 ? 0 : 1)
                }
                .frame(height: full).background(night, in: .rect(topLeadingRadius: Corner.panel, topTrailingRadius: Corner.panel))
                .clipShape(.rect(topLeadingRadius: Corner.panel, topTrailingRadius: Corner.panel))
                .shadow(color: .black.opacity(0.35), radius: 12).offset(y: height - shown).animation(move, value: level)
                VStack(spacing: Gap.small) {
                    RunStrip().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { strip = $0 }
                    // Когда карта почти во весь экран, сообщения ложатся на неё, а не на шапку панели.
                    Messages().padding(.top, level == .top ? head : 0).frame(maxWidth: .infinity)
                        .background(alignment: .top) { if m.lens == .live, level != .top { StartTag() } }
                }.padding(.horizontal, Gap.edge).padding(.top, safe.top)
                Flash(count: m.flash.count, color: m.flash.genre.color).id(m.flash.count)
            }.frame(height: height).ignoresSafeArea()
        }.foregroundStyle(.white)
    }
    /// «Уменьшение движения»: панель сразу стоит на месте.
    private var move: Animation? { calm ? nil : .spring(duration: 0.42, bounce: 0.14) }
}

/// Шапка панели: видна на любом уровне. За неё панель и тянут, карта под ней двигается сама по себе.
struct PanelHead: View {
    @Environment(RunModel.self) private var m
    @Binding var pull: CGFloat
    /// Высота, которую шапка занимает целиком: внизу карты под ней нет.
    var room: CGFloat?
    let drop: (CGFloat) -> Void
    @State private var sure = false
    /// Сбрасывается и тогда, когда жест оборвала система.
    @GestureState private var touching = false
    var body: some View {
        VStack(spacing: Gap.small) {
            Capsule().fill(.white.opacity(m.panel.locked ? 0 : 0.5)).frame(width: 54, height: 6)
            HStack(spacing: Gap.small) {
                TakeCard(); NextGate()
                Button { if sure { m.finish() } else { sure = true; Task { try? await Task.sleep(for: .seconds(3)); sure = false } } } label: {
                    Group { if sure { Text("Точно?").font(.text(17, .heavy)) } else { Image(systemName: "stop.fill").font(.text(25, .bold)) } }
                        .foregroundStyle(sure ? .black : .white).frame(width: 68, height: 64).background(sure ? sun : Faint.fill, in: .rect(cornerRadius: Corner.button)).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel(sure ? "Точно закончить?" : "Финиш")
            }
            if room != nil { Spacer(minLength: 0) }
            PlanRow()
            if room != nil { Spacer(minLength: 0) }
            Lineup(parts: m.jam?.loops ?? [], take: m.jam?.take, tile: room == nil ? 42 : 58)
        }
        .padding(.horizontal, Gap.wide).padding(.top, Gap.small).padding(.bottom, Gap.edge).frame(maxWidth: .infinity).frame(height: room.map { max($0, 210) }, alignment: .top).background(night).contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global).updating($touching) { _, on, _ in on = true }.onChanged { v in if !m.panel.locked { pull = v.translation.height } }.onEnded { v in if !m.panel.locked { drop(v.predictedEndTranslation.height) } })
        .onChange(of: touching) { m.pulling = touching && !m.panel.locked; if !touching, pull != 0 { drop(pull) } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("шапка")
        .accessibilityAdjustableAction { d in m.pull(to: Panel.Level(rawValue: m.panel.level.rawValue + (d == .increment ? 1 : -1)) ?? m.panel.level) }
    }
}
/// Что бегун пишет прямо сейчас и сколько осталось. Между записями - что в ближайших воротах.
struct TakeCard: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let take = m.jam?.take, still = m.jam?.stride == .still, part = take?.part ?? m.ahead.flatMap { $0.gate.isRare ? nil : Jam.Part(instrument: $0.gate.instrument, genre: $0.gate.genre) }
        HStack(spacing: Gap.small) {
            if let part { Image(systemName: part.instrument.icon).font(.text(25, .bold)).frame(width: 56, height: 56).background(part.genre.color, in: .circle).overlay { if let take { Circle().trim(from: 0, to: take.progress).stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90)) } } }
            VStack(alignment: .leading, spacing: 1) {
                if let take {
                    HStack(spacing: 5) { Circle().fill(still ? .white.opacity(0.5) : hot).frame(width: 11, height: 11); Text(still ? "Ждёт, " : "Пишешь, ") + Text("\(Int(take.left.rounded(.up))) м").monospacedDigit() }.font(.text(17, .bold)).foregroundStyle(sun)
                } else { Text(part == nil ? "Беги" : "Впереди").font(.text(17, .bold)).foregroundStyle(sun) }
                Text(part?.instrument.name ?? (m.ahead == nil ? "вперёд" : "к редким")).font(.wide(21, .heavy))
            }.lineLimit(1).minimumScaleFactor(0.55)
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}
/// Куда бежать: стрелка к ближайшим воротам, что в них и сколько до них.
struct NextGate: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place
        if let a = m.ahead {
            VStack(spacing: 1) {
                HStack(spacing: 4) { Image(systemName: "arrow.up").font(.text(25, .black)).rotationEffect(.radians(m.bearing(to: a.gate.position))); Image(systemName: a.gate.symbol).font(.text(17, .bold)) }.frame(height: 32)
                Text("\(Int(a.distance)) м").font(.text(18, .heavy)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 80, height: 64).background(a.gate.isRare ? rareTint : a.gate.genre.color, in: .rect(cornerRadius: Corner.button))
            .accessibilityElement(children: .ignore).accessibilityLabel("Ближайшие ворота").accessibilityValue("\(Int(a.distance)) метров")
        }
    }
}
extension Gate { var symbol: String { if case .rare(let s) = kind { s.icon } else { instrument.icon } } }

/// Полоса поверх камеры: время, путь и темп.
struct RunStrip: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: Gap.edge) {
                HStack(alignment: .lastTextBaseline, spacing: Gap.edge) {
                    Text(countdown(Double(m.seconds))).font(.wide(28, .heavy)); Text(km(m.run?.distance ?? 0)).font(.wide(19))
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0); TempoBar()
            }
            Text(m.bySteps ? "GPS слабый, считаю по шагам" : TempoBar.text(m.jam)).font(.text(17, .bold)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(TempoBar.tint(m.jam))
        }.padding(.horizontal, Gap.wide).padding(.vertical, Gap.small).background(night.opacity(0.92), in: .rect(cornerRadius: Corner.card))
    }
}
/// Темп пятью делениями. Рывок и спад видны стрелкой и цветом.
struct TempoBar: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let s = m.jam?.stride ?? .still, t = m.jam?.trend ?? .even, tint = t == .even ? sun : Self.tint(m.jam)
        HStack(spacing: Gap.tight) {
            if t != .even { Image(systemName: t == .rising ? "arrow.up.right" : "arrow.down.right").font(.text(24, .black)).foregroundStyle(tint) }
            HStack(alignment: .bottom, spacing: 4) { ForEach(0..<5) { i in RoundedRectangle(cornerRadius: 3).fill(i <= s.rawValue && s != .still ? tint : Faint.empty).frame(width: 10, height: 10 + CGFloat(i) * 5) } }
        }.frame(height: 32).animation(.easeOut(duration: 0.2), value: s).accessibilityHidden(true)
    }
    static func tint(_ j: Jam?) -> Color { guard let j, j.stride != .still else { return .white }; return switch j.trend { case .rising: hot; case .falling: cool; case .even: .white } }
    static func text(_ j: Jam?) -> String {
        if j?.stride != .still { if j?.trend == .rising { return "Разгон: музыка нарастает" }; if j?.trend == .falling { return "Спад: музыка редеет" } }
        return switch j?.stride { case .walk: "Шаг: мало нот"; case .easy: "Легко: нот меньше"; case .steady: "Твой обычный темп"; case .fast: "Быстро: нот больше, выше"; default: "Стоишь" }
    }
}
/// Короткие сообщения и причина, по которой ворот не видно.
struct Messages: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        VStack(spacing: Gap.small) {
            if let c = m.caption { Caption(title: c.title, note: c.note, run: c.run).transition(.scale(scale: 0.9).combined(with: .opacity)) }
            else if let t = m.toast { Text(t).font(.wide(21, .heavy)).multilineTextAlignment(.center).padding(.horizontal, Gap.wide).padding(.vertical, Gap.edge).background(night, in: .rect(cornerRadius: Corner.button)).transition(.scale(scale: 0.9).combined(with: .opacity)) }
            if let h = m.hint { Label(h, systemImage: "exclamationmark.triangle.fill").font(.text(17, .bold)).foregroundStyle(.black).padding(.horizontal, Gap.wide).padding(.vertical, Gap.edge).background(sun, in: .rect(cornerRadius: Corner.button)) }
        }.animation(.spring(duration: 0.35), value: m.toast).animation(.spring(duration: 0.35), value: m.caption?.title).allowsHitTesting(false)
    }
}
/// Низ карты: атрибуция, возврат к бегуну, выбранные ворота и ползунок симуляции.
struct MapTools: View {
    @Environment(RunModel.self) private var m
    let map: MapCamera
    var body: some View {
        @Bindable var m = m
        VStack(spacing: Gap.small) {
            HStack(alignment: .bottom) { Credit(); Spacer(); if !map.follow { Button { map.recenter() } label: { Round(icon: "location.fill") }.accessibilityLabel("Вернуться ко мне") } }
            if m.target != nil { TargetCard() }
            if m.isDemo { HStack { Text("\(Int(m.demoSpeed)) км/ч").monospacedDigit().frame(width: 66, alignment: .leading); Slider(value: $m.demoSpeed, in: 0...16, step: 1).tint(sun).accessibilityLabel("Скорость симуляции") }.font(.text(15, .medium)).padding(.horizontal, Gap.edge).background(night, in: .capsule) }
        }.padding(.horizontal, Gap.edge).padding(.bottom, Gap.tight)
    }
}
/// Состав трека: семь мест, занятые цветом жанра, на пустых контур.
struct Lineup: View {
    let parts: [Jam.Part]
    var take: Jam.Take?
    var tile: CGFloat = 42
    var body: some View {
        HStack(spacing: Gap.tight) {
            ForEach(Instrument.band, id: \.self) { i in
                let live = take?.part.instrument == i, part = live ? take?.part : parts.last { $0.instrument == i }
                Image(systemName: i.icon).font(.system(size: 17, weight: .bold)).foregroundStyle(.white.opacity(part == nil ? 0.5 : 1)).frame(maxWidth: .infinity).frame(height: tile)
                    .background(part?.genre.color ?? .clear, in: .rect(cornerRadius: Corner.slot))
                    .overlay(RoundedRectangle(cornerRadius: Corner.slot).stroke(live ? .white : part == nil ? Faint.line : .clear, lineWidth: live ? 3.5 : 1.5))
            }
        }.accessibilityElement().accessibilityLabel("Состав трека").accessibilityValue(parts.isEmpty ? "пусто" : parts.map { "\($0.instrument.name), \($0.genre.title)" }.joined(separator: "; "))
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
func pace(_ v: Double) -> String { guard v > 0.7 else { return "–" }; let s = Int(1000 / v); return String(format: "%d:%02d /км", s / 60, s % 60) }
