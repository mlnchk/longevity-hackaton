import ARKit
import Combine
import Core
import CoreLocation
import RealityKit
import SwiftUI

/// Камера с воротами на реальных дорожках. В симуляции вместо камеры рисуется тот же парк по данным карты.
struct WorldView: View {
    let model: RunModel, lens: RunModel.Lens
    @State private var fitting = Fitting()
    var body: some View {
        WorldCanvas(model: model, lens: lens, fitting: fitting)
            .overlay(alignment: .bottom) { if fitting.waiting, lens == .live { Gathering(progress: fitting.progress).padding(.bottom, 96).transition(.opacity) } }
            .animation(.easeOut(duration: 0.3), value: fitting.waiting)
    }
}
/// Насколько мир камеры совмещён с картой. Пока не совмещён, ворот в камере нет.
@MainActor @Observable final class Fitting {
    fileprivate(set) var waiting = false
    fileprivate(set) var progress = 0.0
}

/// Ждём совмещения: лепестки ворот слетаются, пока бегун идёт вперёд.
struct Gathering: View {
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var calm
    private static let count = 9
    var body: some View {
        VStack(spacing: Gap.small) {
            ZStack {
                ForEach(0..<Self.count, id: \.self) { i in
                    // Лепестки встают снизу вверх по обеим сторонам, как растут сами ворота.
                    let a = Double(i) / Double(Self.count - 1), order = 1 - abs(2 * a - 1), here = progress > 0.08 + order * 0.8
                    let turn = Angle.degrees(-100 + 200 * a)
                    Capsule().fill(here ? sun : .white.opacity(0.85)).overlay(Capsule().stroke(night, lineWidth: 3)).frame(width: 15, height: 30)
                        .scaleEffect(here ? 1 : 0.6).offset(y: here || calm ? -46 : -64).rotationEffect(turn).opacity(here ? 1 : 0.75)
                        .animation(calm ? nil : .spring(duration: 0.5, bounce: 0.35), value: here)
                }
            }.frame(width: 140, height: 118).offset(y: 12)
            Text("Walk down the path. Placing your arches").font(.text(19, .heavy)).foregroundStyle(.white).multilineTextAlignment(.center)
                .padding(.horizontal, Gap.wide).padding(.vertical, Gap.small).background(night, in: .rect(cornerRadius: Corner.button))
        }.padding(.horizontal, Gap.edge).allowsHitTesting(false).accessibilityElement(children: .combine)
    }
}

private struct WorldCanvas: UIViewRepresentable {
    let model: RunModel, lens: RunModel.Lens, fitting: Fitting
    func makeCoordinator() -> WorldScene { WorldScene(model, fitting) }
    func makeUIView(context: Context) -> ARView {
        #if targetEnvironment(simulator)
        let v = ARView(frame: .zero)
        #else
        let v = ARView(frame: .zero, cameraMode: model.isDemo ? .nonAR : .ar, automaticallyConfigureSession: false)
        #endif
        context.coordinator.attach(v); return v
    }
    func updateUIView(_ v: ARView, context: Context) { context.coordinator.set(lens, v) }
    static func dismantleUIView(_ v: ARView, coordinator: WorldScene) { coordinator.detach(v) }
}

