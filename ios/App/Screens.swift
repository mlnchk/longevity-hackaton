import ARKit
import Core
import SwiftUI

let sun = Color(red: 1, green: 0.78, blue: 0.15), hot = Color(red: 1, green: 0.3, blue: 0.2), night = Color(red: 0.07, green: 0.08, blue: 0.11)
/// Цвет ступени: от холодного к горячему.
func heat(_ l: Int) -> Color { let t = Double(l) / 10; return Color(hue: t < 0.5 ? 0.55 - t * 0.84 : 0.13 - (t - 0.5) * 0.24, saturation: 0.35 + 0.5 * t, brightness: 0.95) }
extension Font { static func wide(_ s: CGFloat, _ w: Font.Weight = .bold) -> Font { .system(size: s, weight: w).width(.expanded) } }

extension Genre {
    var title: String { switch self { case .lofi: "лоу-фай"; case .dnb: "драм-н-бейс"; case .techno: "техно" } }
    var color: Color { Color(uiColor: uiColor) }
    var uiColor: UIColor {
        switch self {
        case .lofi: UIColor(red: 0, green: 0.62, blue: 0.45, alpha: 1)
        case .dnb: UIColor(red: 1, green: 0.4, blue: 0, alpha: 1)
        case .techno: UIColor(red: 0.93, green: 0.05, blue: 0.5, alpha: 1)
        }
    }
}
let rareTint = Color(red: 0.56, green: 0.2, blue: 0.95)
func countdown(_ s: Double) -> String { let t = max(0, Int(s)); return String(format: "%d:%02d", t / 60, t % 60) }

struct RootView: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        switch m.phase { case .home: HomeView(); case .running: RunView(); case .done: DoneView() }
    }
}

// MARK: экраны

/// Атрибуция, обязательная по лицензии ODbL.
struct Credit: View { var body: some View { Text("© OpenStreetMap").font(.system(size: 12, weight: .medium)).foregroundStyle(.black.opacity(0.75)).padding(.horizontal, 7).padding(.vertical, 3).background(.white.opacity(0.7), in: .capsule).allowsHitTesting(false) } }
struct Round: View {
    let icon: String
    var body: some View { Image(systemName: icon).font(.system(size: 23, weight: .bold)).foregroundStyle(.white).frame(width: 58, height: 58).background(night, in: .circle).overlay(Circle().stroke(.white, lineWidth: 2.5)) }
}

