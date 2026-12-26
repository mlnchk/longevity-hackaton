import Core
import Metal
import RealityKit
import UIKit

/// Форма арки. У каждого жанра своя: жанр узнаётся по силуэту, а не только по цвету.
/// Поля повторяют `Form` в шейдере, поэтому здесь только `Float` и в том же порядке.
struct RingForm {
    /// Сколько складок по арке и на сколько оборотов каждая закручена вокруг неё.
    var folds: Float, twist: Float
    /// Толщина арки в метрах и доля, которую вырезают складки: 0 - гладкая труба.
    var thickness: Float, depth: Float
    /// 1 - круглые складки, больше - широкие с узкими бороздами, меньше - острые гребни.
    var round: Float
    /// Рябь от верхних частот: сколько волн по арке и высота в метрах.
    var ripples: Float, ripple: Float
    /// Как быстро складки ползут по арке, радиан в секунду.
    var drift: Float
    /// На сколько метров низкие частоты раздувают арку.
    var swell: Float
    /// Сколько светлых нитей идёт вдоль складок. 0 - нитей нет.
    var strings: Float
    /// Граней вокруг трубы вблизи: острым гребням их нужно больше.
    var sides = 40

    /// Крупные мягкие складки жгутом.
    static let funk = RingForm(folds: 5, twist: 1, thickness: 0.8, depth: 0.6, round: 1.7, ripples: 42, ripple: 0.08, drift: 0.35, swell: 1.3, strings: 16)
    /// Блестящие пухлые шары.
    static let hyperpop = RingForm(folds: 7, twist: 0, thickness: 0.95, depth: 0.5, round: 3.4, ripples: 64, ripple: 0.05, drift: 0.9, swell: 0.75, strings: 0)
    /// Острые зубья.
    static let industrial = RingForm(folds: 9, twist: 1, thickness: 0.95, depth: 0.86, round: 0.5, ripples: 26, ripple: 0.16, drift: 0.12, swell: 1.7, strings: 0, sides: 72)
    /// Канат из тонких струн.
    static let orchestral = RingForm(folds: 8, twist: 4, thickness: 0.68, depth: 0.42, round: 1.1, ripples: 90, ripple: 0.03, drift: 0.18, swell: 0.7, strings: 20)
    /// Частая резьба пружины.
    static let garage = RingForm(folds: 25, twist: 2, thickness: 0.78, depth: 0.32, round: 0.42, ripples: 30, ripple: 0.1, drift: 2.4, swell: 0.4, strings: 0, sides: 72)
}

/// Краски от тёмного контура до светлого ребра.
struct RingPaint {
    let key: String, contour: SIMD3<Float>, groove: SIMD3<Float>, main: SIMD3<Float>, edge: SIMD3<Float>
    init(_ key: String, _ contour: Int, _ groove: Int, _ main: Int, _ edge: Int) {
        func c(_ v: Int) -> SIMD3<Float> { SIMD3(Float(v >> 16 & 255), Float(v >> 8 & 255), Float(v & 255)) / 255 }
        self.key = key; self.contour = c(contour); self.groove = c(groove); self.main = c(main); self.edge = c(edge)
    }
    var tint: UIColor { UIColor(main) }
    static let funk = RingPaint("funk", 0x210A00, 0x9E2900, 0xFF9405, 0xFFF5B8)
    static let hyperpop = RingPaint("hyperpop", 0x2B0016, 0xA80A5C, 0xFF4FA8, 0xFFE3F1)
    static let industrial = RingPaint("industrial", 0x1F0000, 0x7A0800, 0xF5301C, 0xFFD9C9)
    static let orchestral = RingPaint("orchestral", 0x00092B, 0x0B2C9C, 0x2E86FF, 0xDDF1FF)
    static let garage = RingPaint("garage", 0x0E1600, 0x3F5A00, 0xB4E61E, 0xF8FFD0)
    /// Редкие ворота фиолетовые, а форма остаётся от жанра.
    static let rare = RingPaint("rare", 0x14032B, 0x400D99, 0x8F33F2, 0xF5E0FF)
}
private extension UIColor { convenience init(_ c: SIMD3<Float>) { self.init(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1) } }

