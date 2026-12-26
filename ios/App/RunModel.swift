import ARKit
import AVFoundation
import Core
import CoreLocation
import CoreMotion
import Observation
import simd
import UIKit

/// Состояние приложения: где бегун, какие ворота рядом, что звучит.
@MainActor @Observable final class RunModel: NSObject {
    enum Phase { case home, running, done }
    /// Что происходит с местом и дорожками. Бежать можно в любом состоянии.
    enum Status: Equatable { case locating, imprecise, denied, loading, ready, noPaths, offline }

    private(set) var phase = Phase.home
    private(set) var status = Status.locating
    private(set) var network = PathNetwork.empty(origin: RunModel.campus) { didSet { mapVersion += 1 } }
    /// Меняется каждый кадр, поэтому экраны перерисовываются по `place`, а не по нему.
    @ObservationIgnored private(set) var run: Run?
    private(set) var isDemo = false
    /// Позиция на карте, обновляется 10 раз в секунду для интерфейса.
    private(set) var place = P2.zero
    /// Направление взгляда или бега.
    @ObservationIgnored private(set) var look = Double.pi / 2
    private(set) var speed = 0.0
    /// Что бегун играет: какая партия пишется, что уже в составе, как темп меняет музыку.
    private(set) var jam: Jam?
    /// Ближайшие ворота впереди: что они предлагают и сколько до них.
    private(set) var ahead: (gate: Gate, distance: Double)?
    /// Развилка впереди, на которой пора выбирать дорогу.
    @ObservationIgnored private(set) var fork: Fork?
    private(set) var level = 0
    private(set) var score = 0
    /// Жанр дорожки под ногами: в нём откроется следующий инструмент.
    private(set) var genre = Genre.garageRock
    private(set) var toast: String?
    /// Растёт, когда меняется загруженный участок карты.
    private(set) var mapVersion = 0
    /// Ворота, на которые нажали: путь к ним нарисован на карте.
    struct Target { let gate: Gate; var route: [P2], distance: Double }
    private(set) var target: Target?
    /// Только что пройденные ворота: экран вспыхивает их цветом.
    private(set) var flash: (count: Int, genre: Genre) = (0, .garageRock)
    /// Почему ворот не видно или они стоят неточно, и что с этим делать.
    private(set) var hint: String?
    /// Что мешает ARKit, приходит от камеры.
    @ObservationIgnored var trackingIssue: String?
    /// Apple узнала место по камере: ворота стоят с точностью около метра.
    @ObservationIgnored private(set) var geoAt = -10.0
    /// Секунды пробежки: часы на экране и таймеры редких ворот идут и на стоянке.
    private(set) var seconds = 0
    /// Ошибка GPS в метрах, `nil`, пока точек нет.
    private(set) var accuracy: Double?
    private(set) var bySteps = false
    /// Панель с картой поверх камеры.
    private(set) var panel = Panel()
    /// Палец держит панель: камера просыпается сразу, не дожидаясь нового уровня.
    @ObservationIgnored var pulling = false
    /// Камера под панелью. Отдыхает: ничего не рисует, но помнит, где она. Спит: выключена совсем.
    enum Lens { case live, resting, asleep }
    private(set) var lens = Lens.live
    /// Есть чем смотреть: камера разрешена и ARKit работает на этом устройстве.
    private(set) var canSee = false
    /// Тестовая раскладка: редкие ворота рядом, ступени открываются быстро.
    var testLayout = UserDefaults.standard.bool(forKey: "testLayout") { didSet { UserDefaults.standard.set(testLayout, forKey: "testLayout"); rebuild(at: here) } }
    /// Выбранная программа. `nil` - свободный бег. Новичок начинает с первой пробежки.
    var plan: Program? = { let id = UserDefaults.standard.string(forKey: "plan"); return id == nil ? .first : Program.all.first { $0.id == id } }() { didSet { UserDefaults.standard.set(plan?.id ?? "free", forKey: "plan") } }
    /// Ведёт по программе. Для экрана обновляется 10 раз в секунду.
    private(set) var coach: Coach?
    /// Крупная надпись программы.
    private(set) var caption: (title: String, note: String?, run: Bool)?
    /// Скорость симуляции, км/ч.
    var demoSpeed = 8.0
    /// Законченная пробежка: след и цифры. Запись звука может не получиться, след остаётся.
    private(set) var finished = RunLog()
    private(set) var playback: Playback?
    /// Есть что послушать с прошлого раза, даже если приложение тогда упало.
    private(set) var lastRun: URL?

