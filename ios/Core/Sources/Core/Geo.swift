import Foundation
import simd

/// Точка на местности в метрах: x на восток, y на север.
public typealias P2 = SIMD2<Double>

public struct GeoPoint: Codable, Hashable, Sendable {
    public var lat, lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

/// Плоская проекция вокруг начальной точки. На радиусе пары километров ошибка меньше сантиметров.
public struct Projection: Sendable {
    public let origin: GeoPoint
    private let mLat = 111_132.95, mLon: Double
    public init(origin: GeoPoint) { self.origin = origin; mLon = 111_319.49 * cos(origin.lat * .pi / 180) }
    public func meters(_ g: GeoPoint) -> P2 { P2((g.lon - origin.lon) * mLon, (g.lat - origin.lat) * mLat) }
    public func geo(_ p: P2) -> GeoPoint { GeoPoint(lat: origin.lat + p.y / mLat, lon: origin.lon + p.x / mLon) }
}

public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var s: UInt64
    public init(_ seed: UInt64) { s = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Кратчайшая разница углов в радианах.
public func angleDiff(_ a: Double, _ b: Double) -> Double { atan2(sin(a - b), cos(a - b)) }
