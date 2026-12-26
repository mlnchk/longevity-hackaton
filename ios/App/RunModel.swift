import Core
import CoreLocation
import CoreMotion
import Observation
import simd
import UIKit

/// Состояние приложения: где бегун, какие ноты рядом, что звучит.
@MainActor @Observable final class RunModel: NSObject {
    enum Phase { case home, running, done }
    enum Loading: Equatable { case idle, loading, ready, failed(String) }

    private(set) var phase = Phase.home
    private(set) var loading = Loading.idle
    private(set) var network: PathNetwork?
    /// Меняется каждый кадр, поэтому экраны перерисовываются по `place`, а не по нему.
    @ObservationIgnored private(set) var run: Run?
    private(set) var isDemo = false
    /// Позиция на карте и направление взгляда, обновляются 10 раз в секунду для интерфейса.
    private(set) var place = P2.zero
    @ObservationIgnored private(set) var look = 0.0
    private(set) var speed = 0.0
    private(set) var cadence = 0.0
    private(set) var level = 0
    private(set) var score = 0
    private(set) var toast: String?
    var showMap = false
    /// Скорость симуляции, км/ч.
    var demoSpeed = 10.0
    private(set) var playingBack = false

    // Горячие данные кадра, интерфейс за ними не следит.
    @ObservationIgnored var aligner = Aligner()
    @ObservationIgnored private(set) var here = P2.zero
    @ObservationIgnored var demo: Demo?
    @ObservationIgnored var onCollect: ((Pickup) -> Void)?
    @ObservationIgnored private var synth: Synth?
    @ObservationIgnored private let audio = AudioOutput()
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let pedometer = CMPedometer()
    @ObservationIgnored private var lastStep = 0.0
    @ObservationIgnored private var lastUI = 0.0
    @ObservationIgnored private var lastAR = 0.0
    @ObservationIgnored private var lastPing = 0.0
    @ObservationIgnored private var caught = 0
    @ObservationIgnored private var drive = Drive()
    @ObservationIgnored private var gps: P2?
    @ObservationIgnored private var gpsCourse: Double?
    @ObservationIgnored private var lastPlace: (p: P2, t: Double)?
    @ObservationIgnored private var stepsAt = 0.0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    private var userOrigin: GeoPoint?

    /// Вшитый участок: озёра Ang Kaew и Tad Chompoo, кампус Chiang Mai University.
    static let sample = GeoPoint(lat: 18.8054, lon: 98.9487)

    func boot() {
        guard loading == .idle else { return }
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.activityType = .fitness
        #if DEBUG
        // Для проверки из терминала: simctl launch ... -demo YES -kmh 16 -map YES -finish 20
        let d = UserDefaults.standard
        if d.bool(forKey: "demo") {
            startDemo(); showMap = d.bool(forKey: "map")
            if d.integer(forKey: "kmh") > 0 { demoSpeed = Double(d.integer(forKey: "kmh")) }
            let end = d.integer(forKey: "finish"); if end > 0 { Task { try? await Task.sleep(for: .seconds(end)); finish() } }
            return
        }
        #endif
        if [.denied, .restricted].contains(location.authorizationStatus) { loadSample() }
        else { loading = .loading; location.requestWhenInUseAuthorization(); location.startUpdatingLocation() }
    }

    // MARK: дорожки

