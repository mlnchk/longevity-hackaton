import Testing
@testable import Core

/// Двигает время и возвращает, насколько тише стала полоса речи.
private func wait(_ r: inout VoiceRoom, _ seconds: Double) -> Double { for _ in 0..<Int((seconds * 100).rounded()) { r.step(0.01) }; return r.speech }

@Test func musicMakesRoomBeforeTheFirstWordAndKeepsTheKick() {
    var r = VoiceRoom(); r.set(true); #expect(wait(&r, 0.21) <= -9); #expect(r.all >= -4, "бочка и бас остаются")
}
@Test func musicDoesNotSurfaceBetweenTwoPhrases() {
    var r = VoiceRoom(); r.set(true); let deep = wait(&r, 2); r.set(false); #expect(wait(&r, 0.45) == deep); r.set(true); #expect(wait(&r, 1) == deep)
    r.set(false); #expect(wait(&r, 0.8) > deep && r.speech < 0, "возвращается мягко"); #expect(wait(&r, 0.5) == 0 && r.all == 0)
}
@Test func answeringTheMicrophoneNeedsTheMusicFurtherAwayAndThenItReturnsUnderTheVoice() {
    var r = VoiceRoom(); r.set(true); _ = wait(&r, 1); let voice = r.all; r.set(true, for: .microphone); _ = wait(&r, 1); #expect(r.all < voice - 6)
    r.set(false, for: .microphone); _ = wait(&r, 2); #expect(r.all == voice); r.set(false); #expect(wait(&r, 2) == 0)
}