/// Форма и краски жанра. Соответствие задано только здесь.
extension Genre {
    var ring: (form: RingForm, paint: RingPaint) {
        switch self {
        case .funk: (.funk, .funk)
        case .hyperpop: (.hyperpop, .hyperpop)
        case .industrialRock: (.industrial, .industrial)
        case .orchestral: (.orchestral, .orchestral)
        case .garageRock: (.garage, .garage)
        }
    }
}

/// Ворота-арка: столбы за краями дороги, на дороге ничего нет. Стоит началом координат на дороге, проход вдоль Z.
@MainActor final class Ring: Entity {
    private let form: RingForm, paint: RingPaint, arc: [Float], half: Float, height: Float, model = ModelEntity(), sign: Entity?
    private var detailed: Skin?, coarse: Skin?, near = false, skip = true, dressed = false, seed: Float, post: Float = 0, shades: [Entity] = []
    /// Как бегун движется вдоль оси арки, метров за кадр, и откуда полетят лепестки.
    private var pace: Float = 0, last: Float?, from: Float?

    /// `nil`, если видеочип не принял шейдер: тогда остаются прежние ворота.
    static func gate(_ g: Gate) -> Ring? {
        guard RingShader.shared != nil else { return nil }
        // Столбы стоят за краем дороги с запасом на ошибку GPS. На широкой улице арка перекрывает только полосу бегуна.
        let w = Float(g.width), half = min(5.1, max(2.1, w / 2 + 0.6)), paint = g.isRare ? .rare : g.genre.ring.paint
        return Ring(g.genre.ring.form, paint, half: half, height: min(6.2, max(4.9, w * 0.68)), seed: Float(abs(g.id % 97)), sign: Props.ringSign(g, paint))
    }
    /// Продолжение арки `g` по краям экрана: та же форма без таблички и теней.
    static func edge(_ g: Gate, half: Float, height: Float) -> Ring? {
        guard RingShader.shared != nil else { return nil }
        return Ring(g.genre.ring.form, g.isRare ? .rare : g.genre.ring.paint, half: half, height: height, seed: Float(abs(g.id % 97)), sign: nil)
    }
    /// Готовит шейдер заранее, чтобы первая арка не задержало кадр.
    static func warm() {
        Task.detached(priority: .utility) { _ = RingShader.shared }
        // Сетки делаем до старта и потом передаём от пройденной арки к новой: при шаге 5 м новая нужна каждые две секунды.
        guard spare.isEmpty else { return }
        for (n, m, count) in [(112, 18, 10), (280, 40, 3), (280, 72, 3)] { for _ in 0..<count { if let s = Skin(segments: n, sides: m) { spare.append(s) } } }
    }
    private static var spare: [Skin] = []
    private static func skin(_ segments: Int, _ sides: Int) -> Skin? {
        if let i = spare.firstIndex(where: { $0.segments == segments && $0.sides == sides }) { return spare.remove(at: i) }
        return Skin(segments: segments, sides: sides)
    }
    /// Арка больше не нужна: сетки достанутся следующей.
    func retire() { model.model = nil; Self.spare += [detailed, coarse].compactMap { $0 }; detailed = nil; coarse = nil }

