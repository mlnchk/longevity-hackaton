import ARKit
import AVFoundation
import Core
import CoreLocation
import CoreMotion
import Observation
import simd
import UIKit

/// Состояние приложения: где бегун, какие арки рядом, что звучит.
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
    /// Что звучит: жанр, тема и кто солирует.
    private(set) var music: StemPlayer.Now?
    /// Как бегун движется: стоит, идёт, бежит, насколько резко.
    private(set) var movement = Movement()
    /// Арка, к которой бегун бежит, и метры до неё по дороге.
    private(set) var ahead: Ahead?
    /// Голограмма впереди, которую ещё не открыли. Все остальные в `run.holograms`.
    private(set) var hologram: HologramAhead?
    /// Куда бежать к `ahead` по дороге, от взгляда: радианы, влево плюс.
    private(set) var turn: Double?
    /// Развилка впереди, на которой пора выбирать дорогу.
    @ObservationIgnored private(set) var fork: Fork?
    /// Жанр, который звучит: выбранный или последней пройденной арки.
    private(set) var genre = RunModel.savedGenres.first
    /// Жанры, которые есть на карте. Первый включён последним, с него начинается пробежка.
    private(set) var genres = RunModel.savedGenres
    /// Сколько раз не дали выключить последний жанр: его кнопка дрожит.
    private(set) var refused: [Genre: Int] = [:]
    private(set) var toast: String?
    /// Растёт, когда меняется загруженный участок карты.
    private(set) var mapVersion = 0
    /// Ворота, на которые нажали: путь к ним нарисован на карте.
    struct Target { let gate: Gate; var route: [P2], distance: Double }
    private(set) var target: Target?
    /// Только что пройденные ворота: экран вспыхивает их цветом.
    private(set) var flash: (count: Int, genre: Genre) = (0, .funk)
    /// Почему ворот не видно или они стоят неточно, и что с этим делать.
    private(set) var hint: String?
    /// Что мешает ARKit, приходит от камеры.
    @ObservationIgnored var trackingIssue: String?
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
    /// Метры между арками. Меняет дев-меню, действует сразу.
    var spacing = Run.usualSpacing { didSet { if spacing != oldValue, phase != .running { rebuild(at: here) } } }
    /// Дев-меню открыто.
    var tuning = false
    /// Кнопки темпа под временем пробежки. Спрятали - снова работают датчики.
    var pacing = UserDefaults.standard.bool(forKey: "pacing") { didSet { UserDefaults.standard.set(pacing, forKey: "pacing"); if !pacing { simulated = false } } }
    /// Темп кнопкой или ключом запуска вместо датчиков. На место на карте не влияет, только на музыку.
    var simulated = false { didSet { simulate() } }
    var cadence = 165.0 { didSet { simulate() } }
    var broken = false { didSet { simulate() } }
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
    @ObservationIgnored var onReveal: ((Hologram) -> Void)?
    @ObservationIgnored var arPosition: P2?
    @ObservationIgnored private(set) var player: StemPlayer?
    /// Саманта: голос и реплика на экране.
    let voice = RunVoice()
    /// Развилка впереди и когда её искали. Когда последний раз сменился жанр.
    @ObservationIgnored private var crossing: (at: Double, next: Crossing?) = (-10, nil)
    @ObservationIgnored private var turned = -10.0
    @ObservationIgnored private var meter = MovementMeter()
    /// Кто солировал и что звучало в прошлый раз: об изменении говорит надпись.
    @ObservationIgnored private var heard: (lead: String?, genre: Genre?) = (nil, nil)
    /// Нарастание и дроп из дев-меню: когда начались и какого жанра арка.
    @ObservationIgnored private var rehearsal: (at: Double, genre: Genre)?
    @ObservationIgnored private var staged = 0
    /// Скорость для секунд до арки: сглажена, чтобы нарастание не дёргалось вместе с GPS.
    @ObservationIgnored private var pace = (speed: 0.0, told: -10.0)
    @ObservationIgnored private var layout = 0
    @ObservationIgnored private var shook: Double?
    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var lastMark = 0.0
    @ObservationIgnored private var lastKeep = 0.0
    @ObservationIgnored private let audio = AudioOutput()
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let pedometer = CMPedometer()
    /// Идёт человек или бежит по мнению iOS. Отстаёт на несколько секунд, поэтому только подсказывает.
    @ObservationIgnored private let sense = CMMotionActivityManager()
    @ObservationIgnored private var activity: Drive.Gait?
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var grip = Grip()
    @ObservationIgnored private var coveredAt: Double?
    @ObservationIgnored private var heated = false
    @ObservationIgnored private var noted = (at: -10.0, line: "")
    @ObservationIgnored private var track = GroundTrack(at: .zero)
    @ObservationIgnored private var clock = 0.0
    @ObservationIgnored private var lastStep = 0.0
    @ObservationIgnored private var lastUI = 0.0
    @ObservationIgnored private var lastAR = -10.0
    @ObservationIgnored private var steps = (cadence: 0.0, at: -100.0)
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
        // Для проверки из терминала: simctl launch ... -demo YES -kmh 16 -panel mid|top -warp 10 -finish 20.
        // -hot YES включает перегрев, -blind YES отбирает камеру. -spacing 5, -pace 165, -broken YES - шаг арок, темп и сбитый шаг, -dev YES открывает дев-меню, -pacing YES - кнопки темпа, -pick 0...4 - жанр, -genres '(0,2)' - набор.
        let d = UserDefaults.standard, end = d.integer(forKey: "finish")
        if d.integer(forKey: "spacing") > 0 { spacing = d.double(forKey: "spacing") }
        if d.object(forKey: "pace") != nil { cadence = d.double(forKey: "pace"); simulated = true }
        broken = d.bool(forKey: "broken"); tuning = d.bool(forKey: "dev")
        if d.object(forKey: "pick") != nil, let g = Genre(rawValue: d.integer(forKey: "pick")) { choose(genre: g) }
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
    /// Новая пробежка: все арки на месте, улица старта играет выбранный жанр.
    private func rebuild(at p: P2) {
        run = Run(network: network, seed: seed, start: p, genres: genres, spacing: spacing); mapVersion += 1
        here = p; place = p; track = GroundTrack(at: p); target = nil; genre = run?.genre ?? genre
    }
    /// Жанр выбрал человек: в знакомстве или на главном экране. Дорога под ногами красится в него.
    func choose(genre g: Genre) {
        // Пока набор не собран руками, вокруг выбранного жанра два других.
        if Self.handpicked == nil { genres = GenreSet(around: g) } else { genres.lead(g); Self.handpicked = genres }
        Genre.favorite = g; repaint()
    }
    /// Включает или выключает жанр. Мир намечен до старта, поэтому на бегу набор не меняется.
    func toggle(_ g: Genre) {
        guard genres.toggle(g) else {
            refused[g, default: 0] += 1; UINotificationFeedbackGenerator().notificationOccurred(.warning)
            UIAccessibility.post(notification: .announcement, argument: "Keep at least one genre"); return
        }
        Self.handpicked = genres; Genre.favorite = genres.first
        repaint()
    }
    private func repaint() { if phase != .running { rebuild(at: here) } }
    /// Набор, который человек собрал сам: живёт между запусками.
    private static var handpicked: GenreSet? {
        get { GenreSet((UserDefaults.standard.array(forKey: "genres") ?? []).compactMap { Int("\($0)").flatMap(Genre.init) }) }
        set { UserDefaults.standard.set(newValue?.list.map(\.rawValue), forKey: "genres") }
    }
    private static var savedGenres: GenreSet { handpicked ?? GenreSet(around: Genre.favorite ?? .funk) }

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
        func file(_ r: Int) -> URL { URL.cachesDirectory.appending(path: "ways3_\(o.lat)_\(o.lon)_\(r).json") }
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
                Task { @MainActor in if let self, let c { self.steps = (c * 60, self.clock); self.recorder?.hear("phone \(Int(c * 60))") } }
            }
        }
        if CMMotionActivityManager.isActivityAvailable() {
            sense.startActivityUpdates(to: .main) { [weak self] a in
                guard let a else { return }
                let now: Drive.Gait? = a.confidence == .low ? nil : a.running ? .running : a.walking ? .walking : a.stationary ? .standing : nil
                let told = "ios \(a.running ? "running" : a.walking ? "walking" : a.stationary ? "standing" : a.cycling ? "cycling" : a.automotive ? "driving" : "unknown") \(["low", "medium", "high"][min(2, max(0, a.confidence.rawValue))])"
                MainActor.assumeIsolated { guard let self else { return }; self.activity = now; self.recorder?.hear(told) }
            }
        }
    }
    func startDemo() {
        loadTask?.cancel(); loadTask = nil; location.stopUpdatingLocation()
        guard let url = Bundle.main.url(forResource: "cmu", withExtension: "json"), let data = try? Data(contentsOf: url),
              let net = try? PathNetwork(json: data, origin: Self.campus), let d = Demo(network: net) else { return }
        network = net; status = .ready; isDemo = true
        demo = d; rebuild(at: d.position); begin()
    }
    private func begin() {
        aligner = Aligner(); meter = MovementMeter(); movement = Movement(); clock = 0; steps = (0, -100); activity = nil; lastUI = 0; lastAR = -10; shook = nil; simulate()
        target = nil; seconds = 0; speed = 0; rehearsal = nil; pace = (0, -10); playback = nil; warp = 1; lastMark = 0; lastKeep = 0
        // Мир намечен от места старта: дорога под ногами и музыка начинают с одного жанра.
        rebuild(at: here)
        player = StemPlayer(genre: genre, seed: seed); music = player?.now; heard = (nil, genre); noted = (-10, ""); ahead = nil; turn = nil; fork = nil
        if let player { recorder = Recorder(sampleRate: player.rate); audio.listens = voice.hears; audio.play(player, into: recorder) } else { recorder = nil }
        crossing = (-10, nil); turned = -10; voice.duck = { [audio] in audio.duck($0) }; voice.clear = { [audio] in audio.duck($0, for: .microphone) }; voice.openMicrophone = { [audio] in audio.openMicrophone() && audio.listens };
        voice.loudness = { [audio] in AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker } ? audio.loudness : nil }; voice.note = { [weak self] in self?.recorder?.note($0) }; voice.begin(seed: seed)
        panel = Panel(); grip = Grip(); pulling = false; coveredAt = nil; heated = false; lens = .live; trackingIssue = nil; arPosition = nil
        #if DEBUG
        let d = UserDefaults.standard
        if let l = ["mid": Panel.Level.mid, "top": .top][d.string(forKey: "panel") ?? ""] { panel = Panel(l) }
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
        say(player == nil ? "No tracks in this build, running without music" : !canSee ? "No camera, playing on the map" : network.playable.isEmpty ? "Go! Arches will pop up ahead" : run?.ahead.map { "First arch in \(Int($0.distance)) m" } ?? "Run through an arch")
    }
    func finish() {
        timer?.invalidate(); timer = nil; if !isDemo { pedometer.stopUpdates(); sense.stopActivityUpdates() }; location.allowsBackgroundLocationUpdates = false; location.stopUpdatingLocation()
        demo = nil; onPass = nil; onReveal = nil; mark(); voice.finish(); audio.stop(); recorder?.close(); toast = nil; motion.stopDeviceMotionUpdates(); UIApplication.shared.isIdleTimerDisabled = false
        playback = recorder.flatMap { Playback($0.folder) }; finished = recorder?.log ?? RunLog(); recorder = nil; phase = .done; tuning = false
    }
    /// Прошлая пробежка из файла.
    func openLast() {
        guard let u = lastRun, let p = Playback(u) else { say("Couldn't open that run"); lastRun = nil; return }
        playback = p; finished = p.log; phase = .done
    }
    private func mark() { if let run { recorder?.mark(run, origin: network.projection.origin) } }
    func home() {
        voice.hush(); playback?.close(); playback = nil; player = nil; music = nil; phase = .home; toast = nil; lastRun = Recorder.last()
        if isDemo { isDemo = false; located = false; loaded = nil; loadTask?.cancel(); loadTask = nil; network = .empty(origin: Self.campus); status = .locating; here = .zero }
        rebuild(at: here); bootAt = .now; findPlace()
    }
    // MARK: панель и камера

    func pull(to l: Panel.Level) { panel.pull(to: l); watchCamera() }
    /// Подняли телефон - панель вниз, опустили - вверх. Без датчика панель двигают только руками.
    private func watchHands() {
        guard !isDemo, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 0.02
        motion.startDeviceMotionUpdates(to: .main) { [weak self] d, _ in
            guard let d else { return }; let g = d.gravity, a = d.userAcceleration, at = d.timestamp
            MainActor.assumeIsolated {
                guard let self else { return }
                // Промежутки между шагами считаются по этим отсчётам, поэтому время берём настоящее.
                let dt = min(0.5, max(0, at - (self.shook ?? at - 0.02))); self.shook = at
                self.meter.shake(a.x, a.y, a.z, gravity: SIMD3(g.x, g.y, g.z), dt: dt); if self.phase == .running { self.recorder?.feel(at, SIMD3(a.x, a.y, a.z), SIMD3(g.x, g.y, g.z)) }
                guard self.phase == .running, !self.pulling, let h = self.grip.update(gravity: SIMD3(g.x, g.y, g.z), dt: dt) else { return }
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
        if can != canSee || clock == 0 { canSee = can; if !can { say("No camera, playing on the map") } }
        // Просыпается, только когда телефон остыл по-настоящему, а не на границе.
        let hotNow = heated ? heat != .nominal && heat != .fair : heat == .serious || heat == .critical
        if hotNow != heated { heated = hotNow; say(hotNow ? "Phone is hot, camera is resting" : "Phone cooled down, camera is back") }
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
        // Пока совмещение не готово, угол может врать на 100 градусов: смотрим по компасу или курсу.
        if tracking || clock - lastAR < 0.6, aligner.ready { look = heading + aligner.angle }
    }
    /// ARKit начал с нуля: прежнее совмещение ни о чём.
    func arRestarted() { aligner = Aligner(); arPosition = nil }

    /// Один шаг игры.
    func step() {
        let now = CACurrentMediaTime(), dt = min(0.5, now - lastStep); lastStep = now
        guard phase == .running, dt > 0 else { return }
        for _ in 0..<(isDemo ? warp : 1) { tick(dt) }
        if clock - lastUI > 0.1 * Double(warp) {
            lastUI = clock; place = here; speed = track.speed; accuracy = track.accuracy; bySteps = track.bySteps
            if let t = target, clock - routedAt > 1.5 { select(t.gate) }
            if clock - lastMark >= 0.5 { lastMark = clock; mark() }
            if clock - lastKeep > 3 { lastKeep = clock; audio.keep() }
            let h = findHint(); if h != hint { hint = h }
            if seconds != Int(run?.elapsed ?? 0) { seconds = Int(run?.elapsed ?? 0) }
            music = player?.now; movement = meter.movement; noteMusic()
            listen(); watchCamera(); talk()
            fork = run?.fork(ahead: here, look: look)
            ahead = run?.ahead; aim()
            let mem = run?.hologram; if mem != nil || hologram != nil { hologram = mem }
            if let l = run?.layout, l != layout { layout = l; mapVersion += 1 }
        }
    }
    /// Стрелка к `ahead`. Мелкие повороты камеры её не дёргают.
    private func aim() {
        guard let p = run?.toward else { if turn != nil { turn = nil }; return }
        let t = -bearing(to: p); if turn.map({ abs(angleDiff($0, t)) > 8 * .pi / 180 }) ?? true { turn = t }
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
        else { here = track.position; if let c = track.course, track.speed > 0.7 { look = c } }

        let v = track.speed
        meter.update(speed: v, cadence: cadence, activity: activity, dt: dt); player?.move(meter.movement)
        for g in run?.move(to: here, dt: dt, facing: look) ?? [] { passed(g) }
        // Попал в другую зону мимо арки: жанр меняется тихо.
        if let g = run?.genre, g != genre { genre = g; player?.drift(to: g) }
        pace.speed += (v - pace.speed) * (1 - exp(-dt / 2)); approach()
    }
    /// Строка в журнал: состояние музыки, темп, откуда он взят и кто солирует. Когда что-то сменилось и каждые 5 секунд.
    private func noteMusic() {
        guard let n = music else { return }
        let s = "\(n.state) \(meter.source.rawValue) \(n.genre) \(n.lead ?? "-")"
        guard s != noted.line || clock - noted.at > 5 else { return }
        noted = (clock, s); recorder?.note("music \(s) cadence \(Int(movement.cadence)) energy \(String(format: "%.2f", movement.energy)) phone \(Int(clock - steps.at < 5 ? steps.cadence : 0)) map \(String(format: "%.1f", track.speed)) ios \(activity.map { "\($0)" } ?? "-")")
    }
    /// Четыре раза в секунду говорит плееру, через сколько секунд арка. Стоит или свернул - арки впереди нет.
    private func approach() {
        guard clock - pace.told > 0.25 else { return }
        pace.told = clock
        if let r = rehearsal {
            let left = 12 - (clock - r.at); player?.approach(max(0, left), genre: r.genre); guard left <= 0 else { return }
            rehearsal = nil; staged += 1; run?.genre = r.genre; hit(id: -1_000_000 - staged, r.genre); return
        }
        let a = run?.drop.flatMap { $0.closing && pace.speed > 0.6 ? $0 : nil }
        player?.approach(a.map { $0.distance / pace.speed }, genre: a?.gate.genre)
    }
    /// Говорит, кто вышел солировать и какой жанр вступил.
    private func listen() {
        guard let n = music else { return }
        if n.genre != heard.genre { heard.genre = n.genre; turned = clock; say(n.genre.title) } else if let l = n.lead, l != heard.lead { say("\(l) solo") }
        heard.lead = n.lead
    }

    /// Рассказывает Саманте, что происходит. Во время соло и смены жанра она молчит.
    private func talk() {
        guard let run else { return }
        if clock - crossing.at > 0.5 { crossing = (clock, run.crossing()) }
        func metres(_ solo: Bool) -> Double? { run.far.filter { run.gates[$0.key]?.solo == solo }.values.min() }
        voice.step(.init(time: clock, distance: run.distance, speed: track.speed, gait: movement.gait, cadence: movement.cadence, even: movement.trend == .even, genre: run.genre,
                         busy: music.map { $0.lead != nil || $0.genre != run.genre } ?? false || clock - turned < 4, crossing: crossing.next, arch: run.drop.map { .init(id: $0.gate.id, distance: $0.distance, closing: $0.closing, surprise: $0.gate.surprise) },
                         // Нарастание по кнопке тоже место музыки.
                         nearest: rehearsal != nil ? 0 : metres(false), solo: metres(true), hologram: run.hologram.map { RunTalk.Hologram($0) }))
    }

    // MARK: дев-меню

    /// Кнопка темпа. Нажали на выбранную - снова слушаем датчики.
    func pace(_ c: Double) { let off = simulated && cadence == c; cadence = c; simulated = !off; UISelectionFeedbackGenerator().selectionChanged() }
    private func simulate() { meter.simulate(cadence: simulated ? cadence : nil, broken: broken) }
    /// Нарастание и дроп, как перед настоящей аркой, только стоя на месте.
    func buildUp() { guard phase == .running, rehearsal == nil else { return }; rehearsal = (clock, run?.drop?.gate.genre ?? genre) }

    /// Нажали на ворота: строим к ним путь по дорожкам. `nil` снимает выбор.
    func select(_ g: Gate?) {
        guard let g, let run, run.gates[g.id] != nil else { target = nil; return }
        let way = network.reach(from: here), straight = simd_distance(here, g.position)
        // Ворота свободного режима стоят вне дорожек, к ним ведём напрямик.
        if let d = way.distance(to: g.position), d < straight * 4 + 60 { target = Target(gate: g, route: way.route(to: g.position), distance: d) }
        else { target = Target(gate: g, route: [here, g.position], distance: straight) }
        routedAt = clock
    }
    private func findHint() -> String? {
        if canSee, lens == .live, panel.level != .top {
            if clock - lastAR > 1 { return trackingIssue ?? "Starting the camera. Point it at the road ahead" }
            guard let d = ahead?.distance else { return empty }
            if d < 60, let a = accuracy, a > 25 { return "GPS is off by \(Int(a)) m, arches may stand beside the road" }
            return nil
        }
        return ahead == nil ? empty : nil
    }
    /// Ворот вокруг нет совсем: причина и что делать.
    private var empty: String {
        let why = switch status {
        case .locating: "Still looking for GPS"
        case .imprecise: "Precise Location is off"
        case .denied: "No access to your location"
        case .loading: "Loading roads"
        case .offline: "The map didn't load, trying again"
        case .ready, .noPaths: "No roads nearby"
        }
        return why + ". Just run, arches will pop up ahead"
    }
    /// Фаза доли 0...1 для анимации.
    func beat() -> Double { phase == .running ? player?.now?.phase ?? 1 : 1 }
    /// Бегун навёл камеру на голограмму. `false`, если она уже открыта.
    @discardableResult func reveal(_ id: Int) -> Bool {
        guard phase == .running, let h = run?.holograms.first(where: { $0.id == id }), run?.open(id) == true else { return false }
        hologram = nil; voice.found(); UIImpactFeedbackGenerator(style: .rigid).impactOccurred(); onReveal?(h); return true
    }
    private func passed(_ g: Gate) {
        // Арка-соло жанр не меняет, а начатое по кнопке нарастание не сбивает.
        if g.solo { player?.solo(id: g.id); voice.passedSolo(); UIImpactFeedbackGenerator(style: .medium).impactOccurred(); onPass?(g); return }
        rehearsal = nil; hit(id: g.id, g.genre, surprise: g.surprise); onPass?(g)
    }
    private func hit(id: Int, _ g: Genre, surprise: Bool = false) {
        player?.arch(id: id, genre: g); voice.passed(surprise: surprise); genre = g
        flash = (flash.count + 1, g); UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    }
    /// Бежим, а не идём. Панель принимает цвет жанра.
    var racing: Bool { movement.gait == .running }
    /// Угол до точки относительно взгляда, вправо положительный.
    func bearing(to p: P2) -> Double { let d = p - here; return angleDiff(look, atan2(d.y, d.x)) }
    private func say(_ t: String) {
        toast = t; toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(2.5)); if !Task.isCancelled { toast = nil } }
    }

    /// Точка GPS в метрах карты.
    private func gpsFix(_ p: P2, accuracy a: Double, speed v: Double?, course: Double?) {
        if let v { recorder?.hear(String(format: "map %.1f", v)) }
        track.fix(p, accuracy: a, speed: v, course: course, network: network)
        if clock - lastAR < 0.6 { aligner.fix(p, accuracy: a, course: course, network: network) }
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
            track.facing = a; if clock - lastAR > 0.6 || !aligner.ready, track.speed < 0.7 || track.course == nil { look = a }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
}

/// Симуляция: бегун на реальных дорожках, но датчики врут так же, как на улице.
/// GPS гуляет на несколько метров, компас повёрнут на 10 градусов. Выравнивание работает по-настоящему.
struct Demo {
    private var bot: PathBot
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
    private mutating func run(_ metres: Double) { bot.advance(metres); position = bot.position; course = bot.course }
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
