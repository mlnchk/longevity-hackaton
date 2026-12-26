import Foundation
import simd

/// Мем-голограмма у дороги. На карте её нет: чтобы открыть, нужно навести камеру.
public struct Hologram: Identifiable, Sendable {
    /// Открытую голограмму, от которой бегун ушёл, на том же месте сменяет новая: номер и картинка у неё другие.
    public let id: Int, position: P2
    /// Номер картинки, 0..<10.
    public let meme: Int
    /// Куда от дороги она стоит, в радианах. Лицом к дороге - в обратную сторону.
    public let side: Double

    public static let memes = 10
}

/// Ближайшая неоткрытая голограмма впереди.
public struct HologramAhead: Sendable {
    public enum Side: Sendable { case left, right, ahead }
    public let hologram: Hologram
    /// Метры по дороге.
    public let distance: Double
    /// С какой стороны от бегуна, если смотреть по ходу бега.
    public let side: Side
}
