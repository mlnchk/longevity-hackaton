#if DEBUG
import ARKit
import Core
import CoreLocation

/// Пишет сырые данные совмещения в `Documents/ar`, чтобы пробежку можно было проиграть в тесте.
/// В файле координаты: он остаётся на телефоне и не попадает в резервную копию.
@MainActor final class ArJournal: NSObject {
    private let file: FileHandle, queue = DispatchQueue(label: "ar journal", qos: .utility), start = ProcessInfo.processInfo.systemUptime, compass = CLLocationManager()
    private var posed = -1.0, heard = 0, map = -1, mapped = P2.zero, shown = false, epoch = 0, judged = -1.0, listened = -1.0, issue: String?
    private var now: Double { ProcessInfo.processInfo.systemUptime - start }

    override init() {
        var dir = URL.documentsDirectory.appending(path: "ar"); let files = FileManager.default
        try? files.createDirectory(at: dir, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true; try? dir.setResourceValues(v)
        // Храним пять последних: имена начинаются с времени, поэтому порядок по имени и есть порядок по дате.
        let old = ((try? files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for u in old.dropLast(4) { try? files.removeItem(at: u) }
        let name = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)-\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let u = dir.appending(path: name + ".jsonl"); files.createFile(atPath: u.path, contents: nil)
        file = (try? FileHandle(forWritingTo: u)) ?? .nullDevice
        super.init()
        compass.delegate = self; compass.headingFilter = 2; compass.startUpdatingHeading()
        note(UIDevice.current.systemName + " " + UIDevice.current.systemVersion)
        for f in ARWorldTrackingConfiguration.supportedVideoFormats { note("format \(f.captureDeviceType.rawValue) \(Int(f.imageResolution.width))×\(Int(f.imageResolution.height)) \(f.framesPerSecond) fps") }
    }
    func stop() { compass.stopUpdatingHeading(); let f = file; queue.async { try? f.close() } }
    func note(_ t: String) { var r = ArRecord(t: now); r.note = t; put(r) }

    /// Раз в кадр. Поза пишется десять раз в секунду, решения - раз в секунду и сразу, когда ворота появились или пересобрались.
    func frame(_ m: RunModel, at ar: P2, height: Double, heading: Double, ok: Bool) {
        let t = now, al = m.aligner
        if m.mapVersion != map || simd_distance(m.here, mapped) > 400 { map = m.mapVersion; mapped = m.here; put(.map(m.network, around: m.here, radius: 700, t: t)) }
        if al.heard.count != heard {
            heard = al.heard.count
            if heard > 0 { var r = ArRecord(t: t); r.gps = [al.heard.map.x, al.heard.map.y, al.heard.accuracy]; r.course = al.heard.course; r.seen = al.heard.seen; put(r) }
        }
        if t - posed > 0.095 { posed = t; var r = ArRecord(t: t); r.pose = [ar.x, ar.y, heading, height]; if !ok { r.lost = true }; put(r) }
        if al.ready != shown || al.epoch != epoch || t - judged > 1 { shown = al.ready; epoch = al.epoch; judged = t; put(.fit(al, t: t)) }
        if m.trackingIssue != issue { issue = m.trackingIssue; note(issue ?? "tracking ok") }
        // Сбои звука. Спрашиваем не с главного потока: ответ ждёт очередь, которая сводит музыку.
        if t - listened > 5, let p = m.player { listened = t; let f = file; queue.async { let x = p.trouble; var r = ArRecord(t: t); r.note = "sound starved \(x.starved) failures \(x.failures)"; Self.write(r, f) } }
    }
    private func put(_ r: ArRecord) {
        let f = file
        queue.async { Self.write(r, f) }
    }
    nonisolated private static func write(_ r: ArRecord, _ f: FileHandle) { guard var d = try? JSONEncoder().encode(r) else { return }; d.append(10); try? f.write(contentsOf: d) }
}
extension ArJournal: CLLocationManagerDelegate {
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateHeading h: CLHeading) {
        MainActor.assumeIsolated { var r = ArRecord(t: now); r.compass = [(90 - (h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading)) * .pi / 180, h.headingAccuracy * .pi / 180]; put(r) }
    }
}
#endif
