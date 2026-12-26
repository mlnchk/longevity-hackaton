import Foundation
import Testing
@testable import Core

/// След пробежки из отрезков: жанр, секунды, метры. Между отрезками арка.
private func log(_ parts: [(Genre, seconds: Double, metres: Double)]) -> (log: RunLog, end: Double) {
    var l = RunLog(), t = 0.0, d = 0.0
    for (i, p) in parts.enumerated() { for _ in 0..<Int(p.seconds) { _ = l.add(.init(time: t, position: .zero, genre: p.0, distance: d, moving: t, gates: i), origin: GeoPoint(lat: 0, lon: 0)); t += 1; d += p.metres / p.seconds } }
    return (l, t)
}
@Test func runIsCutAtEveryArchAndNothingIsLost() {
    let (l, end) = log([(.funk, 120, 300), (.hyperpop, 100, 300), (.hyperpop, 90, 300)]), s = l.sections(until: end)
    #expect(s.map(\.genre) == [.funk, .hyperpop, .hyperpop]); #expect(s.map(\.duration) == [120, 100, 90])
    #expect(abs(s[1].pace! - 333) < 2); #expect(RunLog.fastest(s) == 2); #expect(RunLog().sections(until: 5).isEmpty)
}
/// Соло-арка жанр не меняет: столбик один, хотя пройденных арок стало больше. И после чтения записи с телефона тоже.
@Test func soloArchDoesNotCutTheSection() {
    var l = RunLog(), text = ""; for t in 0..<200 { text += l.add(.init(time: Double(t), position: .zero, genre: .funk, distance: Double(t) * 3, moving: 0, gates: t < 50 ? 0 : t < 120 ? 1 : 2, drops: t < 120 ? 0 : 1), origin: GeoPoint(lat: 0, lon: 0)) }
    let back = RunLog(text: text); #expect(back.sections(until: 200).map(\.duration) == [120, 80]); #expect(back.points.last?.gates == 2)
}
/// Срезал мимо арки: жанр сменился, арки нет, а цвет столбика всё равно один.
@Test func genreThatChangedWithoutAnArchStartsItsOwnSection() {
    var l = RunLog(); for t in 0..<100 { _ = l.add(.init(time: Double(t), position: .zero, genre: t < 40 ? .funk : .orchestral, distance: Double(t) * 3, moving: 0, gates: 0), origin: GeoPoint(lat: 0, lon: 0)) }
    #expect(l.sections(until: 100).map(\.genre) == [.funk, .orchestral])
}
@Test func shortSprintOnBadGPSIsNotTheFastest() {
    let (l, end) = log([(.funk, 120, 300), (.hyperpop, 6, 60), (.funk, 100, 280)]); #expect(RunLog.fastest(l.sections(until: end)) == 2)
}
@Test(arguments: [1, 3, 8, 20, 60]) func everySectionIsVisibleFitsAndCanBeTapped(count: Int) {
    // Каждый четвёртый отрезок - пять секунд, каждый шестой - почти стоянка.
    let (l, end) = log((0..<count).map { i in (Genre.allCases[i % 5], i % 4 == 2 ? 5 : 100 + Double(i * 37 % 90), i % 6 == 4 ? 12 : i % 4 == 2 ? 14 : 300) }), s = l.sections(until: end), c = PaceBars(s, width: 345, height: 76)
    #expect(c.bars.count == count); #expect(c.bars.last.map { $0.x + $0.width <= 345.01 } == true); #expect(c.bars.allSatisfy { $0.height >= PaceBars.low && $0.height <= 76.01 })
    #expect(c.bars.allSatisfy { $0.width >= (count <= 20 ? PaceBars.thin : 3) })
    // Нажатие в середину любого столбика попадает в него.
    #expect(c.bars.indices.allSatisfy { c.bar(at: c.bars[$0].x + c.bars[$0].width / 2) == $0 })
    for t in stride(from: 0.0, to: end, by: 7) { #expect(abs(c.time(at: c.x(at: t)) - t) < 0.01) }
}
@Test func narrowBarBetweenWideOnesIsEasyToHit() {
    let (l, end) = log([(.funk, 200, 600), (.hyperpop, 5, 14), (.funk, 200, 500)]), c = PaceBars(l.sections(until: end), width: 345, height: 76), b = c.bars[1], mid = b.x + b.width / 2
    #expect(b.width == PaceBars.thin); #expect(c.bar(at: mid - 11) == 1 && c.bar(at: mid + 11) == 1); #expect(c.bar(at: mid - 14) == 0 && c.bar(at: mid + 14) == 2)
}
