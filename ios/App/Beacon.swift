import Core
import RealityKit
import UIKit

/// Табличка с жанром и метрами. На обелиске висит на уровне глаз, у арки - над сводом, между ними переезжает плавно.
@MainActor final class Beacon: Entity {
    /// Выше этого над глазами табличку закрывают верхние плашки экрана: с кнопками темпа и без них. Всё в долях расстояния, как и её высота.
    static let crowded: Float = 0.112, roomy: Float = 0.215
    private static let level: Float = 0.045, letter: Float = 0.06, widest: Float = 0.4
    private let plate: Plate, letter: Float
    private var lift: Float?

    init(_ g: Gate) {
        plate = g.surprise ? Plate(.surprise) : Plate(.genre(g.genre)); letter = g.surprise ? 0.08 : Self.letter
        super.init(); addChild(plate)
    }
    @available(*, unavailable) required init() { fatalError() }

    /// `at` - место арки на земле, `d` - метры до неё, `metres` - что написать, `nil` - таблички нет.
    /// `top` - верх арки над землёй, `nil` у обелиска. Табличка сидит над аркой, пока не упрётся в `limit`, а потом висит в проёме.
    func update(at: SIMD3<Float>, camera: SIMD3<Float>, distance d: Float, top: Float?, limit: Float, metres: Int?, strength: Float, dt: Float) {
        plate.isEnabled = metres != nil && d > 9; guard let metres, plate.isEnabled else { return }
        let to = SIMD3(at.x - camera.x, 0, at.z - camera.z), way = to / max(simd_length(to), 0.01), near = min(d, 90)
        position = SIMD3(camera.x, 0, camera.z) + way * near; orientation = simd_quatf(angle: atan2(-way.x, -way.z), axis: [0, 1, 0])
        plate.show(metres)
        // Длинное имя мельче, иначе табличка шире пол-экрана.
        let size = min(letter, max(0.046, Self.widest / plate.width)), want = min(limit, top.map { (at.y + $0 - camera.y) / d + size * 0.7 } ?? Self.level), from = lift ?? want
        let high = from + (want - from) * min(1, dt * 6); lift = high
        plate.scale = .one * (size * near); plate.position = [0, camera.y + high * near, min(4, near * 0.12)]
        plate.components.set(OpacityComponent(opacity: Self.smooth(9, 14, d) * strength))
    }
    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }

    private static var looks: [String: any RealityKit.Material] = [:]
    /// Прямоугольник с краской жанра. `at` получает x -1...1 и y 0...1 снизу вверх, отдаёт светлоту и плотность.
    static func quad(_ p: RingPaint, _ kind: String, _ at: (Float, Float) -> (light: Float, alpha: Float)) -> ModelEntity {
        let key = kind + p.key
        if looks[key] == nil, let t = RingShader.picture(64, 128, { u, v in let c = at(u * 2 - 1, 1 - v); return SIMD4(p.main + (p.edge - p.main) * c.light, c.alpha) }) {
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