@MainActor final class WorldScene: NSObject {
    private let model: RunModel, fitting: Fitting
    private weak var view: ARView?
    private var sub: (any Cancellable)?
    private let root = AnchorEntity(world: .zero), camera = PerspectiveCamera()
    /// С `wake` метров арка оживает вместе с нарастанием в музыке, к `full` бурлит в полную силу.
    private static let wake = 40.0, full = 14.0
    /// Арка на месте и табличка у неё. Пока арку не видно, она сложена в обелиск: `fold` 1 - обелиск, 0 - арка.
    private struct Shown { let gate: Gate, sign: Beacon, arch: Entity, born: Double; var sight = Sight(), looked = -1.0, fold: Float = 0, live: Float = 0 }
    private var shown: [Int: Shown] = [:], signs: [String: (e: TurnSign, born: Double)] = [:], edge = RingEdge(), eye = AnchorEntity(.camera), way: (fork: Int, course: Double)?, side: Float = 0, lastGate: Entity.ID?, bursting: [(e: Entity, t: Double)] = [], fading: [(e: Entity, t: Double, from: Float)] = []
    /// На границе зоны бывает и десяток арок, а каждая стоит времени кадра. Рисуем ближние.
    private static let most = 6
    /// Ворота собираются из лепестков столько секунд, а обелиск раскрывается в арку столько.
    private static let gather = 0.9, unfold: Float = 0.4
    private var pins = Pins(), glide = Glide(), epoch = 0, tracking = false
    private var geo = false, lastGeo = 0.0, compass = CLLocationManager(), lens = RunModel.Lens.live, lastPose = 0.0, lastNorth = Date.distantPast
    private var ground: Float = -1.35, time = 0.0, passedAt = -100.0, lastRay = 0.0
    private var scenery: Scenery?
    private let holograms = Holograms()
    /// Видно ли голограмму с дороги, решаем четыре раза в секунду, как и у арок.
    private var glimpses: [Int: (sight: Sight, looked: Double)] = [:]
    #if DEBUG
    private var journal: ArJournal?
    #endif
    init(_ m: RunModel, _ f: Fitting) { model = m; fitting = f }

    func attach(_ v: ARView) {
        view = v; v.scene.addAnchor(root); root.addChild(holograms); Ring.warm(); Holograms.warm()
        if model.isDemo {
            ground = 0; v.scene.addAnchor({ let a = AnchorEntity(world: .zero); camera.camera.fieldOfViewInDegrees = 62; a.addChild(camera); camera.addChild(edge); return a }())
            if let d = model.demo { let s = Scenery(model.network, truth: d.truth); scenery = s; root.addChild(s.root); s.light(v) }
        } else {
            #if DEBUG
            journal = ArJournal()
            #endif
            startAR(v); v.scene.addAnchor(eye); eye.addChild(edge)
        }
        sub = v.scene.subscribe(to: SceneEvents.Update.self) { [weak self] e in self?.frame(e.deltaTime) }
        model.onPass = { [weak self] g in self?.burst(g) }
    }
    func detach(_ v: ARView) {
        sub?.cancel(); model.onPass = nil; compass.stopUpdatingHeading()
        #if DEBUG
        journal?.stop()
        #endif
        #if !targetEnvironment(simulator)
        v.session.pause()
        #endif
    }

    /// Камера под картой. Отдых: кадр не рисуется, но ARKit следит за местом, поэтому ворота после подъёма стоят там же.
    /// Сон: сессия выключена, после него ARKit начинает заново.
    func set(_ next: RunModel.Lens, _ v: ARView) {
        guard next != lens else { return }
        let was = lens; lens = next
        v.isHidden = next != .live; root.isEnabled = next == .live
        #if !targetEnvironment(simulator)
        guard !model.isDemo else { return }
        switch next {
        case .live: if was == .asleep { startAR(v) } else if !geo { v.session.run(world(v, light: false)) }
        case .resting: if !geo, was == .live { v.session.run(world(v, light: true)) }
        case .asleep: v.session.pause()
        }
        #endif
    }

