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
    /// Что звучит: жанр, открытые слои и их громкость.
    private(set) var music: StemPlayer.Now?
    /// Как бегун движется: стоит, идёт, бежит, насколько резко.
    private(set) var movement = Movement()
    /// Ближайшие ворота впереди: что они предлагают и сколько до них.
    private(set) var ahead: (gate: Gate, distance: Double)?
    /// Развилка впереди, на которой пора выбирать дорогу.
    @ObservationIgnored private(set) var fork: Fork?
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
    /// Что управляет музыкой. Меняется и на ходу, маршрут от этого не меняется.
    var mode = MusicMode(rawValue: UserDefaults.standard.integer(forKey: "mode")) ?? .gates { didSet {
        guard mode != oldValue else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: "mode"); player?.setMode(mode); run?.only = only; genre = run?.genre ?? genre; recorder?.mark(mode)
        // В «Движении» звучит выбранный жанр, в остальных - жанр дороги под ногами.
        player?.choose(genre: genre)
        if phase == .running { UISelectionFeedbackGenerator().selectionChanged(); say(mode.title) }
    } }
    /// Жанр из онбординга. В режиме «Движение» звучит только он.
    var taste: Genre { Tuning.saved.taste?.genre ?? .funk }
    private var only: Genre? { mode == .motion ? taste : nil }
    /// Онбординг прошли заново, и жанр мог смениться.
    func tasteChanged() { if phase == .home { run?.only = only } }
    /// Маршрут для сравнения режимов, один и тот же, пока не попросят новый. `nil`, пока не построен или дорог рядом нет.
    private(set) var loop: Loop?
    /// Маршрут сейчас строится.
    private(set) var routing = false
    /// Бегун ушёл с маршрута: путь обратно.
    private(set) var back: [P2]?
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
    @ObservationIgnored private var player: StemPlayer?
    @ObservationIgnored private var meter = MovementMeter()
    @ObservationIgnored private var routeTask: Task<Void, Never>?
    /// Кусок маршрута под ногами: на смене жанра музыка узнаёт о развилке.
    @ObservationIgnored private var leg: Int?
    @ObservationIgnored private var strayed = 0.0
    /// Поворот маршрута впереди для указателя в камере.
    @ObservationIgnored private(set) var turn: Turn?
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
    /// Программа каждого кадра.
    @ObservationIgnored private var guide: Coach?
    @ObservationIgnored private var captionTask: Task<Void, Never>?
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var lastStep = 0.0
    @ObservationIgnored private var lastUI = 0.0
    @ObservationIgnored private var lastAR = -10.0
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
    /// Новая пробежка: все ворота на месте, счёт с нуля.
    private func rebuild(at p: P2) {
        let test = Self.testLayout; run = Run(network: network, seed: seed, start: p, test: test, loop: test ? nil : loop?.placed(network.projection)); run?.only = only
        here = p; place = p; track = GroundTrack(at: p); target = nil; genre = run?.genre ?? genre
    }

    /// `-testLayout YES` в запуске из терминала: ворота через 14 м вместо маршрута. Сохранённое на телефоне значение не в счёт.
    private static var testLayout: Bool { (UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["testLayout"] as? String).map { ["YES", "1", "true"].contains($0) } ?? false }

    // MARK: маршрут

    /// Дальше этого от маршрута он уже не «от места старта»: ищем другой.
    private static let routeReach = 250.0
    /// Берёт сохранённый маршрут рядом с бегуном, а если его нет, строит. `fresh` строит новый в любом случае.
    private func findRoute(fresh: Bool = false) {
        guard routeTask == nil, covered, !Self.testLayout else { return }
        if !fresh {
            if let l = loop, l.placed(network.projection).nearest(here).distance < Self.routeReach { return }
            if let l = Routes.near(network.projection.geo(here), within: Self.routeReach) { use(l); return }
        }
        let n = network, p = here, seed = fresh ? UInt64.random(in: 1...9999) : 1, old = fresh ? loop : nil
        routing = true
        routeTask = Task {
            let l = await Task.detached(priority: .userInitiated) { fresh ? Loop.another(n, near: p, than: old, seed: seed) : Loop.make(n, near: p, seed: seed) }.value
            routeTask = nil; routing = false
            guard let l, phase != .running || loop == nil else { return }
            Routes.save(l, instead: old); use(l)
        }
    }
    private func use(_ l: Loop) {
        loop = l; mapVersion += 1
        if phase == .running { run?.adopt(network, loop: l.placed(network.projection)); run?.only = only } else { rebuild(at: here) }
    }
    func newRoute() { findRoute(fresh: true) }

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
            if await show(d, origin) { loaded = (Projection(origin: origin).meters(Self.campus), 1100); findRoute(); return }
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
            // Маршрут строим, когда загружено всё, иначе он упрётся в край карты.
            if done == 900 { loaded = (center, 900); findRoute(); return }
            if done > 0 { findRoute() }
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
              let net = try? PathNetwork(json: data, origin: Self.campus), let stray = Demo(network: net) else { return }
        network = net; status = .ready; isDemo = true; here = P2(284, 100)
        let l = Self.testLayout ? nil : Routes.near(net.projection.geo(here), within: Self.routeReach) ?? { let l = Loop.make(net, near: here, seed: 1); if let l { Routes.save(l) }; return l }(); loop = l
        let branch = UserDefaults.standard.string(forKey: "branch") == "keep" ? 0 : 1, ways = l?.placed(net.projection).tours(forward: true) ?? []
        let d = ways.isEmpty ? stray : Demo(line: ways[min(branch, ways.count - 1)]); demo = d; rebuild(at: d.position); begin()
    }
    private func begin() {
        aligner = Aligner(); meter = MovementMeter(); movement = Movement(); clock = 0; steps = (0, -100); lastUI = 0; lastAR = -10; geoAt = -10; leg = nil; back = nil; strayed = 0; turn = nil
        target = nil; score = 0; seconds = 0; speed = 0; knownRares = []; playback = nil; warp = 1; lastMark = 0; lastKeep = 0
        // Одинаковый маршрут звучит одинаково: зерно от него, а не от часов.
        player = StemPlayer(genre: only ?? run?.genre ?? taste, mode: mode, seed: loop.map { UInt64($0.lengths.upperBound * 100) } ?? seed); music = player?.now; ahead = nil; fork = nil
        if let player { recorder = Recorder(sampleRate: player.rate); audio.play(player, into: recorder) } else { recorder = nil }
        recorder?.mark(mode)
        guide = plan.map(Coach.init); coach = guide; caption = nil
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
        if player == nil { say("Треков нет в приложении, бежим без музыки") } else if !canSee || plan == nil { say(!canSee ? "Камеры нет, играем по карте" : network.playable.isEmpty ? "Беги, ворота появятся впереди" : "Беги к ближайшим воротам") }
    }
    func finish() {
        timer?.invalidate(); timer = nil; if !isDemo { pedometer.stopUpdates() }; location.allowsBackgroundLocationUpdates = false; location.stopUpdatingLocation()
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
        playback?.close(); playback = nil; player = nil; music = nil; phase = .home; toast = nil; lastRun = Recorder.last()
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
            guard let g = d?.gravity, let a = d?.userAcceleration else { return }
            MainActor.assumeIsolated {
                self?.meter.shake(a.x, a.y, a.z, dt: 0.05)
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
            music = player?.now; movement = meter.movement
            coach = guide; watchCamera()
            fork = run?.fork(ahead: here, look: look); turn = run?.turn(ahead: here, look: look); followRoute()
            ahead = nearest().map { ($0, simd_distance($0.position, here)) }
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
        meter.update(speed: v, cadence: cadence > 0 ? cadence : v < 0.5 ? 0 : min(186, max(90, 60 + v * 46)), dt: dt)
        let got = run?.move(to: here, dt: dt) ?? []; for g in got { passed(g) }
        lead(dt, passed: got.map(\.id))
        for r in run?.visibleRares ?? [] where !knownRares.contains(r.id) { knownRares.insert(r.id); say("Рядом редкое кольцо") }
    }
    /// Шаг программы: время идёт, пока бегун движется, а громкость партий следует за отрезком.
    private func lead(_ dt: Double, passed: [Int]) {
        if var c = guide {
            let way = track.speed > 0.7 ? track.course ?? look : look
            let events = c.update(dt: dt, standing: meter.movement.gait == .standing, speed: track.speed, gates: c.looking ? run?.ahead(of: here, look: way) ?? [] : [], passed: passed); guide = c
            for e in events { coach = c; cue(e, c) }
        }
        player?.move(meter.movement, program: guide?.leg.map { $0.kind == .run ? .running : .walking })
    }
    /// Сигнал программы: надпись, вибрация и короткий звук. Звук слышно и в кармане.
    private func cue(_ e: Coach.Event, _ c: Coach) {
        switch e {
        case .begin(let l):
            show("\(l.kind.verb) \(span(l.seconds))", c.index == 0 ? "разогреваемся" : l.kind == .run ? "до следующего шага" : "отдышись", run: l.kind == .run)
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
        if back != nil, let far = run?.loop?.nearest(here).distance { return "До маршрута \(Int(far)) м, вернись по пунктиру" }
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
    func beat() -> Double { phase == .running ? player?.now?.phase ?? 1 : 1 }
    private func passed(_ g: Gate) {
        player?.gate(id: g.id, genre: g.genre, rare: g.isRare); if g.isRare { say("Редкое кольцо твоё") }
        flash = (flash.count + 1, g.genre)
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred(); onPass?(g)
    }
    /// Следит за маршрутом: сменилась ветка - музыка узнаёт жанр развилки, ушёл в сторону - путь обратно.
    private func followRoute() {
        guard let run, let l = run.loop else { return }
        let near = l.nearest(here), on = l.legs[near.leg]
        if near.distance < 20, near.leg != leg, on.length > 20 {
            // На самой развилке ветка ещё не выбрана.
            let ends = [on.points.first!, on.points.last!].map { simd_distance($0, here) }.min()!
            if leg == nil || ends > 9 { let was = leg.map { l.legs[$0].genre }; leg = near.leg; if let was, was != on.genre { player?.fork(genre: on.genre) } }
        }
        if near.distance < 35 { if back != nil { back = nil } } else if clock - strayed > 2 { strayed = clock; back = run.wayBack(from: here) }
    }
    /// До чего ближайшие ворота: что они добавят в трек.
    var gift: String {
        guard let g = ahead?.gate else { return "" }
        if g.isRare { return "до редкого кольца" }
        guard mode != .motion, let open = music?.open else { return "до арки" }
        return open < 2 ? "до баса" : open < 3 ? "до мелодии" : "до новой части"
    }
    /// Сейчас бежим: по программе или, без неё, на самом деле. Панель принимает цвет жанра.
    var racing: Bool { if let c = coach, let l = c.leg { l.kind == .run } else { movement.gait == .running } }
    /// Угол до точки относительно взгляда, вправо положительный.
    func bearing(to p: P2) -> Double { let d = p - here; return angleDiff(look, atan2(d.y, d.x)) }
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

/// Сохранённые маршруты, по файлу на место. Переживают перезапуск и смену дня.
enum Routes {
    private static var folder: URL { let u = URL.applicationSupportDirectory.appending(path: "routes"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
    private static func file(_ l: Loop) -> URL { let g = Projection(origin: l.origin).geo(l.start); return folder.appending(path: "\(Int((g.lat * 1e5).rounded()))_\(Int((g.lon * 1e5).rounded())).json") }
    /// Ближайший маршрут, если до него недалеко.
    static func near(_ g: GeoPoint, within: Double) -> Loop? {
        let all = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).compactMap { u in (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(Loop.self, from: $0) } }
        return all.map { ($0, $0.nearest(Projection(origin: $0.origin).meters(g)).distance) }.filter { $0.1 < within }.min { $0.1 < $1.1 }?.0
    }
    static func save(_ l: Loop, instead old: Loop? = nil) {
        if let old { try? FileManager.default.removeItem(at: file(old)) }
        do { try JSONEncoder().encode(l).write(to: file(l), options: .atomic) } catch { print("Маршрут не сохранился:", error) }
    }
}
extension Taste { var genre: Genre { switch self { case .funk: .funk; case .hyperpop: .hyperpop; case .rock: .industrialRock; case .orchestral: .orchestral; case .garage: .garageRock } } }
extension MusicMode {
    var title: String { switch self { case .gates: "Ворота и шаг"; case .motion: "Движение"; case .route: "Маршрут" } }
    var about: String { switch self { case .gates: "Арки открывают партии, темп идёт за твоим шагом"; case .motion: "Музыка слушает тело: стоишь, идёшь или бежишь"; case .route: "Трек растёт на арках, шаг его не меняет" } }
}

/// Симуляция: бегун на реальных дорожках, но датчики врут так же, как на улице.
/// GPS гуляет на несколько метров, компас повёрнут на 10 градусов. Выравнивание работает по-настоящему.
struct Demo {
    /// Бежит по маршруту круг за кругом, а без маршрута - куда глаза глядят.
    private var bot: PathBot?, line: [P2] = [], ran = 0.0
    private(set) var position: P2
    private var course: Double
    let twist = 10.0 * .pi / 180
    private(set) var ar = P2.zero
    private(set) var heading: Double
    private(set) var bob = 0.0
    private var bias = P2(2.5, -2)
    private var clock = 0.0
    private(set) var speed = 0.0
    private var r = SeededRandom(4)
    private var started: P2
    init?(network: PathNetwork) { guard let b = PathBot(network: network, near: P2(284, 100)) else { return nil }; bot = b; position = b.position; course = b.course; heading = b.course; started = b.position }
    init(line l: [P2]) { line = l; position = l[0]; let d = Run.point(l, at: 3) - l[0]; course = atan2(d.y, d.x); heading = course; started = l[0] }
    private mutating func run(_ metres: Double) {
        if bot != nil { bot!.advance(metres); position = bot!.position; course = bot!.course; return }
        ran += metres; let all = zip(line, line.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }; if ran > all { ran -= all }
        position = Run.point(line, at: ran); let d = Run.point(line, at: min(all, ran + 3)) - position; if simd_length(d) > 0.5 { course = atan2(d.y, d.x) }
    }
    /// Мир AR -> настоящая карта.
    var truth: (angle: Double, shift: P2) { (twist, started) }
    mutating func advance(dt: Double, kmh: Double) -> (gps: P2, course: Double)? {
        speed += (kmh / 3.6 - speed) * min(1, dt * 2); run(speed * dt); bob += speed * dt
        heading += angleDiff(course, heading) * min(1, dt * 2.2)
        let d = position - started; ar = P2(d.x * cos(-twist) - d.y * sin(-twist), d.x * sin(-twist) + d.y * cos(-twist))
        clock += dt; guard clock > 1 else { return nil }; clock = 0
        bias = bias * 0.95 + P2(r.unit() - 0.5, r.unit() - 0.5) * 2.6
        return (position + bias, course)
    }
}
