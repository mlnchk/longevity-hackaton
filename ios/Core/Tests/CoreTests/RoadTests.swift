import Foundation
import simd
import Testing
@testable import Core

/// Сворачивает на дорогу развилки и идёт прямо, пока она не кончится или не наберётся `far` метров.
func turn(onto e: Fork.Exit, of f: Fork, _ n: PathNetwork, far: Double) -> [P2] {
    guard let w = n.playable.first(where: { $0.id == e.way }), let k = w.nodes.firstIndex(of: f.id) else { return [] }
    let next = [k + 1, k - 1].filter { w.points.indices.contains($0) }.min { a, b in func off(_ i: Int) -> Double { let d = w.points[i] - f.position; return abs(angleDiff(atan2(d.y, d.x), e.direction)) }; return off(a) < off(b) }!
    var line = [f.position], way = w, at = next, step = next - k, left = far
    while left > 0 {
        let p = way.points[at], d = simd_distance(line.last!, p); line.append(p); left -= d
        if way.points.indices.contains(at + step) { at += step; continue }
        // Дорога кончилась: дальше туда, где прямее всего.
        let u = simd_normalize(p - line[line.count - 2] + P2(1e-9, 0)), node = way.nodes[at]; var best: (w: Way, at: Int, step: Int, k: Double)?
        for o in n.playable where o.id != way.id { for i in o.nodes.indices where o.nodes[i] == node { for s in [1, -1] where o.points.indices.contains(i + s) {
            let c = simd_dot(simd_normalize(o.points[i + s] - p + P2(1e-9, 0)), u); if c > (best?.k ?? 0.2) { best = (o, i + s, s, c) }
        } } }
        guard let b = best else { break }; way = b.w; at = b.at; step = b.step
    }
    return line
}
func metres(_ l: [P2]) -> Double { zip(l, l.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }
/// Первая арка на этом пути.
func meet(_ line: [P2], in run: Run) -> (gate: Gate, at: Double)? {
    var r = run; let all = metres(line)
    for s in stride(from: 0, through: all, by: 1) { if let g = r.move(to: Run.point(line, at: s), dt: 0.5).first(where: { !$0.isRare }) { return (g, s) } }
    return nil
}
/// Тот же квартал, но загружены только дороги ближе `radius` метров от центра.
func clip(_ radius: Double) throws -> Data {
    let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "chiangmai-old-city.json"), pr = Projection(origin: oldCity)
    var all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: u)) as? [String: Any])
    all["elements"] = (all["elements"] as! [[String: Any]]).filter { e in (e["geometry"] as? [[String: Double]] ?? []).contains { simd_length(pr.meters(GeoPoint(lat: $0["lat"]!, lon: $0["lon"]!))) < radius } }
    return try JSONSerialization.data(withJSONObject: all)
}