    #if !targetEnvironment(simulator)
    /// `light` - только слежение за местом: без людей, плоскостей и сетки окружения.
    private func world(_ v: ARView, light: Bool) -> ARWorldTrackingConfiguration {
        let c = ARWorldTrackingConfiguration()
        c.worldAlignment = .gravityAndHeading
        // Чем шире кадр, тем дольше ворота видны вблизи. Обычно ARKit отдаёт только основную камеру; список форматов пишет журнал.
        if let wide = ARWorldTrackingConfiguration.supportedVideoFormats.first(where: { $0.captureDeviceType == .builtInUltraWideCamera && $0.imageResolution.width * 3 == $0.imageResolution.height * 4 }) { c.videoFormat = wide }
        if light { return c }
        c.planeDetection = [.horizontal]; c.environmentTexturing = .automatic
        // Прохожие закрывают собой ворота, которые стоят за ними.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) { c.frameSemantics.insert(.personSegmentationWithDepth) }
        // На iPhone с LiDAR ворота прячутся ещё и за деревьями и столбами.
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { c.sceneReconstruction = .mesh; v.environment.sceneUnderstanding.options.insert(.occlusion) }
        return c
    }
    #endif
    private func startAR(_ v: ARView) {
        #if !targetEnvironment(simulator)
        geo = false; model.arRestarted(); v.session.delegate = self; compass.headingFilter = 1; compass.startUpdatingHeading()
        v.renderOptions.insert(.disableMotionBlur)
        v.session.run(world(v, light: false), options: [.resetTracking, .removeExistingAnchors])
        // Где Apple умеет узнавать улицу по камере, точность около метра. Где не умеет, остаётся GPS.
        guard ARGeoTrackingConfiguration.isSupported else { return }
        let g = model.network.projection.geo(model.here)
        ARGeoTrackingConfiguration.checkAvailability(at: CLLocationCoordinate2D(latitude: g.lat, longitude: g.lon)) { [weak self, weak v] ok, _ in
            Task { @MainActor in
                guard ok, let self, let v, self.view === v, self.lens == .live, !self.geo else { return }
                let c = ARGeoTrackingConfiguration(); c.planeDetection = [.horizontal]; c.environmentTexturing = .automatic
                if ARGeoTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) { c.frameSemantics.insert(.personSegmentationWithDepth) }
                self.geo = true; self.model.arRestarted(); v.session.run(c)
            }
        }
        #endif
    }

    private func frame(_ dt: Double) {
        guard let v = view, model.phase == .running, lens == .live else { return }
        time += dt
        var cam = SIMD3<Float>(0, 1.6, 0)
        model.step()
        if let d = model.demo {
            let h = d.heading - d.twist
            cam = SIMD3(Float(d.ar.x), 1.62 + Float(abs(sin(d.bob * 2.9))) * 0.045, Float(-d.ar.y))
            camera.position = cam; camera.orientation = simd_quatf(angle: Float(h - .pi / 2), axis: [0, 1, 0]) * simd_quatf(angle: 0.06, axis: [1, 0, 0])
            model.arMoved(to: d.ar, heading: h, tracking: true, dt: dt); tracking = true
            scenery?.update(dt)
        } else {
            #if !targetEnvironment(simulator)
            guard let f = v.session.currentFrame else { return }
            cam = follow(f, v, dt)
            // Якорь камеры бывает повёрнут вместе с матрицей, а не с экраном: доворачиваем на четверть оборота.
            let q = eye.orientation(relativeTo: nil).inverse * v.cameraTransform.rotation
            edge.orientation = simd_quatf(angle: (2 * atan2(q.imag.z, q.real) / (.pi / 2)).rounded() * .pi / 2, axis: [0, 0, 1])
            if time - lastRay > 0.4 {
                lastRay = time
                let y = v.raycast(from: CGPoint(x: v.bounds.midX, y: v.bounds.height * 0.88), allowing: .estimatedPlane, alignment: .horizontal).first?.worldTransform.columns.3.y
                let want = y.flatMap { cam.y - $0 > 0.7 && cam.y - $0 < 2.1 ? $0 : nil } ?? cam.y - 1.35
                ground += (want - ground) * (abs(want - ground) > 1 ? 1 : 0.2)
            }
            #endif
        }
        SoundLevel.shared.advance(dt); place(cam, dt); closeUp(cam, v, dt)
        fading = fading.filter { b in
            let k = Float((time - b.t) / 0.5); if k > 1 { drop(b.e); return false }
            b.e.components.set(OpacityComponent(opacity: b.from * (1 - k))); return true
        }
        // Пройденные ворота разлетаются вокруг бегуна.
        bursting = bursting.filter { b in
            let k = Float((time - b.t) / (b.e is Ring ? 0.8 : 0.5)); if k > 1 { drop(b.e); return false }
            if let r = b.e as? Ring { r.update(time: time, sound: .shared, camera: cam, burst: k, live: 1); return true }
            b.e.scale = .one * (1 + k * 0.9); b.e.components.set(OpacityComponent(opacity: 1 - k)); return true
        }
    }

    #if !targetEnvironment(simulator)
    /// Поза из кадра ARKit уходит в игру, рисует её кто-нибудь или нет.
    private func follow(_ f: ARFrame, _ v: ARView, _ dt: Double) -> SIMD3<Float> {
        let m = f.camera.transform, z = m.columns.2, cam = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        var ok = false
        switch f.camera.trackingState {
        case .normal: ok = true; model.trackingIssue = nil
        case .limited(.excessiveMotion): ok = true; model.trackingIssue = "Too shaky. Hold the phone steadier"
        case .limited(.insufficientFeatures): model.trackingIssue = "Can't see enough. Point the camera at the road ahead"
        case .limited(.relocalizing): model.trackingIssue = "Finding my place. Point the camera where it was before"
        case .limited: model.trackingIssue = "Looking around. Point at the road and take a few steps"
        case .notAvailable: model.trackingIssue = "Camera is warming up"
        @unknown default: break
        }
        if geo, let g = f.geoTrackingStatus, g.state == .localized, time - lastGeo > 1 {
            lastGeo = time
            // Это ещё одно мнение о месте рядом со спутниками, а не истина: дороги карты учитываем и здесь.
            let trust = switch g.accuracy { case .high: 1.0; case .medium: 2.0; default: 4.0 }
            v.session.getGeoLocation(forPoint: cam) { [weak self] at, _, error in
                guard error == nil else { return }
                Task { @MainActor in if let m = self?.model { m.aligner.fix(m.network.projection.meters(GeoPoint(lat: at.latitude, lon: at.longitude)), accuracy: trust, course: nil, network: m.network, seen: true) } }
            }
        }
        // Камера смотрит в землю - направление берём по верхнему краю телефона.
        let x = m.columns.0, side = SIMD2(Double(-z.x - x.x), Double(z.z + x.z)), heading = atan2(side.y, side.x)
        // Север самого ARKit бывает неверен на 100°, поэтому сверяем с компасом телефона.
        if ok, let h = compass.heading, h.timestamp != lastNorth, h.headingAccuracy >= 0, h.headingAccuracy < 40 {
            lastNorth = h.timestamp; model.aligner.north((90 - (h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading)) * .pi / 180 - heading)
        }
        model.arMoved(to: P2(Double(cam.x), Double(-cam.z)), heading: heading, tracking: ok, dt: dt); tracking = ok
        #if DEBUG
        journal?.frame(model, at: P2(Double(cam.x), Double(-cam.z)), height: Double(cam.y), heading: heading, ok: ok)
        #endif
        return cam
    }
    #endif

    /// Точка карты на земле мира AR и поворот для предмета, который смотрит вдоль `direction`.
    private func spot(_ p: P2) -> SIMD3<Float> { onGround(model.aligner.toAR(p)) }
    private func onGround(_ a: P2) -> SIMD3<Float> { SIMD3(Float(a.x), ground, Float(-a.y)) }
    /// `a` - направление в мире AR.
    private func facing(_ a: Double) -> simd_quatf { simd_quatf(angle: Float(atan2(cos(a), -sin(a))), axis: [0, 1, 0]) }

    /// Ставит арки, знаки над ними и указатели в мир AR по текущему совмещению с картой.
    private func place(_ cam: SIMD3<Float>, _ dt: Double) {
        let al = model.aligner, wait = !al.ready && tracking && model.run != nil
        if fitting.waiting != wait { fitting.waiting = wait }
        if wait, abs(fitting.progress - al.progress) > 0.02 { fitting.progress = al.progress }
        // Место потеряно: гаснет всё. Нашлась ошибка: указатели гаснут, а арки доедут до места или соберутся там заново.
        if !al.ready { epoch = al.epoch; scatter() } else if al.epoch != epoch { epoch = al.epoch; fadeSigns() }
        guard al.ready, let run = model.run else { holograms.update([], camera: cam, look: [0, 0, -1], time: time, dt: dt) { _ in }; return }
        let me = P2(Double(cam.x), Double(-cam.z)), next = model.ahead
        // Первыми та, к которой бежим, и ближайшая смена жанра, за ними ближние. Соло-арка издали не видна, поэтому места не занимает.
        func far(_ g: Gate) -> Double { g.id == next?.gate.id || g.id == run.drop?.gate.id ? 0 : simd_distance(g.position, model.here) }
        let gates = run.rim.filter { !$0.solo || simd_distance($0.position, model.here) < 125 }.sorted { far($0) < far($1) }.prefix(Self.most)
        let ids = Set(gates.map(\.id))
        for (id, x) in shown where !ids.contains(id) { fade(x); shown[id] = nil }
        for g in gates {
            guard let at = glide.move(g.id, to: pins.place(g.id, at: g.position, direction: g.direction, me: me, by: al), me: me, dt: dt) else { if let x = shown.removeValue(forKey: g.id) { fade(x) }; continue }
            // На месте пройденной арки встала арка назад. Пока бегун в ней, её не строим: здесь ещё летят лепестки.
            if shown[g.id] == nil, time - passedAt < 30, simd_distance(at.at, me) < 10 { continue }
            var x = shown[g.id] ?? { let n = Shown(gate: g, sign: Beacon(g), arch: Ring.gate(g) ?? Props.gate(g), born: time); root.addChild(n.sign); root.addChild(n.arch); return n }()
            let pos = onGround(at.at), d = simd_distance(SIMD2(pos.x, pos.z), SIMD2(cam.x, cam.z)), mine = next?.gate.id == g.id
            let metres: Double = mine ? next!.distance : run.drop.flatMap { $0.gate.id == g.id ? $0.distance : nil } ?? Double(d)
            // Свернул или встал - арка снова дремлет.
            let near = Float((Self.wake - metres) / (Self.wake - Self.full)), want: Float = mine && next!.closing ? Beacon.smooth(0, 1, near) : 0
            x.live += (want - x.live) * Float(min(1, dt * 2.5))
            // Видно ли её, решаем четыре раза в секунду. Видна - стоит арка, не видна - обелиск, вместе их не бывает. У соло-арки обелиска нет.
            if time - x.looked > 0.25 {
                let first = x.looked < 0; x.looked = time
                x.sight.look(at: g, from: model.here, road: mine ? next!.distance : run.far[g.id], on: model.network, time: time); if first { x.fold = x.sight.clear ? 0 : 1 }
            }
            let step = Float(dt) / Self.unfold; x.fold = min(1, max(0, x.fold + (x.sight.clear ? -step : step)))
            stand(x.arch, pos, at.angle, d, part: max(Float(max(0, 1 - (time - x.born) / Self.gather)), g.solo ? x.fold : 0), live: x.live, fold: g.solo ? 0 : x.fold, cam)
            // Табличка одна - у арки, к которой бежим. У остальных она появляется вблизи: два жанра рядом бегун не прочтёт.
            let goal = mine || run.drop?.gate.id == g.id, label: Int? = g.solo && x.fold > 0.5 ? nil : goal || d < 60 ? Int(metres) : nil, strength: Float = (goal ? 1 : 0.5) * Float(min(1, (time - x.born) / 0.6))
            // С тротуара большой улицы середины арки не видно: табличка едет вдоль свода туда, где бежит бегун.
            var hang = pos, slide: Float = 0
            if let r = x.arch as? Ring, r.half > 6 {
                let across = facing(at.angle).act([1, 0, 0]), room = max(0, r.half * r.scale(d) - 3.5); slide = min(room, max(-room, simd_dot(cam - pos, across))) * (1 - x.fold); hang += across * slide
            }
            x.sign.update(at: hang, camera: cam, distance: simd_distance(SIMD2(hang.x, hang.z), SIMD2(cam.x, cam.z)), top: x.sight.clear ? (x.arch as? Ring)?.top(d, at: slide) ?? 5.4 * Ring.scale(d) : nil, limit: model.pacing ? Beacon.crowded : Beacon.roomy, metres: label, strength: strength, dt: Float(dt))
            shown[g.id] = x
        }
        let memes = placeHolograms(run, cam, me, al, dt), kept = placeSigns(cam, me, al); pins.forget(except: ids.union(kept).union(memes)); glide.forget(except: ids.union(memes))
    }
    /// Кадр арки в `d` метрах. `part` - сколько ей ещё собираться из лепестков.
    private func stand(_ e: Entity, _ pos: SIMD3<Float>, _ angle: Double, _ d: Float, part: Float, live: Float, fold: Float, _ cam: SIMD3<Float>) {
        // При «Уменьшении движения» одно гаснет, другое проступает.
        let calm = UIAccessibility.isReduceMotionEnabled, m = calm ? (fold > 0.5 ? 1 : 0) : Beacon.smooth(0, 1, fold)
        // Дальний обелиск ставим ближе и во столько же раз меньше: на экране то же самое, а в дальний край сцены он не упирается.
        let full = (e as? Ring)?.scale(d) ?? Ring.scale(d), size = full + (Ring.far(d) - full) * m, pull = min(1, 120 / max(d, 1))
        e.position = cam + (pos - cam) * pull; e.orientation = facing(angle); e.scale = .one * (e is Ring ? size : size * (1 - part * part * 0.6)) * pull
        (e as? Ring)?.update(time: time, sound: .shared, camera: cam, burst: m > 0 ? 0 : part, flying: false, live: live, fold: m)
        e.components.set(OpacityComponent(opacity: (1 - part * part) * (calm ? abs(1 - 2 * fold) : 1)))
    }
    /// Мемы у дороги. Навёл камеру и подержал - открылся.
    private func placeHolograms(_ run: Run, _ cam: SIMD3<Float>, _ me: P2, _ al: Aligner, _ dt: Double) -> Set<Int> {
        guard let v = view else { return [] }
        var keep: Set<Int> = [], items: [Holograms.Item] = []
        let near = run.holograms.filter { simd_distance($0.position, model.here) < Double(Holograms.load) }
        for h in near {
            let key = "голограмма \(h.id)".hashValue; keep.insert(key)
            guard let at = glide.move(key, to: pins.place(key, at: h.position, direction: h.side, me: me, by: al), me: me, dt: dt) else { continue }
            var g = glimpses[h.id] ?? (Sight(), -1)
            if time - g.looked > 0.25 { g.looked = time; g.sight.look(at: h, from: model.here, on: model.network, time: time); glimpses[h.id] = g }
            guard g.sight.clear else { continue }
            items.append(.init(id: h.id, meme: h.meme, at: onGround(at.at), open: run.isOpen(h.id)))
        }
        glimpses = glimpses.filter { k, _ in near.contains { $0.id == k } }
        holograms.update(items, camera: cam, look: v.cameraTransform.rotation.act([0, 0, -1]), time: time, dt: dt) { [model] in model.reveal($0) }
        return keep
    }
    /// Указатели на развилке впереди: за 45 м, у каждого ответвления, кроме того, откуда бежим.
    private func placeSigns(_ cam: SIMD3<Float>, _ me: P2, _ al: Aligner) -> Set<Int> {
        var keep: Set<String> = []
        func put(_ key: String, _ p: P2, along: Double, metres: Int, _ make: () -> TurnSign) {
            keep.insert(key)
            let (e, born) = signs[key] ?? { let n = (make(), time); root.addChild(n.0); signs[key] = n; return n }()
            let at = pins.place(key.hashValue, at: p, direction: along, me: me, by: al), pos = onGround(at.at)
            e.position = pos; e.orientation = facing(at.angle + .pi); e.show(metres)
            e.components.set(OpacityComponent(opacity: Float(min(1, (time - born) / 0.4))))
        }
        if let f = model.fork, simd_distance(f.position, model.here) < 45 {
            let to = f.position - model.here
            // У самой развилки направление подхода прыгает, поэтому помним его с шести метров.
            if way?.fork != f.id || simd_length(to) > 6 { way = (f.id, atan2(to.y, to.x)) }
            let course = way!.course
            for (i, e) in f.exits.enumerated() {
                let turn = angleDiff(e.direction, course)
                // Ответвление смотрит нам в лицо: по нему мы и пришли.
                if abs(turn) > 2.4 { continue }
                let side: TurnSign.Direction = abs(turn) < 0.5 ? .straight : turn > 0 ? .left : .right
                let genre = e.surprise ? nil : e.genre
                put("развилка \(f.id) \(i) \(side) \(genre.map(\.title) ?? "?")", e.at + P2(cos(e.direction), sin(e.direction)) * 3, along: course, metres: Int(e.distance)) { TurnSign(direction: side, genre: genre) }
            }
        } else { way = nil }
        for (id, s) in signs where !keep.contains(id) { s.e.removeFromParent(); signs[id] = nil }
        return Set(keep.map(\.hashValue))
    }

    /// Ворота вблизи шире кадра: их продолжение идёт по краям экрана, пока бегун не пройдёт сквозь них.
    private func closeUp(_ cam: SIMD3<Float>, _ v: ARView, _ dt: Double) {
        let size = v.bounds.size; guard size.width > 0, size.height > 0 else { return }
        var half = SIMD2<Float>(tan(camera.camera.fieldOfViewInDegrees * .pi / 360) * Float(size.width / size.height), tan(camera.camera.fieldOfViewInDegrees * .pi / 360)), look = v.cameraTransform.rotation.act([0, 0, -1])
        #if !targetEnvironment(simulator)
        if !model.isDemo, let c = v.session.currentFrame?.camera { let m = c.projectionMatrix(for: .portrait, viewportSize: size, zNear: 0.05, zFar: 100); half = SIMD2(1 / m.columns.0.x, 1 / m.columns.1.y) }
        #endif
        look.y = 0
        // Ближайшие ворота, в проём которых бегун сейчас бежит.
        var best: (g: Int, d: Float, z: Float)?
        for (id, x) in shown {
            // Соло-арка скромнее: по краям экрана не раскрывается.
            guard !x.gate.solo, let e = x.arch as? Ring else { continue }
            let p = e.convert(position: cam, from: nil), to = e.position - cam, d = abs(p.z)
            guard d < RingEdge.from + 1, d < best?.d ?? .infinity, abs(p.x) < e.half + 0.2 else { continue }
            // Прошли сквозь проём: край раскрывается сразу, не дожидаясь, пока проход засчитает карта.
            if e.id == lastGate, side * p.z < 0, d < 2 { edge.pass(x.gate, time: time); edge.flash(x.gate, strength: power, time: time) }
            guard d < 0.6 || simd_dot(look, SIMD3(to.x, 0, to.z)) > 0.5 * simd_length(look) * simd_length(SIMD2(to.x, to.z)) else { continue }
            best = (id, d, p.z)
        }
        lastGate = best.flatMap { shown[$0.g]?.arch.id }; side = best?.z ?? 0
        edge.update(best.flatMap { shown[$0.g]?.gate }, distance: best?.d ?? 0, view: half, camera: cam, time: time, dt: dt, sound: .shared, live: best.flatMap { shown[$0.g]?.live } ?? 0)
    }
    /// Чем быстрее бежит человек, тем ярче вспышка: так же силён и дроп в музыке.
    private var power: Float { switch model.movement.gait { case .running: 0.9; case .walking: 0.55; case .standing: 0.35 } }
    private func burst(_ g: Gate) {
        passedAt = time
        // За соло-аркой жанр тот же: вспышка мягкая, без раскрытия во весь экран.
        edge.pass(g, time: time); edge.flash(g, strength: power * (g.solo ? 0.35 : 1), time: time)
        if let x = shown.removeValue(forKey: g.id) { x.sign.removeFromParent(); (x.arch as? Ring)?.reveal(g); bursting.append((x.arch, time)) }
    }
    private func drop(_ e: Entity) { e.removeFromParent(); (e as? Ring)?.retire() }
    /// Гаснет там, где стояло.
    private func fade(_ x: Shown) { for e in [x.arch, x.sign] { fading.append((e, time, e.components[OpacityComponent.self]?.opacity ?? 1)) } }
    private func fadeSigns() { for s in signs.values { fading.append((s.e, time, 1)) }; signs = [:] }
    /// Прежние места неверны все сразу.
    private func scatter() { for x in shown.values { fade(x) }; fadeSigns(); shown = [:]; pins = Pins(); glide = Glide() }
}

