import Core
import ImageIO
import Metal
import RealityKit
import UIKit

/// Мемы-голограммы у дороги. Закрытая - столбик-проектор с дрожащим шумом и «?», наведённая камера её открывает.
@MainActor final class Holograms: Entity {
    /// Что стоит в мире: место на земле, номер картинки, открыта ли.
    struct Item { let id: Int, meme: Int, at: SIMD3<Float>, open: Bool }
    /// Видна с этого расстояния; уже видимая гаснет чуть дальше. Картинка грузится заранее.
    static let sight: Float = 45, lose: Float = 50, load: Float = 80
    /// Каждая стоит времени кадра.
    private static let most = 2
    private var shown: [Int: Projector] = [:], fading: [(e: Projector, t: Double)] = [], aim = Aim()
    /// Скорость камеры по земле, сглаженная за шаг: по ней видно, куда бегут.
    private var last: SIMD2<Float>?, speed = SIMD2<Float>.zero
    private let ring = AimRing()

    required init() { super.init(); addChild(ring) }
    /// Готовит шейдер заранее, чтобы первая голограмма не задержала кадр.
    static func warm() {
        Task.detached(priority: .utility) { _ = HologramShader.shared; await Projector.warm() }
    }

    /// `look` - куда смотрит камера. `opened` получает номер голограммы в миг, когда бегун её открыл. Исчезли из списка - гаснут.
    func update(_ items: [Item], camera: SIMD3<Float>, look: SIMD3<Float>, time: Double, dt: Double, opened: (Int) -> Void) {
        let me = SIMD2(camera.x, camera.z)
        // Рывок дальше шага за кадр - это новое начало мира AR, а не бег.
        if let last, dt > 0, simd_distance(last, me) < 1 { speed += ((me - last) / Float(dt) - speed) * Float(min(1, dt / 0.7)) } else { speed = .zero }
        last = me
        func far(_ i: Item) -> Float { simd_distance(SIMD2(i.at.x, i.at.z), SIMD2(camera.x, camera.z)) }
        func aside(_ i: Item) -> Double? {
            let to = SIMD2(i.at.x, i.at.z) - me; guard simd_length(speed) > 0.8, simd_length(to) > 0.1 else { return nil }
            return Double(acos(min(1, max(-1, simd_dot(simd_normalize(to), simd_normalize(speed))))))
        }
        // Та, что осталась за спиной, места не занимает.
        func rank(_ i: Item) -> Float { let to = i.at - camera, d = far(i); return d + (d > 6 && to.x * look.x + to.z * look.z < 0 ? Self.lose : 0) }
        let near = items.sorted { rank($0) < rank($1) }
        HologramPictures.shared.want(near.filter { far($0) < Self.load }.prefix(Self.most + 1).map(\.meme))
        let now = near.filter { far($0) < (shown[$0.id] == nil ? Self.sight : Self.lose) }.prefix(Self.most), ids = Set(now.map(\.id))
        for (id, e) in shown where !ids.contains(id) { fading.append((e, time)); shown[id] = nil }
        var seen: [Aim.Seen] = []
        for i in now {
            let e = shown[i.id] ?? { let n = Projector(meme: i.meme, seed: Float(abs(i.id % 89)), open: i.open, time: time); addChild(n); shown[i.id] = n; return n }()
            if i.open { e.open(time) }
            e.place(i.at, camera, far(i))
            if !e.isOpen { seen.append(.init(id: i.id, angle: e.angle(from: camera, look), distance: Double(far(i)), aside: aside(i))) }
        }
        if let id = aim.look(at: seen, dt: dt), let e = shown[id] {
            e.open(time); opened(id)
        }
        fading = fading.filter { f in let k = Float((time - f.t) / 0.4); if k >= 1 { f.e.retire(); return false }; f.e.fade(1 - k); return true }
        guard !shown.isEmpty, let s = HologramShader.shared, let b = s.queue.makeCommandBuffer() else { return }
        for e in shown.values { e.draw(b, s, time) }
        if let e = aim.target.flatMap({ shown[$0] }) { ring.show(aim.progress, around: e, camera, b, s) } else { ring.isEnabled = false }
        b.commit()
    }
}