    // Горячие данные кадра, интерфейс за ними не следит.
    @ObservationIgnored var aligner = Aligner()
    @ObservationIgnored private(set) var here = P2.zero
    @ObservationIgnored private(set) var demo: Demo?
    @ObservationIgnored var onPass: ((Gate) -> Void)?
    @ObservationIgnored var arPosition: P2?
    @ObservationIgnored private var synth: Synth?
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var lastMark = 0.0
    @ObservationIgnored private var lastKeep = 0.0
    @ObservationIgnored private let audio = AudioOutput()
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let pedometer = CMPedometer()
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var grip = Grip()
    @ObservationIgnored private var coveredAt: Double?
    @ObservationIgnored private var heated = false
    @ObservationIgnored private var track = GroundTrack(at: .zero)
    @ObservationIgnored private var drive = Drive()
    /// Программа каждого кадра и громкость партий по ней.
    @ObservationIgnored private var guide: Coach?
    @ObservationIgnored private var mix = Mix()
    @ObservationIgnored private var captionTask: Task<Void, Never>?
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var lastStep = 0.0
    @ObservationIgnored private var lastUI = 0.0
    @ObservationIgnored private var lastAR = -10.0
    @ObservationIgnored private var lastPing = 0.0
    @ObservationIgnored private var caught = 0
    @ObservationIgnored private var steps = (cadence: 0.0, at: -100.0)
    @ObservationIgnored private var knownRares: Set<Int> = []
    @ObservationIgnored private var warp = 1
    @ObservationIgnored private var routedAt = 0.0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    // Где мы и что загружено.
    @ObservationIgnored private var located = false
    @ObservationIgnored private var bootAt = Date.now
    @ObservationIgnored private var loaded: (center: P2, radius: Double)?
    @ObservationIgnored private var loading = P2.zero
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var seed = RunModel.today
    #if DEBUG
    @ObservationIgnored private var forcedOffline = UserDefaults.standard.bool(forKey: "offline")
    #else
    @ObservationIgnored private let forcedOffline = false
    #endif

    /// Вшитый участок: озёра Ang Kaew и Tad Chompoo, кампус Chiang Mai University.
    static let campus = GeoPoint(lat: 18.8054, lon: 98.9487)
    /// Обычная скорость бегуна с прошлых пробежек.
    private static var usual: Double { get { let v = UserDefaults.standard.double(forKey: "usual"); return (1.2...5).contains(v) ? v : beginnerPace } set { UserDefaults.standard.set(newValue, forKey: "usual") } }
    /// Раскладка меняется каждый день: на том же маршруте ворота стоят иначе.
    private static var today: UInt64 { UInt64(Date.now.timeIntervalSince1970 / 86400) }

    func boot() {
        guard run == nil else { return }
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.activityType = .fitness
        rebuild(at: .zero); bootAt = .now; lastRun = Recorder.last()
        #if DEBUG
        // Для проверки из терминала: simctl launch ... -demo YES -kmh 16 -panel low|mid|top -warp 10 -finish 20. -camera YES то же, что -panel low.
        // -hot YES включает перегрев, -blind YES отбирает камеру.
        let d = UserDefaults.standard, end = d.integer(forKey: "finish")
        // -finish 20 -play YES -seek 60 открывает итог и играет запись, -again YES возвращается на карту и стартует снова.
        if end > 0 { Task {
            try? await Task.sleep(for: .seconds(end)); finish()
            if d.integer(forKey: "seek") > 0 { playback?.seek(to: Double(d.integer(forKey: "seek"))) }
            if d.bool(forKey: "play") { playback?.play() }
            if d.bool(forKey: "again") { try? await Task.sleep(for: .seconds(2)); home(); try? await Task.sleep(for: .seconds(3)); start() }
        } }
        if d.bool(forKey: "last") { openLast(); return }
        if d.bool(forKey: "demo") {
            startDemo(); warp = max(1, d.integer(forKey: "warp"))
            if d.integer(forKey: "kmh") > 0 { demoSpeed = Double(d.integer(forKey: "kmh")) }
            return
        }
        if d.bool(forKey: "run") { Task { try? await Task.sleep(for: .seconds(3)); start() } }
        #endif
        findPlace()
    }

