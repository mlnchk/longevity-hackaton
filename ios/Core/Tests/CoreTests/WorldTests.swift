import Foundation
import simd
import Testing
@testable import Core

let origin = GeoPoint(lat: 18.8054, lon: 98.9487)
func park() throws -> PathNetwork {
    let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../App/Resources/cmu.json")
    return try PathNetwork(json: Data(contentsOf: u), origin: origin)
}

@Test func networkIsReal() throws {
    let n = try park()
    let km = n.playable.reduce(0) { $0 + $1.length } / 1000
    print("дорожек \(n.playable.count), \(km) км, деревьев \(n.trees.count), зданий \(n.buildings.count)")
    #expect(km > 5)
}

@Test func pickupsLieOnPathsAndNotOnCrossings() throws {
    let n = try park(), run = Run(network: n, seed: 1, start: .zero)
    print("нот и пластинок: \(run.pickups.count)")
    #expect(run.pickups.count > 200)
    for p in run.pickups.values {
        let s = try #require(n.snap(p.position, within: 1)); #expect(s.distance < 0.05)
    }
    #expect(n.playable.allSatisfy { $0.kind == .path })
}

@Test func collectingWorksOffCentre() throws {
    let n = try park(); var run = Run(network: n, seed: 1, start: .zero)
    let t = try #require(run.pickups.values.first { $0.kind == .note })
    #expect(run.move(to: t.position + P2(4, 2), dt: 0.1).contains { $0.id == t.id })
    #expect(run.score >= 1)
}

/// Полная цепочка: шумный GPS + повёрнутый и дрейфующий ARKit. Меряем, где нота видна относительно дорожки.
@Test(arguments: [(3.0, 8.0), (5.0, 12.0), (5.0, -15.0), (8.0, 12.0)]) func alignmentKeepsNotesOnPath(noise: Double, headingErr: Double) throws {
    let n = try park(); var errs: [Double] = [], raw: [Double] = []
    for seed in 0..<6 {
        var r = SeededRandom(UInt64(seed)); func g() -> Double { (0..<6).reduce(0.0) { s, _ in s + r.unit() - 0.5 } * 1.41 }
        var bot = try #require(PathBot(network: n, near: P2(Double(seed) * 60 - 150, Double(seed % 3) * 80 - 80))), al = Aligner()
        let th = headingErr * .pi / 180
        var bias = P2(g(), g()) * noise, drift = 0.0, prev = bot.position, arP = P2.zero, lastFix = bot.position
        for i in 0..<(30 * 240) {
            bot.advance(2.8 / 30); let d = bot.position - prev; prev = bot.position; drift += 0.00003 * g()
            let a = -th + drift; arP += P2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a)) * 1.01
            al.moved(to: arP, dt: 1 / 30)
            if i % 30 == 0 {
                // Ошибка GPS медленная, а не белый шум.
                bias = bias * 0.96 + P2(g(), g()) * noise * 0.28
                let fix = bot.position + bias, c = fix - lastFix
                al.fix(fix, accuracy: noise * 1.3, course: simd_length(c) > 1.5 ? atan2(c.y, c.x) : nil, network: n); lastFix = fix
                if i > 30 * 40 {
                    // Нота в 15 м впереди на дорожке: насколько вбок от неё она нарисована.
                    let dir = P2(cos(bot.course), sin(bot.course)), q = bot.position + dir * 15
                    let A = -th + drift, seen = al.toAR(q) - arP, truth = P2((q - bot.position).x * cos(A) - (q - bot.position).y * sin(A), (q - bot.position).x * sin(A) + (q - bot.position).y * cos(A))
                    let u = simd_normalize(truth); errs.append(abs(u.x * (seen - truth).y - u.y * (seen - truth).x)); raw.append(abs(dir.x * bias.y - dir.y * bias.x) + 15 * abs(sin(th)))
                }
            }
        }
    }
    errs.sort(); raw.sort()
    print("GPS \(noise) м, компас \(headingErr)°: вбок медиана \(String(format: "%.1f", errs[errs.count / 2])) м, 90% \(String(format: "%.1f", errs[errs.count * 9 / 10])) м; без выравнивания медиана \(String(format: "%.1f", raw[raw.count / 2])) м")
    #expect(errs[errs.count / 2] < raw[raw.count / 2])
    // Между домами GPS ошибается на 8 м и больше: там точность заметно хуже, чем в парке.
    #expect(errs[errs.count / 2] < (noise > 5 ? 3.5 : 2.5))
}

@Test func botRunBuildsWholeTrack() throws {
    let n = try park()
    var bot = try #require(PathBot(network: n, near: .zero)), run = Run(network: n, seed: 7, start: bot.position), marks: [String] = []
    for _ in 0..<(30 * 60 * 20) { let l = run.level; bot.advance(2.8 / 30); _ = run.move(to: bot.position, dt: 1 / 30); if run.level != l { marks.append("\(Stage.all[run.level].name) \(Int(run.distance)) м") } }
    print(marks.joined(separator: ", "), "| всего \(Int(run.distance)) м, очков \(run.score)")
    #expect(run.level == Stage.all.count - 1)
}
