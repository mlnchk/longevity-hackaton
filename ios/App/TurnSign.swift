import Core
import RealityKit
import UIKit

/// Начало координат на дороге. Бегун подходит со стороны +Z, прямо — вдоль −Z.
@MainActor final class TurnSign: Entity {
    enum Direction { case left, right, straight }

    private static var arrows: [Direction: TextureResource] = [:]
    private let plate: Plate

    /// `genre` нет, если за этим выходом сюрприз: указатель белый, на табличке «?».
    init(direction: Direction, genre: Genre?) {
        plate = Plate(genre.map(Plate.Promise.genre) ?? .surprise)
        super.init()
        plate.scale = .one * 0.85; plate.position = [0, 3.15, 0.05]; addChild(plate)
        guard let texture = Self.arrow(direction) else { return }
        let tint = genre?.uiColor ?? .white
        var paint = UnlitMaterial()
        paint.color = .init(tint: tint, texture: .init(texture))
        paint.blending = .transparent(opacity: .init(floatLiteral: 1))

        let sign = ModelEntity(mesh: .generatePlane(width: 2, height: 2), materials: [paint])
        sign.position.y = 1.65
        addChild(sign)

        // В перспективе разметка вдоль дороги сильно сжимается.
        let road = ModelEntity(mesh: .generatePlane(width: 1.9, height: 4.8), materials: [paint])
        road.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        road.position = [0, 0.035, 2.5]
        addChild(road)
    }

    @available(*, unavailable) required init() { fatalError() }
    /// Сколько от развилки до арки, если свернуть сюда.
    func show(_ metres: Int) { plate.show(metres) }

    /// Белую стрелку с чёрным контуром можно тонировать без перекраски контура.
    private static func arrow(_ direction: Direction) -> TextureResource? {
        if let texture = arrows[direction] { return texture }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format).image { ctx in
            let path = UIBezierPath()
            func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
            switch direction {
            case .straight:
                path.move(to: CGPoint(x: 256, y: 42))
                line(436, 232); line(316, 232); line(316, 462)
                line(196, 462); line(196, 232); line(76, 232)
            case .left, .right:
                if direction == .right {
                    ctx.cgContext.translateBy(x: 512, y: 0)
                    ctx.cgContext.scaleBy(x: -1, y: 1)
                }
                path.move(to: CGPoint(x: 42, y: 202))
                line(222, 40); line(222, 145); line(438, 145); line(438, 460)
                line(324, 460); line(324, 259); line(222, 259); line(222, 364)
            }
            path.close()
            path.lineJoinStyle = .round
            path.lineWidth = 64
            UIColor.black.setStroke()
            path.stroke()
            UIColor.white.setFill()
            path.fill()
        }
        guard let cg = image.cgImage else { return nil }
        let texture = try? TextureResource(image: cg, options: .init(semantic: .color))
        arrows[direction] = texture
        return texture
    }
}
