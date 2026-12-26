import ARKit
import Core
import MapKit
import SwiftUI

let sun = Color(red: 1, green: 0.78, blue: 0.15), hot = Color(red: 1, green: 0.3, blue: 0.2), night = Color(red: 0.07, green: 0.08, blue: 0.11)
/// Цвет ступени: от холодного к горячему.
func heat(_ l: Int) -> Color { let t = Double(l) / 10; return Color(hue: t < 0.5 ? 0.55 - t * 0.84 : 0.13 - (t - 0.5) * 0.24, saturation: 0.35 + 0.5 * t, brightness: 0.95) }
extension Font { static func wide(_ s: CGFloat, _ w: Font.Weight = .bold) -> Font { .system(size: s, weight: w).width(.expanded) } }
extension GeoPoint { var cl: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) } }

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

// MARK: карта

/// Ноты и след на настоящей карте. Круги лежат на земле в масштабе, поэтому видно, на какой они дорожке.
struct RunMap: View {
    @Environment(RunModel.self) private var m
    enum Mode { case overview, follow, mini, trail }
    let mode: Mode
    @State private var camera = MapCameraPosition.automatic
    var body: some View {
        Map(position: $camera, interactionModes: mode == .mini || mode == .follow ? [] : .all) {
            let net = m.network; let _ = m.seconds; if let run = m.run {
                if mode != .trail {
                    ForEach(Array(run.lanes.filter { l in l.points.contains { simd_distance($0, m.place) < 400 } }.enumerated()), id: \.offset) { _, l in
                        MapPolyline(coordinates: l.points.map { net.projection.geo($0).cl }).stroke(l.genre.color.opacity(0.8), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    }
                    ForEach(run.near(m.place, radius: mode == .overview ? 420 : mode == .mini ? 90 : 230)) { p in
                        MapCircle(center: net.projection.geo(p.position).cl, radius: (p.kind == .note ? 3 : 5) * (mode == .overview ? 1.5 : 1))
                            .foregroundStyle(p.kind == .note ? sun : hot).stroke(.black.opacity(0.5), lineWidth: 1)
                    }
                }
                ForEach(Array(segments(run).enumerated()), id: \.offset) { _, s in
                    MapPolyline(coordinates: s.points.map { net.projection.geo($0).cl }).stroke(heat(s.level), style: StrokeStyle(lineWidth: mode == .mini ? 4 : 7, lineCap: .round, lineJoin: .round))
                }
                if mode != .trail {
                    ForEach(run.visibleRares) { r in
                        Annotation("", coordinate: net.projection.geo(r.position).cl) {
                            VStack(spacing: 2) {
                                Text(countdown(r.expires - run.elapsed)).font(.system(size: 17, weight: .heavy)).monospacedDigit()
                                Image(systemName: "sparkles").font(.system(size: 22, weight: .black))
                            }.foregroundStyle(.white).padding(8).background(rareTint, in: .rect(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(.white, lineWidth: 2)).accessibilityLabel("Редкая нота: \(r.sound.name)")
                        }
                    }
                    Annotation("", coordinate: net.projection.geo(m.place).cl) {
                        Image(systemName: mode == .overview ? "circle.fill" : "location.north.fill").font(.system(size: mode == .mini ? 16 : 26)).foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 3)
                    }
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: mode == .overview ? .automatic : .muted, pointsOfInterest: .excludingAll)).mapControlVisibility(.hidden)
        .onChange(of: m.place, initial: true) { follow() }
        .onChange(of: m.network.projection.origin) { follow() }
    }
    private func follow() {
        let net = m.network, c = net.projection.geo(m.place).cl, course = 90 - m.look * 180 / .pi
        switch mode {
        case .overview: camera = .camera(MapCamera(centerCoordinate: c, distance: 900, heading: 20, pitch: 50))
        case .follow: withAnimation(.linear(duration: 0.15)) { camera = .camera(MapCamera(centerCoordinate: c, distance: 260, heading: course, pitch: 62)) }
        case .mini: camera = .camera(MapCamera(centerCoordinate: c, distance: 330, heading: course, pitch: 0))
        case .trail: camera = .automatic
        }
    }
    private func segments(_ run: Run) -> [(level: Int, points: [P2])] {
        var out: [(level: Int, points: [P2])] = []
        for t in run.trail { if out.last?.level == t.level { out[out.count - 1].points.append(t.p) } else { let l = out.last?.points.last; out.append((t.level, (l.map { [$0] } ?? []) + [t.p])) } }
        return out.filter { $0.points.count > 1 }
    }
}

// MARK: экраны

struct HomeView: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        @Bindable var m = m
        ZStack(alignment: .bottom) {
            RunMap(mode: .overview).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("Трек").font(.wide(54, .black))
                Text(status).font(.system(size: 17)).fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: $m.testLayout) { Text("Тестовая раскладка").font(.system(size: 17, weight: .semibold)); Text("Редкие ноты и все ступени в двух минутах пешком").font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)) }.tint(sun)
                Button("Побежали") { m.start() }.buttonStyle(Big(fill: sun))
                if let fix { Button(fix) { m.retry() }.buttonStyle(Big(fill: .white.opacity(0.16), ink: .white)) }
                Button("Симуляция: кампус CMU") { m.startDemo() }.buttonStyle(Big(fill: .white.opacity(0.16), ink: .white))
                Text("Дорожки © участники OpenStreetMap").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
            }
            .padding(22).frame(maxWidth: .infinity, alignment: .leading).background(night.clipShape(.rect(topLeadingRadius: 28, topTrailingRadius: 28)).ignoresSafeArea())
        }
    }
    /// Что происходит прямо сейчас. Бежать можно в любом случае.
    private var status: String {
        let ahead = "Беги куда хочешь: ноты появятся впереди."
        return switch m.status {
        case .locating: "Ищу GPS" + (m.accuracy.map { ", пока с точностью \(Int($0)) м" } ?? "") + ". Можно уже бежать: ноты появятся впереди."
        case .imprecise: "Выключена «Точная геопозиция», дорожки не найти. \(ahead)"
        case .denied: "Нет доступа к геопозиции, считаю по шагам. \(ahead)"
        case .loading: "Загружаю дорожки рядом. Можно уже бежать."
        case .noPaths: "На карте здесь нет дорожек. \(ahead)"
        case .offline: "Дорожки не загрузились: сервер карт не отвечает. Пробую снова каждые 15 секунд. \(ahead)"
        case .ready: "Ноты лежат на дорожках и тихих улицах вокруг. Чем больше соберёшь, тем мощнее трек."
        }
    }
    private var fix: String? { switch m.status { case .imprecise, .denied: "Открыть Настройки"; case .offline: "Загрузить дорожки сейчас"; default: nil } }
}
struct Big: ButtonStyle {
    var fill: Color, ink = Color.black
    func makeBody(configuration c: Configuration) -> some View { c.label.font(.system(size: 18, weight: .semibold)).foregroundStyle(ink).frame(maxWidth: .infinity, minHeight: 56).background(fill, in: .rect(cornerRadius: 18)).opacity(c.isPressed ? 0.7 : 1) }
}

