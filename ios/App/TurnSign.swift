import Core
import RealityKit
import UIKit

/// Начало координат на дороге. Бегун подходит со стороны +Z, прямо — вдоль −Z.
@MainActor final class TurnSign: Entity {
    enum Direction { case left, right, straight, uTurn }

    private static var arrows: [Direction: TextureResource] = [:]
    private static var names: [Genre: MeshResource] = [:]

    init(direction: Direction, genre: Genre? = nil) {
        super.init()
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

        if let genre { addName(genre) }
    }

    @available(*, unavailable) required init() { fatalError() }

    private func addName(_ genre: Genre) {
        let mesh = Self.names[genre] ?? MeshResource.generateText(
            genre.title, extrusionDepth: 0.002, font: .systemFont(ofSize: 1, weight: .heavy))
        Self.names[genre] = mesh
        let ink = UnlitMaterial(color: .black)
        let text = ModelEntity(mesh: mesh, materials: [ink])
        let scale = min(0.56, 3.3 / mesh.bounds.extents.x)
        text.scale = .one * scale
        text.position = [0, 3.2, 0.02] - mesh.bounds.center * scale
        addChild(text)

        let width = mesh.bounds.extents.x * scale + 0.44
        for inset: Float in [0, 0.08] {
            let plate = MeshResource.generatePlane(width: width - 2 * inset, height: 0.88 - 2 * inset,
                                                   cornerRadius: 0.3 - inset)
            let board = ModelEntity(mesh: plate, materials: [inset == 0 ? ink : UnlitMaterial(color: genre.uiColor)])
            board.position = [0, 3.2, inset / 8]
            addChild(board)
        }
    }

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
            case .uTurn:
                path.move(to: CGPoint(x: 446, y: 446))
                line(446, 212)
                path.addArc(withCenter: CGPoint(x: 272, y: 212), radius: 174,
                            startAngle: 0, endAngle: -.pi, clockwise: false)
                line(98, 302); line(38, 302); line(150, 464); line(262, 302); line(202, 302); line(202, 212)
                path.addArc(withCenter: CGPoint(x: 272, y: 212), radius: 70,
                            startAngle: -.pi, endAngle: 0, clockwise: true)
                line(342, 446)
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
