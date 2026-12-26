import AVFoundation
import CoreImage
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Глаза Саманты: раз в несколько секунд один кадр с задней камеры, разобранный прямо на телефоне.
/// Кадр живёт в памяти доли секунды, на диск и в сеть не попадает.
final class SamanthaEyes: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Что нашлось в кадре: предметы от самого заметного, улица ли это и есть ли люди.
    struct Glimpse: Sendable { var things: [String] = [], outdoors: Bool?, people = false }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "samantha.eyes", qos: .utility), painter = CIContext(options: [.cacheIntermediates: false])
    private var waiting: CheckedContinuation<CGImage?, Never>?, ready = false
    /// Модель Apple ошиблась дважды подряд: дальше смотрим только через Vision.
    private var strikes = 0

    static var exists: Bool { AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil }
    static var allowed: Bool { exists && AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    func open() {
        guard Self.allowed else { return }
        queue.async { [self] in
            if !ready {
                guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back), let i = try? AVCaptureDeviceInput(device: d) else { return }
                session.automaticallyConfiguresApplicationAudioSession = false
                session.beginConfiguration(); session.sessionPreset = .vga640x480
                let out = AVCaptureVideoDataOutput(); out.alwaysDiscardsLateVideoFrames = true; out.setSampleBufferDelegate(self, queue: queue)
                if session.canAddInput(i), session.canAddOutput(out) { session.addInput(i); session.addOutput(out); ready = true }
                if let c = out.connection(with: .video), c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
                session.commitConfiguration()
            }
            if ready, !session.isRunning { session.startRunning() }
        }
    }
    func close() { queue.async { [self] in if session.isRunning { session.stopRunning() }; waiting?.resume(returning: nil); waiting = nil } }

    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let w = waiting, let p = b.imageBuffer else { return }
        waiting = nil; let i = CIImage(cvPixelBuffer: p); w.resume(returning: painter.createCGImage(i, from: i.extent))
    }
    private func frame() async -> CGImage? {
        await withCheckedContinuation { c in
            queue.async { [self] in
                guard session.isRunning, waiting == nil else { c.resume(returning: nil); return }
                waiting = c
                queue.asyncAfter(deadline: .now() + 2) { [self] in waiting?.resume(returning: nil); waiting = nil }
            }
        }
    }

    /// `topics` - предметы, про которые ещё есть шутки: модель выбирает среди них.
    func look(topics: [String]) async -> Glimpse? {
        guard let f = await frame() else { return nil }
        var g = await Task.detached(priority: .utility) { Self.vision(f) }.value
        // Людей в кадре не обсуждаем, и вещи рядом с ними тоже: шутка прилетит в человека.
        guard !g.people, g.things != ["dark"] else { return g }
        #if canImport(FoundationModels)
        if #available(iOS 27.0, *), strikes < 2, Self.canThink {
            do {
                let (thing, outdoors) = try await Self.soon { try await Self.think(f, topics) }; strikes = 0
                if let thing { g.things = [thing] + g.things.filter { $0 != thing } }
                if let outdoors { g.outdoors = outdoors }
            } catch { strikes += 1 }
        }
        #endif
        return g
    }

    // MARK: запасной путь - Vision, работает на любом iPhone

    /// Метки Vision, похожие на предметы из списка реплик. Беспорядок и зеркало Vision не различает, их видит только модель.
    static let names: [(thing: String, labels: Set<String>)] = [
        ("laptop", ["laptop"]), ("cup", ["cup", "mug", "coffee", "tea_drink", "teapot"]), ("shoes", ["shoes", "sneaker", "footwear", "boot"]), ("books", ["book", "bookshelf"]),
        ("plant", ["houseplant", "decorative_plant", "plant", "flower", "flower_arrangement", "potted_plant"]), ("food", ["food", "fruit", "vegetable", "baked_goods", "dessert"]), ("bed", ["bed", "bedding", "pillow", "bedroom"]),
        ("sofa", ["sofa", "armchair"]), ("screen", ["computer_monitor", "television"]), ("clothes", ["clothing", "jacket", "clothesline", "closet", "scarf"]), ("window", ["window", "curtain", "blinds"]), ("door", ["door"]), ("desk", ["desk", "table"]),
    ]
    static func vision(_ f: CGImage) -> Glimpse {
        var g = Glimpse(); let (light, detail) = brightness(f)
        if light < 0.06 { g.things = ["dark"]; return g }
        let labels = VNClassifyImageRequest(), pets = VNRecognizeAnimalsRequest(), people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = true
        try? VNImageRequestHandler(cgImage: f).perform([labels, pets, people])
        g.people = (people.results ?? []).contains { $0.confidence > 0.6 && $0.boundingBox.height > 0.25 }
        let sure = Dictionary((labels.results ?? []).map { ($0.identifier, Double($0.confidence)) }, uniquingKeysWith: max)
        let out = ["outdoor", "sky", "street", "road", "sidewalk"].compactMap { sure[$0] }.max() ?? 0, room = ["interior_room", "living_room", "bedroom", "kitchen_room", "bathroom_room"].compactMap { sure[$0] }.max() ?? 0
        g.outdoors = out > 0.5 && out > room ? true : room > 0.4 ? false : nil
        if g.outdoors == true { return g }
        var found = names.compactMap { n -> (String, Double)? in let c = n.labels.compactMap { sure[$0] }.max() ?? 0; return c > 0.35 ? (n.thing, c) : nil }.sorted { $0.1 > $1.1 }.map(\.0)
        for a in (pets.results ?? []).flatMap(\.labels) where a.confidence > 0.7 { found.insert(a.identifier == VNAnimalIdentifier.cat.rawValue ? "cat" : "dog", at: 0) }
        g.things = found.isEmpty && detail < 0.05 ? ["empty"] : found
        return g
    }
    /// Средняя яркость и разброс, 0...1.
    private static func brightness(_ f: CGImage) -> (Double, Double) {
        var p = [UInt8](repeating: 0, count: 1024)
        guard let c = CGContext(data: &p, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return (1, 1) }
        c.interpolationQuality = .medium; c.draw(f, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        let v = p.map { Double($0) / 255 }, mean = v.reduce(0, +) / 1024
        return (mean, (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 1024).squareRoot())
    }

    // MARK: основной путь - модель Apple на телефоне, iOS 27

    #if canImport(FoundationModels)
    @available(iOS 27.0, *) private static var canThink: Bool { let m = SystemLanguageModel.default; return m.isAvailable && m.capabilities.contains(.vision) }
    private static let hints = ["screen": "TV or computer monitor", "clothes": "clothes lying or hanging around, not worn", "mess": "clutter, untidy pile of things", "empty": "bare room or blank wall", "cup": "cup or mug", "desk": "desk or table"]
    private struct Late: Error {}
    /// Модель думает не дольше шести секунд, иначе Саманта комментирует уже другую комнату.
    private static func soon<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { g in
            g.addTask { try await work() }; g.addTask { try await Task.sleep(for: .seconds(6)); throw Late() }
            defer { g.cancelAll() }; return try await g.next()!
        }
    }
    /// Модель только узнаёт предмет, готовая реплика подбирается по нему.
    @available(iOS 27.0, *) private static func think(_ f: CGImage, _ topics: [String]) async throws -> (String?, Bool?) {
        let list = topics.filter { $0 != "dark" }
        let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Glimpse", properties: [
            .init(name: "place", schema: DynamicGenerationSchema(name: "Place", anyOf: ["indoors", "outdoors", "unclear"])),
            .init(name: "thing", schema: DynamicGenerationSchema(name: "Thing", anyOf: list + ["none"])),
        ]), dependencies: [])
        let session = LanguageModelSession(instructions: "You look at one photo from a phone camera and report only what is clearly visible. Never describe people.")
        let what = list.map { t in hints[t].map { "\(t): \($0)" } ?? t }.joined(separator: "; ")
        let r = try await session.respond(schema: schema, options: GenerationOptions(sampling: .greedy)) {
            "Is the photo taken indoors or outdoors? Which one of these things is the most noticeable: \(what)? Answer none if you are not sure."
            Attachment(f)
        }.content
        let place = try r.value(String.self, forProperty: "place"), thing = try r.value(String.self, forProperty: "thing")
        return (thing == "none" ? nil : thing, place == "unclear" ? nil : place == "outdoors")
    }
    #endif
}