struct RunView: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        @Bindable var m = m
        ZStack {
            if m.camera { WorldView(model: m).ignoresSafeArea() } else { RunMap(mode: .follow).ignoresSafeArea() }
            
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Stage.title(m.score)).font(.wide(27, .heavy)).contentTransition(.numericText())
                        Text(next).font(.system(size: 16, weight: .medium))
                        Text("Дорожка: \(m.genre.title)").font(.system(size: 15, weight: .bold)).padding(.horizontal, 10).padding(.vertical, 5).background(m.genre.color, in: .capsule)
                    }
                    Spacer()
                    Button { withAnimation(.easeInOut(duration: 0.25)) { m.toggleCamera() } } label: {
                        Group { if !m.camera { Label("Камера", systemImage: "camera.fill").labelStyle(.iconOnly).font(.system(size: 24)).frame(width: 64, height: 64).background(night) } else { RunMap(mode: .mini).frame(width: 112, height: 112).allowsHitTesting(false) } }
                            .clipShape(.circle).overlay(Circle().stroke(.white, lineWidth: 2.5))
                    }.accessibilityLabel(!m.camera ? "Показать камеру" : "Показать карту")
                }
                if let t = m.toast { Text(t).font(.wide(30, .black)).multilineTextAlignment(.center).padding(.top, 60).transition(.scale(scale: 0.8).combined(with: .opacity)) }
                Spacer()
                Pointer()
                TrackBar(score: m.score, beat: m.beat).frame(height: 84).padding(.top, 14)
                HStack(alignment: .lastTextBaseline) {
                    Meter(); Spacer()
                    Button("Финиш") { m.finish() }.font(.system(size: 17, weight: .semibold)).padding(.horizontal, 18).frame(minHeight: 46).background(night, in: .capsule).buttonStyle(.plain)
                }.monospacedDigit().padding(.top, 10)
                if m.isDemo { HStack { Text("\(Int(m.demoSpeed)) км/ч").monospacedDigit().frame(width: 66, alignment: .leading); Slider(value: $m.demoSpeed, in: 0...16, step: 1).tint(sun).accessibilityLabel("Скорость симуляции") }.font(.system(size: 15, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 4).background(night.opacity(0.85), in: .capsule).padding(.top, 8) }
            }
            .shadow(color: .black.opacity(0.55), radius: 5).padding(.horizontal, 20).padding(.top, 8).animation(.spring(duration: 0.35), value: m.toast)
        }.foregroundStyle(.white)
    }
    private var next: String {
        guard let n = Stage.next(m.score) else { return "Собрано \(m.score). Это финал" }
        return "Ещё \(n.left) до «\(n.name)»"
    }
}
struct Meter: View {
    @Environment(RunModel.self) private var m
    var body: some View { let _ = m.place; Text(km(m.run?.distance ?? 0)).font(.wide(30, .heavy)); Text(pace(m.speed)).font(.wide(18)).padding(.leading, 12) }
}
func km(_ d: Double) -> String { d < 1000 ? "\(Int(d)) м" : String(format: "%.2f км", d / 1000).replacingOccurrences(of: ".", with: ",") }
func pace(_ v: Double) -> String { guard v > 0.7 else { return "–" }; let s = Int(1000 / v); return String(format: "%d:%02d /км", s / 60, s % 60) }

