import Core
import SwiftUI

/// Вход в приложение: при первом запуске онбординг, потом игра. С главного экрана онбординг можно пройти снова.
struct Entrance: View {
    @Environment(RunModel.self) private var game
    @State private var intro = Onboarding.wanted
    var body: some View {
        if intro { OnboardingView(game: game) { withAnimation(.easeOut(duration: 0.35)) { intro = false } }.transition(.opacity) }
        else {
            RootView().task { game.boot() }.overlay(alignment: .topTrailing) {
                if game.phase == .home {
                    Button { withAnimation(.easeOut(duration: 0.35)) { intro = true } } label: { Image(systemName: "figure.cooldown").font(.system(size: 23, weight: .bold)).foregroundStyle(.white).frame(width: 58, height: 58).background(night, in: .circle).overlay(Circle().stroke(.white, lineWidth: 2.5)) }
                        .buttonStyle(Press()).accessibilityLabel(Say.again).padding(.trailing, 16).padding(.top, 8)
                }
            }.transition(.opacity)
        }
    }
}
/// Почти чёрный фон из макета «Кольца».
private let ink = Color(red: 0.03, green: 0.03, blue: 0.04), pale = Color(red: 0.79, green: 0.79, blue: 0.82)
/// Кнопка отвечает в момент касания.
private struct Press: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed ? 0.96 : 1).opacity(c.isPressed ? 0.85 : 1).animation(.easeOut(duration: 0.12), value: c.isPressed) } }

struct OnboardingView: View {
    let close: () -> Void
    @State private var o: Onboarding
    /// Угол пальца на кольце и размер кольца, чтобы его считать.
    @State private var angle: Double?
    @State private var ringSize = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var scene
    @Environment(RunModel.self) private var game
    @AccessibilityFocusState private var titled: Bool

    init(game: RunModel, close: @escaping () -> Void) { self.close = close; _o = State(initialValue: Onboarding(game: game)) }

    var body: some View {
        let big = type.isAccessibilitySize
        VStack(spacing: 0) {
            top
            SamanthaBar(s: o.samantha)
            if big {
                ScrollView { VStack(spacing: 16) { ring.frame(height: 210).zIndex(-1); words(big); chips; }.frame(maxWidth: .infinity) }.scrollBounceBehavior(.basedOnSize)
            } else {
                ring.frame(maxHeight: .infinity).zIndex(-1)
                VStack(spacing: 18) { words(big); chips }.frame(minHeight: 150, alignment: .top)
            }
            buttons.padding(.top, 14)
        }
        .padding(.horizontal, 20).padding(.bottom, 6).foregroundStyle(.white)
        .background(ink.ignoresSafeArea())
        .animation(.easeOut(duration: calm ? 0.2 : 0.3), value: o.step).animation(.easeOut(duration: 0.25), value: o.stage).animation(.easeOut(duration: 0.2), value: o.taste).animation(.easeOut(duration: 0.25), value: o.stuck)
        .onAppear { o.open() }
        .onChange(of: o.closed) { close() }
        .onChange(of: scene) { _, s in o.active(s == .active) }
        .onChange(of: o.step) { titled = true }.onChange(of: o.stage) { titled = true }
    }

