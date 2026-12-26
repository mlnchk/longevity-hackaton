import ARKit
import Core
import SwiftUI

func countdown(_ s: Double) -> String { let t = max(0, Int(s)); return String(format: "%d:%02d", t / 60, t % 60) }

struct RootView: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        switch m.phase { case .home: HomeView(); case .running: RunView(); case .done: DoneView() }
    }
}

// MARK: экраны

/// Атрибуция, обязательная по лицензии ODbL.
struct Credit: View { var body: some View { Text("© OpenStreetMap").font(.text(12, .medium)).foregroundStyle(.black.opacity(0.75)).padding(.horizontal, 7).padding(.vertical, 3).background(.white.opacity(0.7), in: .capsule).allowsHitTesting(false) } }
struct Round: View {
    let icon: String
    var body: some View { Image(systemName: icon).font(.text(23, .bold)).foregroundStyle(.white).frame(width: 58, height: 58).background(night, in: .circle).overlay(Circle().stroke(.white, lineWidth: 2.5)) }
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
                    Text(status).font(.text(17, .medium)).fixedSize(horizontal: false, vertical: true)
                    if let fix { Button(fix) { m.retry() }.buttonStyle(Big(fill: .white.opacity(0.16), ink: .white)) }
                    PlanPicker()
                    Toggle(isOn: $m.testLayout) { Text("Тестовая раскладка").font(.text(17, .semibold)); Text("Все жанры и редкие ворота в двух минутах пешком").font(.text(14, .regular)).foregroundStyle(.white.opacity(0.75)) }.tint(sun)
                    Button("Побежали") { m.start() }.buttonStyle(Big(fill: sun))
                    HStack {
                        if m.lastRun != nil { Button { m.openLast() } label: { Label("Прошлая пробежка", systemImage: "play.circle.fill").lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect) } }
                        Button { m.startDemo() } label: { Text("Симуляция").lineLimit(1).frame(minWidth: 110, maxWidth: m.lastRun == nil ? .infinity : nil, minHeight: 44).contentShape(.rect) }
                    }.font(.text(16, .semibold)).foregroundStyle(.white.opacity(0.85))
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
    var body: some View { HStack(spacing: 8) { ForEach(Genre.allCases, id: \.self) { g in Text(g.title).font(.text(15, .bold)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 32).background(g.color, in: .capsule) } } }
}
/// Что лежит в выбранной точке, сколько до неё и что она даст.
struct TargetCard: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.seconds
        if let t = m.target {
            HStack(spacing: 14) {
                Image(systemName: icon(t)).font(.text(24, .bold)).frame(width: 52, height: 52).background(tint(t), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(t)).font(.text(19, .heavy))
                    Text(gives(t)).font(.text(15, .medium)).fixedSize(horizontal: false, vertical: true)
                    Text("\(km(t.distance)), \(minutes(t.distance)) бегом").font(.text(17, .bold)).foregroundStyle(sun)
                }
                Spacer(minLength: 0)
                Button { m.select(nil) } label: { Image(systemName: "xmark").font(.text(18, .bold)).frame(width: 48, height: 48).contentShape(.rect) }.accessibilityLabel("Закрыть")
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
    func makeBody(configuration c: Configuration) -> some View { c.label.font(.text(18, .semibold)).foregroundStyle(ink).frame(maxWidth: .infinity, minHeight: 56).background(fill, in: .rect(cornerRadius: 18)).opacity(c.isPressed ? 0.7 : 1) }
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
            } else { Text("Звук этой пробежки не записался.").font(.text(17, .semibold)) }
            Button("На карту") { m.home() }.buttonStyle(Big(fill: .white.opacity(0.16), ink: .white))
        }.padding(20).foregroundStyle(.white).background(night)
    }
    private func stat(_ v: String, _ l: String) -> some View { VStack(alignment: .leading) { Text(v).font(.wide(20)); Text(l).font(.text(14, .regular)).foregroundStyle(.white.opacity(0.75)) } }
}
/// Что звучит на этой секунде записи.
struct Moment: View {
    let playback: Playback
    var body: some View {
        if playback.time > 0, let p = playback.log.parts.last(where: { $0.time <= playback.time })?.part {
            Label("\(p.instrument.name), \(p.genre.title)", systemImage: p.instrument.icon).font(.text(17, .bold)).padding(.horizontal, 14).padding(.vertical, 8).background(p.genre.color, in: .capsule)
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
            HStack { Text(countdown(t)); Spacer(); Text(countdown(all)) }.font(.text(16, .semibold)).monospacedDigit()
        }
        .accessibilityElement().accessibilityLabel("Перемотка").accessibilityValue("\(countdown(t)) из \(countdown(all))")
        .accessibilityAdjustableAction { playback.seek(to: t + ($0 == .increment ? 15 : -15)) }
    }
}
