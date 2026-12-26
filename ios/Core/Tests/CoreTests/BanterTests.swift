import Foundation
import Testing
@testable import Core

/// Настоящие реплики из приложения.
func remarks() throws -> [Remark] {
    let u = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../App/Resources/samantha/lines.json")
    return try JSONDecoder().decode([Remark].self, from: Data(contentsOf: u))
}
@Test func samanthaTalksAboutWhatSheSeesAndNeverRepeatsHerself() throws {
    var b = Banter(try remarks(), seed: 3), said: [Remark] = []
    for i in 0..<200 { b.notice(i % 3 == 0 ? ["cat", "bed"] : ["bed", "window"]); if let r = b.next(waiting: Double(i) * 8) { said.append(r) } }
    #expect(Set(said.map(\.id)).count == said.count); #expect(said.first?.tag == "cat")
    // Один предмет дважды подряд не обсуждаем. «Ты ещё дома?» звучит и тогда, когда остальные реплики кончились.
    for (a, b) in zip(said, said.dropFirst()) { #expect(a.tag != b.tag || a.tag == "any" || a.tag == "home") }
    #expect(said.filter { $0.tag == "home" }.map(\.id) == (1...5).map { "home-\($0)" })
    #expect(said.allSatisfy { ["cat", "bed", "window", "any", "home"].contains($0.tag) })
}
@Test func atTheDoorSheRemembersTheRoomSheJustSaw() throws {
    var b = Banter(try remarks(), seed: 5); b.notice(["sofa", "plant"]); b.notice(["cat"])
    // Телефон опустили, в кадре пол.
    b.notice([]); let said = (0..<3).compactMap { _ in b.next(waiting: 0)?.tag }
    #expect(said.first == "cat"); #expect(Set(said) == ["cat", "sofa", "plant"])
    // Через пару минут та комната уже не к месту.
    var late = Banter(try remarks(), seed: 5); late.notice(["sofa"]); for _ in 0..<30 { late.notice([]) }
    #expect(late.next(waiting: 0)?.tag == "any")
}
@Test func withPeopleInFrameSheLeavesTheRoomAlone() throws {
    var b = Banter(try remarks(), seed: 2); b.notice(["cat", "clothes"]); b.notice(["clothes"], people: true)
    #expect((0..<4).compactMap { _ in b.next(waiting: 0) }.allSatisfy { $0.tag == "any" })
}
@Test func withoutCameraSheStillHasSomethingToSay() throws {
    var b = Banter(try remarks(), seed: 1); let said = (0..<8).compactMap { b.next(waiting: Double($0) * 10) }
    #expect(said.count >= 6); #expect(said.allSatisfy { $0.tag == "any" || $0.tag == "home" })
}
@Test func everyThingAndEveryMomentHasALine() throws {
    let tags = Set(try remarks().map(\.tag))
    #expect(Banter.things.subtracting(tags).isEmpty)
    #expect(Set(["hello", "pace", "paced", "squat", "squatted", "turn", "turned", "home", "any", "street"]).subtracting(tags).isEmpty)
}
@Test func walkingOutIsNoticedAndGPSJumpsAtHomeAreNot() {
    /// Вышел: точный GPS и 60 м пути.
    var out = OutsideJudge(); for i in 0..<30 { out.fix(P2(Double(i) * 2, 0), accuracy: i < 5 ? 25 : 8) }
    #expect(out.outside)
    /// Камера видит улицу, GPS средний.
    var seen = OutsideJudge(); for i in 0..<20 { seen.fix(P2(Double(i) * 2, 0), accuracy: 20); if i % 5 == 0 { seen.saw(outdoors: true) } }
    #expect(seen.outside)
    /// Дома точка прыгает на 40 м, а камера видит комнату.
    var home = OutsideJudge(); for i in 0..<60 { home.fix(P2(i % 7 < 4 ? 40 : 0, 0), accuracy: 28); if i % 5 == 0 { home.saw(outdoors: false) } }
    #expect(!home.outside)
    /// Балкон: небо в кадре, но никто никуда не ушёл.
    var balcony = OutsideJudge(); for _ in 0..<60 { balcony.fix(P2(3, 1), accuracy: 9); balcony.saw(outdoors: true) }
    #expect(!balcony.outside)
}
