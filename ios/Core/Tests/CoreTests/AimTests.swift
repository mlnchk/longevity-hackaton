import Foundation
import Testing
@testable import Core

/// Голограмму открывают камерой: навёл и подержал.
struct AimTests {
    private let frame = 1 / 60.0
    private func seen(_ id: Int = 1, degrees: Double = 0, metres: Double = 15) -> Aim.Seen { .init(id: id, angle: degrees * .pi / 180, distance: metres) }
    /// Держит кадр столько секунд, отдаёт время открытия и номер.
    private func hold(_ aim: inout Aim, _ s: [Aim.Seen], for seconds: Double) -> (id: Int, at: Double)? {
        for i in 1...Int((seconds / frame).rounded()) { if let id = aim.look(at: s, dt: frame) { return (id, Double(i) * frame) } }; return nil
    }

    @Test func holdingTheCameraOnAHologramOpensItInSixTenthsOfASecond() {
        var aim = Aim(); let open = hold(&aim, [seen(7, degrees: 8)], for: 2)
        #expect(open?.id == 7); #expect(abs((open?.at ?? 0) - 0.6) < 0.05)
    }
    @Test func glancingPastAHologramDoesNotOpenIt() {
        var aim = Aim()
        for _ in 0..<10 { #expect(hold(&aim, [seen()], for: 0.3) == nil); #expect(hold(&aim, [], for: 0.5) == nil) }
    }
    @Test func hologramAtTheEdgeOfTheFrameOrTooFarStaysClosed() {
        var aim = Aim()
        #expect(hold(&aim, [seen(degrees: 14)], for: 3) == nil)
        #expect(hold(&aim, [seen(metres: 32)], for: 3) == nil)
    }
    @Test func shakingPhoneOnTheRunStillOpensTheHologram() {
        var aim = Aim(), open: Int?
        // На каждом шаге голограмма на десятую секунды вылетает из конуса.
        for step in 0..<8 where open == nil { _ = step; open = hold(&aim, [seen(4)], for: 0.25)?.id ?? hold(&aim, [seen(4, degrees: 20)], for: 0.05)?.id }
        #expect(open == 4)
    }
    @Test func neighbourInTheFrameDoesNotStealTheAim() {
        var aim = Aim(); _ = hold(&aim, [seen(1, degrees: 5), seen(2, degrees: 9)], for: 0.4)
        #expect(hold(&aim, [seen(1, degrees: 9), seen(2, degrees: 5)], for: 0.3)?.id == 1)
    }
    @Test func runnerLookingStraightAheadDoesNotOpenHologramsByTheRoad() {
        // Узкая дорожка: голограмма в 5,5 м сбоку. Бежит на неё с 45 м, камера смотрит вперёд или на голограмму.
        func run(turning: Bool) -> Int? {
            var aim = Aim(); for x in stride(from: 45.0, to: 1, by: -2.6 * frame) { let aside = atan2(5.5, x); if let id = aim.look(at: [.init(id: 3, angle: turning ? 0.05 : aside, distance: hypot(x, 5.5), aside: aside)], dt: frame) { return id } }; return nil
        }
        #expect(run(turning: false) == nil); #expect(run(turning: true) == 3)
    }
    @Test func frozenFrameDoesNotOpenAHologram() {
        var aim = Aim(); #expect(aim.look(at: [seen()], dt: 3) == nil)
    }
}
