import Core
import Metal
import RealityKit
import UIKit

/// Форма и цвет кольца. У каждого жанра свои: жанр узнаётся по силуэту, а не только по цвету.
/// Поля повторяют `Form` в шейдере, поэтому здесь только `Float` и в том же порядке.
struct RingForm {
    /// Сколько складок по кольцу и на сколько оборотов каждая закручена вокруг него. Целые, иначе шов виден.
    var folds: Float, twist: Float
    /// Толщина кольца в метрах и доля, которую вырезают складки: 0 - гладкий бублик.
    var thickness: Float, depth: Float
    /// 1 - круглые складки, больше - широкие с узкими бороздами, меньше - острые гребни.
    var round: Float
    /// Рябь от верхних частот: сколько волн по кольцу и высота в метрах.
    var ripples: Float, ripple: Float
    /// Как быстро складки ползут по кольцу, радиан в секунду.
    var drift: Float
    /// На сколько метров низкие частоты раздувают кольцо.
    var swell: Float
    /// Сколько светлых нитей идёт вдоль складок. `strings * folds / twist` должно быть целым.
    var strings: Float

    /// Широкие мягкие складки, как у скрученного жгута.
    static let funk = RingForm(folds: 7, twist: 1, thickness: 0.6, depth: 0.6, round: 1.7, ripples: 42, ripple: 0.08, drift: 0.35, swell: 1.05, strings: 16)
}

/// Краски от тёмного контура до светлого ребра.
struct RingPaint {
    let key: String, contour: SIMD3<Float>, groove: SIMD3<Float>, main: SIMD3<Float>, edge: SIMD3<Float>
    var tint: UIColor { UIColor(red: CGFloat(main.x), green: CGFloat(main.y), blue: CGFloat(main.z), alpha: 1) }
    static let amber = RingPaint(key: "amber", contour: [0.13, 0.04, 0], groove: [0.62, 0.16, 0], main: [1, 0.58, 0.02], edge: [1, 0.96, 0.72])
    /// Редкие ворота фиолетовые в любом жанре.
    static let rare = RingPaint(key: "rare", contour: [0.08, 0.01, 0.17], groove: [0.25, 0.05, 0.6], main: [0.56, 0.2, 0.95], edge: [0.96, 0.88, 1])
}

/// Ворота-кольцо. Стоит началом координат на дороге, проход вдоль Z.
@MainActor final class Ring: Entity {
    private let form: RingForm, half: Float, height: Float, model = ModelEntity(), sign: Entity
    private var fine: Skin?, coarse: Skin?, near = false, skip = true, seed: Float = 0
    /// Как бегун движется вдоль оси кольца, метров за кадр, и откуда полетят лепестки.
    private var pace: Float = 0, last: Float?, from: Float?

    /// `nil`, если жанр ещё без кольца или видеочип не принял шейдер: тогда остаются прежние ворота.
    static func gate(_ g: Gate) -> Ring? {
        guard let form = form(g.genre), RingShader.shared != nil else { return nil }
        return Ring(g, form)
    }
    /// Пока кольцо только у одной дорожки, чтобы на улице сравнить его со старыми воротами.
    private static func form(_ g: Genre) -> RingForm? { g == .funk ? .funk : nil }
    /// Готовит шейдер заранее, чтобы первое кольцо не задержало кадр.
    static func warm() { Task.detached(priority: .utility) { _ = RingShader.shared } }

    private init(_ g: Gate, _ f: RingForm) {
        let paint = g.isRare ? RingPaint.rare : .amber
        form = f; half = Float(g.width) / 2; height = min(6.2, max(4.9, Float(g.width) * 0.68)); sign = Props.ringSign(g, paint)
        super.init()
        seed = Float(abs(g.id % 97)); model.model = nil; addChild(model)
        addChild(sign)
        coarse = Skin(segments: 112, sides: 18, paint: paint, half: half, height: height); fine = Skin(segments: 280, sides: 40, paint: paint, half: half, height: height)
        show(coarse)
    }
    @available(*, unavailable) required init() { fatalError() }
    private func show(_ s: Skin?) { if let s { model.model = ModelComponent(mesh: s.mesh, materials: s.materials) } }

