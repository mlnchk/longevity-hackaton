import AVFoundation
import Core
import Synchronization

/// Слои треков на диске. В памяти лежат только куски вокруг мест чтения, открыты только слои, которые звучали последними:
/// всех больше полутора сотен, а система даёт приложению 256 открытых файлов на всё.
final class StemFiles: StemSource {
    private static let page = 8192, most = 24
    private final class Stem {
        let file: AVAudioFile
        var pages: [(index: Int, data: AVAudioPCMBuffer)] = []
        init(_ f: AVAudioFile) { file = f }
        /// Кадр, с которого файл отдаст следующий кусок без перемотки, и когда слой читали в последний раз.
        var next = 0, used = 0
    }
    private let folder: URL, tracks: [StemTrack]
    private var open: [Int: Stem] = [:], clock = 0
    /// Кусок файла не прочитался: слой в этом месте молчит.
    private(set) var failures = 0
    init(folder: URL, tracks: [StemTrack]) { self.folder = folder; self.tracks = tracks }

    private func stem(_ track: Int, _ layer: Layer) -> Stem? {
        let key = track * 8 + layer.rawValue; clock += 1
        if let s = open[key] { s.used = clock; return s }
        guard tracks[track].holds(layer) else { return nil }
        guard let f = try? AVAudioFile(forReading: folder.appending(path: "\(tracks[track].id)-\(layer).m4a"), commonFormat: .pcmFormatFloat32, interleaved: false) else { failures += 1; return nil }
        if open.count >= Self.most, let old = open.min(by: { $0.value.used < $1.value.used }) { open[old.key] = nil }
        let s = Stem(f); s.used = clock; open[key] = s; return s
    }
    private func page(_ s: Stem, _ index: Int) -> AVAudioPCMBuffer? {
        if let p = s.pages.first(where: { $0.index == index }) { return p.data }
        let at = index * Self.page
        guard at >= 0, at < s.file.length, let b = AVAudioPCMBuffer(pcmFormat: s.file.processingFormat, frameCapacity: AVAudioFrameCount(Self.page)) else { return nil }
        // Чтение может вернуть меньше, чем просили: дочитываем.
        if s.next != at { s.file.framePosition = AVAudioFramePosition(at) }
        let want = min(Self.page, Int(s.file.length) - at)
        guard let part = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameCapacity) else { return nil }
        while Int(b.frameLength) < want {
            do { try s.file.read(into: part, frameCount: AVAudioFrameCount(want - Int(b.frameLength))) } catch { failures += 1; break }
            guard part.frameLength > 0 else { failures += 1; break }
            for c in 0..<Int(b.format.channelCount) { memcpy(b.floatChannelData![c] + Int(b.frameLength), part.floatChannelData![c], Int(part.frameLength) * 4) }
            b.frameLength += part.frameLength
        }
        s.next = at + Int(b.frameLength)
        s.pages.append((index, b)); if s.pages.count > 6 { s.pages.removeFirst() }
        return b
    }
    func read(track: Int, layer: Layer, from: Int, count: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>) {
        memset(left, 0, count * 4); memset(right, 0, count * 4)
        guard let s = stem(track, layer) else { return }
        var done = max(0, -from)
        while done < count {
            let at = from + done, i = at / Self.page, inside = at - i * Self.page
            guard let p = page(s, i), inside < Int(p.frameLength) else { return }
            let n = min(count - done, Int(p.frameLength) - inside), c = p.floatChannelData!
            memcpy(left + done, c[0] + inside, n * 4); memcpy(right + done, c[p.format.channelCount > 1 ? 1 : 0] + inside, n * 4); done += n
        }
    }
}

/// Музыка пробежки. Отдельная очередь сводит слои на 0,2 с вперёд, звуковой поток только забирает готовое.
final class StemPlayer: @unchecked Sendable {
    /// С какой частотой записаны треки и играет плеер.
    let rate: Double
    private static let ahead = 0.2, size = 1 << 16
    private let tracks: [StemTrack], files: StemFiles, mixer: StemMixer, lock = NSLock(), queue = DispatchQueue(label: "trek.stems", qos: .userInteractive)
    private var inbox: [(inout Arranger) -> Void] = [], recent: [(frame: Int, length: Double, beat: Arranger.Beat)] = []
    private let left = UnsafeMutablePointer<Float>.allocate(capacity: size), right = UnsafeMutablePointer<Float>.allocate(capacity: size)
    private let written = Atomic<Int>(0), taken = Atomic<Int>(0), starved = Atomic<Int>(0)
    private var timer: DispatchSourceTimer?

    /// Без очереди: `render` сводит сам, на месте. Так трек пишется в файл быстрее реального времени.
    private let offline: Bool