struct HomeView: View {
    @Environment(RunModel.self) private var m
    @State private var camera = MapCamera()
    @State private var panel: CGFloat = 330
    var body: some View {
        @Bindable var m = m
        ZStack(alignment: .bottom) {
            GameMap(mode: .home, camera: camera, bottom: panel, top: 50).ignoresSafeArea()
            VStack(spacing: 10) {
                HStack(alignment: .bottom) { Credit(); Spacer(); if !camera.follow { Button { camera.recenter() } label: { Round(icon: "location.fill") }.accessibilityLabel("Вернуться ко мне") } }.padding(.horizontal, 16)
                if m.target != nil { TargetCard().padding(.horizontal, 12) }
                VStack(alignment: .leading, spacing: 12) {
                    Legend()
                    Text(status).font(.system(size: 17, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    if let fix { Button(fix) { m.retry() }.buttonStyle(Big(fill: .white.opacity(0.16), ink: .white)) }
                    Toggle(isOn: $m.testLayout) { Text("Тестовая раскладка").font(.system(size: 17, weight: .semibold)); Text("Все жанры и редкие ворота в двух минутах пешком").font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)) }.tint(sun)
                    Button("Побежали") { m.start() }.buttonStyle(Big(fill: sun))
                    HStack {
                        if m.lastRun != nil { Button { m.openLast() } label: { Label("Прошлая пробежка", systemImage: "play.circle.fill").lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect) } }
                        Button { m.startDemo() } label: { Text("Симуляция").lineLimit(1).frame(minWidth: 110, maxWidth: m.lastRun == nil ? .infinity : nil, minHeight: 44).contentShape(.rect) }
                    }.font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 20).padding(.top, 18).frame(maxWidth: .infinity, alignment: .leading)
                .background(night.clipShape(.rect(topLeadingRadius: 28, topTrailingRadius: 28)).ignoresSafeArea())
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panel = $0 + 34 }
            }
        }
    }
    /// Что происходит прямо сейчас. Бежать можно в любом случае.
    private var status: String {
        let ahead = "Беги куда хочешь: ворота появятся впереди."
        return switch m.status {
        case .locating: "Ищу GPS" + (m.accuracy.map { ", пока с точностью \(Int($0)) м" } ?? "") + ". Можно уже бежать: ворота появятся впереди."
        case .imprecise: "Выключена «Точная геопозиция», дорожки не найти. \(ahead)"
        case .denied: "Нет доступа к геопозиции, считаю по шагам. \(ahead)"
        case .loading: "Загружаю дорожки рядом. Можно уже бежать."
        case .noPaths: "На карте здесь нет дорожек. \(ahead)"
        case .offline: "Дорожки не загрузились: сервер карт не отвечает. Пробую снова каждые 15 секунд. \(ahead)"
        case .ready: "Пробеги сквозь ворота, и твой темп напишет партию инструмента. На развилке выбирай, что добавить в трек."
        }
    }
    private var fix: String? { switch m.status { case .imprecise, .denied: "Открыть Настройки"; case .offline: "Загрузить дорожки сейчас"; default: nil } }
}
/// Цвета дорожек.
struct Legend: View {
    var body: some View { HStack(spacing: 8) { ForEach(Genre.allCases, id: \.self) { g in Text(g.title).font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 32).background(g.color, in: .capsule) } } }
}
/// Что лежит в выбранной точке, сколько до неё и что она даст.
struct TargetCard: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.seconds
        if let t = m.target {
            HStack(spacing: 14) {
                Image(systemName: icon(t)).font(.system(size: 24, weight: .bold)).frame(width: 52, height: 52).background(tint(t), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(t)).font(.system(size: 19, weight: .heavy))
                    Text(gives(t)).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    Text("\(km(t.distance)), \(minutes(t.distance)) бегом").font(.system(size: 17, weight: .bold)).foregroundStyle(sun)
                }
                Spacer(minLength: 0)
                Button { m.select(nil) } label: { Image(systemName: "xmark").font(.system(size: 18, weight: .bold)).frame(width: 48, height: 48).contentShape(.rect) }.accessibilityLabel("Закрыть")
            }.foregroundStyle(.white).padding(.leading, 14).padding(.vertical, 12).background(night, in: .rect(cornerRadius: 24))
        }
    }
    private func icon(_ t: RunModel.Target) -> String { if case .rare(let s) = t.gate.kind { s.icon } else { t.gate.instrument.icon } }
    private func tint(_ t: RunModel.Target) -> Color { t.gate.isRare ? rareTint : t.gate.genre.color }
    private func title(_ t: RunModel.Target) -> String { if case .rare(let s) = t.gate.kind { "Редкие ворота: \(s.name.lowercased())" } else { "\(t.gate.instrument.name), \(t.gate.genre.title)" } }
    private func gives(_ t: RunModel.Target) -> String {
        if let r = m.targetRare { return "Новый голос до конца пробежки. Исчезнут через \(countdown(r.expires - (m.run?.elapsed ?? 0)))" }
        guard let old = m.jam?.loops.last(where: { $0.instrument == t.gate.instrument }) else { return "Пробеги насквозь, и твой темп напишет партию" }
        return "Заменит твою партию, \(old.genre.title)"
    }
    private func minutes(_ d: Double) -> String { let s = d / beginnerPace; return s < 60 ? "меньше минуты" : "\(Int((s / 60).rounded())) мин" }
}
struct Big: ButtonStyle {
    var fill: Color, ink = Color.black
    func makeBody(configuration c: Configuration) -> some View { c.label.font(.system(size: 18, weight: .semibold)).foregroundStyle(ink).frame(maxWidth: .infinity, minHeight: 56).background(fill, in: .rect(cornerRadius: 18)).opacity(c.isPressed ? 0.7 : 1) }
}