    private init(_ f: RingForm, _ p: RingPaint, half w: Float, height h: Float, seed n: Float, sign s: Entity?) {
        form = f; paint = p; half = w; height = h; seed = n; sign = s; arc = Self.byLength(w + 0.6, h + 0.3)
        super.init()
        addChild(model); post = half + f.thickness * 0.75; near = s == nil
        if let s {
            addChild(s)
            for x in [-post, post] { let e = Props.shade(2.6, 0.5); e.position = [x, 0.012, 0]; addChild(e); shades.append(e) }
        }
    }
    /// Углы 64 точек, которые делят арку на равные по длине куски.
    private static func byLength(_ w: Float, _ h: Float) -> [Float] {
        let n = 720, p = (0...n).map { i -> SIMD2<Float> in let a = Float(i) / Float(n) * .pi, c = cos(a), s = sin(a); return SIMD2(c, s) * pow(pow(abs(c) / w, 2.7) + pow(abs(s) / h, 2.7), -1 / 2.7) }
        var sum: [Float] = [0]; for i in 1...n { sum.append(sum[i - 1] + simd_distance(p[i], p[i - 1])) }
        var k = 0; return (0..<64).map { j in let want = sum[n] * Float(j) / 63; while k < n - 1, sum[k + 1] < want { k += 1 }; return (Float(k) + (want - sum[k]) / max(sum[k + 1] - sum[k], 1e-6)) / Float(n) * .pi }
    }
    @available(*, unavailable) required init() { fatalError() }
    /// Сетка нужной подробности: берётся, когда понадобилась впервые.
    private func dress() -> Skin? {
        if near, detailed == nil { detailed = Self.skin(280, form.sides) }; if !near, coarse == nil { coarse = Self.skin(112, 18) }
        let s = near ? detailed : coarse
        if !dressed, let s, let look = RingShader.look(paint) { model.model = ModelComponent(mesh: s.mesh, materials: look); dressed = true }
        return s
    }

    /// Кадр арки. `camera` в мире, `burst` 0...1 - насколько она раскрылась после прохода. Обратный ход собирает арку из лепестков.
    /// `flying` - раскрываясь, летит вперёд. `fine` - можно ли тратить на неё подробную сетку.
    func update(time: Double, sound: SoundLevel, camera: SIMD3<Float>, burst: Float = 0, flying: Bool = true, fine: Bool = true) {
        let calm = UIAccessibility.isReduceMotionEnabled, eye = convert(position: camera, from: nil), d = simd_length(eye), want = sign == nil || fine && d < (near ? 34 : 30)
        if want != near { near = want; dressed = false; if !want, let f = detailed { Self.spare.append(f); detailed = nil } }
        // Раскрываясь, арка улетает вперёд, иначе бегун, стоящий прямо в нём, ничего не увидит.
        // GPS засчитывает проход и с опозданием: если арка уже за спиной, лепестки стартуют от бегуна.
        if burst == 0 || !flying { if let last { pace += (eye.z - last - pace) * 0.1 }; last = eye.z }
        else if !calm {
            let ahead: Float = pace > 0 ? 1 : -1, start = from ?? (eye.z * ahead > 0 ? eye.z : 0); from = start
            model.position.z = start + ahead * 12 * burst * (2 - burst)
        }
        // Вдали хватает половины кадров: движение там меньше точки экрана.
        skip.toggle(); if !near, burst == 0, dressed, skip { return }
        var u = RingFrame(half: half, height: height, time: Float(time.truncatingRemainder(dividingBy: 3600)), seed: seed, burst: calm ? 0 : burst, calm: calm ? 1 : 0, bold: min(1, max(0, (d - 12) / 40)), delay: sound.delay, eye: (eye.x, eye.y, eye.z - model.position.z))
        dress()?.draw(form, &u, sound.history, arc)
        // Табличка сидит на арке и подпрыгивает, когда удар доходит до верха.
        let hit = calm ? 0 : sound.history[min(SoundLevel.count - 1, Int(sound.delay) + 26)].x, size = 1 + 0.45 * u.bold
        if let sign { place(sign, height: height + form.thickness * size * 1.6 + 0.8 * size + 0.1 + form.swell * 0.7 * hit, size: size * (1 - min(1, burst * 7)), eye) }
        for e in shades { e.scale = .one * max(0.001, 1 - burst) }
        if calm { components.set(OpacityComponent(opacity: 1 - burst)) }
    }

