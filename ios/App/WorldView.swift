import ARKit
import Combine
import Core
import RealityKit
import SwiftUI

/// Камера с нотами на реальных дорожках. В симуляции вместо камеры рисуется тот же парк по данным карты.
struct WorldView: UIViewRepresentable {
    let model: RunModel
    func makeCoordinator() -> WorldScene { WorldScene(model) }
    func makeUIView(context: Context) -> ARView {
        #if targetEnvironment(simulator)
        let v = ARView(frame: .zero)
        #else
        let v = ARView(frame: .zero, cameraMode: model.isDemo ? .nonAR : .ar, automaticallyConfigureSession: false)
        #endif
        context.coordinator.attach(v); return v
    }
    func updateUIView(_ v: ARView, context: Context) {}
    static func dismantleUIView(_ v: ARView, coordinator: WorldScene) { coordinator.detach(v) }
}

@MainActor final class WorldScene {
    private let model: RunModel
    private weak var view: ARView?
    private var sub: (any Cancellable)?
    private let root = AnchorEntity(world: .zero), camera = PerspectiveCamera()
    private var shown: [Int: Entity] = [:], flying: [(e: Entity, t: Double, from: SIMD3<Float>)] = []
    private var ground: Float = -1.35, time = 0.0, lastRay = 0.0
    private var scenery: Scenery?
    init(_ m: RunModel) { model = m }

    func attach(_ v: ARView) {
        view = v; v.scene.addAnchor(root)
        if model.isDemo {
            ground = 0; v.scene.addAnchor({ let a = AnchorEntity(world: .zero); camera.camera.fieldOfViewInDegrees = 62; a.addChild(camera); return a }())
            if let d = model.demo { let s = Scenery(model.network, truth: d.truth); scenery = s; root.addChild(s.root); s.light(v) }
        } else { startAR(v) }
        sub = v.scene.subscribe(to: SceneEvents.Update.self) { [weak self] e in self?.frame(e.deltaTime) }
        model.onCollect = { [weak self] p in self?.collect(p) }
    }
    func detach(_ v: ARView) {
        sub?.cancel(); model.onCollect = nil
        #if !targetEnvironment(simulator)
        v.session.pause()
        #endif
    }

    private func startAR(_ v: ARView) {
        #if !targetEnvironment(simulator)
        let c = ARWorldTrackingConfiguration()
        c.worldAlignment = .gravityAndHeading
        c.planeDetection = [.horizontal]; c.environmentTexturing = .automatic
        // Прохожие закрывают собой ноты, которые висят за ними.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) { c.frameSemantics.insert(.personSegmentationWithDepth) }
        // На iPhone с LiDAR ноты прячутся ещё и за деревьями и столбами.
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { c.sceneReconstruction = .mesh; v.environment.sceneUnderstanding.options.insert(.occlusion) }
        v.renderOptions.insert(.disableMotionBlur)
        v.session.run(c, options: [.resetTracking, .removeExistingAnchors])
        #endif
    }

    private func frame(_ dt: Double) {
        guard let v = view, model.phase == .running else { return }
        time += dt
        var cam = SIMD3<Float>(0, 1.6, 0)
        model.step()
        if let d = model.demo {
            let h = d.heading - d.twist
            cam = SIMD3(Float(d.ar.x), 1.62 + Float(abs(sin(d.bob * 2.9))) * 0.045, Float(-d.ar.y))
            camera.position = cam; camera.orientation = simd_quatf(angle: Float(h - .pi / 2), axis: [0, 1, 0]) * simd_quatf(angle: 0.06, axis: [1, 0, 0])
            model.arMoved(to: d.ar, heading: h, tracking: true, dt: dt)
            scenery?.update(dt)
        } else {
            #if !targetEnvironment(simulator)
            guard let f = v.session.currentFrame else { return }
            let m = f.camera.transform, z = m.columns.2; cam = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
            var ok = false; if case .normal = f.camera.trackingState { ok = true }
            let p = P2(Double(cam.x), Double(-cam.z))
            model.arMoved(to: p, heading: atan2(Double(z.z), Double(-z.x)), tracking: ok, dt: dt)
            if time - lastRay > 0.4 {
                lastRay = time
                let y = v.raycast(from: CGPoint(x: v.bounds.midX, y: v.bounds.height * 0.88), allowing: .estimatedPlane, alignment: .horizontal).first?.worldTransform.columns.3.y
                let want = y.flatMap { cam.y - $0 > 0.7 && cam.y - $0 < 2.1 ? $0 : nil } ?? cam.y - 1.35
                ground += (want - ground) * (abs(want - ground) > 1 ? 1 : 0.2)
            }
            #endif
        }
        place(cam)
        flying = flying.filter { f in
            let t = time - f.t; if t > 0.55 { f.e.removeFromParent(); return false }
            let k = Float(t / 0.55), to = cam + [0, 0.5, 0]
            f.e.position = f.from + (to - f.from) * k * k; f.e.orientation = simd_quatf(angle: k * 9, axis: [0, 1, 0]); f.e.scale = .one * (1.25 - k)
            return true
        }
    }