struct RunView: View {
    @Environment(RunModel.self) private var m
    @State private var map = MapCamera()
    @State private var panels = (top: CGFloat(0), bottom: CGFloat(0))
    @State private var sure = false
    var body: some View {
        @Bindable var m = m
        ZStack {
            if m.camera { WorldView(model: m).ignoresSafeArea() } else { GameMap(mode: .run, camera: map, bottom: panels.bottom + 34, top: panels.top + 62).ignoresSafeArea() }
            Flash(count: m.flash.count, color: m.flash.genre.color).id(m.flash.count)
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    TakeCard()
                    Button { withAnimation(.easeInOut(duration: 0.25)) { m.toggleCamera() } } label: {
                        VStack(spacing: 4) { Image(systemName: m.camera ? "map.fill" : "camera.fill").font(.system(size: 28, weight: .bold)); Text(m.camera ? "Карта" : "Камера").font(.system(size: 15, weight: .bold)) }
                            .foregroundStyle(.black).frame(width: 84).frame(minHeight: 96, maxHeight: .infinity).background(sun, in: .rect(cornerRadius: 24))
                    }.buttonStyle(.plain)
                }.fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panels.top = $0 }
                if let t = m.toast { Text(t).font(.wide(21, .heavy)).multilineTextAlignment(.center).padding(.horizontal, 18).padding(.vertical, 12).background(night, in: .rect(cornerRadius: 20)).transition(.scale(scale: 0.9).combined(with: .opacity)) }
                if let h = m.hint { Label(h, systemImage: "exclamationmark.triangle.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.black).padding(.horizontal, 16).padding(.vertical, 12).background(sun, in: .rect(cornerRadius: 18)) }
                Spacer()
                HStack(alignment: .bottom) {
                    if !m.camera { Credit() }
                    Spacer()
                    if m.camera { Pointer(); Spacer() } else if !map.follow { Button { map.recenter() } label: { Round(icon: "location.fill") }.accessibilityLabel("Вернуться ко мне") }
                }
                VStack(spacing: 10) {
                    if m.target != nil { TargetCard() }
                    VStack(spacing: 8) {
                        TempoBar()
                        Lineup(parts: m.jam?.loops ?? [], take: m.jam?.take)
                        HStack(alignment: .center) {
                            Meter(); Spacer(minLength: 8)
                            Button(sure ? "Точно?" : "Финиш") { if sure { m.finish() } else { sure = true; Task { try? await Task.sleep(for: .seconds(3)); sure = false } } }
                                .font(.system(size: 18, weight: .bold)).foregroundStyle(sure ? .black : .white).padding(.horizontal, 18).frame(minHeight: 54).background(sure ? sun : .white.opacity(0.16), in: .capsule).buttonStyle(.plain)
                        }.monospacedDigit()
                        if m.isDemo { HStack { Text("\(Int(m.demoSpeed)) км/ч").monospacedDigit().frame(width: 66, alignment: .leading); Slider(value: $m.demoSpeed, in: 0...16, step: 1).tint(sun).accessibilityLabel("Скорость симуляции") }.font(.system(size: 15, weight: .medium)) }
                    }.padding(.horizontal, 16).padding(.vertical, 14).background(night, in: .rect(cornerRadius: 24))
                }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panels.bottom = $0 }
            }
            .padding(.horizontal, 12).padding(.top, 4).animation(.spring(duration: 0.35), value: m.toast)
        }.foregroundStyle(.white)
    }
}

