import Foundation
import simd
import Testing
@testable import Core

private func fresh(_ n: PathNetwork, _ start: P2 = .zero) -> Run { Run(network: n, seed: 1, start: start, genres: trio) }
/// Бежит по ломаной, открывает всё, мимо чего пробегает, и записывает, что и с какой стороны.
private func collect(_ r: inout Run, _ line: [P2], open: Bool = true) -> [(hologram: Hologram, side: HologramAhead.Side)] {
    var out: [(hologram: Hologram, side: HologramAhead.Side)] = []
    for s in stride(from: 0, through: metres(line), by: 1) {
        _ = r.move(to: Run.point(line, at: s), dt: 0.4)
        if let h = r.hologram, h.distance < 12, out.last?.hologram.id != h.hologram.id { out.append((h.hologram, h.side)); if open { r.open(h.hologram.id) } }
    }
    return out
}

@Test(arguments: ["старый город", "кампус"]) func hologramsStandBesideTheRoadAwayFromArchesAndTheStart(name: String) throws {
    let n = name == "кампус" ? try park() : try block(), r = fresh(n, P2(-20, 0)), arches = r.world.arches.map(\.position) + r.world.solos.map(\.position)
    #expect(r.holograms.count > 10); #expect(Set(r.holograms.map(\.id)).count == r.holograms.count); #expect(Set(r.holograms.map(\.meme)) == Set(0..<10))
    for h in r.holograms {
        #expect(arches.allSatisfy { simd_distance($0, h.position) >= 40 }); #expect(simd_distance(h.position, r.start) >= 60)
        let road = try #require(n.nearest(h.position, in: n.playable, within: 20)); #expect((4...15).contains(road.distance), "на обочине, а не на дороге: \(road.distance) \(String(describing: n.kinds[road.way]))")
    }
}
@Test func hologramsAlternateSidesAndPicturesAlongAStreet() throws {
    var r = fresh(try town([long])); let met = collect(&r, [.zero, P2(1450, 0)])
    #expect(met.count >= 4); for (a, b) in zip(met, met.dropFirst()) { #expect(a.side != b.side); #expect(a.hologram.meme != b.hologram.meme) }
}
@Test func hologramOnTheLeftIsOnTheRightOnTheWayBack() throws {
    let n = try town([long]); var r = fresh(n); let met = collect(&r, [.zero, P2(700, 0)], open: false), first = try #require(met.first); #expect(first.side != .ahead)
    #expect(first.side == (first.hologram.position.y > 0 ? .left : .right))
    let x = first.hologram.position.x; r = fresh(n); _ = collect(&r, [.zero, P2(x - 60, 0)], open: false); #expect(r.hologram == nil, "дальше 45 м")
    _ = collect(&r, [P2(x - 60, 0), P2(x - 30, 0)], open: false); #expect(r.hologram?.hologram.id == first.hologram.id); #expect(abs(r.hologram!.distance - 30) < 6)
    _ = collect(&r, [P2(x - 30, 0), P2(x + 20, 0)], open: false); #expect(r.hologram?.hologram.id != first.hologram.id, "осталась за спиной")
    let back = collect(&r, [P2(x + 20, 0), P2(x + 40, 0), P2(x - 5, 0)], open: false).filter { $0.hologram.id == first.hologram.id }; #expect(back.map(\.side) == [first.side == .left ? .right : .left])
}
@Test func openedHologramDoesNotOpenAgain() throws {
    var r = fresh(try town([long])); let h = try #require(collect(&r, [.zero, P2(700, 0)], open: false).first?.hologram), x = h.position.x
    r = fresh(try town([long])); _ = collect(&r, [.zero, P2(x - 20, 0)], open: false)
    let once = r.open(h.id); #expect(once); #expect(r.hologram == nil); let twice = r.open(h.id), wrong = r.open(-5); #expect(!twice); #expect(!wrong); #expect(r.hologramsOpened == 1)
    #expect(r.isOpen(h.id)); _ = r.move(to: P2(x - 19, 0), dt: 0.4); #expect(r.hologram?.hologram.id != h.id)
}
@Test func everyLapOfAStadiumShowsAnotherPicture() throws {
    func half(_ x: Double, _ a: Double) -> [P2] { (0...10).map { let t = a + Double($0) / 10 * .pi; return P2(x + 36.5 * cos(t), 36.5 * sin(t)) } }
    var c = half(42, -.pi / 2) + half(-42, .pi / 2); c.append(c[0]); var r = fresh(try town([c]), c[0]), laps: [[Int]] = []
    for _ in 0..<5 { laps.append(collect(&r, c).map(\.hologram.meme)) }
    #expect(laps.allSatisfy { (1...2).contains($0.count) }); #expect(zip(laps, laps.dropFirst()).allSatisfy { $0 != $1 }); let all = laps.flatMap { $0 }; #expect(zip(all, all.dropFirst()).allSatisfy { $0 != $1 }); #expect(r.hologramsOpened == all.count)
}
@Test func hologramsStayWhereTheyWereWhenRoadsArrive() throws {
    var r = Run(network: try PathNetwork(json: clip(230), origin: oldCity), seed: 3, start: P2(-20, 0), genres: trio); let before = r.holograms; r.adopt(try block())
    #expect(r.holograms.count > before.count); for (a, b) in zip(before, r.holograms) { #expect(a.id == b.id && a.position == b.position && a.meme == b.meme) }
}
@Test(arguments: ["старый город", "кампус"]) func wanderingRunnerFindsAHologramEveryFewHundredMetres(name: String) throws {
    let city = name != "кампус", n = city ? try block() : try park(); var found = 0, run = 0.0
    for k: UInt64 in 0..<12 { var me = Wanderer(n, near: P2(Double(k % 4) * 40 - 60, 0), seed: k, edge: city ? 340 : 850, straight: 0.7), r = Run(network: n, seed: k, start: me.position, genres: trio)
        while r.distance < 3000 { me.advance(1); _ = r.move(to: me.position, dt: 0.4); if let h = r.hologram, h.distance < 12 { r.open(h.hologram.id) } }; found += r.hologramsOpened; run += r.distance }
    print("\(name): голограмма каждые \(Int(run / Double(max(1, found)))) м"); #expect((230...500).contains(run / Double(max(1, found))))
}
