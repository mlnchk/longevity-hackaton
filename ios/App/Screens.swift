import ARKit
import Core
import SwiftUI

func countdown(_ s: Double) -> String { let t = max(0, Int(s)); return String(format: "%d:%02d", t / 60, t % 60) }

struct RootView: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        @Bindable var m = m
        Group { switch m.phase { case .home: HomeView(); case .running: RunView(); case .done: DoneView().overlay(alignment: .top) { VoiceCaption().padding(.horizontal, Gap.edge) } } }.sheet(isPresented: $m.tuning) { DevMenu().environment(m).preferredColorScheme(.dark) }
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
    @State private var panel: CGFloat = 430
    var body: some View {
        ZStack(alignment: .bottom) {
            GameMap(mode: .home, camera: camera, bottom: panel, top: 50).ignoresSafeArea()
            VStack(spacing: 10) {
                HStack(alignment: .bottom) { Credit(); Spacer(); if !camera.follow { Button { camera.recenter() } label: { Round(icon: "location.fill") }.accessibilityLabel("Back to me") } }.padding(.horizontal, 16)
                if m.target != nil { TargetCard().padding(.horizontal, 12) }
                VStack(alignment: .leading, spacing: Gap.wide) {
                    HStack {
                        Text("Trek").font(.big(42)).contentShape(.rect).onLongPressGesture(minimumDuration: 0.6) { m.tuning = true }
                        Spacer()
                        if m.lastRun != nil { Button { m.openLast() } label: { Label("Last run", systemImage: "play.circle.fill").font(.text(17)).foregroundStyle(quiet).frame(minHeight: 48).contentShape(.rect) }.buttonStyle(.plain) }
                    }
                    if let status { Text(status).font(.text(17, .medium)).fixedSize(horizontal: false, vertical: true) }
                    if let fix { Button(fix) { m.retry() }.buttonStyle(Big(fill: key, ink: .white)) }
                    // Чуть шире остального, иначе три коротких имени не встают в ряд.
                    Flow(gap: Gap.tight) { ForEach([Genre.funk, .hyperpop, .garageRock, .industrialRock, .orchestral], id: \.self) { g in
                        let on = m.genres.contains(g)
                        GenreChip(genre: g, title: g.short, on: on, ink: on ? night : quiet, fill: on ? g.color : key, refused: m.refused[g] ?? 0) { m.toggle(g) }
                    } }.padding(.horizontal, -8)
                    Button("Run") { m.start() }.buttonStyle(Big(fill: .white))
                }
                .padding(.horizontal, Gap.side).padding(.top, 20).frame(maxWidth: .infinity, alignment: .leading)
                .background(night.clipShape(.rect(topLeadingRadius: Corner.panel, topTrailingRadius: Corner.panel)).ignoresSafeArea())
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panel = $0 + 34 }
            }
        }.foregroundStyle(.white)
    }
    /// Что мешает прямо сейчас. Бежать можно в любом случае.
    private var status: String? {
        let ahead = "Run anywhere: arches will pop up ahead."
        return switch m.status {
        case .locating: "Looking for GPS" + (m.accuracy.map { ", \(Int($0)) m off so far" } ?? "") + ". You can start already."
        case .imprecise: "Precise Location is off, so Trek can't find roads. \(ahead)"
        case .denied: "No access to your location, counting steps instead. \(ahead)"
        case .loading: "Loading roads nearby. You can start already."
        case .noPaths: "No roads on the map here. \(ahead)"
        case .offline: "The map server isn't answering. Trying again every 15 seconds."
        case .ready: nil
        }
    }
    private var fix: String? { switch m.status { case .imprecise, .denied: "Open Settings"; case .offline: "Load roads now"; default: nil } }
}
/// Что лежит в выбранной точке, сколько до неё и что она даст.
struct TargetCard: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.seconds
        if let t = m.target {
            HStack(spacing: 14) {
                Image(systemName: icon(t)).font(.text(24, .bold)).foregroundStyle(night).frame(width: 52, height: 52).background(tint(t), in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(t)).font(.text(19, .heavy))
                    Text(gives(t)).font(.text(15, .medium)).fixedSize(horizontal: false, vertical: true)
                    Text("\(km(t.distance)), \(minutes(t.distance)) of running").font(.text(17, .bold)).foregroundStyle(quiet)
                }
                Spacer(minLength: 0)
                Button { m.select(nil) } label: { Image(systemName: "xmark").font(.text(18, .bold)).frame(width: 48, height: 48).contentShape(.rect) }.accessibilityLabel("Close")
            }.foregroundStyle(.white).padding(.leading, 14).padding(.vertical, 12).background(night, in: .rect(cornerRadius: 24))
        }
    }
    private func icon(_ t: RunModel.Target) -> String { t.gate.isRare ? "sparkles" : "music.note" }
    private func tint(_ t: RunModel.Target) -> Color { t.gate.isRare ? rareTint : t.gate.genre.color }
    private func title(_ t: RunModel.Target) -> String { t.gate.isRare ? "Rare \(t.gate.genre.title)" : t.gate.genre.title }
    private func gives(_ t: RunModel.Target) -> String {
        if let r = m.targetRare { return "A long solo and the brightest theme. Gone in \(countdown(r.expires - (m.run?.elapsed ?? 0)))" }
        return t.gate.genre == m.genre ? "Run through it for a solo" : "Run through it to switch genre"
    }
    private func minutes(_ d: Double) -> String { let s = d / beginnerPace; return s < 60 ? "under a minute" : "\(Int((s / 60).rounded())) min" }
}
struct Big: ButtonStyle {
    var fill: Color, ink = night
    func makeBody(configuration c: Configuration) -> some View { c.label.font(.text(20, .heavy)).foregroundStyle(ink).frame(maxWidth: .infinity, minHeight: 56).background(fill, in: .capsule).opacity(c.isPressed ? 0.7 : 1) }
}

