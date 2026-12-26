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

/// Места голограмм на всей карте. Намечены вместе с миром, догруженная карта только добавляет новые.
struct Holograms: Sendable {
    /// `road` - место на дороге, напротив которого стоит голограмма.
    struct Place: Sendable { let road: P2; fileprivate(set) var now: Hologram; fileprivate(set) var opened: Double? }
    private(set) var places: [Place] = []
    private var bag: [Int] = [], random: SeededRandom

    /// Метры между соседними по прямой, до арок, до старта и от края дороги.
    static let apart = 76.0, clear = 40.0, quiet = 60.0, off = 4.0
    /// Открытая сменяется, когда бегун пробежал после неё столько метров.
    static let fresh = 150.0

    init(seed: UInt64) { random = SeededRandom(seed &+ 7) }

    private static func half(_ k: Way.Kind) -> Double { switch k { case .path: 1.5; case .street: 3; case .road: 3.5; case .tertiary: 4.5; default: 8 } }

    mutating func grow(_ net: PathNetwork, arches: [P2], start: P2) {
        var spots: [(d: Double, p: P2, u: P2, off: Double)] = []
        for w in net.playable where w.length > 20 { for s in stride(from: 6.0, to: w.length - 5, by: 8) {
            let p = Run.point(w.points, at: s), v = Run.point(w.points, at: s + 5) - Run.point(w.points, at: s - 5); guard simd_length(v) > 9 else { continue }
            // Лево и право не зависят от того, с какого конца нарисована дорога.
            let u = simd_normalize(v); spots.append((simd_distance(p, start), p, u.x < 0 || u.x == 0 && u.y < 0 ? -u : u, Self.half(w.kind) + Self.off))
        } }
        let roads = net.playable + net.majors
        for s in spots.sorted(by: { ($0.d, $0.p.x, $0.p.y) < ($1.d, $1.p.x, $1.p.y) }) {
            guard s.d >= Self.quiet + 10, !places.contains(where: { simd_distance($0.road, s.p) < Self.apart }) else { continue }
            // Сторона чередуется: не та, что у ближайшей соседней.
            let left = P2(-s.u.y, s.u.x), last = places.min { simd_distance($0.road, s.p) < simd_distance($1.road, s.p) }, turn = last.map { simd_dot($0.now.position - $0.road, left) > 0 } ?? (random.unit() < 0.5)
            for n in turn ? [-left, left] : [left, -left] {
                let q = s.p + n * s.off
                guard !arches.contains(where: { simd_distance($0, q) < Self.clear }), roads.allSatisfy({ w in net.nearest(q, in: [w], within: Self.half(w.kind) + 2.9) == nil }), !net.buildings.contains(where: { Self.inside(q, $0) }) else { continue }
                let id = places.count * 1000; places.append(Place(road: s.p, now: Hologram(id: id, position: q, meme: draw(near: s.p), side: atan2(n.y, n.x)))); break
            }
        }
    }
    /// Следующая картинка из перемешанной колоды: не такая, как у шести соседних.
    private mutating func draw(near p: P2, not old: Int? = nil) -> Int {
        let taken = Set(places.sorted { simd_distance($0.road, p) < simd_distance($1.road, p) }.prefix(6).map(\.now.meme) + (old.map { [$0] } ?? []))
        if !bag.contains(where: { !taken.contains($0) }) { bag += Array(0..<Hologram.memes).shuffled(using: &random) }
        return bag.remove(at: bag.firstIndex { !taken.contains($0) }!)
    }
    mutating func open(_ id: Int, at metres: Double) { if let k = places.firstIndex(where: { $0.now.id == id }) { places[k].opened = metres } }
    /// Бегун ушёл от открытой голограммы: на её месте встаёт следующая.
    mutating func renew(_ p: P2, at metres: Double) {
        for k in places.indices { guard let t = places[k].opened, metres - t >= Self.fresh, simd_distance(places[k].road, p) > 50 else { continue }
            let h = places[k].now; places[k].now = Hologram(id: h.id + 1, position: h.position, meme: draw(near: places[k].road, not: h.meme), side: h.side); places[k].opened = nil
        }
    }
    private static func inside(_ p: P2, _ line: [P2]) -> Bool {
        var hit = false; for (a, b) in zip(line, line.dropFirst()) where (a.y > p.y) != (b.y > p.y) && p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) { hit.toggle() }; return hit
    }
}