/// Главное на бегу: какую партию бегун пишет прямо сейчас и сколько осталось. Между записями - что впереди.
struct TakeCard: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let take = m.jam?.take, still = m.jam?.stride == .still, part = take?.part ?? m.ahead.flatMap { $0.gate.isRare ? nil : Jam.Part(instrument: $0.gate.instrument, genre: $0.gate.genre) }
        HStack(spacing: 12) {
            if let part { Image(systemName: part.instrument.icon).font(.system(size: 26, weight: .bold)).frame(width: 58, height: 58).background(part.genre.color, in: .circle).overlay { if let take { Circle().trim(from: 0, to: take.progress).stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90)) } } }
            VStack(alignment: .leading, spacing: 2) {
                if let take {
                    HStack(spacing: 6) { Circle().fill(still ? .white.opacity(0.5) : hot).frame(width: 12, height: 12); Text(still ? "Запись ждёт" : "Пишешь") }.font(.system(size: 16, weight: .bold))
                    Text(take.part.instrument.name).font(.wide(23, .heavy))
                    Text("ещё \(Int(take.left.rounded(.up))) м").font(.wide(19)).foregroundStyle(sun).monospacedDigit()
                } else if let part, let a = m.ahead {
                    Text("Впереди").font(.system(size: 16, weight: .bold)); Text(part.instrument.name).font(.wide(23, .heavy))
                    Text("через \(Int(a.distance)) м").font(.wide(19)).foregroundStyle(sun).monospacedDigit()
                } else { Text(m.ahead == nil ? "Беги вперёд" : "Впереди редкие ворота").font(.wide(21, .heavy)) }
            }.lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        .background(alignment: .leading) { ZStack(alignment: .leading) { night; if let take { take.part.genre.color.opacity(0.55).containerRelativeFrame(.horizontal) { w, _ in w * 0.72 * take.progress } } } }
        .clipShape(.rect(cornerRadius: 24)).accessibilityElement(children: .combine)
    }
}
/// Как темп меняет музыку: пять делений заполняются с ростом темпа, рывок и спад видны стрелкой и цветом.
struct TempoBar: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let s = m.jam?.stride ?? .still, t = m.jam?.trend ?? .even, tint = t == .rising ? hot : t == .falling ? Color(red: 0.35, green: 0.7, blue: 1) : sun
        HStack(spacing: 10) {
            HStack(alignment: .bottom, spacing: 4) { ForEach(0..<5) { i in RoundedRectangle(cornerRadius: 3).fill(i <= s.rawValue && s != .still ? tint : .white.opacity(0.22)).frame(width: 11, height: 12 + CGFloat(i) * 6) } }
            Text(text(s, t)).font(.system(size: 19, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(t == .even ? .white : tint)
            Spacer(minLength: 0)
            if t != .even { Image(systemName: t == .rising ? "arrow.up.right" : "arrow.down.right").font(.system(size: 26, weight: .black)).foregroundStyle(tint).transition(.scale) }
        }.frame(height: 38).animation(.spring(duration: 0.3), value: s).animation(.spring(duration: 0.3), value: t).accessibilityElement(children: .combine)
    }
    private func text(_ s: Pace.Stride, _ t: Pace.Trend) -> String {
        if s != .still { if t == .rising { return "Разгон: музыка нарастает" }; if t == .falling { return "Спад: музыка редеет" } }
        return switch s { case .still: "Стоишь"; case .walk: "Шаг: мало нот"; case .easy: "Легко: нот меньше"; case .steady: "Твой обычный темп"; case .fast: "Быстро: нот больше, выше" }
    }
}
/// Состав трека: семь мест, занятые цветом жанра, на пустых контур.
struct Lineup: View {
    let parts: [Jam.Part]
    var take: Jam.Take?
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Instrument.band, id: \.self) { i in
                let live = take?.part.instrument == i, part = live ? take?.part : parts.last { $0.instrument == i }
                Image(systemName: i.icon).font(.system(size: 17, weight: .bold)).foregroundStyle(.white.opacity(part == nil ? 0.5 : 1)).frame(maxWidth: .infinity).frame(height: 42)
                    .background(part?.genre.color ?? .clear, in: .rect(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(live ? .white : part == nil ? .white.opacity(0.3) : .clear, lineWidth: live ? 3.5 : 1.5))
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
struct Meter: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: 12) { Text(countdown(Double(m.seconds))).font(.wide(28, .heavy)); Text(km(m.run?.distance ?? 0)).font(.wide(19)) }.lineLimit(1).minimumScaleFactor(0.7)
            Text(m.bySteps ? "GPS слабый, считаю по шагам" : pace(m.speed)).font(.system(size: 17, weight: .semibold))
        }
    }
}
func km(_ d: Double) -> String { d < 1000 ? "\(Int(d)) м" : String(format: "%.2f км", d / 1000).replacingOccurrences(of: ".", with: ",") }
func pace(_ v: Double) -> String { guard v > 0.7 else { return "–" }; let s = Int(1000 / v); return String(format: "%d:%02d /км", s / 60, s % 60) }

/// Подсказка, куда бежать, когда ближайших ворот нет в кадре.
struct Pointer: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place
        if let t = m.nearest() {
            let a = m.bearing(to: t.position), d = simd_distance(t.position, m.here)
            if abs(a) > 0.4 || d > 45 {
                HStack(spacing: 8) { Image(systemName: "arrow.up").rotationEffect(.radians(a)); Text("\(Int(d)) м").monospacedDigit() }
                    .font(.system(size: 19, weight: .bold)).foregroundStyle(.black).padding(.horizontal, 18).padding(.vertical, 11).background(sun, in: .capsule).accessibilityLabel("Ближайшие ворота")
            }
        }
    }
}

