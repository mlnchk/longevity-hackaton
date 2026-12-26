import Core
import RealityKit
import UIKit

/// Парк для симуляции: дорожки, деревья, дома и вода по данным OpenStreetMap плюс прохожие.
@MainActor final class Scenery {
    let root = Entity()
    private var people: [(e: Entity, bot: PathBot, v: Double, side: Double)] = []

    init(_ net: PathNetwork, truth: (angle: Double, shift: P2)) {
        // Мир построен в координатах карты и повёрнут так, как его видит AR с ошибкой компаса.
        let s = truth.shift, a = truth.angle
        root.orientation = simd_quatf(angle: Float(-a), axis: [0, 1, 0])
        root.position = root.orientation.act(SIMD3(Float(-s.x), 0, Float(s.y)))
        add(.generatePlane(width: 2400, depth: 2400), UIColor(red: 0.36, green: 0.5, blue: 0.27, alpha: 1), y: -0.3)
        ribbons(net.ways.filter { $0.kind == .path || $0.kind == .steps }.map(\.points), width: 3.2, UIColor(red: 0.72, green: 0.68, blue: 0.62, alpha: 1), y: 0.0)
        ribbons((net.ways + net.majors).filter { [.street, .crossing, .road, .tertiary, .major].contains($0.kind) }.map(\.points), width: 5.5, UIColor(white: 0.36, alpha: 1), y: -0.012)
        for w in net.water { if let m = polygon(w, height: 0) { add(m, UIColor(red: 0.35, green: 0.52, blue: 0.62, alpha: 1), y: -0.15, rough: 0.05) } }
        var r = SeededRandom(3)
        for b in net.buildings { let h = 7 + r.unit() * 9; if let m = polygon(b, height: Float(h)) { let t = 0.55 + r.unit() * 0.2; add(m, UIColor(red: t + 0.08, green: t, blue: t - 0.06, alpha: 1), y: 0) } }

        let bark = mat(UIColor(red: 0.33, green: 0.25, blue: 0.2, alpha: 1)), leaf = [0.0, 1, 2].map { mat(UIColor(red: 0.26 + $0 * 0.05, green: 0.42 + $0 * 0.05, blue: 0.2, alpha: 1)) }
        let trunk = MeshResource.generateCylinder(height: 1, radius: 0.18), ball = MeshResource.generateSphere(radius: 1)
        // На карте отмечены не все деревья, поэтому досаживаем вдоль дорожек, но не на них.
        var spots = net.trees
        for w in net.playable { var k = 0; for p in w.points where w.length > 30 { k += 1; guard k % 2 == 0 else { continue }; let q = p + P2((r.unit() - 0.5) * 22, (r.unit() - 0.5) * 22); if net.snap(q, within: 4) == nil { spots.append(q) } } }
        for p in spots where simd_length(p - s) < 420 {
            let t = Entity(), h = Float(4 + r.unit() * 5), tr = ModelEntity(mesh: trunk, materials: [bark]); tr.scale = [1, h, 1]; tr.position.y = h / 2; t.addChild(tr)
            for k in 0..<3 { let c = ModelEntity(mesh: ball, materials: [leaf[k]]); c.scale = SIMD3(1, 0.85, 1) * (h * 0.34); c.position = [Float(r.unit() - 0.5) * h * 0.35, h * (0.85 + Float(k) * 0.13), Float(r.unit() - 0.5) * h * 0.35]; t.addChild(c) }
            t.position = [Float(p.x), 0, Float(-p.y)]; root.addChild(t)
        }
        let coats = [UIColor.systemRed, .systemBlue, .systemTeal, .white, .darkGray, .systemPurple, .systemOrange]
        for i in 0..<46 {
            guard let bot = PathBot(network: net, near: s + P2((r.unit() - 0.5) * 300, (r.unit() - 0.5) * 300)) else { continue }
            let e = Entity(), skin = mat(UIColor(red: 0.8, green: 0.62, blue: 0.5, alpha: 1)), coat = mat(coats[i % coats.count].withAlphaComponent(1)), dark = mat(UIColor(white: 0.16, alpha: 1))
            let body = ModelEntity(mesh: .generateBox(size: [0.44, 0.66, 0.26], cornerRadius: 0.12), materials: [coat]); body.position.y = 1.16
            let head = ModelEntity(mesh: .generateSphere(radius: 0.125), materials: [skin]); head.position.y = 1.64; e.addChild(body); e.addChild(head)
            for x in [Float(-0.1), 0.1] { let l = ModelEntity(mesh: .generateBox(size: [0.15, 0.86, 0.17], cornerRadius: 0.06), materials: [dark]); l.position = [x, 0.43, 0]; e.addChild(l) }
            root.addChild(e); people.append((e, bot, 1 + r.unit() * 0.6, (r.unit() - 0.5) * 1.8))
        }
    }
    func update(_ dt: Double) {
        for i in people.indices {
            people[i].bot.advance(people[i].v * dt); let p = people[i], b = p.bot, c = b.course
            p.e.position = [Float(b.position.x - sin(c) * p.side), 0, Float(-(b.position.y + cos(c) * p.side))]; p.e.orientation = simd_quatf(angle: Float(c) + .pi / 2, axis: [0, 1, 0])
            let swing = Float(sin(simd_length(b.position) * 0 + CACurrentMediaTime() * p.v * 5)) * 0.35
            p.e.children[2].orientation = simd_quatf(angle: swing, axis: [1, 0, 0]); p.e.children[3].orientation = simd_quatf(angle: -swing, axis: [1, 0, 0])
        }
    }
    func light(_ v: ARView) {
        let w = 256, h = 128, cs = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let g = CGGradient(colorsSpace: cs, colors: [UIColor(red: 0.3, green: 0.36, blue: 0.27, alpha: 1), UIColor(red: 0.8, green: 0.84, blue: 0.85, alpha: 1), UIColor(red: 0.95, green: 0.93, blue: 0.88, alpha: 1), UIColor(red: 0.6, green: 0.76, blue: 0.9, alpha: 1), UIColor(red: 0.32, green: 0.55, blue: 0.83, alpha: 1)].map(\.cgColor) as CFArray, locations: [0, 0.49, 0.52, 0.68, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h), options: [])
            if let img = ctx.makeImage(), let env = try? EnvironmentResource(equirectangular: img) { v.environment.lighting.resource = env; v.environment.background = .skybox(env) }
        }
        let sun = DirectionalLight(); sun.light.intensity = 3200; sun.light.color = UIColor(red: 1, green: 0.95, blue: 0.86, alpha: 1); sun.shadow = .init(maximumDistance: 45, depthBias: 2)
        sun.look(at: .zero, from: [14, 22, 9], relativeTo: nil); let a = AnchorEntity(world: .zero); a.addChild(sun); v.scene.addAnchor(a)
    }

    private func mat(_ c: UIColor, rough: Float = 0.9) -> any RealityKit.Material { SimpleMaterial(color: c, roughness: .float(rough), isMetallic: false) }
    private func add(_ m: MeshResource, _ c: UIColor, y: Float, rough: Float = 0.9) { let e = ModelEntity(mesh: m, materials: [mat(c, rough: rough)]); e.position.y = y; root.addChild(e) }

    private func ribbons(_ lines: [[P2]], width: Double, _ c: UIColor, y: Float) {
        var pos: [SIMD3<Float>] = [], idx: [UInt32] = []
        for l in lines {
            for (a, b) in zip(l, l.dropFirst()) where simd_distance(a, b) > 0.05 {
                let d = simd_normalize(b - a), n = P2(-d.y, d.x) * width / 2, e = d * 0.4, i = UInt32(pos.count)
                for q in [a - e + n, a - e - n, b + e - n, b + e + n] { pos.append([Float(q.x), 0, Float(-q.y)]) }
                idx += [i, i + 1, i + 2, i, i + 2, i + 3]
            }
            // Скруглённые стыки сегментов
            for p in l { let i = UInt32(pos.count); pos.append([Float(p.x), 0, Float(-p.y)]); for k in 0..<10 { let t = Double(k) / 10 * 2 * .pi; pos.append([Float(p.x + cos(t) * width / 2), 0, Float(-p.y - sin(t) * width / 2)]) }; for k in 0..<10 { idx += [i, i + 1 + UInt32(k), i + 1 + UInt32((k + 1) % 10)] } }
        }
        var m = MeshDescriptor(); m.positions = .init(pos); m.normals = .init([SIMD3<Float>](repeating: [0, 1, 0], count: pos.count)); m.primitives = .triangles(idx)
        if let r = try? MeshResource.generate(from: [m]) { add(r, c, y: y) }
    }
    private func polygon(_ p: [P2], height: Float) -> MeshResource? {
        var pts = p.map { SIMD3<Float>(Float($0.x), height, Float(-$0.y)) }; if pts.first == pts.last { pts.removeLast() }
        guard pts.count > 2 else { return nil }
        // Крыша: многоугольник рисуем с двух сторон, чтобы не зависеть от направления обхода.
        let n = UInt32(pts.count); var pos = pts, idx: [UInt32] = [], tri = ears(p.dropLast(p.first == p.last ? 1 : 0).map { $0 })
        if tri.isEmpty { tri = (1..<n - 1).flatMap { [0, $0, $0 + 1] } }
        for k in stride(from: 0, to: tri.count, by: 3) { idx += [tri[k], tri[k + 1], tri[k + 2], tri[k], tri[k + 2], tri[k + 1]] }
        if height > 0 { for i in 0..<Int(n) { let a = pts[i], b = pts[(i + 1) % Int(n)], j = UInt32(pos.count); pos += [a, b, [b.x, 0, b.z], [a.x, 0, a.z]]; idx += [j, j + 1, j + 2, j, j + 2, j + 3, j, j + 2, j + 1, j, j + 3, j + 2] } }
        var m = MeshDescriptor(); m.positions = .init(pos); m.primitives = .triangles(idx); return try? MeshResource.generate(from: [m])
    }
    /// Триангуляция отрезанием ушей.
    private func ears(_ p: [P2]) -> [UInt32] {
        var ids = Array(p.indices), out: [UInt32] = []
        func cr(_ a: P2, _ b: P2, _ c: P2) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        let area = p.indices.reduce(0.0) { let a = p[$1], b = p[($1 + 1) % p.count]; return $0 + a.x * b.y - b.x * a.y }; if area < 0 { ids.reverse() }
        var spin = 0
        while ids.count > 2, spin < ids.count {
            let a = ids[0], b = ids[1], c = ids[2]
            if cr(p[a], p[b], p[c]) > 0, !ids.dropFirst(3).contains(where: { cr(p[a], p[b], p[$0]) >= 0 && cr(p[b], p[c], p[$0]) >= 0 && cr(p[c], p[a], p[$0]) >= 0 }) { out += [UInt32(a), UInt32(b), UInt32(c)]; ids.remove(at: 1); spin = 0 }
            else { ids.append(ids.removeFirst()); spin += 1 }
        }
        return out
    }
}