/// Финиш: путь на карте, трек отрезками цвета жанра, прослушивание.
struct DoneView: View {
    @Environment(RunModel.self) private var m
    @State private var camera = MapCamera()
    @State private var story: Image?
    var body: some View {
        GeometryReader { box in
            let top = box.size.height * 0.54, log = m.finished, end = log.points.last
            ZStack(alignment: .top) {
                GameMap(mode: .trail, camera: camera, bottom: 24).frame(height: top + 24)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) { Text(km(end?.distance ?? 0)).font(.big(38)); Text("\(end?.gates ?? 0) \(end?.gates == 1 ? "arch" : "arches") in \(countdown(end?.moving ?? 0))").font(.text(17)).foregroundStyle(quiet); Credit().padding(.top, 6) }.monospacedDigit().shadow(color: night, radius: 4)
                    Spacer()
                    Button { m.home() } label: { Round(icon: "xmark") }.accessibilityLabel("Back to the map")
                }.padding(.horizontal, Gap.side).padding(.top, 62)
                VStack(alignment: .leading, spacing: 18) {
                    if let p = m.playback { Player(playback: p) } else { Text("This run has no sound").font(.text(24)); Text(end?.genre.title ?? "").font(.big(42)) }
                    Spacer(minLength: 0)
                    if let story { ShareLink(item: story, preview: SharePreview("My track", image: story)) { Text("Share") }.buttonStyle(Big(fill: .white)) }
                }.padding(.horizontal, Gap.side).padding(.top, 28).padding(.bottom, 34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(night, in: .rect(topLeadingRadius: Corner.panel, topTrailingRadius: Corner.panel)).padding(.top, top)
            }
        }.ignoresSafeArea().foregroundStyle(.white).background(night).statusBarHidden()
        .task { story = Story.picture(m.finished) }
    }
}
/// Трек десятью отрезками: сыгранное ярким, остальное тёмным. Тянут за любое место.
struct Player: View {
    let playback: Playback
    @State private var resume: Bool?
    var body: some View {
        let t = playback.time, all = max(0.1, playback.duration), n = 10, now = min(n - 1, Int(t / all * Double(n))), genre = genre(at: t)
        VStack(alignment: .leading, spacing: 18) {
            GeometryReader { box in
                HStack(spacing: 5) { ForEach(0..<n, id: \.self) { i in
                    let part = min(1, max(0, t / all * Double(n) - Double(i))), c = self.genre(at: (Double(i) + 0.5) / Double(n) * all).color
                    RoundedRectangle(cornerRadius: 8).fill(c).brightness(-0.02).opacity(0.5).overlay(alignment: .leading) { GeometryReader { b in Rectangle().fill(c).frame(width: b.size.width * part) } }.clipShape(.rect(cornerRadius: 8))
                } }
                .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 5, height: 44).offset(x: box.size.width * t / all - 2.5) }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in if resume == nil { resume = playback.playing; playback.pause() }; playback.seek(to: all * v.location.x / box.size.width) }
                    .onEnded { _ in if resume == true, playback.time < all - 0.3 { playback.play() }; resume = nil })
            }.frame(height: 34).accessibilityElement().accessibilityLabel("Position").accessibilityValue("\(countdown(t)) of \(countdown(all))").accessibilityAdjustableAction { playback.seek(to: t + ($0 == .increment ? 15 : -15)) }
            VStack(alignment: .leading, spacing: 0) {
                Text(genre.title).font(.big(42)).lineLimit(1).minimumScaleFactor(0.7)
                Text("part \(now + 1) of \(n)").font(.text(17)).foregroundStyle(quiet)
            }
            HStack(spacing: 20) {
                Button { playback.toggle() } label: { Image(systemName: playback.playing ? "pause.fill" : "play.fill").font(.system(size: 44, weight: .heavy)).foregroundStyle(night).frame(width: 104, height: 104).background(genre.color, in: .circle) }.buttonStyle(.plain).accessibilityLabel(playback.playing ? "Pause" : "Play your track")
                VStack(alignment: .leading, spacing: 0) { Text(countdown(t)).font(.big(50)); Text("of \(countdown(all))").font(.text(17)).foregroundStyle(quiet) }.monospacedDigit()
            }
        }
    }
    private func genre(at t: Double) -> Genre { playback.log.index(at: t).map { playback.log.points[$0].genre } ?? .funk }
}
/// Картинка для сторис: кольцо главного жанра, внутри маршрут. Карты и улиц нет: по ним видно дом бегуна.
struct Story: View {
    let log: RunLog
    var body: some View {
        let genre = main, look = genre.look, end = log.points.last
        ZStack {
            Color(uiColor: hex(0xFFF1B0))
            VStack(spacing: 40) {
                Canvas { g, s in
                    let c = CGPoint(x: s.width / 2, y: s.height / 2), r = s.width / 2 - 16, ink = Color(uiColor: hex(0x210A00))
                    // Семь складок: каждая от светлого гребня к тёмной впадине.
                    var ring = GameMap.outline(.petals(7)).applying(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: r, y: r)); let edge = ring
                    let hole = Path(ellipseIn: CGRect(x: c.x - r * 0.6, y: c.y - r * 0.6, width: r * 1.2, height: r * 1.2)); ring.addPath(hole)
                    var inside = g; inside.clip(to: ring, style: FillStyle(eoFill: true)); inside.fill(ring, with: .color(Color(uiColor: look.tint)), style: FillStyle(eoFill: true))
                    for i in 0..<56 { let a = Double(i) / 56 * 2 * .pi - .pi / 2, k = abs(cos(Double(i) / 56 * 7 * .pi)); var p = Path(); p.move(to: CGPoint(x: c.x + cos(a) * r * 0.6, y: c.y + sin(a) * r * 0.6)); p.addQuadCurve(to: CGPoint(x: c.x + cos(a + 0.32) * r, y: c.y + sin(a + 0.32) * r), control: CGPoint(x: c.x + cos(a + 0.04) * r * 0.86, y: c.y + sin(a + 0.04) * r * 0.86)); inside.stroke(p, with: .color(k > 0.62 ? .white.opacity((k - 0.62) * 1.3) : Color(uiColor: look.bed).opacity((0.62 - k) * 0.75)), lineWidth: r * 0.075) }
                    g.stroke(edge, with: .color(ink), style: StrokeStyle(lineWidth: 12, lineJoin: .round)); g.stroke(hole, with: .color(ink), lineWidth: 12)
                    path(g, in: CGRect(x: c.x - r * 0.36, y: c.y - r * 0.36, width: r * 0.72, height: r * 0.72))
                }.frame(width: 920, height: 920)
                VStack(spacing: 8) {
                    Text("My track").font(.system(size: 190, weight: .heavy)).tracking(-7)
                    Text("\(km(end?.distance ?? 0)) in \(max(1, Int(((end?.moving ?? 0) / 60).rounded()))) min").font(.system(size: 64, weight: .semibold))
                }.foregroundStyle(Color(uiColor: hex(0x210A00)))
            }.padding(.top, 250).padding(.bottom, 340)
        }.frame(width: 1080, height: 1920)
    }
    private var main: Genre { Dictionary(grouping: log.points, by: \.genre).max { $0.value.count < $1.value.count }?.key ?? .funk }
    private func path(_ g: GraphicsContext, in box: CGRect) {
        let xs = log.points.map(\.position.x), ys = log.points.map(\.position.y); guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return }
        let k = min(box.width / max(30, x1 - x0), box.height / max(30, y1 - y0)), put = { (p: P2) in CGPoint(x: box.midX + (p.x - (x0 + x1) / 2) * k, y: box.midY - (p.y - (y0 + y1) / 2) * k) }
        var parts: [(genre: Genre, path: Path)] = []; var all = Path(), prev: CGPoint?
        for p in log.points { let q = put(p.position); if let prev { all.addLine(to: q); if parts.last?.genre != p.genre { var n = Path(); n.move(to: prev); parts.append((p.genre, n)) }; parts[parts.count - 1].path.addLine(to: q) } else { all.move(to: q) }; prev = q }
        func line(_ w: Double) -> StrokeStyle { StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }
        g.stroke(all, with: .color(Color(uiColor: hex(0x210A00))), style: line(44)); for p in parts { g.stroke(p.path, with: .color(Color(uiColor: p.genre.look.bed)), style: line(32)); g.stroke(p.path, with: .color(p.genre.color), style: line(18)) }
    }
    /// `nil`, если пробежка слишком короткая.
    @MainActor static func picture(_ log: RunLog) -> Image? {
        guard log.points.count > 4 else { return nil }
        let r = ImageRenderer(content: Story(log: log)); r.scale = 1
        #if DEBUG
        if let i = r.uiImage, UserDefaults.standard.bool(forKey: "story") { try? i.pngData()?.write(to: URL.documentsDirectory.appending(path: "story.png")) }
        #endif
        return r.uiImage.map { Image(uiImage: $0) }
    }
}