/// Столбик у дороги и то, что он показывает. Весь повёрнут к бегуну.
@MainActor private final class Projector: Entity {
    private static let post: Float = 0.42
    /// Ширина и высота шума, м.
    private static let noise = SIMD2<Float>(1.05, 1.45)
    /// Фигуры в рост выше остальных.
    private static func height(_ meme: Int) -> Float { [0, 1, 5].contains(meme) ? 2 : 1.6 }

    private let meme: Int, seed: Float, born: Double, closed: Screen?, noise = ModelEntity(), sheet = ModelEntity()
    private var screen: Screen?, picture: HologramPictures.Picture?, distance: Float = 0, asked: Double?, began: Double?, instant: Bool, skip = false
    private(set) var isOpen: Bool

    init(meme m: Int, seed s: Float, open: Bool, time: Double) {
        meme = m; seed = s; born = time; isOpen = open; instant = open
        closed = open ? nil : Self.spare.popLast() ?? Screen(192, 264)
        super.init()
        for (mesh, y, paint) in Self.body { let e = ModelEntity(mesh: mesh, materials: [paint]); e.position.y = y; addChild(e) }
        let light = Self.flat(Self.glow); light.scale = [1.5, 1.5, 1]; light.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0]); light.position.y = 0.015; addChild(light)
        let beam = Self.flat(Self.beam); beam.scale = [0.62, 0.5, 1]; beam.position = [0, Self.post + 0.2, -0.04]; addChild(beam)
        noise.position = [0, Self.post + 0.06 + Self.noise.y / 2, 0]; noise.scale = [Self.noise.x, Self.noise.y, 1]; addChild(noise); addChild(sheet)
        if let closed { noise.model = ModelComponent(mesh: Self.square, materials: [closed.material]) }
        components.set(OpacityComponent(opacity: 0))
    }
    @available(*, unavailable) required init() { fatalError() }
    static func warm() {
        guard spare.isEmpty, let s = HologramShader.shared, let b = s.queue.makeCommandBuffer() else { return }
        var u = HologramFrame(time: 0, seed: 0, since: 0, calm: 0, open: 0)
        spare = (0..<2).compactMap { _ in Projector(meme: 0, seed: 0, open: false, time: 0).closed }; for c in spare { c.draw(b, s, &u, s.sign) }; b.commit()
    }
    /// Готовые экраны для шума: новая голограмма берёт их отсюда и возвращает, когда исчезла.
    private static var spare: [Screen] = []
    func retire() { if let closed { noise.model = nil; Self.spare.append(closed) }; removeFromParent() }

    func open(_ time: Double) { guard asked == nil else { return }; isOpen = true; asked = time }
    func fade(_ k: Float) { components.set(OpacityComponent(opacity: k)) }

    /// Вдали предмет чуть больше настоящего, с 12 м - какой есть.
    func place(_ at: SIMD3<Float>, _ camera: SIMD3<Float>, _ d: Float) {
        distance = d; position = at; scale = .one * (1 + max(0, d - 12) * 0.024)
        if d > 0.5 { orientation = simd_quatf(angle: atan2(camera.x - at.x, camera.z - at.z), axis: [0, 1, 0]) }
    }
    /// Середина шума в мире и половина его высоты.
    var middle: (at: SIMD3<Float>, half: Float) { (position + [0, (Self.post + 0.06 + Self.noise.y / 2) * scale.x, 0], Self.noise.y / 2 * scale.x) }
    /// Угол между взглядом и ближайшей к нему точкой голограммы. Она высокая: вблизи хватает любой её части.
    func angle(from camera: SIMD3<Float>, _ look: SIMD3<Float>) -> Double {
        let m = middle, flat = max(simd_length(SIMD2(look.x, look.z)), 0.05), y = min(m.at.y + m.half, max(m.at.y - m.half, camera.y + look.y / flat * distance))
        let to = simd_normalize(SIMD3(m.at.x, y, m.at.z) - camera); return Double(acos(min(1, max(-1, simd_dot(to, simd_normalize(look))))))
    }

    func draw(_ b: MTLCommandBuffer, _ s: HologramShader, _ time: Double) {
        fade(Float(min(1, (time - born) / 0.4)))
        if asked != nil, began == nil, let p = HologramPictures.shared[meme], let c = Screen(p.width, p.height) {
            let h = Self.height(meme); screen = c; picture = p; began = time
            sheet.model = ModelComponent(mesh: Self.square, materials: [c.material]); sheet.scale = [h * Float(p.width) / Float(p.height), h, 1]; sheet.position = [0, Self.post + 0.06 + h / 2, 0.02]
        }
        let calm = UIAccessibility.isReduceMotionEnabled, t = Float(time.truncatingRemainder(dividingBy: 1800)), since = instant ? 9 : Float(began.map { time - $0 } ?? 0)
        // Вдали движение меньше точки экрана: хватает половины кадров. Развёртку показываем всю.
        skip.toggle(); if skip, distance > 14, time - born > 0.1, began == nil || since > 1 { return }
        var u = HologramFrame(time: calm ? 3 : t, seed: seed, since: since, calm: calm ? 1 : 0, open: began == nil ? 0 : 1)
        if let screen, let picture {
            u.kind = 1; u.grid = UInt32(picture.grid); u.frame = calm ? 0 : Float((time / 0.16).truncatingRemainder(dividingBy: Double(picture.grid * picture.grid)))
            screen.draw(b, s, &u, picture.texture)
        }
        // Шум уходит, пока по нему идёт развёртка.
        if since < 0.7 { u.kind = 0; closed?.draw(b, s, &u, s.sign) } else if noise.isEnabled { noise.isEnabled = false }
    }

    private static let square = MeshResource.generatePlane(width: 1, height: 1)
    private static func flat(_ m: any RealityKit.Material) -> ModelEntity { ModelEntity(mesh: square, materials: [m]) }
    private static func paint(_ t: TextureResource?) -> any RealityKit.Material { t.map { Screen.paint($0) } ?? UnlitMaterial(color: .clear) }
    private static let cyan = SIMD3<Float>(0.25, 0.92, 1)
    /// Свет на земле и луч от столбика к картинке.
    private static let glow = paint(RingShader.picture(64, 64) { x, y in let r = simd_length(SIMD2(x, y) * 2 - 1), k = max(0, 1 - r); return SIMD4(cyan, k * k * 0.75) })
    private static let beam = paint(RingShader.picture(64, 64) { x, y in
        let up = 1 - y, w = 0.14 + 0.84 * up, k = max(0, 1 - pow(abs(x * 2 - 1) / w, 3)); return SIMD4(cyan, k * (1 - up) * 0.8)
    })
    /// Столбик всегда стоит к бегуну одной стороной, поэтому тень на нём нарисована.
    private static let body: [(MeshResource, Float, any RealityKit.Material)] = {
        let dark = UnlitMaterial(color: hex(0x0A1822)), side = UnlitMaterial(color: hex(0x24475A)), lamp = UnlitMaterial(color: hex(0x5CEBFF))
        return [(.generateCylinder(height: 0.06, radius: 0.2), 0.03, dark), (.generateCylinder(height: 0.3, radius: 0.105), 0.2, side), (.generateCylinder(height: 0.045, radius: 0.12), 0.3, lamp), (.generateCylinder(height: 0.075, radius: 0.15), 0.375, dark), (.generateCylinder(height: 0.02, radius: 0.125), 0.42, lamp)]
    }()
}

