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
            .overlay(alignment: .bottom) { if fitting.waiting, lens == .live { Gathering(progress: fitting.progress).padding(.bottom, 84).transition(.opacity) } }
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
            Text("Иди вперёд по дорожке, ставлю ворота").font(.text(19, .heavy)).foregroundStyle(.white).multilineTextAlignment(.center)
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
    /// Дальше этого ворота не рисуем: их уже не разглядеть.
    static let sight = 110.0
    private var shown: [Int: (e: Entity, born: Double)] = [:], signs: [Int: (e: Entity, arrow: Entity)] = [:], bursting: [(e: Entity, t: Double, flying: Bool)] = []
    /// Ворота собираются из лепестков столько секунд.
    private static let gather = 0.9
    private var pins = Pins(), epoch = 0, tracking = false
    private var geo = false, lastGeo = 0.0, lens = RunModel.Lens.live, lastPose = 0.0
    private var ground: Float = -1.35, time = 0.0, lastRay = 0.0
    private var scenery: Scenery?
    #if DEBUG
    private var journal: ArJournal?
    #endif
    init(_ m: RunModel, _ f: Fitting) { model = m; fitting = f }

    func attach(_ v: ARView) {
        view = v; v.scene.addAnchor(root); Ring.warm()
        if model.isDemo {
            ground = 0; v.scene.addAnchor({ let a = AnchorEntity(world: .zero); camera.camera.fieldOfViewInDegrees = 62; a.addChild(camera); return a }())
            if let d = model.demo { let s = Scenery(model.network, truth: d.truth); scenery = s; root.addChild(s.root); s.light(v) }
        } else {
            #if DEBUG
            journal = ArJournal()
            #endif
            startAR(v)
        }
        sub = v.scene.subscribe(to: SceneEvents.Update.self) { [weak self] e in self?.frame(e.deltaTime) }
        model.onPass = { [weak self] g in self?.burst(g) }
    }
    func detach(_ v: ARView) {
        sub?.cancel(); model.onPass = nil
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
        geo = false; model.arRestarted(); v.session.delegate = self
        v.renderOptions.insert(.disableMotionBlur)
        v.session.run(world(v, light: false), options: [.resetTracking, .removeExistingAnchors])
        // Где Apple умеет узнавать улицу по камере, точность около метра. Где не умеет, остаётся GPS.
        guard ARGeoTrackingConfiguration.isSupported else { return }
        let g = model.network.projection.geo(model.here)
        ARGeoTrackingConfiguration.checkAvailability(at: CLLocationCoordinate2D(latitude: g.lat, longitude: g.lon)) { [weak self, weak v] ok, error in
            print("Привязка Apple по камере здесь:", ok ? "доступна" : "недоступна", error?.localizedDescription ?? "")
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
            if time - lastRay > 0.4 {
                lastRay = time
                let y = v.raycast(from: CGPoint(x: v.bounds.midX, y: v.bounds.height * 0.88), allowing: .estimatedPlane, alignment: .horizontal).first?.worldTransform.columns.3.y
                let want = y.flatMap { cam.y - $0 > 0.7 && cam.y - $0 < 2.1 ? $0 : nil } ?? cam.y - 1.35
                ground += (want - ground) * (abs(want - ground) > 1 ? 1 : 0.2)
            }
            #endif
        }
        SoundLevel.shared.advance(dt); place(cam)
        // Пройденные ворота разлетаются вокруг бегуна.
        bursting = bursting.filter { b in
            let k = Float((time - b.t) / (b.e is Ring ? b.flying ? 0.8 : 0.55 : 0.5)); if k > 1 { b.e.removeFromParent(); return false }
            if let r = b.e as? Ring { r.update(time: time, sound: .shared, camera: cam, burst: k, flying: b.flying); return true }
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
        case .limited(.excessiveMotion): ok = true; model.trackingIssue = "Телефон сильно трясёт. Держи камеру ровнее"
        case .limited(.insufficientFeatures): model.trackingIssue = "Камере не за что зацепиться. Направь её на дорогу впереди"
        case .limited(.relocalizing): model.trackingIssue = "Вспоминаю место. Направь камеру туда же, куда раньше"
        case .limited: model.trackingIssue = "Осматриваюсь. Наведи камеру на дорогу и сделай пару шагов"
        case .notAvailable: model.trackingIssue = "Камера ещё не готова"
        @unknown default: break
        }
        if geo, f.geoTrackingStatus?.state == .localized, time - lastGeo > 1 {
            lastGeo = time
            v.session.getGeoLocation(forPoint: cam) { [weak self] at, _, error in if error == nil { Task { @MainActor in self?.model.geoFix(GeoPoint(lat: at.latitude, lon: at.longitude)) } } }
        }
        // Камера смотрит в землю - направление берём по верхнему краю телефона.
        let x = m.columns.0, side = SIMD2(Double(-z.x - x.x), Double(z.z + x.z))
        model.arMoved(to: P2(Double(cam.x), Double(-cam.z)), heading: atan2(side.y, side.x), tracking: ok, dt: dt); tracking = ok
        #if DEBUG
        journal?.frame(model, at: P2(Double(cam.x), Double(-cam.z)), height: Double(cam.y), heading: atan2(side.y, side.x), ok: ok)
        #endif
        return cam
    }
    #endif

    /// Точка карты на земле мира AR и поворот для предмета, который смотрит вдоль `direction`.
    private func spot(_ p: P2) -> SIMD3<Float> { onGround(model.aligner.toAR(p)) }
    private func onGround(_ a: P2) -> SIMD3<Float> { SIMD3(Float(a.x), ground, Float(-a.y)) }
    /// `a` - направление в мире AR.
    private func facing(_ a: Double) -> simd_quatf { simd_quatf(angle: Float(atan2(cos(a), -sin(a))), axis: [0, 1, 0]) }

    /// Ставит ближайшие ворота и указатели в мир AR по текущему совмещению с картой.
    private func place(_ cam: SIMD3<Float>) {
        let al = model.aligner, wait = !al.ready && tracking && model.run != nil
        if fitting.waiting != wait { fitting.waiting = wait }
        if wait, abs(fitting.progress - al.progress) > 0.02 { fitting.progress = al.progress }
        // Мир не доворачиваем: ворота рассыпаются там, где стояли, и собираются на новом месте.
        if !al.ready || al.epoch != epoch { epoch = al.epoch; scatter() }
        guard al.ready, let run = model.run else { return }
        let near = run.near(model.here, radius: Self.sight).sorted { simd_distance_squared($0.position, model.here) < simd_distance_squared($1.position, model.here) }.prefix(12)
        let ids = Set(near.map(\.id)), me = P2(Double(cam.x), Double(-cam.z))
        for (id, x) in shown where !ids.contains(id) { x.e.removeFromParent(); shown[id] = nil }
        pins.forget(except: ids)
        for g in near {
            let (e, born) = shown[g.id] ?? { let n = (Ring.gate(g) ?? Props.gate(g), time); root.addChild(n.0); shown[g.id] = n; return n }()
            let at = pins.place(g.id, at: g.position, direction: g.direction, me: me, by: al), pos = onGround(at.at), part = Float(max(0, 1 - (time - born) / Self.gather)), d = simd_distance(SIMD2(pos.x, pos.z), SIMD2(cam.x, cam.z))
            e.position = pos; e.orientation = facing(at.angle)
            // Издали арка чуть больше настоящей, чтобы её было видно с 50 м на солнце.
            e.scale = .one * (1 + min(0.7, max(0, d - 25) * 0.012)) * (e is Ring ? 1 : 1 - part * part * 0.6)
            if let r = e as? Ring { r.update(time: time, sound: .shared, camera: cam, burst: part, flying: false) }
            else { let emblem = e.children[0]; emblem.position.y = 2.7 + sin(Float(time) * 2 + Float(g.id % 7)) * 0.1; emblem.scale = .one * (1 + 0.12 * Float(pow(1 - model.beat(), 2))) }
            e.components.set(OpacityComponent(opacity: min(1, max(0, (Float(Self.sight) - d) / 30)) * (e is Ring ? 1 : 1 - part)))
        }
        placeSigns(run, cam)
    }
    /// Указатели на развилке впереди: за 45 м, у каждого ответвления, кроме того, откуда бежим.
    private func placeSigns(_ run: Run, _ cam: SIMD3<Float>) {
        var keep: Set<Int> = []
        if let f = model.fork, simd_distance(f.position, model.here) < 45 {
            for (i, e) in f.exits.enumerated() {
                let to = f.position - model.here
                // Ответвление смотрит нам в лицо: по нему мы и пришли.
                if simd_length(to) > 6, abs(angleDiff(e.direction, atan2(-to.y, -to.x))) < 0.7 { continue }
                let id = f.id &* 8 &+ i; keep.insert(id)
                let s = signs[id] ?? { let n = Props.sign(e); root.addChild(n.e); signs[id] = n; return n }()
                let pos = spot(e.at + P2(cos(e.direction), sin(e.direction)) * 3), look = atan2(cam.x - pos.x, cam.z - pos.z)
                s.e.position = pos + [0, 2.5, 0]; s.e.orientation = simd_quatf(angle: look, axis: [0, 1, 0])
                // Поворот стрелки: вверх - прямо от нас, вбок - в сторону улицы.
                let away = atan2(Double(cam.z - pos.z), Double(pos.x - cam.x)), turn = angleDiff(e.direction - model.aligner.angle, away)
                s.arrow.orientation = simd_quatf(angle: Float(turn), axis: [0, 0, 1])
                s.e.scale = .one * (1 + min(0.6, max(0, simd_distance(SIMD2(pos.x, pos.z), SIMD2(cam.x, cam.z)) - 12) * 0.03))
            }
        }
        for (id, s) in signs where !keep.contains(id) { s.e.removeFromParent(); signs[id] = nil }
    }
    private func burst(_ g: Gate) { if let x = shown.removeValue(forKey: g.id) { bursting.append((x.e, time, true)) } }
    /// Прежние места неверны: ворота рассыпаются, указатели пропадают.
    private func scatter() {
        for x in shown.values { bursting.append((x.e, time, false)) }
        for s in signs.values { s.e.removeFromParent() }
        shown = [:]; signs = [:]; pins = Pins()
    }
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
    private static func plain(_ c: UIColor, _ a: Float = 1) -> any RealityKit.Material { var m = UnlitMaterial(color: c); if a < 1 { m.blending = .transparent(opacity: .init(floatLiteral: a)) }; return m }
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
    /// Картинка на табличке: значок и подпись.
    static func picture(_ key: String, size: CGSize, _ draw: @escaping (CGRect) -> Void) -> any RealityKit.Material {
        if let m = pictures[key] { return m }
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: f).image { _ in draw(CGRect(origin: .zero, size: size)) }
        var m = UnlitMaterial(color: .white)
        if let c = image.cgImage, let t = try? TextureResource(image: c, options: .init(semantic: .color)) { m = UnlitMaterial(); m.color = .init(tint: .white, texture: .init(t)); m.blending = .transparent(opacity: .init(floatLiteral: 1)); m.opacityThreshold = 0.05 }
        pictures[key] = m; return m
    }
    static func icon(_ name: String, in r: CGRect, _ color: UIColor = .white) {
        guard let i = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 200, weight: .bold))?.withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        let k = min(r.width / i.size.width, r.height / i.size.height), s = CGSize(width: i.size.width * k, height: i.size.height * k); i.draw(in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
    }
    static func text(_ t: String, in r: CGRect) {
        var size = r.height; var a: [NSAttributedString.Key: Any] = [:]
        repeat { a = [.font: UIFont.systemFont(ofSize: size, weight: .heavy), .foregroundColor: UIColor.white]; size *= 0.94 } while (t as NSString).size(withAttributes: a).width > r.width
        let s = (t as NSString).size(withAttributes: a); (t as NSString).draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2), withAttributes: a)
    }
    /// Табличка видна с обеих сторон.
    static func board(_ w: Float, _ h: Float, _ m: any RealityKit.Material) -> Entity {
        let e = Entity(), plane = mesh("board \(w) \(h)") { .generatePlane(width: w, height: h) }
        for (z, a) in [(Float(0.32), Float(0)), (-0.32, .pi)] { let p = ModelEntity(mesh: plane, materials: [m]); p.position.z = z; p.orientation = simd_quatf(angle: a, axis: [0, 1, 0]); e.addChild(p) }
        return e
    }

    /// Ворота. Первый ребёнок - эмблема инструмента, сквозь которую и пробегает бегун.
    static func gate(_ g: Gate) -> Entity {
        let e = Entity(), tint = g.isRare ? UIColor(red: 0.56, green: 0.2, blue: 0.95, alpha: 1) : g.genre.uiColor, w = g.width, rare: RareSound? = if case .rare(let s) = g.kind { s } else { nil }
        let symbol = rare?.icon ?? g.instrument.icon, name = rare?.name ?? g.instrument.name
        let emblem = board(2.1, 2.1, picture("emblem \(symbol) \(tint)", size: CGSize(width: 512, height: 512)) { r in
            tint.setFill(); UIBezierPath(ovalIn: r.insetBy(dx: 14, dy: 14)).fill(); UIColor.white.setStroke(); let ring = UIBezierPath(ovalIn: r.insetBy(dx: 24, dy: 24)); ring.lineWidth = 26; ring.stroke()
            icon(symbol, in: r.insetBy(dx: 125, dy: 125))
        })
        for c in emblem.children { c.position.z *= 0.1 }
        e.addChild(emblem)
        e.addChild(ModelEntity(mesh: mesh("rim \(w)") { extrude(arch(w - 0.24, post: 0.98, height: 4.3), depth: 0.3) }, materials: [plain(.white)]))
        e.addChild(ModelEntity(mesh: mesh("arch \(w)") { extrude(arch(w, post: 0.72, height: 4.4), depth: 0.6) }, materials: [plain(tint)]))
        let veil = ModelEntity(mesh: mesh("veil \(w)") { .generatePlane(width: Float(w), height: 4.4) }, materials: [plain(tint, 0.2)]), back = veil.clone(recursive: false); back.orientation = simd_quatf(angle: .pi, axis: [0, 1, 0])
        for v in [veil, back] { v.position.y = 2.2; e.addChild(v) }
        let line = ModelEntity(mesh: mesh("line \(w)") { .generateBox(width: Float(w), height: 0.03, depth: 0.6) }, materials: [plain(tint)]); line.position.y = 0.03; e.addChild(line)
        let title = board(5.2, 1.3, picture("title \(name) \(tint)", size: CGSize(width: 1024, height: 256)) { r in
            UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1).setFill(); UIBezierPath(roundedRect: r.insetBy(dx: 6, dy: 6), cornerRadius: 90).fill(); tint.setStroke(); let b = UIBezierPath(roundedRect: r.insetBy(dx: 14, dy: 14), cornerRadius: 84); b.lineWidth = 16; b.stroke()
            text(name, in: r.insetBy(dx: 70, dy: 45))
        }); title.position.y = 5.55; for c in title.children { c.position.z *= 1.1 }; e.addChild(title)
        return e
    }
    /// Указатель развилки: стрелка, инструмент первых ворот на этой дороге и её жанр.
    static func sign(_ to: Fork.Exit) -> (e: Entity, arrow: Entity) {
        let e = Entity(), arrow = Entity(), g = to.genre
        func shape(_ k: Double) -> Path { var p = Path(); p.addLines([CGPoint(x: 0, y: 0.78 + k), CGPoint(x: 0.66 + k * 1.3, y: 0.05 - k * 0.4), CGPoint(x: 0.25 + k, y: 0.05 - k * 0.4), CGPoint(x: 0.25 + k, y: -0.7 - k), CGPoint(x: -0.25 - k, y: -0.7 - k), CGPoint(x: -0.25 - k, y: 0.05 - k * 0.4), CGPoint(x: -0.66 - k * 1.3, y: 0.05 - k * 0.4)]); p.closeSubpath(); return p }
        arrow.addChild(ModelEntity(mesh: mesh("arrow rim") { extrude(shape(0.13), depth: 0.1) }, materials: [plain(.white)])); arrow.addChild(ModelEntity(mesh: mesh("arrow") { extrude(shape(0), depth: 0.2) }, materials: [plain(g.uiColor)]))
        arrow.position.y = 1.65; e.addChild(arrow)
        let label = board(3.2, 1.3, picture("sign \(g) \(to.instrument?.name ?? "")", size: CGSize(width: 960, height: 390)) { r in
            UIColor.white.setFill(); UIBezierPath(roundedRect: r, cornerRadius: 80).fill(); g.uiColor.setFill(); UIBezierPath(roundedRect: r.insetBy(dx: 14, dy: 14), cornerRadius: 68).fill(); 
            guard let i = to.instrument else { text(g.title, in: r.insetBy(dx: 70, dy: 110)); return }
            icon(i.icon, in: CGRect(x: 50, y: 60, width: 170, height: 170)); text(i.name, in: CGRect(x: 245, y: 45, width: 660, height: 170)); text(g.title, in: CGRect(x: 60, y: 235, width: 840, height: 105))
        }); for c in label.children { c.position.z *= 0.1 }; e.addChild(label)
        return (e, arrow)
    }
}