    /// Ставит ближайшие ноты в мир AR по текущему совмещению с картой.
    private func place(_ cam: SIMD3<Float>) {
        guard model.aligner.ready, let run = model.run else { return }
        let near = run.near(model.here, radius: 85).sorted { simd_distance_squared($0.position, model.here) < simd_distance_squared($1.position, model.here) }.prefix(26)
        let ids = Set(near.map(\.id))
        for (id, e) in shown where !ids.contains(id) { e.removeFromParent(); shown[id] = nil }
        for p in near {
            let e = shown[p.id] ?? { let n = Props.pickup(p.kind); root.addChild(n); shown[p.id] = n; return n }()
            let a = model.aligner.toAR(p.position), pos = SIMD3<Float>(Float(a.x), ground, Float(-a.y)), d = simd_distance(SIMD2(pos.x, pos.z), SIMD2(cam.x, cam.z))
            e.position = pos
            let phase = Float(time) + Float(p.id), body = e.children[0]
            // Выше голов: толпа их не перекрывает, и целиться в людей не нужно.
            body.position.y = 2.35 + sin(phase * 1.8) * 0.06
            body.orientation = simd_quatf(angle: p.kind == .note ? atan2(cam.x - pos.x, cam.z - pos.z) + sin(phase * 1.1) * 0.6 : phase * 1.6, axis: [0, 1, 0])
            body.scale = .one * (1 + max(0, d - 20) * 0.022)
            e.components.set(OpacityComponent(opacity: min(1, max(0, (85 - d) / 25))))
        }
    }
    private func collect(_ p: Pickup) {
        guard let e = shown.removeValue(forKey: p.id) else { return }
        Array(e.children).dropFirst().forEach { $0.removeFromParent() }
        let from = e.position + [0, 2.35, 0]; e.position = from; e.children[0].position = .zero; flying.append((e, time, from))
    }
}

