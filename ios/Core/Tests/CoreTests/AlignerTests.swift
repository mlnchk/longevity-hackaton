@testable import Core
import Foundation
import simd
import Testing

/// Прогулка с телефоном: ARKit с повёрнутым миром, запаздывающий GPS с медленной ошибкой.
private struct Walk {
    struct Seen { var metres: Double?, turn = 0.0, side = 0.0, slide = 0.0, rebuilt = 0, pinned = 0.0 }
    /// `twist` - на сколько градусов врёт компас, `noise` - ошибка GPS в метрах, `line` - идём прямо мимо дорожек.
    static func go(_ n: PathNetwork, seed: UInt64, twist: Double, noise: Double, seconds: Int = 75, line: Bool = false) -> Seen? {
        var r = SeededRandom(seed); func g() -> Double { (0..<6).reduce(0.0) { s, _ in s + r.unit() - 0.5 } * 1.41 }
        let w = n.playable[Int(r.unit() * Double(n.playable.count))]
        guard var bot = PathBot(network: n, near: w.points[Int(r.unit() * Double(w.points.count))]) else { return nil }
        bot.advance(r.unit() * 60)
        let a = -twist * .pi / 180 * (r.unit() < 0.5 ? 1 : -1), start = bot.position, way = r.unit() * 2 * .pi, off = g() * 0.6
        func ar(_ p: P2) -> P2 { let d = p - start; return P2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a)) }
        var al = Aligner(), pins = Pins(), o = Seen(), me = start, bias = P2(g(), g()) * noise, walked = 0.0, gates: [(p: P2, first: P2)] = [], epoch = 0, last = start, held: P2?
        for i in 0..<(seconds * 30) {
            let step = i > 60 ? 1.35 / 30 : 0; walked += step; bot.advance(step)
            let c = line ? way : bot.course
            if line { me += P2(cos(way), sin(way)) * step } else { me += (bot.position + P2(-sin(c), cos(c)) * off - me) * 0.06 }
            al.moved(to: ar(me), dt: 1 / 30)
            if i % 30 == 0 {
                bias = bias * 0.96 + P2(g(), g()) * noise * 0.28; let f = last * 0.6 + me * 0.4 + bias; last = me
                al.fix(f, accuracy: noise * 1.3, course: i > 120 ? c + g() * 0.25 : nil, network: n)
            }
            guard al.ready else { continue }
            if o.metres == nil || al.epoch != epoch {
                let first = o.metres == nil; if first { o.metres = walked } else { o.rebuilt += 1 }
                epoch = al.epoch; held = nil; var b = bot
                gates = [12.0, 25].map { d in if line { let q = me + P2(cos(way), sin(way)) * d; return (q, al.toAR(q)) }; b = bot; b.advance(d); return (b.position, al.toAR(b.position)) }
                if first {
                    let q = gates[1].p, e = al.toAR(q) - ar(q), u = simd_normalize(ar(q) - ar(me))
                    o.side = abs(u.x * e.y - u.y * e.x); o.turn = abs(angleDiff(al.angle, -a)) * 180 / .pi
                }
            }
            for q in gates { o.slide = max(o.slide, simd_distance(al.toAR(q.p), q.first)) }
            // Ближние ворота игра рисует через Pins.
            let near = pins.place(1, at: gates[0].p, direction: 0, me: ar(me), by: al).at
            if let h = held { o.pinned = max(o.pinned, simd_distance(near, h)) } else if simd_distance(near, ar(me)) < Pins.reach { held = near }
        }
        return o
    }
    static func many(_ n: PathNetwork, _ count: Int = 24, twist: Double, noise: Double, line: Bool = false) -> [Seen] { (0..<count).compactMap { go(n, seed: UInt64($0 + 40), twist: twist, noise: noise, line: line) } }
}
private func part(_ v: [Double], _ p: Double) -> Double { let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))] }

