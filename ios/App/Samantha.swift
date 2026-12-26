import AVFoundation
import Core
import Observation
import SwiftUI

/// Саманта: смотрит на комнату и подгоняет, пока человек не вышел на улицу.
/// Реплики записаны заранее (`Resources/samantha/<id>.m4a`). Реплику без записи читает голос телефона.
@MainActor @Observable final class Samantha {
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
    @ObservationIgnored var note: (String) -> Void = { _ in } { didSet { speaker.note = note } }
    @ObservationIgnored let eyes = SamanthaEyes()
    @ObservationIgnored private var banter: Banter
    @ObservationIgnored private var queued: Remark?
    @ObservationIgnored private var after: (() -> Void)?
    @ObservationIgnored private let speaker = Speaker()
    /// Текущая реплика звучит, а не только показана.
    @ObservationIgnored private var aloud = false
    @ObservationIgnored private var ending: Task<Void, Never>?
    @ObservationIgnored private var fade: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var chat: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var freeAt = Date.distantPast
    @ObservationIgnored private var waitingSince: Date?
    /// Тишина перед следующим замечанием, секунды.
    @ObservationIgnored private var gap = 5.0
    /// Первый взгляд уже был, и в нём улица.
    @ObservationIgnored private var looked = false
    @ObservationIgnored private var outdoors = false

    init() {
        let all = Bundle.main.url(forResource: "lines", withExtension: "json").flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Remark].self, from: $0) } ?? []
        banter = Banter(all, seed: UInt64(Date.now.timeIntervalSince1970))
    }

    // MARK: речь

    /// Реплика по сценарию. Себя не перебивает: новая ждёт конца текущей, из ожидающих остаётся последняя.
    func say(_ tag: String, then: (() -> Void)? = nil) {
        guard let r = banter.say(tag) else { then?(); return }
        if let then { after = then }
        if speaking { queued = r } else { speak(r) }
    }
    /// Реплика не из `lines.json`: вопрос и ответ пробы.
    func say(_ r: Remark) { if speaking { queued = r } else { speak(r) } }
    /// То же, но возвращается, когда договорила или её оборвали.
    func tell(_ r: Remark) async { drop(); speak(r); let mine = turn; while speaking, turn == mine { try? await Task.sleep(for: .seconds(0.05)); if Task.isCancelled { return } } }
    /// Замолкает и забывает, что собиралась сказать.
    func drop() { after = nil; queued = nil; guard speaking else { return }; ending?.cancel(); speaker.stop(); finished(turn) }
    private func speak(_ r: Remark) {
        turn += 1; let mine = turn; fade?.cancel(); speaking = true; line = r.text; queued = nil
        aloud = !hushed; note("say \(r.id) \(aloud ? "voice" : "text")"); if aloud { duck(true) }
        ending = Task {
            // С «Тише» реплика висит столько, сколько её читают.
            if aloud { await speaker.say(r) } else { try? await Task.sleep(for: .seconds(Speaker.reading(r))) }
            if !Task.isCancelled { finished(mine) }
        }
    }
    private func finished(_ t: Int) {
        guard t == turn, speaking else { return }
        ending?.cancel(); speaking = false; aloud = false; freeAt = .now
        if let queued { speak(queued); return }
        duck(false)
        // Субтитр ненадолго остаётся: дочитать.
        fade = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { line = nil } }
        if let a = after { after = nil; a() }
    }
    private func hush() { guard speaking, aloud else { return }; ending?.cancel(); speaker.stop(); duck(false); finished(turn) }

    // MARK: комната

    /// Начинает смотреть вокруг и отпускать замечания. Без камеры говорит общее.
    /// Смотрит и говорит по отдельности: раньше паузу проверяли раз в кадр, и вместо 5-8 секунд выходило 10-14.
    func look() {
        guard watch == nil else { return }
        if SamanthaEyes.allowed { eyes.open(); watching = true }
        looked = false
        watch = Task { [weak self] in
            // Первые кадры камеры чёрные: она ещё подбирает яркость.
            if SamanthaEyes.allowed { try? await Task.sleep(for: .seconds(1)) }
            while !Task.isCancelled {
                guard let self else { return }
                let g = await self.glance()
                guard !Task.isCancelled else { return }
                if let g { self.note("glimpse \(g.things.joined(separator: " ")) \(g.outdoors.map { $0 ? "outdoors" : "indoors" } ?? "unclear")\(g.people ? " people" : "")"); if let o = g.outdoors { self.saw(o) } }
                self.banter.notice(g?.things ?? [], people: g?.people ?? false); self.outdoors = g?.outdoors == true; self.looked = true
                try? await Task.sleep(for: .seconds(Double.random(in: 4...5)))
            }
        }
        chat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(0.3))
                guard let self, !Task.isCancelled else { return }
                // На улице про мебель не шутим.
                guard self.looked, !self.outdoors, !self.speaking, Date.now.timeIntervalSince(self.freeAt) > self.gap else { continue }
                if let r = self.banter.next(waiting: self.waitingSince.map { Date.now.timeIntervalSince($0) } ?? 0) { self.speak(r); self.gap = .random(in: 5...8) }
            }
        }
    }
    private func glance() async -> SamanthaEyes.Glimpse? {
        #if DEBUG
        // -room bed,cat,window: предметы вместо камеры, для симулятора.
        if let r = UserDefaults.standard.string(forKey: "room") { watching = true; return .init(things: r.split(separator: ",").map(String.init), outdoors: false) }
        #endif
        return watching ? await eyes.look(topics: banter.topics) : nil
    }
    /// Человек собирается выйти: с этого момента она считает минуты и первое замечание отпускает быстро.
    func hurry() { if waitingSince == nil { waitingSince = .now; gap = 2 } }
    func rest() { watch?.cancel(); watch = nil; chat?.cancel(); chat = nil; eyes.close(); watching = false }
    func leave() { rest(); after = nil; queued = nil; turn += 1; speaking = false; ending?.cancel(); fade?.cancel(); speaker.stop(); aloud = false; line = nil }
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
                else { Image(systemName: s.hushed ? "text.bubble.fill" : "waveform").font(.system(size: 20, weight: .bold)).symbolEffect(.variableColor.iterative, isActive: s.speaking && !calm) }
                Circle().strokeBorder(s.speaking ? sun : .white.opacity(0.3), lineWidth: 3)
            }.frame(width: 52, height: 52).accessibilityHidden(true)
            Text(s.line ?? "Samantha").font(.body.weight(s.line == nil ? .medium : .semibold)).foregroundStyle(s.line == nil ? Color(red: 0.79, green: 0.79, blue: 0.82) : .white).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).id(s.line).transition(.opacity)
            Button { s.hushed.toggle() } label: { Text(s.hushed ? "Voice" : "Quiet").font(.body.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44).background(.white.opacity(0.14), in: .capsule) }
                .buttonStyle(.plain).accessibilityLabel(s.hushed ? "Turn Samantha's voice on" : "Quiet: turn Samantha's voice off")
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
