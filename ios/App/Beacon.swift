import Core
import RealityKit
import UIKit

/// Знак над аркой, пока она далеко: столб света, дымка у земли и табличка с жанром и метрами.
/// На 100 м ошибка совмещения в 5° - это 9 м вбок. Поэтому столб мягкий, шириной с эту ошибку и до земли не достаёт:
/// он говорит «примерно там», а точное место занимает сама арка, когда бегун подойдёт.
@MainActor final class Beacon: Entity {
    /// Столб гаснет между этими расстояниями, м: ближе арку видно саму. Дымка у ног держится дольше.
    private static let clear: Float = 62, full: Float = 100
    /// Дальше этого знак рисуем на этом расстоянии: на экране он такой же, а в дальний край сцены не упирается.
    private static let far: Float = 90
    /// Выше этого над глазами табличку закрывают верхние плашки экрана: с кнопками темпа и без них. Всё в долях расстояния, как и её высота.
    static let crowded: Float = 0.112, roomy: Float = 0.215
    private static let letter: Float = 0.06, widest: Float = 0.4
    private let beam: ModelEntity, mist: ModelEntity, plate: Plate
    private let veiled: Bool
    private var wide: Float = 0, lift: Float = 0

    init(_ g: Gate) {
        let p = g.ring.paint, veiled = g.surprise; self.veiled = veiled
        beam = Self.quad(p, "beam") { x, y in
            // Середина светлая, края тают. Низ растворяется над горизонтом, верх уходит в небо.
            let c = 1 - Self.smooth(0.3, 1, abs(x)), core = exp(-x * x * 22), v = Self.smooth(0, 0.14, y) * (1 - Self.smooth(0.45, 1, y))
            // Белый столб на светлом небе не виден, поэтому у сюрприза края темнее.
            return (veiled ? 1 - 1.9 * Self.smooth(0.3, 0.8, abs(x)) : core * 0.8, min(1, 0.7 * c + 0.3 * core) * v)
        }
        mist = Self.quad(p, "mist") { x, y in let r = x * x + (y * 2 - 1) * (y * 2 - 1); return (0.25, 0.8 * pow(max(0, 1 - r), 1.5)) }
        plate = g.surprise ? Plate(.surprise) : Plate(.genre(g.genre))
        super.init(); for e in [beam, mist, plate] { addChild(e) }
    }
    @available(*, unavailable) required init() { fatalError() }

    /// `at` - место арки на земле, `d` - метры до неё, `spread` - неуверенность поворота в градусах, `metres` - что написать.
    /// `strength` - насколько знак важен: 1 у арки, к которой бежим, меньше у остальных.
    /// `top` - верх арки над землёй, табличка сидит над ним, пока не упрётся в `limit`, а потом висит в проёме.
    func update(at: SIMD3<Float>, camera: SIMD3<Float>, distance d: Float, half: Float, top: Float, limit: Float, spread: Float, metres: Int?, strength: Float, dt: Float) {
        let to = SIMD3(at.x - camera.x, 0, at.z - camera.z), way = to / max(simd_length(to), 0.01), near = min(d, Self.far)
        position = SIMD3(camera.x, 0, camera.z) + way * near; orientation = simd_quatf(angle: atan2(-way.x, -way.z), axis: [0, 1, 0])
        let want = min(0.14, max(0.055, spread * 1.3 * .pi / 180)); wide += (want - wide) * (wide == 0 ? 1 : min(1, dt * 1.5))
        let away = Self.smooth(Self.clear, Self.full, d), haze = Self.smooth(38, 75, d)
        beam.isEnabled = away > 0.01; mist.isEnabled = haze > 0.01 && d < 135; plate.isEnabled = metres != nil && d > 9
        if beam.isEnabled {
            beam.scale = [2 * wide * near, 0.62 * near, 1]; beam.position = [0, camera.y - 0.012 * near + 0.31 * near, 0]
            beam.components.set(OpacityComponent(opacity: away * strength))
        }
        if mist.isEnabled {
            // Дымка прячет ноги арки: где именно она стоит, издали ещё неизвестно.
            mist.scale = [2.6 * (half + wide * near * 0.6), 0.05 * near, 1]; mist.position = [0, at.y + 0.012 * near, 2]
            mist.components.set(OpacityComponent(opacity: haze * strength * (1 - Self.smooth(112, 135, d))))
        }
        if let metres, plate.isEnabled {
            plate.show(metres)
            // Длинное имя мельче, иначе табличка шире пол-экрана.
            let letter = min(veiled ? 0.08 : Self.letter, max(0.046, Self.widest / plate.width)); plate.scale = .one * (letter * near); let high = d > Float(WorldScene.sight) ? limit : (at.y + top - camera.y) / d + letter * 0.7; lift += (min(limit, high) - lift) * (lift == 0 ? 1 : min(1, dt * 3))
            plate.position = [0, camera.y + lift * near, min(4, near * 0.12)]
            plate.components.set(OpacityComponent(opacity: Self.smooth(9, 14, d) * strength))
        }
    }
    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }

    private static var looks: [String: any RealityKit.Material] = [:]
    /// Прямоугольник с краской жанра. `at` получает x -1...1 и y 0...1 снизу вверх, отдаёт светлоту (меньше нуля - темнее основного цвета) и плотность.
    static func quad(_ p: RingPaint, _ kind: String, _ at: (Float, Float) -> (light: Float, alpha: Float)) -> ModelEntity {
        let key = kind + p.key
        if looks[key] == nil, let t = RingShader.picture(64, 128, { u, v in let c = at(u * 2 - 1, 1 - v); return SIMD4(p.main + (c.light < 0 ? p.main - p.groove : p.edge - p.main) * c.light, c.alpha) }) {
            var m = UnlitMaterial(applyPostProcessToneMap: false); m.color = .init(tint: .white, texture: .init(t)); m.blending = .transparent(opacity: .init(floatLiteral: 1)); m.writesDepth = false; m.faceCulling = .none; looks[key] = m
        }
        return ModelEntity(mesh: square, materials: [looks[key] ?? UnlitMaterial(color: .clear)])
    }
    private static let square = MeshResource.generatePlane(width: 1, height: 1)
}