    /// Кадр кольца. `camera` в мире, `burst` 0...1 - насколько оно раскрылось после прохода. Обратный ход собирает кольцо из лепестков.
    /// `flying` - раскрываясь, летит вперёд.
    func update(time: Double, sound: SoundLevel, camera: SIMD3<Float>, burst: Float = 0, flying: Bool = true) {
        let calm = UIAccessibility.isReduceMotionEnabled, eye = convert(position: camera, from: nil), d = simd_length(eye), want = d < (near ? 34 : 30)
        if want != near { near = want; show(near ? fine : coarse) }
        // Раскрываясь, кольцо улетает вперёд, иначе бегун, стоящий прямо в нём, ничего не увидит.
        // GPS засчитывает проход и с опозданием: если кольцо уже за спиной, лепестки стартуют от бегуна.
        if burst == 0 || !flying { if let last { pace += (eye.z - last - pace) * 0.1 }; last = eye.z }
        else if !calm {
            let ahead: Float = pace > 0 ? 1 : -1, start = from ?? (eye.z * ahead > 0 ? eye.z : 0); from = start
            model.position.z = start + ahead * 12 * burst * (2 - burst)
        }
        // Вдали хватает половины кадров: движение там меньше точки экрана.
        skip.toggle(); if !near, burst == 0, skip { return }
        var u = RingFrame(half: half, height: height, time: Float(time.truncatingRemainder(dividingBy: 3600)), seed: seed, burst: calm ? 0 : burst, calm: calm ? 1 : 0, bold: min(1, max(0, (d - 12) / 40)), delay: sound.delay, eye: (eye.x, eye.y, eye.z - model.position.z))
        (near ? fine : coarse)?.draw(form, &u, sound.history)
        // Табличка сидит на кольце и подпрыгивает, когда удар доходит до верха.
        let hit = calm ? 0 : sound.history[min(SoundLevel.count - 1, Int(sound.delay) + 26)].x, size = 1 + 0.45 * u.bold
        sign.position.y = height + form.thickness * size * 1.6 + 0.8 * size + 0.1 + form.swell * 0.7 * hit; sign.scale = .one * size * (1 - min(1, burst * 7))
        if calm { components.set(OpacityComponent(opacity: 1 - burst)) }
    }

    /// Сетка одной подробности: тело, тёмный контур вокруг него и ореол.
    @MainActor private final class Skin {
        let mesh: MeshResource, materials: [any RealityKit.Material]
        private let low: LowLevelMesh, segments: Int, sides: Int