    // MARK: место и дорожки

    private func findPlace() {
        location.requestWhenInUseAuthorization(); location.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { location.startUpdatingHeading() }
        checkAuthorization()
    }
    private func checkAuthorization() {
        switch location.authorizationStatus {
        case .denied, .restricted: status = .denied
        case .notDetermined: break
        default:
            if location.accuracyAuthorization == .reducedAccuracy {
                if status == .locating { status = .imprecise; location.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Run") }
            } else if status == .imprecise || status == .denied { status = .locating; bootAt = .now }
            location.startUpdatingLocation()
        }
    }
    func retry() {
        if [.denied, .imprecise].contains(status) { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
        else { loaded = nil; loadTask?.cancel(); loadTask = nil; loadIfNeeded() }
    }
    private func rebuild(at p: P2) { run = Run(network: network, seed: seed, start: p, test: testLayout); here = p; place = p; track = GroundTrack(at: p); target = nil }

    private func located(at g: GeoPoint, accuracy a: Double) {
        accuracy = a
        // Километровую точку даёт выключенная «Точная геопозиция»: дорожки по ней не найти.
        guard a < 1000 else { return }
        if !located {
            // Первые 5 секунд ждём точку получше, потом берём что есть.
            guard a < 100 || Date.now.timeIntervalSince(bootAt) > 5 else { return }
            located = true
            // Карта становится на место так, чтобы уже пройденное осталось под бегуном.
            network = .empty(origin: Projection(origin: g).geo(-here))
            if phase == .running { run?.adopt(network) } else { rebuild(at: here) }
        }
        if phase == .home {
            let p = network.projection.meters(g); here = p; place = p
            if let s = run?.start, simd_distance(s, p) > 40 { rebuild(at: p) }
        }
        loadIfNeeded()
    }
    /// Загруженные дорожки есть рядом с бегуном, а не только в прошлом месте.
    private var covered: Bool { network.snap(here, within: 300) != nil }
    private func loadIfNeeded() {
        guard located else { return }
        // Бегун уехал, пока грузилось прежнее место: оно больше не нужно.
        if loadTask != nil, simd_distance(loading, here) > 300 { loadTask?.cancel(); loadTask = nil }
        guard loadTask == nil else { return }
        if let l = loaded, simd_distance(l.center, here) < l.radius - 350 { return }
        loading = here
        let c = here, origin = network.projection.origin, geo = network.projection.geo(c)
        if !covered { status = .loading }
        loadTask = Task { await load(around: geo, center: c, origin: origin) }
    }
    /// Сначала ближние дорожки, потом дальние. При ошибке пробуем снова, а бег в это время идёт в свободном режиме.
    private func load(around g: GeoPoint, center: P2, origin: GeoPoint) async {
        defer { if !Task.isCancelled { loadTask = nil } }
        // Кампус вшит в приложение и работает без интернета.
        if simd_length(Projection(origin: Self.campus).meters(g)) < 700, let url = Bundle.main.url(forResource: "cmu", withExtension: "json"), let d = try? Data(contentsOf: url) {
            if await show(d, origin) { loaded = (Projection(origin: origin).meters(Self.campus), 1100); return }
        }
        // Округляем примерно до 100 м: точное место серверу не нужно, а повторный запуск берёт кеш.
        let o = GeoPoint(lat: (g.lat * 1000).rounded() / 1000, lon: (g.lon * 1000).rounded() / 1000)
        func file(_ r: Int) -> URL { URL.cachesDirectory.appending(path: "ways2_\(o.lat)_\(o.lon)_\(r).json") }
        while !Task.isCancelled {
            var done = 0
            for r in [350, 900] {
                if r == 350, FileManager.default.fileExists(atPath: file(900).path) { continue }
                guard let d = await fetch(o, r, cache: file(r)), !Task.isCancelled, await show(d, origin) else { break }
                done = r
            }
            if done == 900 { loaded = (center, 900); return }
            if done == 0, !covered { status = .offline }
            try? await Task.sleep(for: .seconds(15))
        }
    }
    private func fetch(_ o: GeoPoint, _ radius: Int, cache: URL) async -> Data? {
        if let d = try? Data(contentsOf: cache) { return d }
        if forcedOffline { return nil }
        let d = try? await PathLoader.load(around: o, radius: radius) { server, query in
            var rq = URLRequest(url: server, timeoutInterval: 14)
            rq.httpMethod = "POST"; rq.setValue("trek-prototype/0.1", forHTTPHeaderField: "User-Agent")
            var form = CharacterSet.alphanumerics; form.insert(charactersIn: "-._")
            rq.httpBody = Data(("data=" + query.addingPercentEncoding(withAllowedCharacters: form)!).utf8)
            let (d, r) = try await URLSession.shared.data(for: rq)
            guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return d
        }
        if let d { try? d.write(to: cache) }
        return d
    }
    private func show(_ data: Data, _ origin: GeoPoint) async -> Bool {
        guard let net = try? await Task.detached(operation: { try PathNetwork(json: data, origin: origin) }).value, !Task.isCancelled else { return false }
        // Новый участок пуст, а старый ещё под ногами: оставляем старый.
        guard !net.playable.isEmpty || !covered else { return true }
        network = net; status = net.playable.isEmpty ? .noPaths : .ready
        if phase == .running { run?.adopt(net) } else { rebuild(at: here) }
        return true
    }

    // MARK: пробежка

    func start() {
        isDemo = false; begin()
        if location.authorizationStatus == .authorizedWhenInUse || location.authorizationStatus == .authorizedAlways {
            // Нужно, чтобы игра шла с заблокированным экраном.
            location.allowsBackgroundLocationUpdates = true; location.showsBackgroundLocationIndicator = true
            location.pausesLocationUpdatesAutomatically = false; location.startUpdatingLocation()
        }
        if CMPedometer.isCadenceAvailable() {
            pedometer.startUpdates(from: .now) { [weak self] d, _ in
                let c = d?.currentCadence?.doubleValue
                Task { @MainActor in if let self, let c { self.steps = (c * 60, self.clock) } }
            }
        }
    }
    func startDemo() {
        loadTask?.cancel(); loadTask = nil; location.stopUpdatingLocation()
        guard let url = Bundle.main.url(forResource: "cmu", withExtension: "json"), let data = try? Data(contentsOf: url),
              let net = try? PathNetwork(json: data, origin: Self.campus), let d = Demo(network: net) else { return }
        network = net; status = .ready; demo = d; isDemo = true; rebuild(at: d.position); begin()
    }
    private func begin() {
        aligner = Aligner(); drive = Drive(); clock = 0; steps = (0, -100); lastUI = 0; lastAR = -10; geoAt = -10; lastPing = 0
        target = nil; level = 0; score = 0; seconds = 0; caught = 0; speed = 0; knownRares = []; playback = nil; warp = 1; lastMark = 0; lastKeep = 0
        let rate = audio.sampleRate, s = Synth(sampleRate: rate, seed: seed &+ UInt64(Date.now.timeIntervalSince1970), usual: isDemo ? beginnerPace : Self.usual); synth = s; jam = s.jam; ahead = nil; fork = nil
        recorder = Recorder(sampleRate: rate); audio.play(s, into: recorder, rate: rate)
        guide = plan.map(Coach.init); coach = guide; mix = Mix(); caption = nil
        panel = Panel(); grip = Grip(); pulling = false; coveredAt = nil; heated = false; lens = .live; trackingIssue = nil; arPosition = nil
        #if DEBUG
        let d = UserDefaults.standard
        if let l = ["low": Panel.Level.low, "mid": .mid, "top": .top][d.string(forKey: "panel") ?? (d.bool(forKey: "camera") ? "low" : "")] { panel = Panel(l) }
        #endif
        watchCamera(); watchHands()
        phase = .running; UIApplication.shared.isIdleTimerDisabled = true; lastStep = CACurrentMediaTime()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Пока камера рисует, шаги идут от её кадров. Без неё и с погасшим экраном - от таймера.
                let idle = CACurrentMediaTime() - self.lastStep
                if idle > (self.canSee && self.lens == .live ? 0.1 : UIApplication.shared.applicationState == .active ? 0.01 : 0.06) { self.step() }
            }
        }
        // С программой первой приходит её надпись.
        if !canSee || plan == nil { say(!canSee ? "Камеры нет, играем по карте" : network.playable.isEmpty ? "Беги, ворота появятся впереди" : "Беги к ближайшим воротам") }
    }
    func finish() {
        timer?.invalidate(); timer = nil; if !isDemo { pedometer.stopUpdates() }; location.allowsBackgroundLocationUpdates = false; location.stopUpdatingLocation()
        if !isDemo, let v = synth?.jam.usual { Self.usual = v }
        demo = nil; onPass = nil; mark(); audio.stop(); recorder?.close(); toast = nil; motion.stopDeviceMotionUpdates(); UIApplication.shared.isIdleTimerDisabled = false
        playback = recorder.flatMap { Playback($0.folder) }; finished = recorder?.log ?? RunLog(); recorder = nil; phase = .done; guide = nil; coach = nil; caption = nil
    }
    /// Прошлая пробежка из файла.
    func openLast() {
        guard let u = lastRun, let p = Playback(u) else { say("Запись не открылась"); lastRun = nil; return }
        playback = p; finished = p.log; phase = .done
    }
    private func mark() { if let run { recorder?.mark(run, origin: network.projection.origin) } }
    func home() {
        playback?.close(); playback = nil; synth = nil; phase = .home; toast = nil; lastRun = Recorder.last()
        if isDemo { isDemo = false; located = false; loaded = nil; loadTask?.cancel(); loadTask = nil; network = .empty(origin: Self.campus); status = .locating; here = .zero }
        rebuild(at: here); bootAt = .now; findPlace()
    }
    // MARK: панель и камера