    init?(folder: URL = Bundle.main.resourceURL!, genre: Genre, seed: UInt64, offline: Bool = false) {
        self.offline = offline
        guard let d = try? Data(contentsOf: folder.appending(path: "tracks.json")), let lib = try? StemLibrary(json: d), !lib.tracks.isEmpty else { return nil }
        rate = lib.rate; tracks = lib.tracks; files = StemFiles(folder: folder, tracks: lib.tracks)
        mixer = StemMixer(Arranger(tracks: lib.tracks, genre: genre, seed: seed), source: files, rate: lib.rate)
    }
    deinit { timer?.cancel(); left.deallocate(); right.deallocate() }

    // MARK: управление, с любого потока

    /// Как человек движется. Звать на каждом шаге игры.
    func move(_ m: Movement) { tell { $0.move(m) } }
    /// Сколько секунд до арки и какого она жанра, около 4 раз в секунду. nil - рядом арки нет или бегун свернул.
    func approach(_ seconds: Double?, genre: Genre?) { tell { $0.approach(seconds, genre: genre) } }
    /// Прошёл арку: дроп. Силу плеер берёт из состояния.
    func arch(id: Int, genre: Genre) { tell { $0.arch(id: id, genre: genre) } }
    /// Прошёл соло-арку: с ближайшего такта 8 тактов соло, жанр и тема прежние, без нарастания и удара.
    func solo(id: Int) { tell { $0.solo(id: id) } }
    /// Бегун попал в зону другого жанра мимо арки: жанр тихо меняется на границе фразы, без дропа.
    func drift(to genre: Genre) { tell { $0.drift(to: genre) } }
    /// Жанр выбрал человек.
    func choose(genre: Genre) { tell { $0.choose(genre) } }
    /// Что слышно сейчас: тема, кто солирует, состояние и насколько горячая музыка, 0...1. `phase` - место внутри доли.
    struct Now { let genre: Genre, theme: String, lead: String?, state: Arranger.State, heat: Double, phase: Double }
    var now: Now? {
        guard let (b, phase) = beat else { return nil }
        let t = tracks[b.track]
        return Now(genre: t.genre, theme: t.parts[b.part].name, lead: b.leadName, state: b.state, heat: b.heat, phase: phase)
    }
    private func tell(_ change: @escaping (inout Arranger) -> Void) { lock.withLock { inbox.append(change) } }
    /// Доля, которая слышна сейчас: её номер от начала и фаза 0...1.
    var beat: (beat: Arranger.Beat, phase: Double)? {
        let now = taken.load(ordering: .relaxed)
        return lock.withLock { recent.last { $0.frame <= now } }.map { ($0.beat, min(1, Double(now - $0.frame) / $0.length)) }
    }
    /// Сколько кадров звуковой поток не дождался и сколько кусков не прочиталось.
    var trouble: (starved: Int, failures: Int) { (starved.load(ordering: .relaxed), queue.sync { files.failures }) }

    // MARK: звук

    func start() {
        guard timer == nil, !offline else { return }
        queue.sync { fill() }
        let t = DispatchSource.makeTimerSource(queue: queue); t.schedule(deadline: .now(), repeating: 0.04, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.fill() }; t.resume(); timer = t
    }
    func stop() { timer?.cancel(); timer = nil }

    private func fill() {
        while written.load(ordering: .relaxed) - taken.load(ordering: .acquiring) < Int(Self.ahead * rate) { mixdown(1024) }
    }
    private func mixdown(_ n: Int) {
        let todo = lock.withLock { let x = inbox; inbox = []; return x }
        for change in todo { change(&mixer.arranger) }
        let at = written.load(ordering: .relaxed), i = at & (Self.size - 1)
        let whole = min(n, Self.size - i)
        mixer.render(left + i, right + i, frames: whole)
        if whole < n { mixer.render(left, right, frames: n - whole) }
        written.store(at + n, ordering: .releasing)
        lock.withLock { recent = mixer.beats.suffix(8) }
    }

    /// Зовётся из звукового потока: без блокировок, диска и выделения памяти.
    func render(left l: UnsafeMutablePointer<Float>, right r: UnsafeMutablePointer<Float>, frames: Int) {
        let at = taken.load(ordering: .relaxed)
        if offline { while written.load(ordering: .relaxed) - at < frames { mixdown(min(1024, frames)) } }
        let n = min(frames, written.load(ordering: .acquiring) - at)
        for f in 0..<n { let i = (at + f) & (Self.size - 1); l[f] = left[i]; r[f] = right[i] }
        if n < frames { memset(l + n, 0, (frames - n) * 4); memset(r + n, 0, (frames - n) * 4); starved.add(frames - n, ordering: .relaxed) }
        taken.store(at + n, ordering: .releasing)
    }
    /// Всё, что было сведено, для проверок.
    var history: [(frame: Int, length: Double, beat: Arranger.Beat)] { mixer.beats }
}
