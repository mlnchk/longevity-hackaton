import AVFoundation
import Core
import CoreLocation
import CoreMotion
import Observation
import simd
import SwiftUI

extension Genre {
    /// Кусок жанра для онбординга, `Resources/onboarding/<clip>.m4a`, и его удары в минуту.
    var clip: String { switch self { case .funk: "funk"; case .hyperpop: "hyperpop"; case .industrialRock: "rock"; case .orchestral: "orchestral"; case .garageRock: "garage" } }
    var clipBPM: Double { switch self { case .funk, .industrialRock: 160; case .hyperpop: 150; case .orchestral: 156; case .garageRock: 149.84 } }

    /// Выбранный жанр, один на всё приложение: приседы, главный экран и бег меняют его через `RunModel.choose(genre:)`.
    /// `nil`, пока не выбирали.
    static var favorite: Genre? {
        get {
            let d = UserDefaults.standard
            if d.object(forKey: "genre") != nil { return Genre(rawValue: d.integer(forKey: "genre")) }
            // Выбор из прежней версии лежал словом рядом с шагом.
            let old = d.data(forKey: "tuning").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["taste"] as? String
            return old.flatMap { o in allCases.first { $0.clip == o } }
        }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "genre") }
    }
}

/// Что онбординг узнал о человеке. Пропущенное остаётся пустым.
struct Tuning: Codable, Equatable {
    /// Шагов в минуту на месте.
    var cadence: Double?
    /// Ошибка компаса в градусах после поворота.
    var compass: Double?

    static var saved: Tuning {
        get { UserDefaults.standard.data(forKey: "tuning").flatMap { try? JSONDecoder().decode(Tuning.self, from: $0) } ?? Tuning() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "tuning") }
    }
    /// Отдаёт каденс игре как первую догадку об обычном темпе. Темп, выученный на настоящей пробежке, не трогает.
    func apply() {
        guard let cadence else { return }
        let d = UserDefaults.standard, now = d.double(forKey: "usual")
        guard now == 0 || now == d.double(forKey: "usualGuess") else { return }
        let v = usualPace(cadence: cadence); d.set(v, forKey: "usual"); d.set(v, forKey: "usualGuess")
    }
}

/// Ход онбординга: датчики, звук и ответы.
@MainActor @Observable final class Onboarding: NSObject {
    enum Step: Int { case pace = 1, taste, talk, around, out }
    /// `ready` ждёт касания, чтобы сначала объяснить разрешение. `live` слушает тело. `done` показывает ответ.
    enum Stage { case ready, live, done }
    private(set) var step = Step.pace
    private(set) var stage = Stage.ready
    private(set) var cadence = 0
    private(set) var taste: Genre?
    /// Давно ничего не слышно: пора подсказать путь без движения.
    private(set) var stuck = false
    /// Первые ворота: метры и сторона относительно взгляда.
    private(set) var goal: (distance: Int, side: String)?
    private(set) var roads = false
    private(set) var closed = false

    @ObservationIgnored let motion = RingMotion()
    @ObservationIgnored let sound = OnboardingSound()
    let samantha = Samantha()
    let trial: TalkTrial
    /// Прощальная реплика уже звучит, пробежка начнётся сразу за ней.
    private(set) var leaving = false
    @ObservationIgnored private unowned let game: RunModel
    @ObservationIgnored private var tuning = Tuning()
    @ObservationIgnored private var steps = StepCounter()
    @ObservationIgnored private var squats = SquatCounter()
    @ObservationIgnored private var turn = TurnMeter()
    @ObservationIgnored private var sensors: CMMotionManager?
    @ObservationIgnored private var pedometer: CMPedometer?
    @ObservationIgnored private var compass: CLLocationManager?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var later: Task<Void, Never>?
    /// Разница между гироскопом и сторонами света.
    @ObservationIgnored private var north: Double?
    @ObservationIgnored private var compassError: Double?
    @ObservationIgnored private var lastTick = 0.0
    @ObservationIgnored private var heardAt = 0.0
    @ObservationIgnored private var chosenAt = 0.0
    /// Время последнего отсчёта: касания считаются по тем же часам, что и шаги.
    @ObservationIgnored private var sampleAt: Double?
    @ObservationIgnored private var lookedAt = 0.0
    /// Сколько восьмых круга уже отщёлкано.
    @ObservationIgnored private var clicks = 0
    @ObservationIgnored private var target: Gate?
    /// Движения репетиции, которые ещё не наступили.
    @ObservationIgnored private var script: ArraySlice<MotionSample> = []
    @ObservationIgnored private var outside = OutsideJudge()
    @ObservationIgnored private var diary = MotionDiary()