    /// Табличка всегда лицом к бегуну и у самых ворот уходит из кадра вверх вместе с аркой.
    private func place(_ sign: Entity, height: Float, size: Float, _ eye: SIMD3<Float>) {
        sign.position.y = height; sign.scale = .one * max(0.001, size)
        if simd_length(SIMD2(eye.x, eye.z)) > 1.5 { sign.orientation = simd_quatf(angle: atan2(eye.x, eye.z), axis: [0, 1, 0]) }
    }

    /// Сетка одной подробности: тело, тёмный контур вокруг него и ореол.
    @MainActor private final class Skin {
        let mesh: MeshResource, segments: Int, sides: Int
        private let low: LowLevelMesh
        /// Порядок вершин у сеток одного размера одинаковый, считаем его один раз.
        private static var orders: [Int: [UInt32]] = [:]

        init?(segments n: Int, sides m: Int) {
            segments = n; sides = m
            let row = m + 1, shell = (n + 1) * row, tris = n * m * 6, halo = n * 12
            var d = LowLevelMesh.Descriptor()
            d.vertexCapacity = shell * 2 + (n + 1) * 3; d.indexCapacity = tris * 2 + halo; d.indexType = .uint32
            d.vertexAttributes = [.init(semantic: .position, format: .float3, offset: 0), .init(semantic: .uv0, format: .float2, offset: 12)]
            d.vertexLayouts = [.init(bufferIndex: 0, bufferStride: 20)]
            guard let l = try? LowLevelMesh(descriptor: d) else { return nil }
            l.withUnsafeMutableIndices { raw in
                let p = raw.bindMemory(to: UInt32.self)
                if let o = Self.orders[n * 1000 + m] { o.withUnsafeBufferPointer { p.baseAddress!.update(from: $0.baseAddress!, count: o.count) }; return }
                var k = 0
                func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) { for v in [a, b, c, a, c, d] { p[k] = UInt32(v); k += 1 } }
                for i in 0..<n { for j in 0..<m { let a = i * row + j; quad(a, a + row, a + row + 1, a + 1) } }
                // Контур вывернут наизнанку: виден только его край за телом.
                for i in 0..<n { for j in 0..<m { let a = shell + i * row + j; quad(a, a + 1, a + row + 1, a + row) } }
                for i in 0..<n { for j in 0..<2 { let a = shell * 2 + i * 3 + j; quad(a, a + 3, a + 4, a + 1) } }
                Self.orders[n * 1000 + m] = Array(p.prefix(k))
            }
            // С запасом на раскрытие самой большой арки, иначе она пропадёт у края кадра.
            let box = BoundingBox(min: [-20, -1, -6], max: [20, 23, 6])
            l.parts.replaceAll([.init(indexOffset: 0, indexCount: tris * 2, materialIndex: 0, bounds: box), .init(indexOffset: tris * 2 * 4, indexCount: halo, materialIndex: 1, bounds: box)])
            guard let r = try? MeshResource(from: l) else { return nil }
            low = l; mesh = r
        }
        func draw(_ form: RingForm, _ frame: inout RingFrame, _ sound: [SIMD2<Float>], _ arc: [Float]) {
            guard let s = RingShader.shared, let b = s.queue.makeCommandBuffer() else { return }
            let out = low.replace(bufferIndex: 0, using: b)
            guard let e = b.makeComputeCommandEncoder() else { return }
            var f = form; frame.segments = UInt32(segments); frame.sides = UInt32(sides)
            e.setComputePipelineState(s.pipeline); e.setBuffer(out, offset: 0, index: 0)
            e.setBytes(&f, length: MemoryLayout<RingForm>.stride, index: 1); e.setBytes(&frame, length: MemoryLayout<RingFrame>.stride, index: 2)
            e.setBytes(sound, length: MemoryLayout<SIMD2<Float>>.stride * sound.count, index: 3); e.setBytes(arc, length: 64 * 4, index: 4)
            e.dispatchThreads(MTLSize(width: low.vertexCapacity, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: min(256, s.pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
            e.endEncoding(); b.commit()
        }
    }
}

/// Ближе 6-8 м ворота не помещаются в кадр. Их продолжение выходит из-за краёв экрана, растёт с приближением
/// и раскрывается вокруг экрана в миг прохода. Начало координат - камера, середина дороги остаётся открытой.
@MainActor final class RingEdge: Entity {
    /// Ворота начинают выходить из кадра и занимают его края целиком, м до бегуна.
    static let from: Float = 8.5, full: Float = 2.5
    private var ring: Ring?, shown: Int?, view = SIMD2<Float>.zero, near: Float = 0, opened: Double?
    /// Арка нарисована в 6 м от глаза и уменьшена в 10 раз: на экране это то же самое, но дерево или столб её не закроет.
    private let far: Float = 6, size: Float = 0.1

    /// `gate` - ворота прямо впереди, `distance` до них. `view` - тангенсы половин углов кадра по ширине и высоте.
    func update(_ gate: Gate?, distance: Float, view v: SIMD2<Float>, camera: SIMD3<Float>, time: Double, dt: Double, sound: SoundLevel) {
        if let t = opened {
            let k = Float((time - t) / 0.7)
            if k > 1 { clear() } else { place(1 + 0.3 * k); ring?.update(time: time, sound: sound, camera: camera, burst: k, flying: false) }
            return
        }
        let x = gate == nil ? 0 : min(1, max(0, (Self.from - distance) / (Self.from - Self.full))), want = x * x * (3 - 2 * x)
        near += (want - near) * Float(min(1, dt * 12))
        guard near > 0.01 else { clear(); return }
        if let gate, gate.id != shown || view != v {
            ring?.removeFromParent(); ring?.retire(); view = v; shown = gate.id
            let r = gate.genre.ring.form.thickness
            ring = Ring.edge(gate, half: far * v.x - r * 0.75, height: 2 * far * v.y - r * 0.4); if let ring { addChild(ring) }
        }
        place(1.55 - 0.55 * near); ring?.update(time: time, sound: sound, camera: camera)
    }
    private func place(_ open: Float) { ring?.scale = .one * size * open; ring?.position = [0, -far * view.y * size * open, -far * size] }
    /// Бегун проходит сквозь ворота.
    func pass(_ g: Int, time: Double) { if shown == g, opened == nil, near > 0.4 { opened = time } }
    private func clear() { ring?.removeFromParent(); ring?.retire(); ring = nil; shown = nil; opened = nil; near = 0 }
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
        catch { print("Arch shader failed:", error); return nil }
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
    struct Form { float folds, twist, thickness, depth, round, ripples, ripple, drift, swell, strings; int sides[2]; };
    struct Frame { float half_, height, time, seed, burst, calm, bold, delay; packed_float3 eye; uint segments, sides; };
    struct Vertex { packed_float3 position; packed_float2 uv; };
    struct Point { float3 p; float ridge; float3 out; float ground, whole; };

    // Удар идёт от дороги вверх по обеим сторонам и сходится наверху.
    static float2 sound(constant float2* h, float up, float calm, float delay) {
        float k = delay + up * 26.0 * (1 - calm); uint i = uint(k);
        return mix(h[min(i, 63u)], h[min(i + 1, 63u)], fract(k));
    }
    // Середина арки: две стойки и свод, внизу разомкнута.
    static float2 path(float a, float w, float h) {
        float r = pow(pow(abs(cos(a)) / w, 2.7) + pow(abs(sin(a)) / h, 2.7), -1.0 / 2.7);
        return float2(cos(a), sin(a)) * r;
    }
    // Угол по доле длины: без него складки у земли растянутся, а на своде сожмутся.
    static float turn(constant float* arc, float s) {
        float k = saturate(s) * 63; uint i = min(uint(k), 62u);
        return mix(arc[i], arc[i + 1], k - i) + (s - saturate(s)) * 0.6;
    }
    static Point surface(float s, float t, constant Form& f, constant Frame& u, constant float2* h, constant float* arc, float fine = 1) {
        float a = turn(arc, s), q0 = s * 2 * M_PI_F, b = t * M_PI_F * 2, up = 1 - abs(2 * s - 1);
        float move = 1 - u.calm;
        float2 v = sound(h, up, u.calm, u.delay) * mix(1.0, 0.35, u.calm);
        float breath = 0.5 + 0.5 * sin(u.time * 1.1 + u.seed);
        float open = u.burst * u.burst * (3 - 2 * u.burst);
        float R = f.thickness * (1 + 0.45 * u.bold);
        // Проход остаётся свободным: стойки целиком снаружи ширины дороги.
        float w = u.half_ + R * 0.75, H = u.height + R * 0.4;
        float2 c = path(a, w, H), e = path(a + 0.01, w, H) - path(a - 0.01, w, H);
        float2 dir = normalize(float2(e.y, -e.x));
        // У самой дороги качается меньше, чтобы арка стояла, а не прыгала.
        float ground = 0.45 + 0.55 * smoothstep(0.0, 1.8, c.y);
        float phase = f.folds * q0 + f.twist * b + u.seed + move * u.time * f.drift;
        float wave = 0.5 + 0.5 * cos(phase);
        float ridge = 1 - pow(1 - wave, f.round);
        float cut = f.depth * (0.75 + 0.35 * v.x);
        float r = R * (1 - cut + cut * ridge * (1 + 0.9 * v.x) + 0.05 * breath);
        r += fine * move * f.ripple * v.y * ridge * sin(f.ripples * q0 - 3 * b + u.time * 9);
        // Удар выбрасывает наружу сами складки, борозды остаются: силуэт становится зубчатым.
        float push = f.swell * v.x * (0.15 + 0.85 * ridge) + 0.06 * breath;
        // Внутрь прохода складки почти не растут.
        float side = cos(b), across = side < 0 ? min(r, R) : r;
        // После прохода арка рвётся по бороздам на лепестки: они разлетаются наружу и тают.
        float cell = 0.5 + 0.5 * cos(f.folds * q0 + u.seed + move * u.time * f.drift);
        float whole = u.burst > 0 ? sqrt(saturate((cell - open) / max(1 - open, 0.001))) * (1 - open * 0.5) : 1;
        push = push * whole + open * (0.3 + 1.5 * cell); across *= whole; r *= whole;
        float3 q = float3(c + dir * (across * side + push * ground), sin(b) * r);
        q.y = max(q.y, 0.0);
        return { q, ridge, float3(dir, 0), ground, whole };
    }

    kernel void ring(device Vertex* out [[buffer(0)]], constant Form& f [[buffer(1)]], constant Frame& u [[buffer(2)]], constant float2* h [[buffer(3)]], constant float* arc [[buffer(4)]], uint id [[thread_position_in_grid]]) {
        uint row = u.sides + 1, shell = (u.segments + 1) * row;
        if (id >= shell * 2) {
            uint k = id - shell * 2, i = k / 3, j = k % 3; float s = float(i) / u.segments;
            Point p = surface(s, 0.0, f, u, h, arc), q = surface(s, 0.5, f, u, h, arc);
            float3 c = (p.p + q.p) / 2; float v = sound(h, 1 - abs(2 * s - 1), u.calm, u.delay).x * (1 - 0.6 * u.calm);
            float reach = (0.25 + 0.3 * v + 0.6 * u.bold) * p.ground;
            float3 x = j == 0 ? q.p - p.out * 0.35 * p.ground : j == 1 ? c : p.p + p.out * reach;
            x.y = max(x.y, 0.01); 
            out[id].position = x; out[id].uv = float2(j == 1 ? (0.7 + 0.3 * v) * p.whole * p.ground : 0.0, 0.5); return;
        }
        bool contour = id >= shell; uint k = contour ? id - shell : id, i = k / row, j = k % row;
        float s = float(i) / u.segments, t = float(j % u.sides) / u.sides, ds = 0.35 / u.segments, dt = 0.35 / u.sides;
        Point p = surface(s, t, f, u, h, arc, contour ? 0 : 1);
        float3 n = cross(surface(s + ds, t, f, u, h, arc).p - surface(s - ds, t, f, u, h, arc).p, surface(s, t + dt, f, u, h, arc).p - surface(s, t - dt, f, u, h, arc).p);
        float len = length(n); n = len > 1e-9 ? n / len : p.out;
        float3 x = p.p, eye = normalize(float3(u.eye) - x);
        float2 v = sound(h, 1 - abs(2 * s - 1), u.calm, u.delay) * mix(1.0, 0.4, u.calm);
        if (contour) {
            float far = length(float3(u.eye) - x);
            // Контур не тоньше пары точек экрана и на большом расстоянии.
            x += n * (0.03 + f.ripple * v.y * (1 - u.calm) + 0.0036 * far) * p.whole; x.y = max(x.y, 0.0);
            // Отодвигаем контур вдоль луча зрения: на экране он там же, но сквозь складки не проступает.
            x += (x - float3(u.eye)) * (1.3 / max(far, 1.3));
            out[id].position = x; out[id].uv = float2(0.03, 0.5); return;
        }
        float light = saturate(dot(n, normalize(float3(0.35, 0.8, eye.z > 0 ? 0.5 : -0.5))));
        float rim = pow(1 - saturate(dot(n, eye)), 3.0);
        float tone = 0.04 + 0.46 * p.ridge + 0.22 * light + 0.36 * pow(p.ridge, 7.0) * (0.35 + 0.65 * v.x) + 0.3 * rim * p.ridge + 0.1 * v.y;
        out[id].position = x; out[id].uv = float2(0.14 + 0.85 * saturate(tone), f.strings == 0 ? 0.75 : f.strings * (float(j) / u.sides + (f.twist == 0 ? 0 : f.folds / f.twist) * float(i) / u.segments));
    }
    """
}

extension Props {
    /// Мягкая тень под стойкой: без неё арка висит в воздухе.
    static func shade(_ w: Float, _ d: Float) -> Entity {
        let e = ModelEntity(mesh: .generatePlane(width: w, depth: d), materials: [picture("shade", size: CGSize(width: 256, height: 64)) { r in
            guard let c = UIGraphicsGetCurrentContext(), let g = CGGradient(colorsSpace: nil, colors: [UIColor.black.withAlphaComponent(0.38).cgColor, UIColor.black.withAlphaComponent(0.3).cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 0.45, 1]) else { return }
            c.scaleBy(x: 1, y: r.height / r.width); c.drawRadialGradient(g, startCenter: CGPoint(x: r.width / 2, y: r.width / 2), startRadius: 0, endCenter: CGPoint(x: r.width / 2, y: r.width / 2), endRadius: r.width / 2, options: [])
        }]); return e
    }
    /// Табличка на верху арки: жанр дороги, а у редкой арки - «rare». Проход под ней открыт.
    static func ringSign(_ g: Gate, _ p: RingPaint) -> Entity {
        let name = g.isRare ? "rare" : g.genre.title
        let e = board(4.6, 1.4, picture("ring sign \(name)", size: CGSize(width: 1104, height: 336)) { r in
            UIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 1).setFill(); UIBezierPath(roundedRect: r, cornerRadius: r.height / 2).fill()
            p.tint.setStroke(); let b = UIBezierPath(roundedRect: r.insetBy(dx: 23, dy: 23), cornerRadius: r.height / 2 - 23); b.lineWidth = 18; b.stroke()
            text(name, in: r.insetBy(dx: 90, dy: 80))
        }); for c in e.children { c.position.z *= 0.1 }
        return e
    }
}