        init?(segments n: Int, sides m: Int, paint: RingPaint, half: Float, height: Float) {
            segments = n; sides = m
            let row = m + 1, shell = (n + 1) * row, tris = n * m * 6, halo = n * 12
            var d = LowLevelMesh.Descriptor()
            d.vertexCapacity = shell * 2 + (n + 1) * 3; d.indexCapacity = tris * 2 + halo; d.indexType = .uint32
            d.vertexAttributes = [.init(semantic: .position, format: .float3, offset: 0), .init(semantic: .uv0, format: .float2, offset: 12)]
            d.vertexLayouts = [.init(bufferIndex: 0, bufferStride: 20)]
            guard let l = try? LowLevelMesh(descriptor: d), let look = RingShader.look(paint) else { return nil }
            l.withUnsafeMutableIndices { raw in
                let p = raw.bindMemory(to: UInt32.self); var k = 0
                func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) { for v in [a, b, c, a, c, d] { p[k] = UInt32(v); k += 1 } }
                for i in 0..<n { for j in 0..<m { let a = i * row + j; quad(a, a + row, a + row + 1, a + 1) } }
                // Контур вывернут наизнанку: виден только его край за телом.
                for i in 0..<n { for j in 0..<m { let a = shell + i * row + j; quad(a, a + 1, a + row + 1, a + row) } }
                for i in 0..<n { for j in 0..<2 { let a = shell * 2 + i * 3 + j; quad(a, a + 3, a + 4, a + 1) } }
            }
            // С запасом на раскрытие, иначе кольцо пропадёт у края кадра.
            let box = BoundingBox(min: [-half * 3 - 4, -1, -5], max: [half * 3 + 4, height * 3 + 4, 5])
            l.parts.replaceAll([.init(indexOffset: 0, indexCount: tris * 2, materialIndex: 0, bounds: box), .init(indexOffset: tris * 2 * 4, indexCount: halo, materialIndex: 1, bounds: box)])
            guard let r = try? MeshResource(from: l) else { return nil }
            low = l; mesh = r; materials = look
        }
        func draw(_ form: RingForm, _ frame: inout RingFrame, _ sound: [SIMD2<Float>]) {
            guard let s = RingShader.shared, let b = s.queue.makeCommandBuffer() else { return }
            let out = low.replace(bufferIndex: 0, using: b)
            guard let e = b.makeComputeCommandEncoder() else { return }
            var f = form; frame.segments = UInt32(segments); frame.sides = UInt32(sides)
            e.setComputePipelineState(s.pipeline); e.setBuffer(out, offset: 0, index: 0)
            e.setBytes(&f, length: MemoryLayout<RingForm>.stride, index: 1); e.setBytes(&frame, length: MemoryLayout<RingFrame>.stride, index: 2)
            e.setBytes(sound, length: MemoryLayout<SIMD2<Float>>.stride * sound.count, index: 3)
            e.dispatchThreads(MTLSize(width: low.vertexCapacity, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: min(256, s.pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
            e.endEncoding(); b.commit()
        }
    }
}

/// Данные кадра, повторяют `Frame` в шейдере.
struct RingFrame {
    var half: Float, height: Float, time: Float, seed: Float, burst: Float, calm: Float, bold: Float, delay: Float
    var eye: (Float, Float, Float)
    var segments: UInt32 = 0, sides: UInt32 = 0
}

/// Шейдер лежит строкой и собирается на телефоне: сборке приложения не нужен отдельный Metal Toolchain.
struct RingShader: @unchecked Sendable {
    let queue: MTLCommandQueue, pipeline: MTLComputePipelineState
    static let shared: RingShader? = {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        do { return RingShader(queue: q, pipeline: try d.makeComputePipelineState(function: d.makeLibrary(source: source, options: nil).makeFunction(name: "ring")!)) }
        catch { print("Кольцо не собралось:", error); return nil }
    }()

    @MainActor private static var looks: [String: [any RealityKit.Material]] = [:]
    /// Материалы краски: плотный для тела с контуром и прозрачный для ореола.
    @MainActor static func look(_ p: RingPaint) -> [any RealityKit.Material]? {
        if let m = looks[p.key] { return m }
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * min(1, max(0, t)) }
        // По горизонтали тон от контура к ребру, по вертикали одна нить: её период повторяется.
        let body = picture(256, 64) { x, y in
            if x < 0.12 { return SIMD4(p.contour, 1) }
            let t = (x - 0.12) / 0.88, c = t < 0.45 ? mix(p.groove, p.main, t / 0.45) : t < 0.7 ? p.main : mix(p.main, p.edge, (t - 0.7) / 0.3)
            let string = exp(-pow((y - 0.5) / 0.13, 2)), dark = exp(-pow((y - 0.24) / 0.1, 2))
            return SIMD4(mix(mix(c, p.groove, dark * 0.35), p.edge, string * (0.3 + 0.4 * t)), 1)
        }
        let halo = picture(128, 4) { x, _ in SIMD4(mix(p.main, p.edge, x * 0.3), x * x * 0.75) }
        guard let body, let halo else { return nil }
        let s = MTLSamplerDescriptor(); s.sAddressMode = .clampToEdge; s.tAddressMode = .repeat; s.minFilter = .linear; s.magFilter = .linear; s.mipFilter = .linear; s.maxAnisotropy = 4
        var a = UnlitMaterial(applyPostProcessToneMap: false); a.color = .init(tint: .white, texture: .init(body, sampler: .init(s)))
        var b = UnlitMaterial(applyPostProcessToneMap: false); b.color = .init(tint: .white, texture: .init(halo, sampler: .init(s))); b.blending = .transparent(opacity: .init(floatLiteral: 1)); b.faceCulling = .none; b.writesDepth = false
        looks[p.key] = [a, b]; return [a, b]
    }
    @MainActor private static func picture(_ w: Int, _ h: Int, _ at: (Float, Float) -> SIMD4<Float>) -> TextureResource? {
        var px = [UInt8](); px.reserveCapacity(w * h * 4)
        for y in 0..<h { for x in 0..<w { let c = at((Float(x) + 0.5) / Float(w), (Float(y) + 0.5) / Float(h)); for v in [c.x * c.w, c.y * c.w, c.z * c.w, c.w] { px.append(UInt8(min(255, max(0, v * 255)))) } } }
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let i = ctx.makeImage() else { return nil }
        return try? TextureResource(image: i, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Form { float folds, twist, thickness, depth, round, ripples, ripple, drift, swell, strings; };
    struct Frame { float half_, height, time, seed, burst, calm, bold, delay; packed_float3 eye; uint segments, sides; };
    struct Vertex { packed_float3 position; packed_float2 uv; };
    struct Point { float3 p; float ridge; float3 out; float ground, whole; };

    // Удар идёт от дороги вверх по обеим сторонам и сходится наверху.
    static float2 sound(constant float2* h, float up, float calm, float delay) {
        float k = delay + up * 26.0 * (1 - calm); uint i = uint(k);
        return mix(h[min(i, 63u)], h[min(i + 1, 63u)], fract(k));
    }
    // Середина кольца: сверху овал, снизу прямее, чтобы кольцо встало на края дороги.
    static float2 path(float a, float w, float h) {
        float s = sin(a), c = cos(a), n = s > 0 ? 2.15 : 3.2;
        float r = pow(pow(abs(c) / w, n) + pow(abs(s) / h, n), -1.0 / n);
        return float2(c, s) * r;
    }
    static Point surface(float s, float t, constant Form& f, constant Frame& u, constant float2* h, float fine = 1) {
        float a = s * M_PI_F * 2 - M_PI_F / 2, b = t * M_PI_F * 2, up = 1 - abs(2 * s - 1);
        float move = 1 - u.calm;
        float2 v = sound(h, up, u.calm, u.delay) * mix(1.0, 0.35, u.calm);
        float breath = 0.5 + 0.5 * sin(u.time * 1.1 + u.seed);
        float open = u.burst * u.burst * (3 - 2 * u.burst);
        float R = f.thickness * (1 + 0.45 * u.bold);
        // Проход остаётся свободным: кольцо целиком снаружи ширины дороги.
        float w = u.half_ + R * 0.75, H = u.height * 0.5 + R * 0.3;
        float2 c = path(a, w, H), e = path(a + 0.01, w, H) - path(a - 0.01, w, H);
        float2 dir = normalize(float2(e.y, -e.x));
        float y = c.y + H, ground = smoothstep(0.05, 1.5, y);
        float phase = f.folds * a + f.twist * b + u.seed + move * u.time * f.drift;
        float wave = 0.5 + 0.5 * cos(phase);
        float ridge = 1 - pow(1 - wave, f.round);
        float cut = f.depth * (0.75 + 0.35 * v.x);
        float r = R * (1 - cut + cut * ridge * (1 + 0.9 * v.x) + 0.05 * breath);
        r += fine * move * f.ripple * v.y * ridge * sin(f.ripples * a - 3 * b + u.time * 9);
        // Удар выбрасывает наружу сами складки, борозды остаются: силуэт становится зубчатым.
        float push = f.swell * v.x * (0.15 + 0.85 * ridge) + 0.06 * breath;
        // Внутрь прохода складки почти не растут.
        float side = cos(b), across = side < 0 ? min(r, R) : r;
        // После прохода кольцо рвётся по бороздам на лепестки: они разлетаются наружу и тают.
        float cell = 0.5 + 0.5 * cos(f.folds * a + u.seed + move * u.time * f.drift);
        float whole = u.burst > 0 ? sqrt(saturate((cell - open) / max(1 - open, 0.001))) * (1 - open * 0.5) : 1;
        push = push * whole + open * (0.3 + 1.5 * cell); across *= whole; r *= whole;
        // На дороге кольцо ложится плоской полосой: об неё не споткнёшься.
        float flat_ = mix(0.06, 1.0, ground);
        float3 q = float3(c + dir * (across * side * flat_ + push * ground), sin(b) * r * mix(0.8, 1.0, ground));
        q.y = max(q.y + H, 0.0) + 0.015;
        return { q, ridge, float3(dir, 0), ground, whole };
    }

    kernel void ring(device Vertex* out [[buffer(0)]], constant Form& f [[buffer(1)]], constant Frame& u [[buffer(2)]], constant float2* h [[buffer(3)]], uint id [[thread_position_in_grid]]) {
        uint row = u.sides + 1, shell = (u.segments + 1) * row;
        if (id >= shell * 2) {
            uint k = id - shell * 2, i = k / 3, j = k % 3; float s = float(i % u.segments) / u.segments;
            Point p = surface(s, 0.0, f, u, h), q = surface(s, 0.5, f, u, h);
            float3 c = (p.p + q.p) / 2; float v = sound(h, 1 - abs(2 * s - 1), u.calm, u.delay).x * (1 - 0.6 * u.calm);
            float reach = (0.7 + 0.5 * v + 0.8 * u.bold) * p.ground;
            float3 x = j == 0 ? q.p - p.out * 0.35 * p.ground : j == 1 ? c : p.p + p.out * reach;
            x.y = max(x.y, 0.01); 
            out[id].position = x; out[id].uv = float2(j == 1 ? (0.7 + 0.3 * v) * p.whole * p.ground : 0.0, 0.5); return;
        }
        bool contour = id >= shell; uint k = contour ? id - shell : id, i = k / row, j = k % row;
        float s = float(i % u.segments) / u.segments, t = float(j % u.sides) / u.sides, ds = 0.35 / u.segments, dt = 0.35 / u.sides;
        Point p = surface(s, t, f, u, h, contour ? 0 : 1);
        float3 n = cross(surface(s + ds, t, f, u, h).p - surface(s - ds, t, f, u, h).p, surface(s, t + dt, f, u, h).p - surface(s, t - dt, f, u, h).p);
        float len = length(n); n = len > 1e-9 ? n / len : p.out;
        float3 x = p.p, eye = normalize(float3(u.eye) - x);
        float2 v = sound(h, 1 - abs(2 * s - 1), u.calm, u.delay) * mix(1.0, 0.4, u.calm);
        if (contour) {
            float far = length(float3(u.eye) - x);
            // Контур не тоньше пары точек экрана и на большом расстоянии.
            x += n * (0.05 + f.ripple * v.y * (1 - u.calm) + 0.0036 * far) * p.whole; x.y = max(x.y, 0.004);
            // На дороге контура нет: там плоская полоса.
            x = mix(surface(s, 0.25, f, u, h).p * 0.5 + surface(s, 0.75, f, u, h).p * 0.5, x, smoothstep(0.02, 0.3, p.ground) * smoothstep(0.0, 0.25, p.whole));
            // Отодвигаем контур вдоль луча зрения: на экране он там же, но сквозь складки не проступает.
            x += (x - float3(u.eye)) * (1.3 / max(far, 1.3));
            out[id].position = x; out[id].uv = float2(0.03, 0.5); return;
        }
        float light = saturate(dot(n, normalize(float3(0.35, 0.8, eye.z > 0 ? 0.5 : -0.5))));
        float rim = pow(1 - saturate(dot(n, eye)), 3.0);
        float tone = 0.04 + 0.46 * p.ridge + 0.22 * light + 0.36 * pow(p.ridge, 7.0) * (0.35 + 0.65 * v.x) + 0.3 * rim * p.ridge + 0.1 * v.y;
        tone = mix(0.62, tone, p.ground);
        out[id].position = x; out[id].uv = float2(0.14 + 0.85 * saturate(tone), f.strings * (float(j) / u.sides + f.folds / f.twist * float(i) / u.segments));
    }
    """
}

extension Props {
    /// Табличка на верху кольца: значок инструмента и имя. Проход под ней открыт.
    static func ringSign(_ g: Gate, _ p: RingPaint) -> Entity {
        let rare: RareSound? = if case .rare(let s) = g.kind { s } else { nil }, symbol = rare?.icon ?? g.instrument.icon, name = rare?.name ?? g.instrument.name
        let e = board(4.6, 1.6, picture("ring sign \(symbol) \(name) \(p.key)", size: CGSize(width: 1104, height: 384)) { r in
            let pill = r.insetBy(dx: 14, dy: 14), disc = CGRect(x: 14, y: 14, width: pill.height, height: pill.height)
            UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1).setFill(); UIBezierPath(roundedRect: r, cornerRadius: r.height / 2).fill()
            p.tint.setStroke(); let b = UIBezierPath(roundedRect: pill.insetBy(dx: 9, dy: 9), cornerRadius: pill.height / 2); b.lineWidth = 18; b.stroke()
            p.tint.setFill(); UIBezierPath(ovalIn: disc).fill()
            icon(symbol, in: disc.insetBy(dx: 72, dy: 72), g.isRare ? .white : UIColor(red: 0.13, green: 0.04, blue: 0, alpha: 1))
            text(name, in: CGRect(x: disc.maxX + 36, y: 110, width: r.width - disc.maxX - 120, height: 164))
        }); for c in e.children { c.position.z *= 0.1 }
        return e
    }
}