/// Тонкое кольцо вокруг закрытой голограммы: заполняется, пока на неё смотрят.
@MainActor private final class AimRing: Entity {
    private lazy var screen = Screen(320, 320)
    private let face = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [])
    required init() { super.init(); addChild(face); isEnabled = false }
    func show(_ progress: Double, around e: Projector, _ camera: SIMD3<Float>, _ b: MTLCommandBuffer, _ s: HologramShader) {
        let m = e.middle, to = camera - m.at, d = simd_length(to); isEnabled = progress > 0 && d > 0.5; guard isEnabled, let screen else { return }
        if face.model?.materials.isEmpty == true { face.model?.materials = [screen.material] }
        // Издали кольцо не мельче 60 точек экрана, вблизи обходит голограмму снаружи.
        look(at: m.at + to, from: m.at + to / d * min(0.5, d * 0.2), relativeTo: nil, forward: .positiveZ); scale = .one * (2.1 * max(m.half * 1.22, d * 0.075))
        var u = HologramFrame(time: 0, seed: 0, since: 0, calm: 0, open: 0); u.kind = 2; u.progress = Float(progress); screen.draw(b, s, &u, s.sign)
        components.set(OpacityComponent(opacity: Float(min(1, progress * 6))))
    }
}

/// Картинка, которую каждый кадр рисует видеочип.
@MainActor private final class Screen {
    let material: any RealityKit.Material
    private let low: LowLevelTexture, width: Int, height: Int
    init?(_ w: Int, _ h: Int) {
        guard HologramShader.shared != nil else { return nil }
        var d = LowLevelTexture.Descriptor(); d.textureType = .type2D; d.pixelFormat = .rgba8Unorm_srgb; d.width = w; d.height = h; d.mipmapLevelCount = 1 + Int(log2(Double(max(w, h)))); d.textureUsage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let l = try? LowLevelTexture(descriptor: d), let t = try? TextureResource(from: l) else { return nil }
        low = l; width = w; height = h; material = Self.paint(t)
    }
    /// Без света сцены, чтобы днём картинка не темнела. Глубину читает, поэтому ближняя арка её закрывает.
    static func paint(_ t: TextureResource) -> any RealityKit.Material {
        let s = MTLSamplerDescriptor(); s.sAddressMode = .clampToEdge; s.tAddressMode = .clampToEdge; s.minFilter = .linear; s.magFilter = .linear; s.mipFilter = .linear
        var m = UnlitMaterial(applyPostProcessToneMap: false); m.color = .init(tint: .white, texture: .init(t, sampler: .init(s))); m.blending = .transparent(opacity: .init(floatLiteral: 1)); m.writesDepth = false; m.faceCulling = .none; return m
    }
    func draw(_ b: MTLCommandBuffer, _ s: HologramShader, _ u: inout HologramFrame, _ picture: MTLTexture) {
        let out = low.replace(using: b); guard let e = b.makeComputeCommandEncoder() else { return }
        e.setComputePipelineState(s.pipeline); e.setTexture(out, index: 0); e.setTexture(picture, index: 1); e.setBytes(&u, length: MemoryLayout<HologramFrame>.stride, index: 0)
        e.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)); e.endEncoding()
        guard let c = b.makeBlitCommandEncoder() else { return }; c.generateMipmaps(for: out); c.endEncoding()
    }
}