    private func loadSample() {
        guard let url = Bundle.main.url(forResource: "cmu", withExtension: "json"), let data = try? Data(contentsOf: url) else { return }
        network = try? PathNetwork(json: data, origin: Self.sample)
        run = network.map { Run(network: $0, seed: 1, start: .zero) }; place = .zero
    }
    private func loadPaths(at g: GeoPoint) async {
        // Округляем примерно до 100 м: точное место серверу не нужно, а повторный запуск берёт кеш.
        let o = GeoPoint(lat: (g.lat * 1000).rounded() / 1000, lon: (g.lon * 1000).rounded() / 1000)
        let file = URL.cachesDirectory.appending(path: "paths_\(o.lat)_\(o.lon).json")
        loading = .loading
        do {
            let data: Data
            if let cached = try? Data(contentsOf: file) { data = cached } else { data = try await Self.download(o); try? data.write(to: file) }
            try await show(data, origin: o, at: g)
        } catch {
            // На кампусе работаем и без интернета: дорожки уже внутри приложения.
            let km = simd_length(Projection(origin: Self.sample).meters(g)) / 1000
            if km < 0.7, let url = Bundle.main.url(forResource: "cmu", withExtension: "json"), let data = try? Data(contentsOf: url), (try? await show(data, origin: Self.sample, at: g)) != nil { return }
            loading = .failed("Не удалось загрузить дорожки. Проверь интернет.")
        }
    }
    private func show(_ data: Data, origin o: GeoPoint, at g: GeoPoint) async throws {
        let net = try await Task.detached { try PathNetwork(json: data, origin: o) }.value
        guard !net.playable.isEmpty else { loading = .failed("Рядом нет размеченных дорожек."); return }
        network = net; place = net.projection.meters(g); here = place
        run = Run(network: net, seed: Self.today, start: place); loading = .ready
    }
    private static func download(_ o: GeoPoint) async throws -> Data {
        var last: Error = URLError(.badServerResponse)
        for host in ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"] {
            var rq = URLRequest(url: URL(string: host)!, timeoutInterval: 25)
            rq.httpMethod = "POST"; rq.setValue("trek-prototype/0.1", forHTTPHeaderField: "User-Agent")
            var form = CharacterSet.alphanumerics; form.insert(charactersIn: "-._")
            rq.httpBody = Data(("data=" + PathNetwork.query(around: o).addingPercentEncoding(withAllowedCharacters: form)!).utf8)
            do { let (d, r) = try await URLSession.shared.data(for: rq); if (r as? HTTPURLResponse)?.statusCode == 200 { return d } } catch { last = error }
        }
        throw last
    }
    func retry() { if let g = userOrigin { Task { await loadPaths(at: g) } } else { loading = .loading; location.startUpdatingLocation() } }
    /// Раскладка меняется каждый день: на том же маршруте ноты лежат иначе.
    private static var today: UInt64 { UInt64(Date.now.timeIntervalSince1970 / 86400) }

    // MARK: пробежка

    func startReal() {
        guard let net = network, loading == .ready else { return }
        isDemo = false; begin(net, start: here, seed: Self.today)
        location.allowsBackgroundLocationUpdates = true; location.pausesLocationUpdatesAutomatically = false; location.startUpdatingLocation()
        if CMPedometer.isCadenceAvailable() {
            pedometer.startUpdates(from: .now) { [weak self] d, _ in
                let c = d?.currentCadence?.doubleValue
                Task { @MainActor in if let self, let c { self.cadence = c * 60; self.stepsAt = CACurrentMediaTime() } }
            }
        }
    }
    func startDemo() {
        loadSample()
        guard let net = network, let d = Demo(network: net) else { return }
        location.stopUpdatingLocation()
        demo = d; isDemo = true; begin(net, start: d.bot.position, seed: UInt64.random(in: 0...9999))
    }
    private func begin(_ net: PathNetwork, start: P2, seed: UInt64) {
        run = Run(network: net, seed: seed, start: start)
        aligner = Aligner(); here = start; place = start; level = 0; score = 0; caught = 0; speed = 0; cadence = 0; lastPlace = nil; lastAR = 0; drive = Drive(); showMap = false; playingBack = false
        let s = Synth(sampleRate: audio.sampleRate, seed: seed &+ UInt64(Date.now.timeIntervalSince1970)); synth = s; audio.play(s)
        phase = .running; UIApplication.shared.isIdleTimerDisabled = true; lastStep = CACurrentMediaTime()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 15, repeats: true) { [weak self] _ in
            // Пока экран рисуется, шаги идут от кадров. Таймер нужен, когда телефон в кармане.
            MainActor.assumeIsolated { guard let self, CACurrentMediaTime() - self.lastStep > 0.1 else { return }; self.step() }
        }
        say("Беги к ближайшей ноте")
    }
    func finish() {
        timer?.invalidate(); timer = nil; if !isDemo { pedometer.stopUpdates() }; location.allowsBackgroundLocationUpdates = false; location.stopUpdatingLocation()
        demo = nil; onCollect = nil; audio.stop(); toast = nil; phase = .done; UIApplication.shared.isIdleTimerDisabled = false
    }
    func togglePlayback() {
        guard let s = synth else { return }
        playingBack.toggle()
        if playingBack { s.update { $0.effort = 1; $0.bpm = max(150, $0.bpm) }; audio.play(s) } else { audio.stop() }
    }
    func home() {
        audio.stop(); synth = nil; playingBack = false; phase = .home; loading = .idle; run = nil; network = nil; userOrigin = nil; isDemo = false; boot()
    }

    /// Поза камеры из ARKit (или симуляции) в метрах мира AR.
    func arMoved(to p: P2, heading: Double, tracking: Bool, dt: Double) {
        if tracking { aligner.moved(to: p, dt: dt); lastAR = CACurrentMediaTime() }
        look = heading + aligner.angle
    }

    /// Один шаг игры.
    func step() {
        let now = CACurrentMediaTime(), dt = min(0.5, now - lastStep); lastStep = now
        guard phase == .running, dt > 0 else { return }
        let arFresh = now - lastAR < 0.6
        if arFresh, aligner.ready, let ar = arPosition { here = aligner.toMap(ar) }
        else if let g = gps { here += (g - here) * min(1, dt * 1.5); if let c = gpsCourse, !arFresh { look = c } }

        if let l = lastPlace, now - l.t > 0.5 {
            let v = simd_distance(here, l.p) / (now - l.t); speed += (min(8, v) - speed) * 0.45; lastPlace = (here, now)
        } else if lastPlace == nil { lastPlace = (here, now) }
        // Нет данных о шагах - оцениваем каденс по скорости.
        if isDemo || now - stepsAt > 4 { cadence = speed < 0.5 ? 0 : min(186, max(90, 60 + speed * 38)) }

        for p in run?.move(to: here, dt: dt) ?? [] { collected(p) }
        let sc = run?.score ?? 0, lv = Stage.level(sc)
        drive.update(speed: speed, cadence: cadence, dt: dt)
        synth?.update { c in
            c.level = lv; c.fraction = Stage.fraction(sc); c.lift = Stage.lift(sc); c.rares = Set(run?.sounds ?? [])
            c.bpm = drive.bpm; c.effort = drive.effort
        }
        if now - lastUI > 0.1 {
            lastUI = now; place = here; score = sc
            if lv != level { level = lv; say(Stage.all[lv].name); UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
        if now - lastPing > 1.6, speed > 0.4, let t = nearest() { lastPing = now; synth?.ping(pan: pan(to: t.position), near: max(0, 1 - simd_distance(t.position, here) / 60)) }
    }
    @ObservationIgnored var arPosition: P2?
    /// Фаза доли 0...1 для анимации.
    func beat() -> Double { phase == .running || playingBack ? synth?.beat.phase ?? 1 : 1 }
    private func collected(_ p: Pickup) {
        if case .rare(let s) = p.kind { synth?.collect(rare: s); say("Редкая нота: \(s.name)") }
        else { synth?.collect(index: caught, pan: pan(to: p.position), record: p.kind == .record); caught += 1 }
        UIImpactFeedbackGenerator(style: p.kind == .record ? .heavy : .light).impactOccurred(); onCollect?(p)
        if p.kind == .record { say("Пластинка: +\(p.value)") }
    }
    /// Угол до точки относительно взгляда, вправо положительный.
    func bearing(to p: P2) -> Double { let d = p - here; return angleDiff(look, atan2(d.y, d.x)) }
    private func pan(to p: P2) -> Double { max(-0.9, min(0.9, sin(bearing(to: p)) * 1.2)) }
    /// Ближайшая нота, с предпочтением тех, что впереди.
    func nearest() -> Pickup? {
        run?.near(here, radius: 120).min { a, b in cost(a) < cost(b) }
    }
    private func cost(_ p: Pickup) -> Double { simd_distance(p.position, here) * (1.4 - 0.6 * cos(bearing(to: p.position))) }
    private func say(_ t: String) {
        toast = t; toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { toast = nil } }
    }

    /// Точка GPS в метрах карты.
    func gpsFix(_ p: P2, accuracy: Double, course: Double?) {
        let s = network?.snap(p, course: course, within: 12); gps = s?.point ?? p; gpsCourse = course
        if CACurrentMediaTime() - lastAR < 0.6 { aligner.fix(p, accuracy: accuracy, course: course, network: network) }
    }
}