/// Лживый компас не должен ставить ворота мимо дороги: поворот берётся из самой дорожки.
@Test(arguments: [10.0, 25, 60], [4.0, 8]) func gatesAppearInPlaceHoweverTheCompassLies(twist: Double, noise: Double) throws {
    let v = Walk.many(try park(), twist: twist, noise: noise), metres = v.map { $0.metres ?? 999 }
    print(String(format: "компас %.0f°, GPS %.0f м: ворота через %.1f/%.1f м, поворот %.1f/%.1f°, вбок в 25 м %.1f/%.1f м, сдвиг потом %.1f м, пересборок %d из %d", twist, noise, part(metres, 0.5), part(metres, 0.9), part(v.map(\.turn), 0.5), part(v.map(\.turn), 0.9), part(v.map(\.side), 0.5), part(v.map(\.side), 0.9), part(v.map(\.slide), 0.5), v.map(\.rebuilt).reduce(0, +), v.count))
    #expect(part(metres, 0.5) < 9); #expect(part(metres, 0.9) < 18)
    #expect(part(v.map(\.turn), 0.5) < 5, "поворот не зависит от компаса")
    #expect(part(v.map(\.side), 0.5) < 2.5, "ворота на дорожке")
}

/// Ворота, к которым уже подбежали, стоят в мире AR неподвижно.
@Test func gatesNearTheRunnerDoNotSlide() throws {
    for s in Walk.many(try park(), twist: 25, noise: 6) { #expect(s.pinned < 0.01) }
}

/// На площади дорожки не помогают, и ворота появляются позже, но появляются.
@Test func gatesAppearEvenOffThePaths() throws {
    for s in Walk.many(try park(), twist: 25, noise: 5, line: true) { #expect((s.metres ?? 999) < 36) }
}

/// Пока бегун стоит, сказать, куда смотрит камера, может только компас. Ему не верим.
@Test func gatesWaitUntilTheRunnerWalks() throws {
    let n = try park(); var al = Aligner(); let p = n.playable[0].points[0]
    for i in 0..<600 { al.moved(to: P2(sin(Double(i)) * 0.05, 0), dt: 1 / 30); if i % 30 == 0 { al.fix(p, accuracy: 5, course: nil, network: n) } }
    #expect(!al.ready); #expect(al.progress < 0.6)
}

/// Журнал с телефона должен показать в тесте то же, что видел бегун.
@Test func runFromTheLogReplaysTheSameWay() throws {
    let n = try park(), way = try #require(n.playable.first { $0.length > 60 }); var bot = try #require(PathBot(network: n, near: way.points[0])), al = Aligner(), text = ""
    func put(_ r: ArRecord) throws { text += try String(decoding: JSONEncoder().encode(r), as: UTF8.self) + "\n" }
    let start = bot.position; try put(.map(n, around: start, radius: 400, t: 0)); var shown: Double?
    for i in 0..<300 {
        let t = Double(i) / 10, d = bot.position - start, ar = P2(d.y, -d.x); var r = ArRecord(t: t); r.pose = [ar.x, ar.y, 0, 1.5]; try put(r); al.moved(to: ar, dt: 0.1)
        if i % 10 == 0 { var g = ArRecord(t: t); g.gps = [bot.position.x, bot.position.y, 5]; try put(g); al.fix(bot.position, accuracy: 5, course: nil, network: n) }
        if al.ready, shown == nil { shown = t }; bot.advance(0.14)
    }
    let out = ArLog(text: text + "{\"t\": 3").replay(), at = try #require(shown)
    #expect(out.shown == 1); #expect(out.lines.contains { $0.contains(String(format: "%.1f с", at)) }, "в ту же секунду: \(at), \(out.lines)")
}

/// Настоящая пробежка: `TREK_AR_LOG=путь swift test --filter recordedRun`. Файл с координатами в репозиторий не кладём.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TREK_AR_LOG"] != nil)) func recordedRunPutsGatesOnThePath() throws {
    let out = try ArLog(path: ProcessInfo.processInfo.environment["TREK_AR_LOG"]!).replay()
    for l in out.lines { print(l) }
    #expect(out.shown > 0, "ворота появились"); #expect(out.rebuilt <= 3)
}