struct DoneView: View {
    @Environment(RunModel.self) private var m
    @State private var camera = MapCamera()
    var body: some View {
        let end = m.finished.points.last, now = m.playback.flatMap { $0.time > 0 ? $0.time : nil } ?? .infinity
        VStack(alignment: .leading, spacing: 16) {
            GameMap(mode: .trail, camera: camera).overlay(alignment: .bottomLeading) { Credit().padding(10) }
                .overlay(alignment: .topLeading) { if let p = m.playback { Moment(playback: p).padding(12) } }.clipShape(.rect(cornerRadius: 26))
            Text("Твой трек").font(.wide(32, .black))
            Lineup(parts: m.finished.lineup(at: now))
            HStack { stat(km(end?.distance ?? 0), "дистанция"); Spacer(); stat(countdown(end?.moving ?? 0), "в движении"); Spacer(); stat("\(end?.gates ?? 0)", "ворот пройдено") }
            if let p = m.playback {
                Scrubber(playback: p)
                Button { p.toggle() } label: { Label(p.playing ? "Пауза" : p.time > 0.5 && p.time < p.duration - 0.5 ? "Слушать дальше" : "Слушать свой трек", systemImage: p.playing ? "pause.fill" : "play.fill") }.buttonStyle(Big(fill: sun))
            } else { Text("Звук этой пробежки не записался.").font(.system(size: 17, weight: .semibold)) }
            Button("На карту") { m.home() }.buttonStyle(Big(fill: .white.opacity(0.16), ink: .white))
        }.padding(20).foregroundStyle(.white).background(night)
    }
    private func stat(_ v: String, _ l: String) -> some View { VStack(alignment: .leading) { Text(v).font(.wide(20)); Text(l).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)) } }
}
/// Что звучит на этой секунде записи.
struct Moment: View {
    let playback: Playback
    var body: some View {
        if playback.time > 0, let p = playback.log.parts.last(where: { $0.time <= playback.time })?.part {
            Label("\(p.instrument.name), \(p.genre.title)", systemImage: p.instrument.icon).font(.system(size: 17, weight: .bold)).padding(.horizontal, 14).padding(.vertical, 8).background(p.genre.color, in: .capsule)
        }
    }
}
/// Перемотка: высота столбика - ступень трека на этой секунде, цвет - жанр дорожки.
struct Scrubber: View {
    let playback: Playback
    @State private var resume: Bool?
    var body: some View {
        let t = playback.time, all = max(0.1, playback.duration)
        VStack(spacing: 6) {
            GeometryReader { box in
                Canvas { g, s in
                    let n = 56, w = s.width / CGFloat(n), x = s.width * t / all
                    for i in 0..<n {
                        let u = (Double(i) + 0.5) / Double(n); guard let k = playback.log.index(at: u * all) else { continue }
                        let p = playback.log.points[k], h = s.height * (0.18 + 0.72 * (Double(p.level) + Stage.fraction(p.score)) / 11)
                        g.fill(Path(roundedRect: CGRect(x: CGFloat(i) * w + 1, y: s.height - h, width: w - 2, height: h), cornerRadius: 2), with: .color(CGFloat(i) * w < x ? p.genre.color : .white.opacity(0.4)))
                    }
                    let q = min(s.width - 3, max(3, x)); g.fill(Path(roundedRect: CGRect(x: q - 3, y: 0, width: 6, height: s.height), cornerRadius: 3), with: .color(.white))
                }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in if resume == nil { resume = playback.playing; playback.pause() }; playback.seek(to: all * v.location.x / box.size.width) }
                    .onEnded { _ in if resume == true, playback.time < all - 0.3 { playback.play() }; resume = nil })
            }.frame(height: 64)
            HStack { Text(countdown(t)); Spacer(); Text(countdown(all)) }.font(.system(size: 16, weight: .semibold)).monospacedDigit()
        }
        .accessibilityElement().accessibilityLabel("Перемотка").accessibilityValue("\(countdown(t)) из \(countdown(all))")
        .accessibilityAdjustableAction { playback.seek(to: t + ($0 == .increment ? 15 : -15)) }
    }
}
