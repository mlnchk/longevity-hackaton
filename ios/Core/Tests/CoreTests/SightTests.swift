import Foundation
import simd
import Testing
@testable import Core

private func arch(_ p: P2) -> Gate { Gate(id: 2, position: p, direction: 0, width: 9, genre: .funk, surprise: false, leadsTo: 1) }
/// Идёт по ломаной шагом и пишет, на каком метре вид сменился. Первая запись - что видно со старта.
private func walk(_ line: [P2], to g: Gate, on n: PathNetwork) -> [(at: Double, clear: Bool)] {
    var s = Sight(), out: [(at: Double, clear: Bool)] = []; let all = metres(line)
    for m in stride(from: 0, through: all, by: 0.5) {
        let p = Run.point(line, at: m); s.look(at: g, from: p, road: n.reach(from: p).distance(to: g.position), on: n, time: m / 2.5)
        if out.last?.clear != s.clear { out.append((m, s.clear)) }
    }
    return out
}

@Test func archDownAStraightStreetIsSeenFromAHundredMetres() throws {
    let n = try town([[.zero, P2(400, 0)]]), seen = walk([.zero, P2(290, 0)], to: arch(P2(300, 0)), on: n)
    #expect(seen.map(\.clear) == [false, true]); #expect(abs(300 - seen[1].at - 105) < 3, "появилась за \(300 - seen[1].at) м")
}
@Test func archAroundTheCornerIsSeenOnlyAfterTheTurn() throws {
    // До угла 100 м, арка в 40 м за ним.
    let n = try town([[.zero, P2(100, 0), P2(100, 200)]]), g = arch(P2(100, 40)), seen = walk([.zero, P2(100, 0), P2(100, 35)], to: g, on: n)
    #expect(seen.map(\.clear) == [false, true]); #expect(abs(seen[1].at - 100) < 6, "появилась на \(seen[1].at) м, угол на 100")
}
@Test func archBehindTheHousesOfTheNextStreetIsNotSeen() throws {
    let n = try town([[.zero, P2(200, 0), P2(200, 40), P2(0, 40)]])
    #expect(walk([P2(0, 0), P2(120, 0)], to: arch(P2(60, 40)), on: n).map(\.clear) == [false])
}
@Test func nearestTwentyFiveMetresAlwaysShowTheArch() throws {
    let n = try town([[.zero, P2(100, 0), P2(100, 200)]]), g = arch(P2(100, 14)); var s = Sight()
    s.look(at: g, from: P2(90, 0), road: 24, on: n, time: 0); #expect(s.clear)
}
@Test func shakyGpsAtTheEdgeOfSightDoesNotMakeTheArchBlink() throws {
    let n = try town([[.zero, P2(400, 0)]]), g = arch(P2(300, 0)); var s = Sight(), r = SeededRandom(5), changes = 0
    for i in 0..<400 { let p = P2(195 + .random(in: -4...4, using: &r), .random(in: -6...6, using: &r)), was = s.clear; s.look(at: g, from: p, road: 300 - p.x, on: n, time: Double(i) / 4); if i > 0, was != s.clear { changes += 1 } }
    #expect(changes <= 1)
}
@Test func hologramAroundTheCornerIsSeenOnlyAfterTheTurn() throws {
    // До угла 100 м, голограмма в 30 м за ним, в 7 м от дороги.
    let n = try town([[.zero, P2(100, 0), P2(100, 200)]]), h = Hologram(id: 1, position: P2(93, 30), meme: 0, side: .pi); var s = Sight(), seen: [Double] = []
    for m in stride(from: 60.0, through: 110, by: 0.5) { s.look(at: h, from: Run.point([.zero, P2(100, 0), P2(100, 200)], at: m), on: n, time: m / 2.5); if s.clear { seen.append(m) } }
    let first = try #require(seen.first); #expect(first > 88 && first < 104, "появилась на \(first) м, угол на 100")
}