    func pull(to l: Panel.Level) { panel.pull(to: l); watchCamera() }
    /// Подняли телефон - панель вниз, опустили - вверх. Без датчика панель двигают только руками.
    private func watchHands() {
        guard !isDemo, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 0.05
        motion.startDeviceMotionUpdates(to: .main) { [weak self] d, _ in
            guard let g = d?.gravity else { return }
            MainActor.assumeIsolated {
                guard let self, self.phase == .running, !self.pulling, let h = self.grip.update(gravity: SIMD3(g.x, g.y, g.z), dt: 0.05) else { return }
                self.panel.held(h); self.watchCamera()
            }
        }
    }
    /// Решает, работает ли камера: под картой она отдыхает, через 45 секунд засыпает, на перегретом телефоне спит.
    private func watchCamera() {
        var can = isDemo || ARWorldTrackingConfiguration.isSupported && ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video)), heat = ProcessInfo.processInfo.thermalState
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "blind") { can = false }
        if UserDefaults.standard.bool(forKey: "hot") { heat = .serious }
        #endif
        if can != canSee || clock == 0 { canSee = can; if !can { say("Камеры нет, играем по карте") } }
        // Просыпается, только когда телефон остыл по-настоящему, а не на границе.
        let hotNow = heated ? heat != .nominal && heat != .fair : heat == .serious || heat == .critical
        if hotNow != heated { heated = hotNow; say(hotNow ? "Телефон нагрелся, камера отдыхает" : "Телефон остыл, камера снова работает") }
        let locked = !can || heated
        if locked != panel.locked { panel.lock(locked); if !locked, let h = grip.hold { panel.held(h) } }
        // Телефон в кармане с открытой камерой: смотреть ей не на что.
        if panel.level == .mid, grip.hold == .lowered, !pulling, clock - lastAR > 30, clock > 40 { panel.pull(to: .top) }
        var next = Lens.live
        if locked { next = .asleep }
        else if panel.level == .top, !pulling {
            let since = coveredAt ?? clock; coveredAt = since
            next = clock - since > 45 ? .asleep : clock - since > 1.2 ? .resting : lens
        } else { coveredAt = nil }
        if next != lens { lens = next }
    }

    /// Поза камеры из ARKit (или симуляции) в метрах мира AR.
    func arMoved(to p: P2, heading: Double, tracking: Bool, dt: Double) {
        if tracking {
            // Камера долго молчала: поворот тот же, место берём с карты.
            if clock - lastAR > 2 { aligner.resume(at: track.position, ar: p) }
            aligner.moved(to: p, dt: dt); aligner.seed(at: track.position); arPosition = p; lastAR = clock
        }
        if tracking || clock - lastAR < 0.6 { look = heading + aligner.angle }
    }
    /// ARKit начал с нуля: прежнее совмещение ни о чём.
    func arRestarted() { aligner = Aligner(); arPosition = nil; geoAt = -10 }

    /// Точная точка от визуальной привязки Apple.
    func geoFix(_ g: GeoPoint) { geoAt = clock; aligner.fix(network.projection.meters(g), accuracy: 1, course: nil, network: nil) }

    /// Один шаг игры.
    func step() {
        let now = CACurrentMediaTime(), dt = min(0.5, now - lastStep); lastStep = now
        guard phase == .running, dt > 0 else { return }
        for _ in 0..<(isDemo ? warp : 1) { tick(dt) }
        if clock - lastUI > 0.1 * Double(warp) {
            lastUI = clock; place = here; score = run?.score ?? 0; speed = track.speed; accuracy = track.accuracy; bySteps = track.bySteps
            if let g = run?.genre, g != genre { genre = g }
            if let t = target, clock - routedAt > 1.5 { select(t.gate) }
            if clock - lastMark >= 0.5 { lastMark = clock; mark() }
            if clock - lastKeep > 3 { lastKeep = clock; audio.keep() }
            let h = findHint(); if h != hint { hint = h }
            if seconds != Int(run?.elapsed ?? 0) { seconds = Int(run?.elapsed ?? 0) }
            let was = jam?.take; jam = synth?.jam
            // Партия дописана и закрепилась в треке.
            if was != nil, jam?.take == nil { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            coach = guide; watchCamera()
            fork = run?.fork(ahead: here, look: look)
            ahead = nearest().map { ($0, simd_distance($0.position, here)) }
            let lv = Stage.level(score) + Stage.lift(score); if lv != level { level = lv; if lv >= Stage.all.count - 1 { say(Stage.title(score)) } }
        }
    }
    private func tick(_ dt: Double) {
        clock += dt
        if var d = demo {
            if let g = d.advance(dt: dt, kmh: demoSpeed) { gpsFix(g.gps, accuracy: 5, speed: d.speed, course: g.course) }
            demo = d
        }
        let cadence = clock - steps.at < 5 ? steps.cadence : 0
        track.advance(dt, cadence: cadence)
        if clock - lastAR < 0.6, aligner.ready, let ar = arPosition { here = aligner.toMap(ar) }
        else { here = track.position; if let c = track.course, track.speed > 0.7, clock - lastAR > 0.6 { look = c } }

        let v = track.speed
        // Нет данных о шагах - оцениваем каденс по скорости.
        drive.update(speed: v, cadence: cadence > 0 ? cadence : v < 0.5 ? 0 : min(186, max(90, 60 + v * 46)), dt: dt)
        synth?.run(speed: v, cadence: cadence, dt: dt)
        let got = run?.move(to: here, dt: dt) ?? []; for g in got { passed(g) }
        lead(dt, passed: got.map(\.id))
        let sc = run?.score ?? 0
        synth?.update { c in
            c.level = Stage.level(sc); c.fraction = Stage.fraction(sc); c.lift = Stage.lift(sc); c.rares = Set(run?.sounds ?? []); c.genres = run?.genres ?? []
            c.bpm = drive.bpm; c.effort = drive.effort
            for (i, g) in mix.gains.enumerated() { c.layers[i] = g }
        }
        for r in run?.visibleRares ?? [] where !knownRares.contains(r.id) { knownRares.insert(r.id); say("Рядом редкие ворота: \(r.sound.name)") }
        if clock - lastPing > 1.6, v > 0.4, let t = nearest() { lastPing = clock; synth?.ping(pan: pan(to: t.position), near: max(0, 1 - simd_distance(t.position, here) / 60)) }
    }
    /// Шаг программы: время идёт, пока бегун движется, а громкость партий следует за отрезком.
    private func lead(_ dt: Double, passed: [Int]) {
        if var c = guide {
            let way = track.speed > 0.7 ? track.course ?? look : look
            let events = c.update(dt: dt, standing: drive.gait == .standing, speed: track.speed, gates: c.looking ? run?.ahead(of: here, look: way) ?? [] : [], passed: passed); guide = c
            for e in events { coach = c; cue(e, c) }
        }
        mix.update(leg: guide?.leg?.kind, lineup: jam?.loops.map(\.instrument) ?? [], live: jam?.take?.part.instrument, dt: dt)
    }
    /// Сигнал программы: надпись, вибрация и короткий звук. Звук слышно и в кармане.
    private func cue(_ e: Coach.Event, _ c: Coach) {
        switch e {
        case .begin(let l):
            show("\(l.kind.verb) \(span(l.seconds))", c.index == 0 ? "ворота собирают трек" : l.kind == .run ? "весь трек звучит" : "музыка спокойнее", run: l.kind == .run)
            audio.cue(l.kind == .run ? [660, 880, 1320] : [880, 587]); buzz(l.kind == .run ? 3 : 2, .heavy)
        case .soon(let k): show("Ещё 10 секунд", k == .run ? c.start == nil ? "и бежим" : "бежим от ворот" : "и идём", run: false); audio.cue([990]); buzz(1, .medium)
        case .finished: show("Программа пройдена", "беги дальше сколько хочешь", run: true); audio.cue([660, 880, 1320, 1760]); buzz(3, .heavy)
        }
    }
    private func show(_ t: String, _ note: String?, run: Bool) {
        caption = (t, note, run); toast = nil; captionTask?.cancel()
        captionTask = Task { try? await Task.sleep(for: .seconds(3.5)); if !Task.isCancelled { caption = nil } }
    }
    private func buzz(_ times: Int, _ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        // С погасшим экраном тонкая вибрация не работает, остаётся обычная.
        guard UIApplication.shared.applicationState == .active else { AudioServicesPlaySystemSound(kSystemSoundID_Vibrate); return }
        Task { let h = UIImpactFeedbackGenerator(style: style); for _ in 0..<times { h.impactOccurred(); try? await Task.sleep(for: .milliseconds(160)) } }
    }
    /// Где стоят ворота, с которых начнётся бег.
    var startSpot: P2? { coach?.start.flatMap { run?.gates[$0.gate]?.position } }
    /// Нажали на ворота: строим к ним путь по дорожкам. `nil` снимает выбор.
    func select(_ g: Gate?) {
        guard let g, let run, run.gates[g.id] != nil || run.visibleRares.contains(where: { $0.id == g.id }) else { target = nil; return }
        let way = network.reach(from: here), straight = simd_distance(here, g.position)
        // Ворота свободного режима стоят вне дорожек, к ним ведём напрямик.
        if let d = way.distance(to: g.position), d < straight * 4 + 60 { target = Target(gate: g, route: way.route(to: g.position), distance: d) }
        else { target = Target(gate: g, route: [here, g.position], distance: straight) }
        routedAt = clock
    }
    private func findHint() -> String? {
        let near = nearest(), d = near.map { simd_distance($0.position, here) }
        if canSee, lens == .live, panel.level != .top {
            if clock - lastAR > 1 { return trackingIssue ?? "Включаю камеру. Наведи её на дорогу впереди" }
            guard let d else { return empty }
            if d > WorldScene.sight { return "Ворот в кадре нет: ближайшие в \(Int(d)) м, беги по стрелке" }
            if clock - geoAt > 5, let a = accuracy, a > 25 { return "GPS врёт на \(Int(a)) м: ворота могут стоять мимо дороги" }
            return nil
        }
        return near == nil ? empty : nil
    }
    /// Ворот вокруг нет совсем: причина и что делать.
    private var empty: String {
        let why = switch status {
        case .locating: "GPS ещё не нашёл тебя"
        case .imprecise: "Выключена «Точная геопозиция»"
        case .denied: "Нет доступа к геопозиции"
        case .loading: "Загружаю дорожки"
        case .offline: "Карта не загрузилась, пробую снова"
        case .ready, .noPaths: "Рядом нет дорожек"
        }
        return why + ". Беги вперёд, ворота появятся перед тобой"
    }
    /// Редкие ворота, если выбраны они.
    var targetRare: Rare? { run?.visibleRares.first { $0.id == target?.gate.id } }
    /// Фаза доли 0...1 для анимации.
    func beat() -> Double { phase == .running ? synth?.beat.phase ?? 1 : 1 }
    private func passed(_ g: Gate) {
        if case .rare(let s) = g.kind { synth?.collect(rare: s); say("Новый голос: \(s.name)") }
        else {
            synth?.collect(index: caught, pan: 0, record: false); caught += 1
            synth?.gate(g.instrument, g.genre, zone: run?.test == true ? 12 : Jam.zone); recorder?.mark(Jam.Part(instrument: g.instrument, genre: g.genre))
        }
        flash = (flash.count + 1, g.genre)
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred(); onPass?(g)
    }
    /// Угол до точки относительно взгляда, вправо положительный.
    func bearing(to p: P2) -> Double { let d = p - here; return angleDiff(look, atan2(d.y, d.x)) }
    private func pan(to p: P2) -> Double { max(-0.9, min(0.9, sin(bearing(to: p)) * 1.2)) }
    /// Ближайшие ворота, с предпочтением тех, что впереди.
    func nearest() -> Gate? { run?.near(here, radius: 600).min { a, b in cost(a) < cost(b) } }
    private func cost(_ p: Gate) -> Double { simd_distance(p.position, here) * (1.4 - 0.6 * cos(bearing(to: p.position))) }
    private func say(_ t: String) {
        toast = t; toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(2.5)); if !Task.isCancelled { toast = nil } }
    }

    /// Точка GPS в метрах карты.
    private func gpsFix(_ p: P2, accuracy a: Double, speed v: Double?, course: Double?) {
        track.fix(p, accuracy: a, speed: v, course: course, network: network)
        if clock - lastAR < 0.6, clock - geoAt > 5 { aligner.fix(p, accuracy: a, course: course, network: network) }
    }
}