    private var top: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) { ForEach(1..<6) { i in Capsule().fill(i <= o.step.rawValue ? AnyShapeStyle(sun) : AnyShapeStyle(.white.opacity(0.22))).frame(height: 5) } }.accessibilityElement().accessibilityLabel(Say.step(o.step.rawValue))
            if o.step != .out { Button { finish(running: false) } label: { Text(Say.skipAll).font(.body.weight(.semibold)).foregroundStyle(pale).lineLimit(1).minimumScaleFactor(0.6).padding(.leading, 14).frame(minHeight: 48).contentShape(.rect) }.buttonStyle(Press()) }
        }.frame(minHeight: 48).dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var ring: some View {
        RingView(motion: o.motion, level: { o.sound.level }, around: { o.around })
            .overlay { center.allowsHitTesting(false) }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { ringSize = $0 }
            .contentShape(.circle)
            .gesture(DragGesture(minimumDistance: o.step == .around ? 6 : 1000).onChanged(drag).onEnded { _ in angle = nil })
            .simultaneousGesture(SpatialTapGesture().onEnded { _ in o.tapRing() })
            .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityLabel(ringLabel).accessibilityValue(o.step == .pace && o.cadence > 0 ? "\(o.cadence) \(Say.paceUnit)" : o.taste?.title ?? "")
            .accessibilityAction { o.step == .around ? o.dragRing(by: .pi / 2) : o.tapRing() }
            .accessibilityHidden(o.step == .out || o.step == .talk)
    }
    private var ringLabel: String { switch o.step { case .pace: "Ring. Tap instead of a step"; case .taste: "Ring. Tap instead of a squat"; case .talk: "Ring"; case .around: "Ring. Tap to turn"; case .out: "" } }
    /// В кольце то, что делать, а как только пошло - что вышло.
    @ViewBuilder private var center: some View {
        Group {
            if o.step == .pace, o.cadence > 0 {
                VStack(spacing: 2) {
                    Text("\(o.cadence)").font(.system(size: 64, weight: .heavy).width(.expanded)).monospacedDigit().contentTransition(.numericText(value: Double(o.cadence))).animation(calm ? nil : .snappy(duration: 0.25), value: o.cadence)
                    Text(Say.paceUnit).font(.system(size: 17, weight: .semibold)).foregroundStyle(pale)
                }.lineLimit(1).minimumScaleFactor(0.5)
            } else if o.step == .talk, o.trial.phase == .listening {
                VoiceBars(levels: o.trial.levels)
            } else if o.stage != .done || o.step == .talk, let icon {
                Image(systemName: icon).font(.system(size: 58, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
            }
        }.frame(maxWidth: 150).transition(.opacity)
    }
    private var icon: String? { switch o.step { case .pace: "figure.walk"; case .taste: o.taste == nil ? "arrow.up.and.down" : nil; case .talk: talkIcon; case .around: o.stage == .ready ? "arrow.trianglehead.counterclockwise.rotate.90" : nil; case .out: nil } }

    private var talkIcon: String {
        switch o.trial.phase { case .heard(.easy): "checkmark"; case .heard(.hard): "tortoise.fill"; case .heard: "questionmark"; case .denied, .closed: "mic.slash.fill"; case .asking: "waveform"; default: "mic.fill" }
    }
    private var talkLine: Say.Line {
        switch o.trial.phase {
        case .idle, .permission: Say.talk
        case .room: Say.talkRoom
        case .asking: Say.talkAsking
        case .listening: Say.talkListening(o.trial.question)
        case .heard(.easy): Say.talkEasy
        case .heard(.hard): Say.talkHard
        case .heard: Say.talkNone
        case .denied: Say.talkDenied
        case .closed: Say.talkClosed
        }
    }
    /// Повторять есть что: отказ система второй раз не спросит.
    private var again: Bool { o.step == .talk && o.stage == .done && o.trial.phase != .denied }

    private func drag(_ v: DragGesture.Value) {
        // Угол вокруг центра кольца: палец ведёт мир за собой.
        let c = ringSize, a = atan2(v.location.y - c.height / 2, v.location.x - c.width / 2)
        if let angle { o.dragRing(by: angleDiff(a, angle)) }
        angle = a
    }

    private var line: Say.Line {
        switch (o.step, o.stage) {
        case (.pace, .ready): Say.pace
        case (.pace, .live): Say.pacing
        case (.pace, .done): Say.paced(o.cadence)
        case (.taste, .done): o.taste.map(Say.tasted) ?? Say.taste
        case (.taste, _): o.taste.map(Say.tasting) ?? Say.taste
        case (.talk, _): talkLine
        case (.around, .ready): Say.around
        case (.around, .live): o.roads ? Say.turning : game.status == .denied ? Say.turningDenied : Say.turningBlind
        case (.around, .done): o.roads ? Say.turned : game.status == .denied ? Say.turnedDenied : Say.turnedBlind
        case (.out, _): o.goal.map { Say.out($0.distance, $0.side, knowsPace: o.cadence > 0) } ?? (game.status == .denied ? Say.outDenied : game.status == .loading ? Say.outLoading : Say.outBlind)
        }
    }
    private var note: String? {
        if o.stage == .ready { return switch o.step { case .pace: Say.paceWhy; case .talk: Ear.permission == .unknown ? Say.talkAsk : Say.talkWhy; default: Say.aroundWhy } }
        guard o.stuck else { return nil }
        return switch o.step { case .pace: Say.paceStuck; case .taste: Say.tasteStuck; case .around: Say.turnStuck; case .talk, .out: nil }
    }
    private func words(_ big: Bool) -> some View {
        VStack(spacing: 8) {
            Text(line.title).font(.title.weight(.heavy).width(.expanded)).tracking(-0.4).foregroundStyle(titleColor).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader).accessibilityFocused($titled)
            Text(line.body).font(.title3.weight(.medium)).foregroundStyle(pale).fixedSize(horizontal: false, vertical: true)
            if let note { Text(note).font(.body.weight(.semibold)).foregroundStyle(sun).fixedSize(horizontal: false, vertical: true).padding(.top, 2).transition(.opacity) }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).id(textID).transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: calm ? 0 : 10)), removal: .opacity.animation(.easeOut(duration: 0.1))))
    }
    /// Живые метры и сторона меняются на месте, остальное сменяется целиком.
    private var textID: String { "\(o.step)\(o.step == .talk ? "\(talkLine)" : "\(o.stage)")\(o.taste?.clip ?? "")" }
    private var titleColor: Color { o.step == .taste ? o.taste?.color ?? .white : .white }

    @ViewBuilder private var chips: some View {
        if o.step == .taste, o.stage == .live {
            Flow(gap: 8) {
                ForEach(Genre.allCases, id: \.self) { t in
                    let on = o.taste == t
                    GenreChip(genre: t, title: t.title, on: on, ink: on ? .black : .white, fill: on ? t.color : .white.opacity(0.12), off: "circle.fill", offInk: t.color, font: .body.weight(.bold)) { o.pick(t) }
                }
            }.transition(.opacity)
        }
    }

    private var buttons: some View {
        VStack(spacing: 2) {
            if let go { Button { o.step == .out ? o.goOut() : o.go() } label: { Text(go).font(.title3.weight(.bold)).foregroundStyle(.black).multilineTextAlignment(.center).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 58).background(sun, in: .rect(cornerRadius: 24)) }.buttonStyle(Press()).transition(.opacity) }
            else { Color.clear.frame(height: 58) }
            Button { again ? o.talk() : o.step == .out ? finish(running: false) : o.skip() } label: { Text(again ? Say.talkAgain : o.step == .out ? Say.outMap : Say.skip).font(.body.weight(.semibold)).foregroundStyle(pale).frame(maxWidth: .infinity, minHeight: 48).contentShape(.rect) }.buttonStyle(Press())
                .opacity(o.stage == .done && !again ? 0 : 1).disabled(o.stage == .done && !again)
        }.dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
    private var go: String? {
        switch (o.step, o.stage) {
        case (.pace, .ready): Say.paceGo
        case (.around, .ready): Say.aroundGo
        case (.talk, .ready): Say.talkGo
        case (.talk, .done): Say.go
        case (.taste, .live): o.taste == nil ? nil : Say.tasteGo
        case (.out, _): o.leaving ? Say.outNow : Say.outGo
        case (_, .done): Say.next
        default: nil
        }
    }
    private func finish(running: Bool) { o.close(running: running) }
}

/// Кнопки в строку, лишние переходят на следующую. Строки по центру.
struct Flow: Layout {
    var gap: CGFloat
    func sizeThatFits(proposal p: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = rows(p.width ?? .infinity, subviews); return CGSize(width: p.width ?? r.map(\.width).max() ?? 0, height: r.map(\.height).reduce(0, +) + gap * CGFloat(max(0, r.count - 1)))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        for r in rows(b.width, subviews) {
            var x = b.midX - r.width / 2
            for i in r.items { let s = size(subviews[i], b.width); subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s)); x += s.width + gap }
            y += r.height + gap
        }
    }
    private func size(_ v: LayoutSubview, _ width: CGFloat) -> CGSize { let s = v.sizeThatFits(.unspecified); return s.width > width ? v.sizeThatFits(ProposedViewSize(width: width, height: nil)) : s }
    private func rows(_ width: CGFloat, _ v: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var out: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        for i in v.indices {
            let s = size(v[i], width)
            if let l = out.last, l.width + gap + s.width <= width { out[out.count - 1] = (l.items + [i], l.width + gap + s.width, max(l.height, s.height)) } else { out.append(([i], s.width, s.height)) }
        }
        return out
    }
}
