import Core
import SwiftUI

/// Настройки для проверки на месте: темп ползунком, частые арки, соло и жанры без бега. Всё действует сразу.
/// Открывается долгим нажатием на метры или на заголовок главного экрана.
struct DevMenu: View {
    @Environment(RunModel.self) private var m
    private static let marks: [(name: String, cadence: Double)] = [("Stand", 0), ("Walk", 105), ("Jog", 150), ("Run", 178)]
    var body: some View {
        @Bindable var m = m
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Readout()
                VStack(spacing: 0) {
                    Toggle(isOn: $m.simulated) { Row("Simulate pace", "\(Int(m.cadence)) spm") }
                    Slider(value: Binding { m.cadence } set: { m.cadence = $0; m.simulated = true }, in: 0...200, step: 1).accessibilityLabel("Pace").accessibilityValue("\(Int(m.cadence)) steps per minute")
                    // Метки стоят под своими местами ползунка: у бегунка радиус около 14 точек.
                    GeometryReader { box in
                        ForEach(Self.marks, id: \.name) { x in
                            Button(x.name) { withAnimation(.easeOut(duration: 0.2)) { m.cadence = x.cadence }; m.simulated = true }.font(.text(15, .bold)).foregroundStyle(quiet).frame(minWidth: 44, minHeight: 40).contentShape(.rect)
                                .position(x: min(box.size.width - 18, max(20, 14 + (box.size.width - 28) * x.cadence / 200)), y: 18)
                        }
                    }.frame(height: 36)
                    Toggle(isOn: Binding { m.broken } set: { m.broken = $0; if $0 { m.simulated = true } }) { Row("Broken step", nil) }
                }
                VStack(spacing: 0) {
                    Row("Arch spacing", "\(Int(m.spacing)) m")
                    Slider(value: $m.spacing, in: Run.spacings, step: 5).accessibilityLabel("Arch spacing").accessibilityValue("\(Int(m.spacing)) metres")
                }
                VStack(alignment: .leading, spacing: Gap.small) {
                    HStack(spacing: Gap.tight) { play("Solo", .white) { m.stage() }; play("Rare", rareTint) { m.stage(rare: true) } }
                    HStack(spacing: Gap.tight) { ForEach(Genre.allCases.prefix(3), id: \.self) { g in play(g.short, g.color) { m.stage(g) } } }
                    HStack(spacing: Gap.tight) { ForEach(Genre.allCases.dropFirst(3), id: \.self) { g in play(g.short, g.color) { m.stage(g) } } }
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
    /// Голос телефона, которым Саманта говорит, пока нет записей.
    private struct Voice: View {
        @Environment(RunModel.self) private var m
        var body: some View {
            let v = PhoneVoices.shared
            VStack(alignment: .leading, spacing: Gap.small) {
                Row("Voice", v.title)
                Button("Say something") { m.voice.trial(alone: m.phase == .home) }.buttonStyle(Big(fill: key, ink: .white))
                if v.ready, v.best.map({ $0.quality == .basic }) ?? true {
                    Text("For a better voice, download an Enhanced or Premium one: Settings → Accessibility → Read & Speak → Voices → English.").font(.text(15, .medium)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
    /// Что игра слышит от тела и что сейчас играет.
    private struct Readout: View {
        @Environment(RunModel.self) private var m
        var body: some View {
            let _ = m.place, x = m.movement, gait = switch x.gait { case .standing: "standing"; case .walking: "walking"; case .running: "running" }, trend = switch x.trend { case .even: ""; case .rising: " ↑"; case .falling: " ↓" }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(gait)\(trend) · \(Int(x.cadence)) spm · energy \(x.energy, specifier: "%.2f") · step \(x.steadiness, specifier: "%.2f")")
                if let n = m.music { Text("\(n.genre.title) · \(n.theme) · \(n.lead.map { "\($0) leads" } ?? "no solo") · heat \(n.heat, specifier: "%.2f")") } else { Text("no music") }
            }.font(.system(size: 14, weight: .medium, design: .monospaced)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
        }
    }
}