/// Предметы. Металл отражает настоящее окружение, поэтому нота выглядит стоящей на улице.
@MainActor enum Props {
    private static let notePath: Path = {
        var head = Path(), stem = Path(), p = Path()
        head.addEllipse(in: CGRect(x: -0.2, y: -0.13, width: 0.4, height: 0.27), transform: CGAffineTransform(rotationAngle: 0.38))
        stem.addRoundedRect(in: CGRect(x: 0.125, y: 0.02, width: 0.065, height: 0.74), cornerSize: CGSize(width: 0.02, height: 0.02))
        p.move(to: CGPoint(x: 0.15, y: 0.76))
        p.addCurve(to: CGPoint(x: 0.4, y: 0.28), control1: CGPoint(x: 0.2, y: 0.55), control2: CGPoint(x: 0.5, y: 0.52))
        p.addCurve(to: CGPoint(x: 0.15, y: 0.5), control1: CGPoint(x: 0.4, y: 0.4), control2: CGPoint(x: 0.3, y: 0.48))
        p.closeSubpath(); return head.union(stem).union(p) // без объединения перекрытия становятся дырками
    }()
    private static func extrude(_ p: Path, depth: Float, chamfer: Float) -> MeshResource {
        var o = MeshResource.ShapeExtrusionOptions(); o.extrusionMethod = .linear(depth: depth); o.chamferRadius = chamfer
        return (try? MeshResource(extruding: p, extrusionOptions: o)) ?? .generateSphere(radius: 0.2)
    }
    private static let noteMesh = extrude(notePath, depth: 0.12, chamfer: 0.02)
    /// Редкая нота: крупная звезда, её не спутать с обычными даже издалека.
    private static let starMesh: MeshResource = {
        var p = Path(); for i in 0..<10 { let a = Double(i) * .pi / 5 + .pi / 2, q = i % 2 == 0 ? 0.75 : 0.34, c = CGPoint(x: cos(a) * q, y: sin(a) * q); if i == 0 { p.move(to: c) } else { p.addLine(to: c) } }
        p.closeSubpath(); return extrude(p, depth: 0.22, chamfer: 0.04)
    }()
    private static let ring: MeshResource = { var p = Path(); p.addEllipse(in: CGRect(x: -0.55, y: -0.55, width: 1.1, height: 1.1)); p = p.strokedPath(StrokeStyle(lineWidth: 0.07)); return extrude(p, depth: 0.004, chamfer: 0) }()
    private static let gold: any RealityKit.Material = {
        var m = PhysicallyBasedMaterial(); m.baseColor = .init(tint: UIColor(red: 1, green: 0.74, blue: 0.06, alpha: 1)); m.metallic = 0.65; m.roughness = 0.22
        m.emissiveColor = .init(color: UIColor(red: 1, green: 0.55, blue: 0, alpha: 1)); m.emissiveIntensity = 0.35; return m
    }()
    private static func plain(_ c: UIColor, _ a: Float = 1) -> any RealityKit.Material { var m = UnlitMaterial(color: c); if a < 1 { m.blending = .transparent(opacity: .init(floatLiteral: a)) }; return m }

    static func pickup(_ k: Pickup.Kind) -> Entity {
        var rare = false; if case .rare = k { rare = true }
        let e = Entity(), body = Entity(), tint = rare ? UIColor(red: 0.56, green: 0.2, blue: 0.95, alpha: 1) : k == .note ? UIColor(red: 1, green: 0.78, blue: 0.15, alpha: 1) : UIColor(red: 1, green: 0.3, blue: 0.2, alpha: 1)
        if k == .note { let n = ModelEntity(mesh: noteMesh, materials: [gold]); n.position = [-0.08, -0.3, 0]; body.addChild(n) }
        else if rare {
            var g = PhysicallyBasedMaterial(); g.baseColor = .init(tint: tint); g.metallic = 0.4; g.roughness = 0.12; g.clearcoat = .init(floatLiteral: 1); g.emissiveColor = .init(color: tint); g.emissiveIntensity = 0.9
            let star = ModelEntity(mesh: starMesh, materials: [g]); body.addChild(star)
        }
        else {
            var v = PhysicallyBasedMaterial(); v.baseColor = .init(tint: UIColor(white: 0.03, alpha: 1)); v.roughness = 0.18; v.clearcoat = .init(floatLiteral: 1); v.metallic = 0.2
            let disc = ModelEntity(mesh: .generateCylinder(height: 0.03, radius: 0.55), materials: [v]), label = ModelEntity(mesh: .generateCylinder(height: 0.04, radius: 0.2), materials: [plain(tint)]), hole = ModelEntity(mesh: .generateCylinder(height: 0.045, radius: 0.03), materials: [plain(.white)])
            for x in [disc, label, hole] { x.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0]); body.addChild(x) }
        }
        // Кольцо и нить связывают предмет с дорожкой: сразу видно, где он стоит.
        let r = ModelEntity(mesh: ring, materials: [plain(tint, 0.85)]); r.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0]); r.position.y = 0.03
        let line = ModelEntity(mesh: .generateBox(width: 0.018, height: 1.85, depth: 0.018), materials: [plain(tint, 0.45)]); line.position.y = 0.95
        e.addChild(body); e.addChild(r); e.addChild(line); return e
    }
}