/// Подсказка, куда бежать, когда ближайшей ноты нет в кадре.
struct Pointer: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        let _ = m.place
        if let t = m.nearest() {
            let a = m.bearing(to: t.position), d = simd_distance(t.position, m.here)
            if abs(a) > 0.4 || d > 45 {
                HStack(spacing: 8) { Image(systemName: "arrow.up").rotationEffect(.radians(a)); Text("\(Int(d)) м").monospacedDigit() }
                    .font(.system(size: 19, weight: .bold)).foregroundStyle(.black).padding(.horizontal, 18).padding(.vertical, 11).background(sun, in: .capsule).accessibilityLabel("Ближайшая нота")
            }
        }
    }
}

/// Растущий трек: каждая ступень добавляет столбики, и все они качаются в темпе шагов.
struct TrackBar: View {
    let score: Int, beat: () -> Double
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            Canvas { g, s in
                let n = 44, w = s.width / CGFloat(n), l = Stage.level(score), filled = (Double(l) + Stage.fraction(score)) / 11, ph = beat(), t = tl.date.timeIntervalSinceReferenceDate
                for i in 0..<n {
                    let u = Double(i) / Double(n), on = u < filled, k = min(10, Int(u * 11))
                    let base = 0.16 + 0.68 * u, wob = on ? pow(1 - ph, 2) * 0.22 + 0.12 * sin(t * (5 + Double(i % 5)) + Double(i) * 1.7) * u : 0
                    let h = max(6, s.height * (on ? base + wob : 0.07))
                    g.fill(Path(roundedRect: CGRect(x: CGFloat(i) * w + 1, y: s.height - h, width: w - 2.5, height: h), cornerRadius: 2.5), with: .color(on ? heat(k) : .white.opacity(0.45)))
                }
            }
        }.accessibilityHidden(true)
    }
}

struct DoneView: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            RunMap(mode: .trail).clipShape(.rect(cornerRadius: 26))
            Text(Stage.all[m.level].name).font(.wide(36, .black))
            Text(m.level == Stage.all.count - 1 ? "Ты разогнал трек до максимума." : "Досюда ты разогнал трек. Впереди ещё \(Stage.all.count - 1 - m.level) из \(Stage.all.count - 1) ступеней.").font(.system(size: 17)).fixedSize(horizontal: false, vertical: true)
            HStack { stat(km(m.run?.distance ?? 0), "дистанция"); Spacer(); stat(time, "в движении"); Spacer(); stat("\(m.run?.notes ?? 0) + \(m.run?.records ?? 0)", "ноты и пластинки") }
            TrackBar(score: m.score, beat: m.beat).frame(height: 64)
            Button(m.playingBack ? "Остановить" : "Слушать свой трек") { m.togglePlayback() }.buttonStyle(Big(fill: sun))
            Button("На карту") { m.home() }.buttonStyle(Big(fill: .white.opacity(0.16), ink: .white))
        }.padding(20).foregroundStyle(.white).background(night)
    }
    private var time: String { let t = Int(m.run?.moving ?? 0); return String(format: "%d:%02d", t / 60, t % 60) }
    private func stat(_ v: String, _ l: String) -> some View { VStack(alignment: .leading) { Text(v).font(.wide(20)); Text(l).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)) } }
}