extension RunModel: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated {
            guard phase == .home else { return }
            switch m.authorizationStatus {
            case .denied, .restricted: loadSample(); loading = .failed("Нет доступа к геопозиции. Включить можно в Настройках.")
            case .notDetermined: break
            default: m.startUpdatingLocation()
            }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations ls: [CLLocation]) {
        MainActor.assumeIsolated {
            guard !isDemo || phase == .home, let l = ls.last, l.horizontalAccuracy > 0 else { return }
            let g = GeoPoint(lat: l.coordinate.latitude, lon: l.coordinate.longitude)
            // Дорожки грузим один раз на первой точной точке, дальше только двигаем метку.
            if phase == .home, network == nil, userOrigin == nil, l.horizontalAccuracy < 100 {
                userOrigin = g; isDemo = false; Task { await loadPaths(at: g) }; return
            }
            guard let net = network, loading == .ready else { return }
            let p = net.projection.meters(g)
            if phase == .running { gpsFix(p, accuracy: l.horizontalAccuracy, course: l.course >= 0 && l.speed > 1 ? (90 - l.course) * .pi / 180 : nil) } else { here = p; place = p }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {
        MainActor.assumeIsolated { if phase == .home, network == nil, (e as? CLError)?.code != .locationUnknown { loadSample(); loading = .failed("Геопозиция недоступна.") } }
    }
}

/// Симуляция: бегун на реальных дорожках, но датчики врут так же, как на улице.
/// GPS гуляет на несколько метров, компас повёрнут на 10 градусов. Выравнивание работает по-настоящему.
struct Demo {
    var bot: PathBot
    let twist = 10.0 * .pi / 180
    private(set) var ar = P2.zero
    private(set) var heading: Double
    private(set) var bob = 0.0
    private var bias = P2(2.5, -2)
    private var clock = 0.0
    private var v = 0.0
    private var r = SeededRandom(4)
    private var started: P2
    init?(network: PathNetwork) { guard let b = PathBot(network: network, near: P2(51, 327)) else { return nil }; bot = b; heading = b.course; started = b.position }
    /// Мир AR -> настоящая карта.
    var truth: (angle: Double, shift: P2) { (twist, started) }
    mutating func advance(dt: Double, kmh: Double) -> (gps: P2, course: Double)? {
        v += (kmh / 3.6 - v) * min(1, dt * 2); bot.advance(v * dt); bob += v * dt
        heading += angleDiff(bot.course, heading) * min(1, dt * 2.2)
        let d = bot.position - started; ar = P2(d.x * cos(-twist) - d.y * sin(-twist), d.x * sin(-twist) + d.y * cos(-twist))
        clock += dt; guard clock > 1 else { return nil }; clock = 0
        bias = bias * 0.95 + P2(r.unit() - 0.5, r.unit() - 0.5) * 2.6
        return (bot.position + bias, bot.course)
    }
}
