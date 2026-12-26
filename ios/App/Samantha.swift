import AVFoundation
import Core
import Observation
import SwiftUI

/// Саманта: смотрит на комнату и язвит, пока человек не вышел на улицу.
/// Реплики записаны заранее (`Resources/samantha/<id>.m4a`), недостающие читает системный голос.
@MainActor @Observable final class Samantha: NSObject {
    /// Что она говорит сейчас: та же реплика идёт субтитром.
    private(set) var line: String?
    private(set) var speaking = false
    /// Камера открыта, и она видит комнату.
    private(set) var watching = false
    /// «Тише»: голос выключен, субтитры остаются.
    var hushed = UIAccessibility.isVoiceOverRunning { didSet { if hushed { hush() } } }

    /// Приглушить музыку на время реплики.
    @ObservationIgnored var duck: (Bool) -> Void = { _ in }
    /// Камера увидела улицу или комнату.
    @ObservationIgnored var saw: (Bool) -> Void = { _ in }
    /// Для отладочной записи: что увидела и что сказала.
    @ObservationIgnored var note: (String) -> Void = { _ in }
    @ObservationIgnored let eyes = SamanthaEyes()
    @ObservationIgnored private var banter: Banter
    @ObservationIgnored private var seen: [String] = []
    @ObservationIgnored private var queued: Remark?
    @ObservationIgnored private var after: (() -> Void)?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private lazy var reader = AVSpeechSynthesizer()
    @ObservationIgnored private var silent: Task<Void, Never>?
    @ObservationIgnored private var fade: Task<Void, Never>?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var freeAt = Date.distantPast
    @ObservationIgnored private var waitingSince: Date?

    override init() {
        let all = Bundle.main.url(forResource: "lines", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Remark].self, from: $0) } ?? []
        banter = Banter(all, seed: UInt64(Date.now.timeIntervalSince1970)); super.init()
    }

    // MARK: речь

    /// Реплика по сценарию. Себя не перебивает: новая ждёт конца текущей, из ожидающих остаётся последняя.
    func say(_ tag: String, then: (() -> Void)? = nil) {
        guard let r = banter.say(tag) else { then?(); return }
        if let then { after = then }
        if speaking { queued = r } else { speak(r) }
    }
    private func speak(_ r: Remark) {
        turn += 1; let mine = turn; note("say \(r.id)")
        fade?.cancel(); speaking = true; line = r.text; queued = nil
        // Страховка: что бы ни случилось со звуком, реплика закончится.
        let length = 0.9 + Double(r.text.count) * 0.075
        guard !hushed else { silent = Task { try? await Task.sleep(for: .seconds(length)); if !Task.isCancelled { finished(mine) } }; return }
        duck(true)
        if let u = Bundle.main.url(forResource: r.id, withExtension: "m4a"), let p = try? AVAudioPlayer(contentsOf: u) {
            player = p; p.volume = AudioOutput.silent ? 0 : 1; p.play()
            silent = Task { try? await Task.sleep(for: .seconds(p.duration + 0.05)); if !Task.isCancelled { finished(mine) } }
        } else {
            let u = AVSpeechUtterance(string: r.text); u.voice = Self.voice; u.rate = 0.52; u.pitchMultiplier = 0.96; u.volume = AudioOutput.silent ? 0 : 1
            reader.usesApplicationAudioSession = true; reader.delegate = self; reader.speak(u)
            silent = Task { try? await Task.sleep(for: .seconds(length + 5)); if !Task.isCancelled { finished(mine) } }
        }
    }
    private static let voice = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "ru-RU" }.max { ($0.quality.rawValue, $0.gender == .female ? 1 : 0) < ($1.quality.rawValue, $1.gender == .female ? 1 : 0) }
    private func finished(_ t: Int) {
        guard t == turn, speaking else { return }
        silent?.cancel(); player = nil; speaking = false; freeAt = .now
        if let queued { speak(queued); return }
        duck(false)
        // Субтитр ненадолго остаётся: дочитать.
        fade = Task { try? await Task.sleep(for: .seconds(1.6)); if !Task.isCancelled { line = nil } }
        if let a = after { after = nil; a() }
    }
    private func hush() { guard speaking else { return }; player?.stop(); reader.stopSpeaking(at: .immediate); duck(false); finished(turn) }

    // MARK: комната

    /// Начинает смотреть вокруг и отпускать замечания. Без камеры говорит общее.
    func look() {
        guard loop == nil else { return }
        if SamanthaEyes.allowed { eyes.open(); watching = true }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let g = await self.glance()
                if let g { self.note("glimpse \(g.things.joined(separator: " ")) \(g.outdoors.map { $0 ? "outdoors" : "indoors" } ?? "unclear")\(g.people ? " people" : "")"); self.seen = g.people ? [] : g.things; if let o = g.outdoors { self.saw(o) } } else { self.seen = [] }
                // На улице про мебель не шутим.
                if g?.outdoors != true, !self.speaking, Date.now.timeIntervalSince(self.freeAt) > self.gap, let r = self.banter.next(seen: self.seen, waiting: self.waitingSince.map { Date.now.timeIntervalSince($0) } ?? 0) { self.speak(r); self.gap = .random(in: 5...8) }
                try? await Task.sleep(for: .seconds(Double.random(in: 4...5)))
            }
        }
    }
    @ObservationIgnored private var gap = 5.0
    private func glance() async -> SamanthaEyes.Glimpse? {
        #if DEBUG
        // -room bed,cat,window: предметы вместо камеры, для симулятора.
        if let r = UserDefaults.standard.string(forKey: "room") { watching = true; return .init(things: r.split(separator: ",").map(String.init), outdoors: false) }
        #endif
        return watching ? await eyes.look(topics: banter.topics) : nil
    }
    /// Человек собирается выйти: с этого момента она считает минуты.
    func hurry() { if waitingSince == nil { waitingSince = .now } }
    func rest() { loop?.cancel(); loop = nil; eyes.close(); watching = false }
    func leave() { rest(); after = nil; queued = nil; turn += 1; speaking = false; silent?.cancel(); player?.stop(); if reader.isSpeaking { reader.stopSpeaking(at: .immediate) }; line = nil }
}
extension Samantha: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in if line == u.speechString { finished(turn) } } }
}