/// Чёрная табличка высотой 1: жанр и метры. У сюрприза вместо жанра «?». Цифры - готовые сетки, поэтому смена метров кадр не задерживает.
@MainActor final class Plate: Entity {
    private static var meshes: [String: MeshResource] = [:]
    private static let ink = UnlitMaterial(color: UIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 1)), white = UnlitMaterial(color: .white)
    private static let size: CGFloat = 0.62, step: Float = 0.4, space: Float = 0.3, side: Float = 0.42
    private let rim: any RealityKit.Material, title: ModelEntity, back = ModelEntity(), edge = ModelEntity(), digits: [ModelEntity], unit: ModelEntity
    private var shown: Int?, length = -1
    /// Ширина при высоте 1.
    private(set) var width: Float = 1

    /// Что обещает табличка.
    enum Promise { case genre(Genre), surprise }
    init(_ p: Promise) {
        switch p { case .genre(let g): rim = UnlitMaterial(color: g.ring.paint.tint); title = Self.word(g.title); case .surprise: rim = Self.white; title = Self.word("?") }
        digits = (0..<4).map { _ in Self.word("0") }; unit = Self.word("m")
        super.init()
        edge.position.z = -0.03; for e in [edge, back, title, unit] + digits { addChild(e) }
        show(nil)
    }
    @available(*, unavailable) required init() { fatalError() }
    private static func mesh(_ key: String, _ make: () -> MeshResource) -> MeshResource { meshes[key] ?? { let m = make(); meshes[key] = m; return m }() }
    private static func glyphs(_ t: String) -> MeshResource { mesh(t) { .generateText(t, extrusionDepth: 0.001, font: .monospacedDigitSystemFont(ofSize: size, weight: .heavy)) } }
    private static func word(_ t: String) -> ModelEntity { let e = ModelEntity(mesh: glyphs(t), materials: [white]); e.position.z = 0.03; return e }
    /// Ставит слово левым краем в `x`, середина заглавной буквы на середине таблички.
    private static func set(_ e: ModelEntity, _ x: Float) { let b = e.model!.mesh.bounds; e.position.x = x - b.min.x; e.position.y = -glyphs("0").bounds.center.y }

    /// Метры на табличке. `nil` - только жанр.
    func show(_ metres: Int?) {
        let m = metres.map { min(9999, max(0, $0)) }; guard m != shown || length < 0 else { return }; shown = m
        let d = m.map { String($0).map(String.init) } ?? [], name = title.model!.mesh.bounds.extents.x + (m == nil ? 0 : Self.space)
        for (i, e) in digits.enumerated() { e.isEnabled = i < d.count; if i < d.count { e.model?.mesh = Self.glyphs(d[i]) } }
        // Цифры одной ширины, поэтому место каждой зависит только от их числа.
        let m0 = Self.glyphs("m").bounds.extents.x, w = Self.side * 2 + name + (d.isEmpty ? 0 : Float(d.count) * Self.step + 0.16 + m0), from = -w / 2 + Self.side
        for (i, e) in digits.enumerated() where i < d.count { let b = e.model!.mesh.bounds; e.position.x = from + name + (Float(i) + 0.5) * Self.step - b.center.x; e.position.y = -Self.glyphs("0").bounds.center.y }
        guard d.count != length else { return }; length = d.count; width = w
        Self.set(title, from); unit.isEnabled = !d.isEmpty; Self.set(unit, w / 2 - Self.side - m0)
        back.model = ModelComponent(mesh: Self.mesh("back \(w)") { .generatePlane(width: w, height: 1, cornerRadius: 0.5) }, materials: [Self.ink])
        edge.model = ModelComponent(mesh: Self.mesh("edge \(w)") { .generatePlane(width: w + 0.16, height: 1.16, cornerRadius: 0.58) }, materials: [rim])
    }
}