extension WorldScene: ARSessionDelegate {
    /// Пока камера отдыхает, кадров сцены нет, и позу берём отсюда, десять раз в секунду.
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        #if !targetEnvironment(simulator)
        MainActor.assumeIsolated {
            guard lens == .resting, let v = view, model.phase == .running, frame.timestamp - lastPose > 0.1 else { return }
            let dt = min(0.5, frame.timestamp - lastPose); lastPose = frame.timestamp; time += dt; _ = follow(frame, v, dt)
        }
        #endif
    }
    /// Экран гас или звонили: бегун убежал, и узнать прежнее место ARKit не сможет. Начинаем заново.
    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        MainActor.assumeIsolated { if let v = view, lens != .asleep { startAR(v); if lens == .resting { lens = .live; set(.resting, v) } } }
    }
}

/// Предметы мира. Цвета не зависят от освещения: на солнце они остаются яркими.
@MainActor enum Props {
    private static func plain(_ c: UIColor) -> any RealityKit.Material { UnlitMaterial(color: c) }
    private static func extrude(_ p: Path, depth: Float) -> MeshResource {
        var o = MeshResource.ShapeExtrusionOptions(); o.extrusionMethod = .linear(depth: depth); o.chamferRadius = 0
        return (try? MeshResource(extruding: p, extrusionOptions: o)) ?? .generateSphere(radius: 0.2)
    }
    private static var meshes: [String: MeshResource] = [:], pictures: [String: any RealityKit.Material] = [:]
    private static func mesh(_ key: String, _ make: () -> MeshResource) -> MeshResource { meshes[key] ?? { let m = make(); meshes[key] = m; return m }() }

