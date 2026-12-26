import Core
import SwiftUI

/// Настройки для проверки на месте: размер зоны, нарастание с дропом и реплики без бега, голос. Размер зоны действует со следующего старта, остальное сразу.
/// Открывается долгим нажатием на метры или на заголовок главного экрана.
struct DevMenu: View {
    @Environment(RunModel.self) private var m
    var body: some View {
        @Bindable var m = m
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 0) {
                    Row(m.phase == .running ? "Zone size, next run" : "Zone size", "\(Int(m.spacing)) m")
                    Slider(value: $m.spacing, in: Run.spacings, step: 10).accessibilityLabel("Zone size").accessibilityValue("\(Int(m.spacing)) metres")
                }
                VStack(alignment: .leading, spacing: Gap.small) {
                    HStack(spacing: Gap.tight) { play("Build-up", .white) { m.buildUp() } }
                    HStack(spacing: Gap.tight) { play("Fork", .white) { m.voice.now(.fork) }; play("Distance", .white) { m.voice.now(.distance) }; play("Talk check", .white) { m.voice.now(.ask) } }.disabled(!m.voice.on).opacity(m.voice.on ? 1 : 0.5)
                    if let v = m.voice.verdict { Text(v).font(.system(size: 14, weight: .medium, design: .monospaced)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true) }
                    if m.phase != .running { Text("Start a run to hear these.").font(.text(15, .medium)).foregroundStyle(quiet) }
                }.disabled(m.phase != .running).opacity(m.phase == .running ? 1 : 0.5)
                Voice()
                if m.phase == .home { Button("Run in a simulation") { m.tuning = false; m.startDemo() }.buttonStyle(Big(fill: key, ink: .white)) }
            }.padding(.horizontal, Gap.side).padding(.top, 28).padding(.bottom, Gap.side)
        }
        .tint(sun).foregroundStyle(.white).background(night)
        .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium)).presentationDragIndicator(.visible).presentationBackground(night)
    }
    private func play(_ t: String, _ c: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Text(t).font(.text(17, .heavy)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(night).padding(.horizontal, Gap.tight).frame(maxWidth: .infinity, minHeight: 48).background(c, in: .capsule).contentShape(.capsule) }.buttonStyle(.plain)
    }
    private struct Row: View {
        let title: String, value: String?
        init(_ t: String, _ v: String?) { title = t; value = v }
        var body: some View { HStack { Text(title).font(.text(19, .bold)); Spacer(); if let value { Text(value).font(.text(19, .bold)).monospacedDigit().foregroundStyle(quiet) } }.frame(minHeight: 40) }
    }
    /// Голос телефона, которым говорит Саманта.
    private struct Voice: View {
        @Environment(RunModel.self) private var m
        var body: some View {
            let v = PhoneVoices.shared
            VStack(alignment: .leading, spacing: Gap.small) {
                Row("Voice", v.title)
                Button("Say something") { m.voice.trial(alone: m.phase == .home) }.buttonStyle(Big(fill: key, ink: .white))
                if v.ready, v.best?.isHers != true {
                    Text("Samantha is meant to sound like Zoe (Premium). Download it in Settings → Accessibility → Read & Speak → Voices → English, then come back. \(v.best == nil ? "There's no English voice yet, so her lines are text only." : "Until then she uses the voice above.")").font(.text(15, .medium)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