extension RunModel: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated { if !isDemo { checkAuthorization() } }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations ls: [CLLocation]) {
        MainActor.assumeIsolated {
            guard !isDemo, phase != .done, let l = ls.last, l.horizontalAccuracy > 0 else { return }
            let g = GeoPoint(lat: l.coordinate.latitude, lon: l.coordinate.longitude), a = l.horizontalAccuracy
            located(at: g, accuracy: a)
            guard phase == .running, located else { return }
            gpsFix(network.projection.meters(g), accuracy: a, speed: l.speed >= 0 ? l.speed : nil, course: l.course >= 0 && l.speed > 1 ? (90 - l.course) * .pi / 180 : nil)
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateHeading h: CLHeading) {
        MainActor.assumeIsolated {
            guard h.headingAccuracy >= 0, !isDemo else { return }
            let a = (90 - (h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading)) * .pi / 180
            track.facing = a; if clock - lastAR > 0.6, track.speed < 0.7 { look = a }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
}

/// Симуляция: бегун на реальных дорожках, но датчики врут так же, как на улице.
/// GPS гуляет на несколько метров, компас повёрнут на 10 градусов. Выравнивание работает по-настоящему.
struct Demo {
    private var bot: PathBot
    var position: P2 { bot.position }
    let twist = 10.0 * .pi / 180
    private(set) var ar = P2.zero
    private(set) var heading: Double
    private(set) var bob = 0.0
    private var bias = P2(2.5, -2)
    private var clock = 0.0
    private(set) var speed = 0.0
    private var r = SeededRandom(4)
    private var started: P2
    init?(network: PathNetwork) { guard let b = PathBot(network: network, near: P2(284, 100)) else { return nil }; bot = b; heading = b.course; started = b.position }
    /// Мир AR -> настоящая карта.
    var truth: (angle: Double, shift: P2) { (twist, started) }
    mutating func advance(dt: Double, kmh: Double) -> (gps: P2, course: Double)? {
        speed += (kmh / 3.6 - speed) * min(1, dt * 2); bot.advance(speed * dt); bob += speed * dt
        heading += angleDiff(bot.course, heading) * min(1, dt * 2.2)
        let d = bot.position - started; ar = P2(d.x * cos(-twist) - d.y * sin(-twist), d.x * sin(-twist) + d.y * cos(-twist))
        clock += dt; guard clock > 1 else { return nil }; clock = 0
        bias = bias * 0.95 + P2(r.unit() - 0.5, r.unit() - 0.5) * 2.6
        return (bot.position + bias, bot.course)
    }
}