/// Картинки мемов. Распаковываются в стороне от главного потока, в памяти только ближние.
@MainActor final class HologramPictures {
    /// `grid` - сколько кадров по стороне атласа, 1 у неподвижной. Размер - одного кадра.
    struct Picture: @unchecked Sendable { let texture: MTLTexture, width: Int, height: Int, grid: Int }
    static let shared = HologramPictures()
    private var ready: [Int: Picture] = [:], loading = Set<Int>(), failed = Set<Int>()
    subscript(_ meme: Int) -> Picture? { ready[meme] }

    func want(_ memes: [Int]) {
        ready = ready.filter { memes.contains($0.key) }
        for m in memes where ready[m] == nil && !loading.contains(m) && !failed.contains(m) {
            loading.insert(m)
            // У четвёртой картинки есть движение: 25 кадров одним листом.
            let moving = m == 3 && !UIAccessibility.isReduceMotionEnabled, name = String(format: "hologram-%02d", m + 1) + (moving ? "-motion" : "")
            Task.detached(priority: .utility) {
                let p = Self.read(name, grid: moving ? 5 : 1)
                await MainActor.run { let s = Self.shared; s.loading.remove(m); if let p { s.ready[m] = p } else { s.failed.insert(m) } }
            }
        }
    }
    private nonisolated static func read(_ name: String, grid: Int) -> Picture? {
        guard let s = HologramShader.shared, let url = Bundle.main.url(forResource: name, withExtension: "heic"), let f = CGImageSourceCreateWithURL(url as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(f, 0, nil) else { return nil }
        return s.texture(i).map { Picture(texture: $0, width: i.width / grid, height: i.height / grid, grid: grid) }
    }
}

/// Данные кадра, повторяют `Frame` в шейдере.
struct HologramFrame { var time: Float, seed: Float, since: Float, calm: Float, open: Float, progress: Float = 0, frame: Float = 0, kind: UInt32 = 0, grid: UInt32 = 1 }

/// Как и у арок, шейдер собирается на телефоне из строки.
struct HologramShader: @unchecked Sendable {
    let queue: MTLCommandQueue, pipeline: MTLComputePipelineState, sign: MTLTexture
    static let shared: HologramShader? = {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        do {
            let p = try d.makeComputePipelineState(function: d.makeLibrary(source: source, options: nil).makeFunction(name: "hologram")!)
            guard let i = question(), let t = texture(i, d) else { return nil }
            return HologramShader(queue: q, pipeline: p, sign: t)
        } catch { print("Hologram shader failed:", error); return nil }
    }()
    func texture(_ i: CGImage) -> MTLTexture? { Self.texture(i, queue.device) }
    private static func texture(_ i: CGImage, _ dev: MTLDevice) -> MTLTexture? {
        let w = i.width, h = i.height, d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false); d.usage = .shaderRead
        guard let t = dev.makeTexture(descriptor: d), let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h)); guard let px = c.data else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4); return t
    }
    /// Знак вопроса для закрытой голограммы: сам знак в красном канале, он же толще - в альфе.
    private static func question() -> CGImage? {
        let s = CGSize(width: 192, height: 264), f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        let base = UIFont.systemFont(ofSize: 190, weight: .black), font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 190) } ?? base
        return UIGraphicsImageRenderer(size: s, format: f).image { _ in
            for (width, color) in [(-16.0, UIColor.black), (0, .white)] {
                let t = NSAttributedString(string: "?", attributes: [.font: font, .foregroundColor: color, .strokeColor: color, .strokeWidth: width]), b = t.size()
                t.draw(at: CGPoint(x: (s.width - b.width) / 2, y: (s.height - b.height) / 2))
            }
        }.cgImage
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Frame { float time, seed, since, calm, open, progress, frame; uint kind, grid; };
    constexpr sampler smooth_(filter::linear, address::clamp_to_edge);
    static float hash(float2 p) { p = fract(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
    static float wave(float x) { float i = floor(x), f = fract(x); return mix(hash(float2(i, 7)), hash(float2(i + 1, 7)), f * f * (3 - 2 * f)); }
    static float3 linear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
    constant float3 cyan = float3(0.25, 0.92, 1.0);

    // Кадр картинки. У движущейся соседние кадры перетекают друг в друга: так не видно ни шага, ни стыка.
    static float4 cell(texture2d<float> t, float2 uv, float i, float n) {
        float2 size = float2(t.get_width(), t.get_height()) / n, k = float2(fmod(i, n), floor(i / n));
        return t.sample(smooth_, (k * size + clamp(uv * size, 0.5, size - 0.5)) / (size * n));
    }
    static float4 picture(texture2d<float> t, float2 uv, constant Frame& u) {
        if (u.grid < 2) return t.sample(smooth_, uv);
        float n = u.grid, all = n * n, i = floor(u.frame);
        return mix(cell(t, uv, i, n), cell(t, uv, fmod(i + 1, all), n), smoothstep(0.4, 1.0, fract(u.frame)));
    }

    // Закрытая: шум строками и «?». Какая картинка внутри, по нему не узнать.
    static float4 closed(float2 uv, float2 size, texture2d<float> sign, constant Frame& u) {
        float up = 1 - uv.y, tick = floor(u.time * 14), row = floor(uv.y * 44);
        float shake = (hash(float2(row, tick + u.seed)) - 0.5) * 0.05 * step(0.72, hash(float2(row * 3.1, tick * 1.7 + u.seed)));
        // Луч снизу узкий, кверху расходится.
        float x = (uv.x + shake) * 2 - 1, w = mix(0.42, 0.94, smoothstep(0.0, 0.45, up)), edge = smoothstep(w, w - 0.16, abs(x)) * smoothstep(1.0, 0.9, up) * smoothstep(0.0, 0.03, up);
        float grain = hash(float2(floor(uv.x * 30 + shake * 30), row) + tick * 13.7 + u.seed), dash = hash(float2(floor(uv.x * 7 + hash(float2(row, tick)) * 9), row + tick * 3.3));
        float light = 0.24 + 0.34 * grain * grain + 0.42 * step(0.8, dash), band = exp(-pow((fract(up - u.time * 0.45) - 0.5) / 0.08, 2.0));
        light += 0.22 * band; light *= 0.86 + 0.14 * cos(uv.y * size.y * 1.05);
        float3 c = mix(float3(0.01, 0.13, 0.24), cyan, saturate(light)); float a = edge * (0.62 + 0.3 * saturate(light));
        float4 q = sign.sample(smooth_, float2(uv.x + shake * 1.4, uv.y));
        c = mix(mix(c, float3(0.0, 0.07, 0.15), q.a * 0.9), float3(0.93, 1, 1), q.r); a = max(a, q.a);
        // Открывается: шум редеет.
        return float4(c, a * (1 - u.open * smoothstep(0.05, 0.4, u.since)));
    }
    static float4 opened(float2 uv, float2 size, texture2d<float> t, constant Frame& u) {
        float up = 1 - uv.y, show = 1, line = 0;
        if (u.calm > 0) show = smoothstep(0.0, 0.45, u.since);
        else {
            // Сначала внизу раскрывается линия, потом она едет вверх и оставляет под собой картинку.
            float wide = smoothstep(0.0, 0.14, u.since), k = saturate((u.since - 0.12) / 0.42), at = k * k * (3 - 2 * k) * 1.04;
            show = smoothstep(at + 0.004, at - 0.012, up);
            line = exp(-pow((up - max(at, 0.008)) / 0.007, 2.0)) * step(abs(uv.x * 2 - 1), wide) * (1 - smoothstep(0.5, 0.6, u.since));
        }
        // Изредка полоска картинки на миг съезжает вбок.
        float tick = floor(u.time * 9), slip = step(0.93, hash(float2(tick, u.seed + 3))) * (1 - u.calm), y0 = hash(float2(tick, u.seed));
        float shift = slip * 0.012 * smoothstep(0.05, 0.0, abs(uv.y - y0));
        float4 p = picture(t, float2(uv.x + shift, uv.y), u);
        float3 c = p.a > 0.01 ? p.rgb / p.a : cyan;
        float fresh = u.calm > 0 ? 0 : 1 - smoothstep(0.35, 0.95, u.since), band = exp(-pow((fract(up - u.time * 0.22 + u.seed * 0.37) - 0.5) / 0.045, 2.0)), flicker = wave(u.time * 7 + u.seed * 5);
        if (u.calm < 1) c = c * (0.95 + 0.05 * cos((up - u.time * 0.05) * 120 * M_PI_F)) + cyan * (0.13 * band + 0.22 * fresh);
        float a = p.a * show * mix(0.93 + 0.06 * flicker, 0.98, u.calm);
        return float4(mix(saturate(c), float3(0.85, 1, 1), line), max(a, line * 0.95));
    }
    static float4 aimed(float2 uv, constant Frame& u) {
        float2 p = uv * 2 - 1; float r = length(p), turn = fract(atan2(p.x, -p.y) / (2 * M_PI_F) + 1);
        // Пустая дорожка тонкая и тёмная, набранное поверх неё светлое и толще.
        float full = smoothstep(u.progress + 0.004, u.progress - 0.004, turn) * step(0.001, u.progress), off = abs(r - 0.92), wide = mix(0.016, 0.034, full);
        float body = smoothstep(wide, wide - 0.012, off), back = smoothstep(wide + 0.03, wide, off);
        return float4(mix(float3(0.0, 0.08, 0.14), mix(float3(0.12, 0.42, 0.52), float3(0.85, 1, 1), full), body), max(back * 0.5, body * mix(0.75, 1.0, full)));
    }
    kernel void hologram(texture2d<float, access::write> out [[texture(0)]], texture2d<float> t [[texture(1)]], constant Frame& u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        float2 size = float2(out.get_width(), out.get_height()), uv = (float2(id) + 0.5) / size;
        float4 c = u.kind == 0 ? closed(uv, size, t, u) : u.kind == 1 ? opened(uv, size, t, u) : aimed(uv, u);
        out.write(float4(linear(saturate(c.rgb)), saturate(c.a)), id);
    }
    """
}
