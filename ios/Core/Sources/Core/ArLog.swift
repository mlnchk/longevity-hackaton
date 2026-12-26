import Foundation
import simd

/// Журнал совмещения: по нему настоящую пробежку можно проиграть в тесте. В нём координаты, поэтому он не покидает телефон сам.
/// Каждая строка файла - одна запись JSON.
public struct ArRecord: Codable, Sendable {
    /// Секунды от начала пробежки.
    public var t: Double
    /// Начало координат карты и дорожки вокруг в виде ответа Overpass.
    public var origin: [Double]?, map: String?
    /// Поза AR: x, y, куда смотрит камера, высота. `lost` - ARKit сам ей не верит.
    public var pose: [Double]?, lost: Bool?
    /// Точка GPS: x, y, точность. Курс отдельно, его часто нет.
    public var gps: [Double]?, course: Double?
    /// Место узнала камера по домам, а не спутники. В старых журналах вместо этого точность ровно 1.
    public var seen: Bool?
    /// Компас: направление и заявленная ошибка в радианах.
    public var compass: [Double]?
    /// Решение: поворот, сдвиг x и y, неуверенность в градусах, отрыв, сколько известно, насколько показанное хуже лучшего; дальше показаны ли ворота и номер сборки.
    public var fit: [Double]?, shown: Bool?, epoch: Int?
    public var note: String?
    public init(t: Double) { self.t = t }

    public static func fit(_ al: Aligner, t: Double) -> ArRecord { var r = ArRecord(t: t); r.fit = [al.angle, al.shift.x, al.shift.y, al.spread, al.lead, al.progress, al.worse]; r.shown = al.ready; r.epoch = al.epoch; return r }
    /// Дорожки не дальше `radius` от бегуна.
    public static func map(_ n: PathNetwork, around p: P2, radius: Double, t: Double) -> ArRecord {
        let list: [[String: Any]] = n.ways.filter { $0.points.contains { simd_distance($0, p) < radius } }.map { w in
            let tag = switch w.kind { case .path, .crossing: "footway"; case .steps: "steps"; case .street: "residential"; case .road: "service"; case .tertiary: "tertiary"; case .major: "primary" }
            return ["type": "way", "id": w.id, "nodes": w.nodes, "tags": w.kind == .crossing ? ["highway": tag, "footway": "crossing"] : ["highway": tag],
                    "geometry": w.points.map { q in let g = n.projection.geo(q); return ["lat": g.lat, "lon": g.lon] }]
        }
        var r = ArRecord(t: t); r.origin = [n.projection.origin.lat, n.projection.origin.lon]
        r.map = (try? JSONSerialization.data(withJSONObject: ["elements": list])).flatMap { String(data: $0, encoding: .utf8) }; return r
    }
}

public struct ArLog: Sendable {
    public struct Replay: Sendable { public var shown = 0, rebuilt = 0, lines: [String] = [] }
    public let records: [ArRecord]
    public init(path: String) throws { try self.init(text: String(contentsOfFile: path, encoding: .utf8)) }
    /// Последняя строка бывает оборвана: приложение могли убить на полуслове.
    public init(text: String) { let d = JSONDecoder(); records = text.split(separator: "\n").compactMap { try? d.decode(ArRecord.self, from: Data($0.utf8)) } }

    /// Проигрывает ту же пробежку через нынешнее совмещение и говорит, когда появились бы ворота.
    public func replay() -> Replay {
        var al = Aligner(), out = Replay(), net: PathNetwork?, last: ArRecord?, at: P2?, ready = false, epoch = 0, walked = 0.0
        for r in records {
            if let m = r.map, let o = r.origin, o.count == 2 { net = try? PathNetwork(json: Data(m.utf8), origin: GeoPoint(lat: o[0], lon: o[1])) }
            if let n = r.note { out.lines.append(String(format: "%6.1f с  ", r.t) + n) }
            if let g = r.gps, g.count > 2 { let p = P2(g[0], g[1]); at = p; al.fix(p, accuracy: g[2], course: r.course, network: net, seen: r.seen ?? (g[2] == 1)) }
            if let c = r.compass, let q = last?.pose, q.count > 2 { al.north(c[0] - q[2]) }
            if let q = r.pose, q.count > 1, r.lost != true {
                let ar = P2(q[0], q[1]), dt = r.t - (last?.t ?? r.t)
                if dt > 2, let at { al.resume(at: at, ar: ar) }
                if let l = last?.pose { walked += min(3, simd_distance(P2(l[0], l[1]), ar)) }
                al.moved(to: ar, dt: dt); if let at { al.seed(at: at) }; last = r
            }
            if al.ready != ready || al.epoch != epoch {
                if al.ready { if al.epoch != epoch, ready { out.rebuilt += 1 }; out.shown += 1 }
                ready = al.ready; epoch = al.epoch
                out.lines.append(String(format: "%6.1f с  %5.1f м  ", r.t, walked) + (ready ? "ворота на местах" : "ворот нет") + String(format: ", поворот %.0f° ± %.0f°, отрыв %.1f", al.angle * 180 / .pi, al.spread, al.lead))
            }
        }
        return out
    }
}
