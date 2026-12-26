import Foundation
import Testing
@testable import Core

/// Что онбординг понял из движений: все распознаватели слушают одни и те же отсчёты.
func watch(_ moves: [Rehearsal.Move], bias: Double = 0.006, seed: UInt64 = 1) -> (steps: StepCounter, squats: SquatCounter, turn: TurnMeter) {
    var a = StepCounter(), b = SquatCounter(), c = TurnMeter()
    for s in Rehearsal(moves, bias: bias, seed: seed).samples { _ = a.feed(s); _ = b.feed(s); c.feed(s) }
    return (a, b, c)
}

/// Чем чаще шаг, тем он резче: от ленивого шарканья до бега на месте.
@Test(arguments: [(80.0, 0.12), (80, 0.25), (100, 0.12), (100, 0.35), (125, 0.12), (125, 0.45), (150, 0.2), (150, 0.7), (175, 0.25), (175, 1)]) func steppingInPlaceGivesItsCadenceAndNoSquats(cadence: Double, power: Double) {
    let r = watch([.still(1), .steps(12, cadence: cadence, power: power), .still(1)])
    #expect(abs(r.steps.cadence - cadence) < cadence * 0.03); #expect(abs(Double(r.steps.count) - cadence / 5) <= 2)
    #expect(r.steps.walked > 10); #expect(r.squats.count == 0); #expect(r.turn.progress < 0.1)
}
@Test(arguments: [1.3, 2, 3], [0.28, 0.4, 0.55]) func eachSquatCountsOnce(seconds: Double, depth: Double) {
    #expect(watch([.still(1), .squat(seconds, depth: depth), .still(3)]).squats.count == 1)
    // Подряд без остановки и с паузой между ними.
    #expect(watch([.still(1), .squat(seconds, depth: depth), .squat(seconds, depth: depth), .squat(seconds, depth: depth), .still(2)]).squats.count == 3)
    #expect(watch([.still(1), .squat(seconds, depth: depth), .still(0.8), .squat(seconds, depth: depth), .still(2)]).squats.count == 2)
}
@Test func squatIsHeardBeforeThePersonFullyStandsUp() {
    var c = SquatCounter(), at: Double?
    for s in Rehearsal([.still(1), .squat(2), .still(1)]).samples where c.feed(s) { at = s.t }
    #expect((2.4...3.0).contains(at ?? 0))
}
@Test func holdingTheSquatAtTheBottomStillCountsOnce() {
    let half = Rehearsal([.still(1), .squat(2)]).samples, low = half.prefix(200), rise = half.suffix(100)
    let hold = Rehearsal([.still(1)], from: 2).samples; var c = SquatCounter()
    for s in low + hold { _ = c.feed(s) }
    #expect(c.count == 0); #expect(c.moving)
    for var s in rise { s.t += 1; _ = c.feed(s) }
    #expect(c.count == 1)
}
@Test func squatAfterSteppingIsNotLost() { #expect(watch([.steps(10, cadence: 115), .still(0.5), .squat(), .still(1)]).squats.count == 1) }
@Test(arguments: [1.0, -1]) func fullTurnEitherWayIsAccepted(side: Double) {
    #expect(watch([.still(1), .turn(8, turns: side), .still(1)]).turn.done)
    // Пол-оборота туда и обратно - это не круг.
    #expect(!watch([.turn(4, turns: 0.5 * side), .turn(4, turns: -0.5 * side), .turn(4, turns: 0.5 * side)]).turn.done)
}
@Test(arguments: [UInt64(1), 2, 3], [0.0, 0.015, -0.015]) func standingStillStartsNothing(seed: UInt64, bias: Double) {
    let r = watch([.still(60)], bias: bias, seed: seed)
    #expect(r.steps.count == 0); #expect(r.squats.count == 0); #expect(r.turn.progress < 0.02)
}
@Test func tappingTheRingWorksInsteadOfSteps() {
    var c = StepCounter(); for i in 0..<10 { c.tap(at: Double(i) * 0.5) }
    #expect(abs(c.cadence - 120) < 1)
}
@Test func recordedMovesReplayTheSame() {
    let s = Rehearsal([.still(1), .squat(), .still(1)]).samples; var c = SquatCounter()
    for x in s.compactMap({ MotionSample(csv: $0.csv) }) { _ = c.feed(x) }
    #expect(c.count == 1); #expect(MotionSample(csv: MotionSample.header) == nil)
}
@Test func livelierSteppingSetsAFasterUsualPaceWithinBeginnerRange() {
    #expect(usualPace(cadence: 90) < usualPace(cadence: 120)); #expect(usualPace(cadence: 120) < usualPace(cadence: 165))
    for c in [40.0, 100, 170, 260] { #expect((1.7...2.5).contains(usualPace(cadence: c))) }
}