/// Полоса Саманты: круглый глаз с тем, что она видит, реплика и «Тише».
struct SamanthaBar: View {
    let s: Samantha
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(.white.opacity(0.1))
                if s.watching, SamanthaEyes.allowed { EyePreview(session: s.eyes.session).clipShape(.circle) }
                else { Image(systemName: "waveform").font(.system(size: 20, weight: .bold)).symbolEffect(.variableColor.iterative, isActive: s.speaking && !calm) }
                Circle().strokeBorder(s.speaking ? sun : .white.opacity(0.3), lineWidth: 3)
            }.frame(width: 52, height: 52).accessibilityHidden(true)
            Text(s.line ?? "Саманта").font(.body.weight(s.line == nil ? .medium : .semibold)).foregroundStyle(s.line == nil ? Color(red: 0.79, green: 0.79, blue: 0.82) : .white).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).id(s.line).transition(.opacity)
            Button { s.hushed.toggle() } label: { Text(s.hushed ? "Голос" : "Тише").font(.body.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44).background(.white.opacity(0.14), in: .capsule) }
                .buttonStyle(.plain).accessibilityLabel(s.hushed ? "Включить голос Саманты" : "Тише: выключить голос Саманты")
        }
        .frame(minHeight: 66).animation(.easeOut(duration: 0.2), value: s.line).animation(.easeOut(duration: 0.2), value: s.speaking).dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}
private struct EyePreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class V: UIView { override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self } }
    func makeUIView(context: Context) -> V { let v = V(), l = v.layer as! AVCaptureVideoPreviewLayer; l.session = session; l.videoGravity = .resizeAspectFill; return v }
    func updateUIView(_ v: V, context: Context) {}
}