    /// Дуга на всю дорогу: столбы стоят по краям, проход между ними свободен.
    private static func arch(_ width: Double, post: Double, height: Double) -> Path {
        let a = width / 2, b = a + post, h = height, t = height + post, c = 0.9, d = c + post * 0.6
        var p = Path()
        p.addLines([CGPoint(x: -b, y: 0), CGPoint(x: -b, y: t - d), CGPoint(x: -b + d, y: t), CGPoint(x: b - d, y: t), CGPoint(x: b, y: t - d), CGPoint(x: b, y: 0),
                    CGPoint(x: a, y: 0), CGPoint(x: a, y: h - c), CGPoint(x: a - c, y: h), CGPoint(x: -a + c, y: h), CGPoint(x: -a, y: h - c), CGPoint(x: -a, y: 0)])
        p.closeSubpath(); return p
    }
    /// Картинка для плоского предмета.
    static func picture(_ key: String, size: CGSize, _ draw: @escaping (CGRect) -> Void) -> any RealityKit.Material {
        if let m = pictures[key] { return m }
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: f).image { _ in draw(CGRect(origin: .zero, size: size)) }
        var m = UnlitMaterial(color: .white)
        if let c = image.cgImage, let t = try? TextureResource(image: c, options: .init(semantic: .color)) { m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); m.blending = .transparent(opacity: .init(floatLiteral: 1)); m.opacityThreshold = 0.05 }
        pictures[key] = m; return m
    }
    /// Простая арка на случай, если видеочип не принял шейдер.
    static func gate(_ g: Gate) -> Entity {
        let e = Entity(), tint = g.ring.paint.tint, w = g.width
        e.addChild(ModelEntity(mesh: mesh("rim \(w)") { extrude(arch(w - 0.24, post: 0.98, height: 4.3), depth: 0.3) }, materials: [plain(.white)]))
        e.addChild(ModelEntity(mesh: mesh("arch \(w)") { extrude(arch(w, post: 0.72, height: 4.4), depth: 0.6) }, materials: [plain(tint)]))
        return e
    }
}