    init(game: RunModel) {
        self.game = game; trial = TalkTrial(samantha: samantha); super.init()
        samantha.duck = { [weak self] in self?.sound.hush($0) }
        samantha.saw = { [weak self] in guard let self else { return }; outside.saw(outdoors: $0) }
        samantha.note = { [weak self] in self?.diary.note($0) }
    }

    // MARK: запуск

    private static let done = "onboarded"
    static var wanted: Bool {
        let d = UserDefaults.standard
        #if DEBUG
        // Для проверки: simctl launch ... -onboarding YES -moves YES (движения без человека) -step 4 (сразу поворот, 3 - проба голоса, -talk easy, hard или none - ответ без микрофона, live - с ним, нажимать не нужно, -next YES - и дальше само) -hold YES (не листать самому), -squats 3, -start YES (в конце выйти на улицу, -stay 30 - через столько секунд), -room bed,cat (что видит Саманта).
        if d.object(forKey: "onboarding") != nil { return d.bool(forKey: "onboarding") }
        if ["demo", "run", "last"].contains(where: { d.bool(forKey: $0) }) { return false }
        #endif
        return !d.bool(forKey: done)
    }
    private static let rehearsing = flag("moves"), holding = flag("hold")
    private static func flag(_ k: String) -> Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: k)
        #else
        false
        #endif
    }

    func open() {
        guard timer == nil, !closed else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        sound.load(); lastTick = CACurrentMediaTime(); motion.lit.goal = 1
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        #if DEBUG
        if let s = Step(rawValue: UserDefaults.standard.integer(forKey: "step")), s != .pace { sound.start(); listen(); if s == .out { game.boot() }; enter(s); return }
        if Self.rehearsing { go() }
        #endif
    }
    private func listen() {
        guard sensors == nil else { return }
        let m = CMMotionManager(); sensors = m; m.deviceMotionUpdateInterval = 0.01
        if m.isDeviceMotionAvailable, !Self.rehearsing {
            m.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] d, _ in
                guard let d else { return }
                MainActor.assumeIsolated {
                    self?.hear(MotionSample(t: d.timestamp, push: [d.userAcceleration.x, d.userAcceleration.y, d.userAcceleration.z], gravity: [d.gravity.x, d.gravity.y, d.gravity.z], spin: [d.rotationRate.x, d.rotationRate.y, d.rotationRate.z]))
                }
            }
        }
        // Компас разрешения не требует.
        let c = CLLocationManager(); compass = c; c.delegate = self; if CLLocationManager.headingAvailable() { c.startUpdatingHeading() }
    }
    /// Экран погас или открыли другое приложение: музыка из кармана тут ни к чему.
    func active(_ on: Bool) { if on { if step != .talk { sound.resume() }; heardAt = CACurrentMediaTime(); if watches, !leaving { samantha.look() } } else { samantha.rest(); sound.pause(); diary.save(); if step == .talk, stage == .live, trial.phase != .permission { trial.stop(); stage = .ready } } }
    /// Саманта смотрит по сторонам с поворота и до самой двери.
    private var watches: Bool { step == .out || step == .around && stage != .ready }

    // MARK: шаги сценария

    private func enter(_ s: Step) {
        if step == .talk { trial.stop(); samantha.drop(); sound.muted = false; sound.resume() }
        later?.cancel(); step = s; stuck = false; stage = .live; heardAt = CACurrentMediaTime(); motion.squash.goal = 0; motion.lit.goal = 1; sound.settle(); sound.clear(1); script = []; motion.dim = s == .taste ? 0.5 : 0.1
        switch s {
        case .pace: steps = StepCounter(); cadence = 0; stage = .ready
        case .taste: squats = SquatCounter(); samantha.say("squat")
        // Музыка мешала бы микрофону, а системный вопрос без объяснения пугает: ждём касания.
        case .talk:
            stage = .ready; sound.muted = true
            #if DEBUG
            if UserDefaults.standard.string(forKey: "talk") != nil { later = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { talk() } } }
            #endif
        case .around:
            let place = game.status == .locating && CLLocationManager().authorizationStatus == .notDetermined, eyes = SamanthaEyes.exists && AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined
            if place || eyes { stage = .ready } else { look() }
        case .out: motion.radar.goal = 1; findGoal(); samantha.look(); samantha.hurry(); follow(); if Self.flag("start") { later = Task { try? await Task.sleep(for: .seconds(UserDefaults.standard.double(forKey: "stay") + 4)); if !Task.isCancelled { goOut() } } }
        }
        if stage == .live { rehearse() }
        diary.note("step \(s)")
    }
    /// Главная кнопка.
    func go() {
        switch (step, stage) {
        case (.pace, .ready):
            diary.note("step pace"); stage = .live; heardAt = CACurrentMediaTime(); motion.lit.goal = 0; sound.start(); listen(); rehearse(); samantha.say("hello")
            // Шагомер спрашивает разрешение. Игре он нужен на бегу, а здесь подстрахует, если телефон лежит слишком мягко.
            if CMPedometer.isCadenceAvailable(), !Self.rehearsing {
                let p = CMPedometer(); pedometer = p
                p.startUpdates(from: .now) { [weak self] d, _ in
                    let c = d?.currentCadence.map { $0.doubleValue * 60 }, n = d?.numberOfSteps.intValue ?? 0
                    Task { @MainActor in self?.pedometer(c, n) }
                }
            }
        case (.taste, .live): if let taste { take(taste) }
        case (.talk, .ready): talk()
        case (.around, .ready):
            // Сначала камера, потом место: два вопроса разом сбивают с толку.
            Task {
                if SamanthaEyes.exists, AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .video) }
                guard step == .around, stage == .ready else { return }
                stage = .live; heardAt = CACurrentMediaTime(); look(); rehearse()
            }
        case (.pace, .done): enter(.taste)
        case (.taste, .done): enter(.talk)
        case (.talk, .done): enter(.around)
        case (.around, .done): enter(.out)
        default: break
        }
    }
    /// Проба голоса, первая или ещё раз.
    func talk() {
        guard step == .talk, stage != .live else { return }
        stage = .live; motion.lit.goal = 0; sound.pause()
        trial.start { [weak self] in guard let self else { return }; stage = .done; motion.lit.goal = 1; diary.note("talk \(trial.phase)"); UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            #if DEBUG
            if Self.flag("next") { later = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { self.go() } } }
            #endif
        }
    }
    func skip() { diary.note("skip"); switch step { case .pace: sound.start(); listen(); enter(.taste); case .taste: enter(.talk); case .talk: enter(.around); case .around, .out: enter(.out) } }
    private func finishStep(after s: Double) {
        stage = .done; samantha.say(step == .pace ? "paced" : step == .taste ? "squatted" : "turned"); stuck = false; motion.lit.goal = 1; motion.squash.goal = 0; motion.tear(); UINotificationFeedbackGenerator().notificationOccurred(.success)
        diary.note("done \(step) cadence \(tuning.cadence ?? 0) genre \(taste?.clip ?? "-") compass \(compassError ?? -1)"); diary.save()
        // С VoiceOver листает только человек: ему нужно время дослушать.
        guard !Self.holding, !UIAccessibility.isVoiceOverRunning else { return }
        later = Task {
            try? await Task.sleep(for: .seconds(s))
            // Дать Саманте договорить, но не дольше четырёх секунд.
            for _ in 0..<20 where samantha.speaking && !Task.isCancelled { try? await Task.sleep(for: .seconds(0.2)) }
            if !Task.isCancelled { go() }
        }
    }
    /// Человек на улице: Саманта прощается одной репликой, и музыка пробежки вступает. Второе касание не ждёт.
    func goOut() {
        guard step == .out else { return }
        if leaving { close(running: true); return }
        leaving = true; later?.cancel(); samantha.rest(); diary.note("out"); motion.tear(); UINotificationFeedbackGenerator().notificationOccurred(.success)
        samantha.say("street") { [weak self] in self?.close(running: true) }
    }
    /// Следит за местом, чтобы заметить выход без касания.
    private func follow() { if let c = compass, [.authorizedWhenInUse, .authorizedAlways].contains(c.authorizationStatus) { c.desiredAccuracy = kCLLocationAccuracyBest; c.startUpdatingLocation() } }

    /// Закрывает онбординг. `running` - сразу на пробежку.
    func close(running: Bool) {
        guard !closed else { return }
        trial.stop(); samantha.leave(); compass?.stopUpdatingLocation(); later?.cancel(); timer?.invalidate(); timer = nil; sensors?.stopDeviceMotionUpdates(); sensors = nil; pedometer?.stopUpdates(); pedometer = nil; compass?.stopUpdatingHeading(); compass = nil
        sound.stop(); diary.save(); UIApplication.shared.isIdleTimerDisabled = false
        if Genre.favorite != nil { Genre.favorite = Genre.favorite }
        var all = Tuning.saved; all.cadence = tuning.cadence ?? all.cadence; all.compass = tuning.compass ?? all.compass
        Tuning.saved = all; all.apply(); UserDefaults.standard.set(true, forKey: Self.done)
        closed = true
        guard running else { return }
        game.boot(); game.start()
    }

    // MARK: движения

    private func hear(_ s: MotionSample) {
        diary.add(s); sampleAt = s.t
        if step.rawValue >= Step.around.rawValue { let was = turn.angle; turn.feed(s); if stage == .live, abs(turn.angle - was) > 0.004 { heard() } }
        guard stage == .live else { return }
        switch step {
        case .pace: if steps.feed(s) { footfall() }
        case .taste:
            if squats.feed(s) { next() }
            if squats.moving { heard(); chosenAt = CACurrentMediaTime() }
            motion.squash.goal = min(1, squats.depth / 0.38)
        case .talk, .around, .out: break
        }
    }
    private func heard() { heardAt = CACurrentMediaTime(); if stuck { stuck = false } }
    private func footfall() {
        heard(); motion.step(); UIImpactFeedbackGenerator(style: .light).impactOccurred()
        cadence = Int(steps.cadence.rounded()); sound.cadence = steps.cadence
        // Со второго шага подключаются бас и барабаны.
        if steps.count == 2 { sound.play("beat") }
        sound.step(); motion.body.goal = min(1, Double(steps.count) / 14)
    }
    private func pedometer(_ c: Double?, _ n: Int) {
        diary.note("pedometer \(c ?? 0) \(n)")
        if step == .pace, stage == .live, steps.count < 4, n > 8, let c, c > 60 { cadence = Int(c); tuning.cadence = c; sound.cadence = c; sound.play("beat"); finishStep(after: 2.8) }
    }
    private func next() {
        let all = Genre.allCases; pick(taste.map { all[(all.firstIndex(of: $0)! + 1) % all.count] } ?? all[0])
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    func pick(_ t: Genre) {
        guard step == .taste, stage == .live else { return }
        heard(); taste = t; motion.taste = t; motion.step(); motion.body.goal = 1; chosenAt = CACurrentMediaTime(); motion.lit = Spring(0, response: 0.12); sound.play(t.clip)
        AccessibilityNotification.Announcement(t.title).post()
    }
    private func take(_ t: Genre) { game.choose(genre: t); finishStep(after: 1.9) }

    /// Касание кольца вместо движения.
    func tapRing() {
        guard stage == .live else { if stage == .ready { go() }; return }
        switch step { case .pace: steps.tap(at: sampleAt ?? CACurrentMediaTime()); footfall(); case .taste: next(); case .talk, .around, .out: break }
    }
    /// Кольцо крутят пальцем: мир едет за ним.
    func dragRing(by a: Double) { guard step == .around, stage == .live else { return }; heard(); turn.turn(by: a) }

    // MARK: вокруг

    private func look() { game.boot(); samantha.say("turn"); samantha.look(); turn = TurnMeter(); clicks = 0; motion.radar.goal = 1; sound.start(); sound.play(taste?.clip ?? "beat"); sound.clear(0.12) }
    /// Направление телефона на карте: плавное от гироскопа, верное от компаса.
    private var facing: Double { turn.angle + (north ?? .pi / 2) }
    var around: Around? {
        guard step == .around && stage != .ready || step == .out else { return nil }
        let here = game.here, r = Around.reach, base = north ?? .pi / 2
        // Дорога в тумане серая, у сюрприза белая.
        let lanes = (game.run?.lanes ?? []).filter { l in l.points.contains { simd_distance($0, here) < r * 1.4 } }.map { l in (points: l.points.map { $0 - here }, color: l.genre?.color ?? (l.open ? .white : Land.street)) }
        let gates = (game.run?.near(here, radius: r) ?? []).map { (at: $0.position - here, color: $0.surprise ? .white : $0.genre.color) }
        return Around(lanes: lanes, gates: gates, goal: step == .out ? target.map { ($0.position - here, $0.surprise ? .white : $0.genre.color) } : nil, facing: facing, seen: step == .around && stage == .live ? turn.least + base...turn.most + base : nil)
    }
    private func findGoal() {
        let here = game.here, near = game.run?.near(here, radius: 600).min { simd_distance($0.position, here) < simd_distance($1.position, here) }
        // Цель не прыгает между двумя почти одинаково близкими воротами.
        if let t = target, let run = game.run, run.gates[t.id] != nil, let near, simd_distance(t.position, here) < simd_distance(near.position, here) + 15 {} else { target = near }
        roads = !(game.run?.lanes ?? []).isEmpty
        guard let target else { if goal != nil { goal = nil }; return }
        let d = target.position - here, side = Say.side(angleDiff(atan2(d.y, d.x), facing)), m = max(5, Int(simd_length(d) / 5) * 5)
        if goal?.distance != m || goal?.side != side { goal = (m, side) }
    }

    // MARK: каждый кадр

    private func rehearse() {
        guard Self.rehearsing else { return }
        let now = CACurrentMediaTime(), n = max(1, UserDefaults.standard.integer(forKey: "squats"))
        switch step {
        case .pace: script = Rehearsal([.still(1), .steps(20, cadence: 116)], from: now).samples[...]
        case .taste: script = Rehearsal([.still(1.5)] + [Rehearsal.Move](repeating: .squat(1.8), count: n) + [.still(5)], from: now).samples[...]
        case .talk: break
        case .around, .out: script = Rehearsal([.still(1), .turn(9, turns: step == .out ? 0 : 1), .still(60)], from: now).samples[...]
        }
    }
    private func tick() {
        let now = CACurrentMediaTime(), dt = min(0.1, now - lastTick); lastTick = now
        while let s = script.first, s.t <= now { script.removeFirst(); hear(s) }
        sound.tick(dt)
        if step.rawValue >= Step.around.rawValue, now - lookedAt > 0.25 { lookedAt = now; findGoal() }
        guard stage == .live else { return }
        switch step {
        case .pace:
            motion.lit.goal = min(1, steps.walked / 10)
            if steps.walked >= 10, steps.cadence > 0 { tuning.cadence = steps.cadence; finishStep(after: 2.8) }
        case .taste:
            guard let taste else { break }
            motion.lit.goal = min(1, max(0, now - chosenAt - 0.2) / 2)
            if now - chosenAt > 2.25, !UIAccessibility.isVoiceOverRunning, !Self.holding { take(taste) }
        case .talk: motion.lit.goal = trial.passed; return
        case .around:
            sound.clear(0.12 + 0.88 * turn.progress)
            if Int(turn.progress * 8) > clicks { clicks = Int(turn.progress * 8); UISelectionFeedbackGenerator().selectionChanged() }
            if turn.done { tuning.compass = compassError; finishStep(after: 2.4) }
        case .out: break
        }
        let quiet = step == .taste && taste != nil ? .infinity : 9.0
        if now - heardAt > quiet, step != .out, !stuck { stuck = true; if step == .pace { samantha.say("pace") } }
    }
}
extension Onboarding: CLLocationManagerDelegate {
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateHeading h: CLHeading) {
        MainActor.assumeIsolated {
            guard h.headingAccuracy >= 0 else { return }
            compassError = h.headingAccuracy
            let a = (90 - (h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading)) * .pi / 180, want = a - turn.angle
            north = north.map { $0 + angleDiff(want, $0) * 0.08 } ?? want
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations ls: [CLLocation]) {
        MainActor.assumeIsolated {
            guard step == .out, !leaving, let l = ls.last, l.horizontalAccuracy > 0, abs(l.timestamp.timeIntervalSinceNow) < 5 else { return }
            outside.fix(game.network.projection.meters(GeoPoint(lat: l.coordinate.latitude, lon: l.coordinate.longitude)), accuracy: l.horizontalAccuracy)
            diary.note("fix accuracy \(Int(l.horizontalAccuracy)) outside \(outside.outside)")
            if outside.outside { goOut() }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
}

/// Отладочная запись отсчётов в `Documents/motion`: по ней сверяем пороги с живым человеком.
struct MotionDiary {
    private var lines: [String] = [], url: URL?
    mutating func add(_ s: MotionSample) {
        #if DEBUG
        lines.append(s.csv)
        #endif
    }
    /// Пометка между отсчётами: какой шаг начался и что понял телефон.
    mutating func note(_ t: String) {
        #if DEBUG
        lines.append("# \(t)")
        #endif
    }
    mutating func save() {
        #if DEBUG
        guard lines.count > 100 else { return }
        let dir = URL.documentsDirectory.appending(path: "motion"), fm = FileManager.default
        if url == nil {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let old = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
            for u in old.dropFirst(4) { try? fm.removeItem(at: u) }
            url = dir.appending(path: "\(Int(Date.now.timeIntervalSince1970)).csv"); lines.insert(MotionSample.header, at: 0)
        }
        let text = lines.joined(separator: "\n"), to = url!
        Task.detached(priority: .utility) { try? Data(text.utf8).write(to: to, options: .atomic) }
        #endif
    }
}
