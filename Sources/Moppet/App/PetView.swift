import SwiftUI
import AppKit
import MarkdownUI
import Pet

// MARK: - Pet interaction (AppKit layer)

/// Invisible marker view: "this rectangle is real, clickable content".
/// Attached as a background to the bubble / question / approval cards; the
/// avatar's MatePetInteractionNSView doubles as its own marker.
final class HitRegionView: NSView {}

struct HitRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> HitRegionView { HitRegionView() }
    func updateNSView(_ view: HitRegionView, context: Context) {}
}

/// Hosting view for the pet panel. The panel can be MUCH wider than the avatar
/// while a wide answer is showing (adaptive bubble width) — the empty
/// transparent space must fall through to the apps underneath instead of
/// swallowing clicks. A click only belongs to Moppet when it lands on real
/// content (a hit-region marker or the avatar interaction layer).
/// 判断窗口内某点是否落在「可点击区域」（模型不透明像素 / 气泡卡片 / 功能按钮）。
///
/// 只靠 `hitTest` 返回 nil 并不能把点击让给下面的 App：点击先按窗口排层派发，
/// 窗口自身仍会吃掉它。PetPanelController 用这个协议按光标位置动态切换
/// `ignoresMouseEvents`，实现真正的穿透。
@MainActor
protocol PetHitRegionProviding: AnyObject {
    func acceptsClick(atWindowPoint point: NSPoint) -> Bool
}

final class PetPanelHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return super.hitTest(point) }
        // `point` arrives in the superview's coordinate space.
        let local = convert(point, from: superview)
        return containsHitRegion(local) ? super.hitTest(point) : nil
    }

    private func containsHitRegion(_ point: NSPoint) -> Bool {
        func walk(_ view: NSView) -> Bool {
            if let interaction = view as? MatePetInteractionNSView {
                // NSView.hitTest expects a point in its superview's coordinates.
                // The avatar owns only opaque model pixels, not its whole frame.
                let parentPoint = interaction.superview?.convert(point, from: self) ?? point
                return interaction.hitTest(parentPoint) != nil
            }
            if view is HitRegionView,
               view.bounds.contains(view.convert(point, from: self)) {
                return true
            }
            return view.subviews.contains(where: walk)
        }
        return walk(self)
    }
}

extension PetPanelHostingView: PetHitRegionProviding {
    func acceptsClick(atWindowPoint point: NSPoint) -> Bool {
        let local = convert(point, from: nil)
        return bounds.contains(local) && containsHitRegion(local)
    }
}

/// Click/double-click/drag/cursor/right-click layer that sits ON TOP of the
/// 3D scene.
/// NSMenuItem does not retain its target — a subclass keeps the closure alive
/// for as long as the menu (and its items) live.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("unsupported") }

    @objc private func fire() { handler() }
}

/// Visual tone of a speech-bubble message. `QuickChat` marks failed turns
/// with a leading "✗"; the bubble renders that as a designed status badge
/// instead of leaking the raw glyph into the prose.
enum PetBubbleTone: Equatable {
    case neutral
    case error

    init(message: String) {
        self = message.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("✗")
            ? .error : .neutral
    }
}

/// Splits the bus message into a renderable body + tone. Error messages
/// arrive as `✗ <detail>`; the badge supplies the glyph, so it is stripped
/// from the prose (a raw "✗ " at 12pt reads as a pasted log line).
private struct PetBubblePresentation {
    let tone: PetBubbleTone
    let body: String

    init(_ message: String) {
        tone = PetBubbleTone(message: message)
        guard tone == .error else { body = message; return }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = String(trimmed.drop(while: { $0 == "✗" }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare "✗" still has to say something: an empty row with a badge
        // is the broken-card look this bubble must never show.
        if stripped.hasPrefix("Required context exceeds the input budget") {
            body = L("This conversation is too long. Shorten the message or choose a model with more context.")
        } else {
            body = stripped.isEmpty ? trimmed : stripped
        }
    }
}

/// Markdown body of the speech bubble. Extracted so it can be laid out
/// offscreen by `--probe-pet-bubble` (the bubble has regressed twice on
/// sizing; the probe measures real laid-out heights).
struct PetBubbleContent: View {
    let message: String
    let width: CGFloat

    var body: some View {
        // Markdown("") lays out as nothing, which is exactly the empty card
        // this bubble must never show — fall back to the hint text.
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? PetBus.emptyAnswerHint : message
        let presentation = PetBubblePresentation(text)
        Group {
            switch presentation.tone {
            case .error:
                errorBody(presentation.body)
            case .neutral:
                // Answers arrive as markdown (bold, lists, code); the same
                // engine as the chat transcript renders them.
                Markdown(presentation.body)
                    .markdownTheme(.airiChat)
                    .markdownTextStyle {
                        FontSize(12)
                        ForegroundColor(Airi.neutral900)
                    }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Failed turns get a badge + a little more leading so the alert reads
    /// as a status, not as another paragraph of the answer.
    private func errorBody(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Airi.danger)
                .frame(width: 20, height: 20)
                // The icon carries the failed-turn state for VoiceOver; the
                // detail text alone may read like an ordinary paragraph.
                .accessibilityLabel(Text(L("Failed")))
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Airi.neutral900)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Scroll metrics reported by the bubble's scrolling viewport.
private struct BubbleContentMetrics: Equatable {
    var contentHeight: CGFloat = 0
    var offset: CGFloat = 0
}

private struct BubbleContentMetricsKey: PreferenceKey {
    static var defaultValue = BubbleContentMetrics()
    static func reduce(value: inout BubbleContentMetrics, nextValue: () -> BubbleContentMetrics) {
        value = nextValue()
    }
}

private struct BubbleViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Coordinate space shared by SlimScrollView's offset reader (statics are not
/// allowed on generic types).
private enum BubbleScrollSpace {
    static let name = "petBubbleScroll"
}

/// Vertical ScrollView with a SLIM custom indicator. The system overlay thumb
/// (wide capsule + groove) read as a heavy bar inside the small speech card —
/// this one is a 3pt rounded sliver that only appears while the content
/// actually overflows, and tracks the scroll position smoothly.
struct SlimScrollView<Content: View>: View {
    @ViewBuilder var content: () -> Content

    @State private var metrics = BubbleContentMetrics()
    @State private var viewportHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content()
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: BubbleContentMetricsKey.self,
                            value: BubbleContentMetrics(
                                contentHeight: geo.size.height,
                                offset: -geo.frame(in: .named(BubbleScrollSpace.name)).minY))
                    }
                )
        }
        .coordinateSpace(name: BubbleScrollSpace.name)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: BubbleViewportHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(BubbleContentMetricsKey.self) { metrics = $0 }
        .onPreferenceChange(BubbleViewportHeightKey.self) { viewportHeight = $0 }
        .overlay(alignment: .trailing) { indicator }
        // Scrolling content must not paint past the card's rounded corners.
        .clipShape(RoundedRectangle(cornerRadius: Airi.radiusPetBubble, style: .continuous))
    }

    private var overflow: CGFloat { metrics.contentHeight - viewportHeight }

    @ViewBuilder
    private var indicator: some View {
        if overflow > 1, viewportHeight > 0, metrics.contentHeight > 0 {
            let track = viewportHeight - 12
            let length = max(28, track * viewportHeight / metrics.contentHeight)
            let fraction = overflow > 0
                ? min(1, max(0, metrics.offset / overflow))
                : 0
            Capsule()
                .fill(Airi.neutral400.opacity(0.5))
                .frame(width: 3, height: length)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.vertical, 6)
                .padding(.trailing, 3)
                .offset(y: fraction * max(0, track - length))
                .airiAnimation(.easeOut(duration: 0.12), value: fraction)
                .allowsHitTesting(false)
        }
    }
}

/// The reading area stays calm. Only the film around it catches the light.
private struct SoapFilm: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var shimmer: AngularGradient {
        AngularGradient(colors: [.white, .cyan, .white, .pink.opacity(0.66),
                                 .white, .mint, .cyan, .white, .purple.opacity(0.48), .white],
                        center: .center, angle: .degrees(26))
    }

    var body: some View {
        GeometryReader { proxy in
            let r = min(34, proxy.size.height / 2)
            let rim = RoundedRectangle(cornerRadius: r, style: .circular)
            let dark = scheme == .dark
            ZStack {
                if opaque || contrast == .increased {
                    rim.fill(MoppetGlass.pearl)
                } else {
                    if #available(macOS 26, *) {
                        rim.fill(.clear).glassEffect(.clear, in: rim)
                    } else {
                        PetGlassBackdrop(cornerRadius: r, material: .underWindowBackground)
                            .opacity(0.40)
                    }
                    rim.fill(MoppetGlass.pearl.opacity(dark ? 0.51 : 0.34))
                    rim.strokeBorder(shimmer, lineWidth: 4)
                        .blur(radius: 3).opacity(0.25).clipShape(rim)
                    rim.fill(LinearGradient(colors: [.white.opacity(dark ? 0.14 : 0.28), .clear,
                                                    .clear, .cyan.opacity(0.09)],
                                            startPoint: .top, endPoint: .bottom))
                }
                rim.strokeBorder(shimmer, lineWidth: 1.0).opacity(0.74)
                rim.inset(by: 1.5).stroke(.white.opacity(dark ? 0.15 : 0.38), lineWidth: 0.5)
                if contrast == .increased { rim.strokeBorder(Color.primary, lineWidth: 1.6) }
                // Curved reflections stay outside the type, even on a one-line reply.
                Path { p in
                    p.addArc(center: CGPoint(x: r, y: r), radius: r - 5,
                             startAngle: .degrees(210), endAngle: .degrees(264), clockwise: false)
                }
                .stroke(.white.opacity(0.91), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                Capsule().fill(.white.opacity(0.76)).frame(width: 6, height: 2.5)
                    .position(x: r + 6, y: 5)
            }
        }
        .allowsHitTesting(false)
    }

    func bead(_ size: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [.white.opacity(0.24), .cyan.opacity(0.30), .white.opacity(0.72)],
                                 center: .center, startRadius: 0, endRadius: size * 0.5))
            .overlay(Circle().strokeBorder(shimmer, lineWidth: 0.95))
            .overlay(Circle().fill(.white).frame(width: size * 0.23, height: size * 0.23)
                .offset(x: -size * 0.18, y: -size * 0.19))
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.14), radius: 1.5, y: 1)
    }
}

/// A fitted speech bubble with two separate droplets pointing toward the head.
struct PetBubbleCard: View {
    let message: String
    let width: CGFloat
    let maxHeight: CGFloat
    static let trail: CGFloat = 18

    var body: some View {
        let viewport = max(1, maxHeight - Self.trail)
        ViewThatFits(in: .vertical) {
            content
            SlimScrollView { content }.frame(height: viewport)
        }
        .frame(width: width)
        .frame(maxHeight: viewport, alignment: .bottom)
        .fixedSize(horizontal: false, vertical: true)
        .background(HitRegion())
        .background(SoapFilm())
        .padding(.bottom, Self.trail)
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                SoapFilm().bead(12).offset(x: -11, y: -5)
                SoapFilm().bead(6)
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .help(PetBubbleTone(message: message) == .error ? message : "")
    }

    private var content: some View {
        PetBubbleContent(message: message, width: width)
    }
}

/// `--probe-pet-bubble`: lay the bubble out inside a pet-panel-sized VStack
/// (mole replaced by a flexible filler) and print the height it actually
/// gets. Short text must hug its content; long text must stop at the cap.
/// The second pass mirrors the REAL layout chain (card + reserved mole strip)
/// and asserts the mole keeps its height — the "pet disappeared behind a wide
/// answer" regression — and that card and mole strip share a center line:
/// the pet must sit mid-bubble, left-right symmetric.
@MainActor
enum PetBubbleProbe {
    /// Named coordinate space the card/mole centers are measured in (the
    /// probe's panel-sized VStack).
    static let chainSpace = "petBubbleProbeChain"

    private final class Store {
        var heights: [String: CGFloat] = [:]
        var moleHeights: [String: CGFloat] = [:]
        var natural: [String: CGFloat] = [:]
        var cardCenterX: [String: CGFloat] = [:]
        var moleCenterX: [String: CGFloat] = [:]
    }

    static func run() -> Never {
        let store = Store()
        let cases: [(CGFloat, CGFloat)] = [(200, 320), (250, 400)]
        let texts: [(String, String)] = [
            ("short", "嗨！我是 Zome ✨ 点我聊天 · 双击开完整窗口"),
            ("long", String(repeating: "很长的回答内容需要滚动才能看完。", count: 40)),
        ]
        for (panelW, panelH) in cases {
            for (label, text) in texts {
                let key = "\(label) \(Int(panelW))x\(Int(panelH))"
                let width = PetView.bubbleWidth(for: text, maxWidth: panelW - 24)
                let cap = max(96, min(208, panelH * 0.62))
                let host = NSHostingView(rootView:
                    VStack(spacing: 4) {
                        PetBubbleCard(message: text, width: width, maxHeight: cap)
                            .background(GeometryReader { g in
                                Color.clear.onAppear {
                                    store.heights[key] = g.size.height
                                }
                            })
                        Color.clear.frame(maxHeight: .infinity)
                    }
                    .frame(width: panelW, height: panelH)
                )
                host.frame = NSRect(x: 0, y: 0, width: panelW, height: panelH)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                print("probe \(key): bubbleH=\(Int(store.heights[key] ?? -1)) cap=\(Int(cap)) "
                      + "width=\(Int(width)) fits=\((store.heights[key] ?? 999) <= cap)")

                // --- Full chain: does the mole survive a long answer? ---
                let moleH = max(120, panelH - 130)
                let naturalHost = NSHostingView(rootView:
                    PetBubbleContent(message: text, width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(GeometryReader { g in
                            Color.clear.onAppear { store.natural[key] = g.size.height }
                        })
                )
                naturalHost.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
                naturalHost.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                let natural = store.natural[key] ?? 60
                let cardH = min(max(natural + PetBubbleCard.trail + 2, 48), max(80, panelH - moleH - 10))
                let targetH = max(panelH, cardH + 4 + moleH + 6)
                let fullHost = NSHostingView(rootView:
                    VStack(spacing: 4) {
                        PetBubbleCard(message: text, width: width, maxHeight: cardH)
                            .background(GeometryReader { g in
                                Color.clear.onAppear {
                                    store.heights[key] = g.size.height
                                    store.cardCenterX[key] =
                                        g.frame(in: .named(Self.chainSpace)).midX
                                }
                            })
                        Color.clear
                            .aspectRatio(230.0 / 270.0, contentMode: .fit)
                            .frame(maxWidth: max(120, panelW - 20),
                                   maxHeight: max(120, panelH - 130))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.horizontal, 10)
                            .layoutPriority(-1)
                            .background(GeometryReader { g in
                                Color.clear.onAppear {
                                    store.moleHeights[key] = g.size.height
                                    store.moleCenterX[key] =
                                        g.frame(in: .named(Self.chainSpace)).midX
                                }
                            })
                    }
                    .coordinateSpace(name: Self.chainSpace)
                    .frame(width: panelW, height: targetH)
                )
                fullHost.frame = NSRect(x: 0, y: 0, width: panelW, height: targetH)
                fullHost.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                let mole = store.moleHeights[key] ?? -1
                let estimate = PetView.bubbleHeight(for: text, width: width)
                let drift = abs((store.cardCenterX[key] ?? -1) - (store.moleCenterX[key] ?? -2))
                print("probe \(key): cardH=\(Int(cardH)) panelH=\(Int(targetH)) "
                      + "moleH=\(Int(mole)) moleKept=\(mole >= moleH - 2) "
                      + "natural=\(Int(natural)) estimate=\(Int(estimate)) "
                      + "centerDrift=\(String(format: "%.1f", drift)) symmetric=\(drift < 0.5)")
            }
        }
        let allHeights = store.heights.count == cases.count * texts.count
        let moleKept = store.moleHeights.values.allSatisfy { $0 >= 118 }
        var allSymmetric = true
        for (key, cardX) in store.cardCenterX {
            let moleX = store.moleCenterX[key] ?? cardX - 10
            if abs(cardX - moleX) >= 0.5 { allSymmetric = false }
        }
        // Exercise the real renderer container and message stack. The placeholder
        // above cannot detect a detached short bubble in a scaled panel.
        let bus = PetBus()
        bus.state = .sad
        bus.message = "✗ Required context exceeds the input budget (13468 > 5735)"
        let renderer = MatePetEngine()
        let view = PetView(panel: nil, engine: renderer, bus: bus, bubbleVisible: true)
        let host = PetPanelHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        let attached = checkGap(host, renderer: renderer)
        exit(attached && allHeights && moleKept && allSymmetric ? 0 : 2)
    }

    private static func checkGap(_ host: NSView, renderer: MatePetEngine) -> Bool {
        var card: CGRect?
        var scene: CGRect?
        func locate(_ child: NSView) {
            if child is HitRegionView { card = child.convert(child.bounds, to: host) }
            if child is MatePetInteractionNSView { scene = child.convert(child.bounds, to: host) }
            child.subviews.forEach(locate)
        }
        locate(host)
        var attached = false
        if let card, let scene {
            let gap = (host.isFlipped ? scene.minY - card.maxY : card.minY - scene.maxY) - PetBubbleCard.trail
            let inset = scene.height * renderer.headroom.fraction
            print("probe live: card=\(card) scene=\(scene) headGap=\(gap + inset)")
            attached = (-1...14).contains(gap + inset) && card.width <= 249 && abs(card.midX - scene.midX) < 1
        }
        return attached
    }

    /// Run after launch on the normal AppKit event loop. Wait for painted
    /// pixels, not just the model-loading event or a pre-load transparent mask.
    static func checkLive() async -> Never {
        let bus = PetBus()
        bus.state = .sad
        bus.message = "✗ Required context exceeds the input budget (13468 > 5735)"
        let renderer = MatePetEngine()
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: PetSettings.currentSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.ignoresMouseEvents = true
        let view = PetView(panel: panel, engine: renderer, bus: bus, bubbleVisible: true)
        let host = PetPanelHostingView(rootView: view)
        panel.contentView = host
        panel.center()
        panel.orderFrontRegardless()
        let deadline = Date().addingTimeInterval(45)
        while !(renderer.isModelReady && renderer.headroom.fraction > 0) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard renderer.isModelReady, renderer.headroom.fraction > 0 else {
            print("probe missing painted silhouette", renderer.isModelReady, renderer.hasPixelHitMask)
            exit(3)
        }
        // Let the entry animation and camera framing settle before measuring.
        try? await Task.sleep(for: .seconds(4))
        let attached = checkGap(host, renderer: renderer)
        print("probe window=\(panel.windowNumber) inset=\(renderer.headroom.fraction)")
        fflush(stdout)
        try? await Task.sleep(for: .seconds(2))
        panel.orderOut(nil)
        exit(attached ? 0 : 2)
    }
}

// MARK: - PetState → MatePet mapping

extension PetState {
    /// The Pet module deliberately does not import Moppet's Core types;
    /// the app maps its richer bus state onto the renderer's small vocabulary.
    var matePetState: MatePetState {
        switch self {
        case .idle: return .idle
        case .thinking: return .thinking
        case .talking: return .talking
        case .scanning: return .scanning
        case .cleaning: return .cleaning
        case .celebrating: return .celebrating
        case .sleeping: return .sleeping
        case .sad: return .sad
        }
    }
}

// MARK: - Pet view (MatePet avatar + bubble + quick chat)

struct PetView: View {
    weak var panel: NSPanel?
    let engine: any MatePetRendering
    /// Probe hook (`--probe-pet-panel`): replace the launch greeting with the
    /// long probe answer so it cannot be overwritten after the panel appears.
    static var debugLongAnswerOnAppear = false

    @State private var bus = PetBus.shared
    @State private var bubbleVisible = false
    @State private var bubbleHideTask: Task<Void, Never>?

    /// Smoke seam (`--smoke`, bug petview-bubble-hardcap-missing-task-nav-
    /// reserve): the memberwise init keeps `bubbleVisible` false, but the
    /// vertical-budget math only runs while the bubble is up. This builds the
    /// view with the bubble forced visible so the live private math
    /// (moleHeight → bubbleHardCap → bubbleCardHeight → targetPanelHeight)
    /// can be read off a detached instance — pure geometry, no window. The
    /// defaults keep the production `PetView(panel:)` call shape working.
    init(panel: NSPanel?,
         engine: any MatePetRendering,
         bus: PetBus = PetBus.shared,
         bubbleVisible: Bool = false) {
        self.panel = panel
        self.engine = engine
        self._bus = State(initialValue: bus)
        self._bubbleVisible = State(initialValue: bubbleVisible)
        self._bubbleHideTask = State(initialValue: nil)
        self._petAnswers = State(initialValue: [:])
        self._answeredRequestID = State(initialValue: nil)
    }

    /// Smoke seam (`--smoke`): the live vertical-budget numbers in one read —
    /// mole strip height, screen-room hard cap, clamped card height, and the
    /// full panel height (task-nav reserve and pending input/approval cards
    /// included when they are showing).
    var smokeVerticalBudget: (mole: CGFloat, hardCap: CGFloat, card: CGFloat, panel: CGFloat) {
        (moleHeight, bubbleHardCap, bubbleCardHeight, targetPanelHeight)
    }

    var body: some View {
        VStack(spacing: 4) {
            userInputCard
            approvalCard
            bubble
                .offset(y: speechInset)
                .airiAnimation(.easeOut(duration: 0.12), value: speechInset)
                .zIndex(1)
            ZStack {
                MatePetSceneView(engine: engine)
                // AppKit interaction layer on top of the WebGL scene; it owns
                // every pointer gesture so WKWebView never fights for events.
                MatePetInteractionView(
                    panel: panel,
                    engine: engine,
                    onTap: {
                        if bubbleVisible {
                            // Click during a visible bubble means "dismiss
                            // it" — same effect as the auto-hide (cancel the
                            // pending timer, drop the bubble, settle talking
                            // back to idle). The input bar is NOT toggled:
                            // closing a bubble and opening a bar in one tap
                            // reads as a glitch. During a streaming turn the
                            // dismissal also covers the rest of the turn —
                            // every token used to pop the bubble right back.
                            bubbleHideTask?.cancel()
                            withAnimation(Airi.controlAnimation) { bubbleVisible = false }
                            if bus.state == .talking { bus.setState(.idle) }
                            bus.dismissStreaming()
                            bus.noteBubbleHidden()   // 任务摘要被点掉：后续进度保持安静
                        } else if bus.state == .celebrating || bus.state == .sad {
                            // Click during a celebration or a sad moment
                            // means "got it" — settle back to idle.
                            bus.settle()
                        } else if bus.state == .sleeping {
                            // A click on a sleeping pet wakes it (the old
                            // path ignored Sleep — the pet napped forever).
                            bus.say(L("Awake! ✨"), state: .talking)
                        } else {
                            QuickChat.shared.toggleInput()
                        }
                    },
                    onDoubleTap: {
                        WindowRouter.shared.showChat()
                    },
                    onInteraction: {
                        MatePetWander.shared.noteInteraction()
                    },
                    onAffection: { action in
                        guard bus.state == .idle || bus.state == .talking else { return }
                        respondToTouch(action)
                    },
                    buildMenu: petMenu
                )
            }
            // Match the actual camera rectangle. At large scales the panel's
            // extra height belongs above the conversation, never between it and the head.
            .frame(width: avatarHeight * 230 / 270, height: avatarHeight)
            // The bubble card is centered in the panel, so the avatar rides the
            // panel's center too (symmetric 10pt side margins). The panel still
            // widens LEFTWARD (right edge pinned), so a wide answer glides
            // the pet left to stay centered instead of pushing it off-screen.
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 10)

        }
        // Content pins to the panel's BOTTOM edge. syncPanelSize keeps the
        // panel's bottom edge fixed and grows it upward, so the pet must ride
        // that edge — a centered stack would drift the pet vertically on
        // every resize, and when the frame is taller than its content (short
        // bubble at a large pet scale) it would split the slack above AND
        // below, detaching the bubble from the pet's head.
        .frame(width: targetPanelWidth,
               height: targetPanelHeight,
               alignment: .bottom)
        .onChange(of: targetPanelSize) { _, size in
            syncPanelSize(size)
        }
        .onChange(of: bus.messageID) { _, _ in
            bubbleHideTask?.cancel()
            withAnimation(Airi.controlAnimation) { bubbleVisible = true }
            let interval = bus.messageHideInterval ?? bus.autoHideInterval
            engine.say(bus.message, seconds: interval > 0 ? interval : nil)
            engine.setTalking(bus.state == .talking)
            // 0 = keep the bubble until the next say() (streaming answers).
            guard interval > 0 else { return }
            bubbleHideTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled else { return }
                withAnimation(Airi.controlAnimation) { bubbleVisible = false }
                engine.setTalking(false)
                if bus.state == .talking { bus.setState(.idle) }
                bus.noteBubbleHidden()   // 摘要气泡到时隐藏：失去显示面
            }
        }
        .onChange(of: bus.state, initial: true) { _, newState in
            engine.setState(newState.matePetState)
            engine.setTalking(newState == .talking)
        }
        .onAppear {
            guard bus.state == .idle else { return }
            if Self.debugLongAnswerOnAppear {
                let long = String(
                    repeating: "这是一段很长的回答内容，用来验证气泡变宽变高时宠物依然完整显示。",
                    count: 10)
                bus.say(long, state: .talking, hideAfter: 0)
                return
            }
            bus.say(String(format: L("Hi, I’m %@. Right-click to play!"),
                           PetIdentity.name),
                    state: .talking)
        }
    }

    private func respondToTouch(_ action: MatePetAction) {
        // Never replace a streamed answer, approval, task result or persistent error.
        if bus.state == .idle && !bubbleVisible && !bus.streamingTurnActive
            && !bus.showingTaskAnswer && pendingCardsHeight == 0 {
            let line: String
            switch action {
            case .pet: line = L("That feels nice!")
            case .wave: line = L("Hi! Over here!")
            case .dance: line = L("Dance with me!")
            default: return
            }
            bus.say(line, hideAfter: 2.6)
        }
        engine.play(action)
    }

    /// The first ring contains social actions. The second keeps desktop controls together.
    private func petMenu() -> NSMenu {
        let menu = NSMenu(title: L("Close"))
        let more = NSMenu(title: L("Back"))
        func item(_ title: String, _ symbol: String, in page: NSMenu? = nil,
                  checked: Bool = false, detail: String? = nil, action: @escaping () -> Void) {
            let entry = ClosureMenuItem(title: title, handler: action)
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            entry.state = checked ? .on : .off
            entry.toolTip = detail
            (page ?? menu).addItem(entry)
        }
        item(L("Chat"), "bubble.left.and.bubble.right") { WindowRouter.shared.showChat() }
        item(L("Head pat"), "hand.raised") { respondToTouch(.pet) }
        item(L("Wave"), "hand.wave") { respondToTouch(.wave) }
        item(L("Dance"), "music.note") { respondToTouch(.dance) }
        if bus.state == .sleeping {
            item(L("Wake"), "sun.max") { bus.say(L("Awake! ✨"), state: .talking) }
        } else {
            item(L("Sleep"), "moon.zzz") { bus.say("Zzz…", state: .sleeping) }
        }
        let next = NSMenuItem(title: L("More"), action: nil, keyEquivalent: "")
        next.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        next.submenu = more
        menu.addItem(next)

        item(L("Main Window"), "macwindow", in: more) { WindowRouter.shared.showMain() }
        item(L("Quick Scan"), "magnifyingglass", in: more) { QuickScan.run() }
        item(L("Stretch"), "figure.flexibility", in: more) { engine.play(.stretch) }
        item(L("Chibi"), "face.smiling", in: more, checked: MatePetSettings.chibi,
             detail: MatePetSettings.chibi ? L("Chibi Mode: On") : L("Chibi Mode: Off")) {
            engine.setChibi(!MatePetSettings.chibi)
        }
        item(L("Wander"), "figure.walk", in: more, checked: MatePetSettings.wander,
             detail: MatePetSettings.wander ? L("Wander: On") : L("Wander: Off")) {
            MatePetSettings.wander.toggle()
            MatePetWander.shared.refresh()
        }
        item(L("Sound"), MatePetSettings.muted ? "speaker.slash" : "speaker.wave.2",
             in: more, checked: !MatePetSettings.muted,
             detail: MatePetSettings.muted ? L("Sound: Off") : L("Sound: On")) {
            engine.setMuted(!MatePetSettings.muted)
        }
        item(L("Hide Pet"), "eye.slash", in: more) { PetPanelController.shared.hideWithAnimation() }
        return menu
    }

    // MARK: Speech bubble

    /// Measured bubble TEXT width for `message`, clamped to `maxWidth`:
    /// a short message sits compactly on one line, a long one wraps at the
    /// available width. MarkdownUI's own ideal width is unreliable for this,
    /// so the width is estimated per character (CJK/emoji/fullwidth ≈ 13pt
    /// at font 12, ASCII ≈ 7.2pt) over the longest line.
    ///
    /// The +38 reserves the 18pt horizontal insets and 2pt of slack;
    /// error rows also reserve the badge + gap (28pt), and their minimum
    /// keeps that gutter from squeezing a two-word message into a column.
    ///
    /// The old version capped the card at the 250pt pet panel; a long answer
    /// wrapped into a skinny strip that was hard to read. `maxWidth` now
    /// derives from the room between the pet's right edge and the screen's
    /// left edge, so the bubble can stretch toward the screen edge.
    static func bubbleWidth(for message: String, maxWidth: CGFloat) -> CGFloat {
        func lineWidth(_ line: Substring) -> CGFloat {
            line.reduce(CGFloat(0)) { acc, ch in
                acc + (ch.unicodeScalars.first.map { $0.value > 0x2E80 ? 13 : 7.2 } ?? 7.2)
            }
        }
        let longest = PetBubblePresentation(message).body
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(lineWidth)
            .max() ?? 0
        let gutter: CGFloat = PetBubbleTone(message: message) == .error ? 28 : 0
        let cap = max(96, maxWidth)
        return min(cap, max(80 + gutter, longest + 38 + gutter))
    }

    /// Large avatars still speak in short lines. Limit error messages separately.
    private var maxBubbleTextWidth: CGFloat {
        let base = PetSettings.currentSize.width - 24
        let ceiling: CGFloat = PetBubbleTone(message: bubbleMessage) == .error ? 248 : 332
        guard let panel else { return min(ceiling, base) }
        let visible = panel.screen?.visibleFrame ?? panel.frame
        return min(ceiling, max(base, panel.frame.maxX - visible.minX - 40))
    }

    /// Never lay out a blank card: `PetBus` already substitutes a hint for an
    /// empty message, this is the view-side guard (probe paths, future
    /// callers). Width, height and content all read THIS, so a blank message
    /// can't produce a wide empty bubble either.
    private var bubbleMessage: String {
        bus.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? PetBus.emptyAnswerHint : bus.message
    }

    private var bubbleWidth: CGFloat {
        Self.bubbleWidth(for: bubbleMessage, maxWidth: maxBubbleTextWidth)
    }

    /// Panel width the layout wants: the base pet size while the bubble is
    /// hidden, wide enough for the whole bubble card while it shows.
    private var targetPanelWidth: CGFloat {
        guard bubbleVisible else { return PetSettings.currentSize.width }
        // The queue nav can be wider than a very short bubble; reserve its
        // width so the panel never clips the capsule.
        let nav: CGFloat = bus.showingTaskAnswer && bus.taskAnswerCount > 1 ? 150 : 0
        return max(PetSettings.currentSize.width, max(bubbleWidth, nav) + 24)
    }

    // MARK: Vertical budget
    //
    // The mole's strip is RESERVED, never negotiable: a wide card made long
    // answers fit without scrolling, ViewThatFits then handed the whole panel
    // height to the card and squeezed the mole into a 50pt sliver (the "pet
    // disappeared" report). Instead the panel GROWS UPWARD — bottom edge
    // pinned so the pet stays put — and only when the screen runs out does the
    // card start scrolling.

    /// Move only the card into the camera's transparent headroom. Leave a
    /// little space for the hair between mask samples and keep the feet fixed.
    private var speechInset: CGFloat {
        guard bubbleVisible, let web = engine as? MatePetEngine else { return 0 }
        return max(0, avatarHeight * web.headroom.fraction - 2)
    }

    private var avatarHeight: CGFloat {
        min(moleHeight, max(120, PetSettings.currentSize.width - 20) * 270 / 230)
    }

    /// Height kept for the mole (its canonical 270pt at the default scale).
    private var moleHeight: CGFloat {
        max(120, PetSettings.currentSize.height - 130)
    }

    /// Estimated height of the pending user-input card (`userInputCard`
    /// above): 8pt card padding, the "Quick question" header line, one
    /// question text + option-chip row per question, then the two caption
    /// lines. Deterministic like bubbleHeight — the panel resizes itself
    /// mid-layout, so a preference-based measure never settles here.
    private var userInputCardEstimate: CGFloat {
        guard let request = UserInputCenter.shared.pending else { return 0 }
        let textWidth: CGFloat = 236 - 16          // card padding (8 × 2)
        var height: CGFloat = 16 + 14              // card padding + header line
        for question in request.questions {
            // Question text (size-10 font, lineLimit(2)): a CJK glyph ≈ 10pt,
            // anything else ≈ 5.5pt, wrapped at the card's inner width.
            let lineWidth = question.question.reduce(CGFloat(0)) { acc, ch in
                acc + (ch.unicodeScalars.first.map { $0.value > 0x2E80 ? 10 : 5.5 } ?? 5.5)
            }
            height += min(2, max(1, ceil(lineWidth / textWidth))) * 14
            height += 2                             // the block's inner spacing
            height += 20                            // option-chip capsule row
        }
        height += 26                                // "Answer in chat…" + footnote
        height += 4 * CGFloat(request.questions.count + 2)   // VStack(spacing: 4)
        return height
    }

    /// Estimated height of the pending approval card (`approvalCard` above):
    /// 8pt card padding, title + detail lines (each line-limited) and the
    /// Deny/Approve button row (AiriButton's 8pt vertical padding + 13pt text).
    private var approvalCardEstimate: CGFloat {
        guard let request = ApprovalCenter.shared.pending else { return 0 }
        let textWidth: CGFloat = 236 - 16
        var height: CGFloat = 16                    // card padding
        // Title (size-11 font, lineLimit(2)): a CJK glyph ≈ 11pt, else ≈ 6pt.
        let titleWidth = request.title.reduce(CGFloat(0)) { acc, ch in
            acc + (ch.unicodeScalars.first.map { $0.value > 0x2E80 ? 11 : 6 } ?? 6)
        }
        height += min(2, max(1, ceil(titleWidth / textWidth))) * 14
        // Detail (mono caption, lineLimit(4)).
        let detailWidth = request.detail.reduce(CGFloat(0)) { acc, ch in
            acc + (ch.unicodeScalars.first.map { $0.value > 0x2E80 ? 11 : 6.5 } ?? 6.5)
        }
        height += min(4, max(1, ceil(detailWidth / textWidth))) * 12
        height += 34                                // Deny/Approve button row
        height += 8                                 // VStack(spacing: 4) × 2
        return height
    }

    /// Vertical room the pending input/approval cards claim. The SAME VStack
    /// that holds the bubble leads with these two cards, conditionally
    /// rendered while UserInputCenter/ApprovalCenter have a request pending —
    /// which fully coincides with a visible bubble (a streaming turn / tool
    /// call). Both budget formulas below must count them the same way, or the
    /// whole unbudgeted deficit lands on the mole's reserved strip
    /// (layoutPriority(-1), no minHeight — the only squeezable child).
    private var pendingCardsHeight: CGFloat {
        userInputCardEstimate + approvalCardEstimate
    }

    /// Room left for the card: everything between the mole's strip and 8pt
    /// below the screen's top edge, with a design ceiling so a giant answer
    /// can't turn the pet into a full-screen reader (it scrolls instead).
    ///
    /// The task-result nav strip is ADDED on top of the card by
    /// targetPanelHeight (card + nav + cards + 4 + mole + 6), so it must be
    /// reserved here too — with the same condition. Without the reserve a
    /// room-clamped bubble pushed the panel top `nav` points past the
    /// screen's top, hiding the prev/next strip under the menu bar exactly
    /// when several task results needed paging through.
    ///
    /// The pending input/approval cards claim the same treatment: they sit
    /// in the same VStack as the bubble and targetPanelHeight sums them, so
    /// bubbleHardCap must spend that room too — with the identical
    /// `pendingCardsHeight` term (mirroring the nav reserve's fix).
    private var bubbleHardCap: CGFloat {
        let designCeiling: CGFloat = 316
        guard let panel else { return designCeiling }
        let nav: CGFloat = bus.showingTaskAnswer && bus.taskAnswerCount > 1 ? 30 : 0
        let cards = pendingCardsHeight
        let visible = panel.screen?.visibleFrame ?? panel.frame
        let room = visible.maxY - 8 - panel.frame.minY - moleHeight - 10 - nav - cards
        return max(120, min(designCeiling, room))
    }

    /// Card height: the ESTIMATED content height (hugs short answers, shows
    /// whole long ones) capped by the room above the mole's strip. The card
    /// itself never exceeds this (ViewThatFits switches to scrolling), so a
    /// sloppy estimate can only cost a little extra scrolling — it can never
    /// squeeze the mole out of the panel again.
    private var bubbleCardHeight: CGFloat {
        guard bubbleVisible else { return 1 }
        let estimate = Self.bubbleHeight(for: bubbleMessage, width: bubbleWidth)
        return min(max(estimate, 48), bubbleHardCap)
    }

    /// Estimated laid-out height of `message` in the bubble (font 12
    /// MarkdownUI basic theme): wraps every line at the card's text width,
    /// charges 17.5pt per wrapped line, 3pt between blocks and the card's
    /// 26pt vertical padding and droplet trail, then a 6% safety margin. Error rows lose a
    /// further 28pt to the status badge + gap, and must be measured that way
    /// or the estimate under-reports and the panel clips the last line.
    ///
    /// A deterministic estimate is used on purpose: the panel resizes itself
    /// while SwiftUI lays it out, and preference-based measurement never
    /// updated past the first layout pass in that setup (verified with
    /// `--probe-pet-panel`), which left the card eating the mole's height.
    static func bubbleHeight(for message: String, width: CGFloat) -> CGFloat {
        let errorGutter: CGFloat = PetBubbleTone(message: message) == .error ? 28 : 0
        let textWidth = max(40, width - 36 - errorGutter)
        let lineHeight: CGFloat = 17.5
        var height: CGFloat = 26 + PetBubbleCard.trail
        var blocks = 0
        for line in PetBubblePresentation(message).body.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
            // List items are indented by the marker gutter (~16pt) and get
            // their own block spacing.
            let isListItem = trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")
                || trimmed.hasPrefix("+ ") || trimmed.first?.isNumber == true && trimmed.contains(". ")
            let indent: CGFloat = isListItem ? 16 : 0
            let usable = max(40, textWidth - indent)
            let lineWidth = line.reduce(CGFloat(0)) { acc, ch in
                acc + (ch.unicodeScalars.first.map { $0.value > 0x2E80 ? 12.2 : 6.9 } ?? 6.9)
            }
            let wrapped = max(1, ceil(lineWidth / usable))
            height += wrapped * lineHeight
            if !trimmed.isEmpty {
                blocks += 1
                if blocks > 1 { height += 3 }
            }
        }
        return height * 1.06 + 4
    }

    private var targetPanelHeight: CGFloat {
        // The cards render with or without the bubble, so they claim room in
        // both branches — the mole strip stays reserved either way.
        let cards = pendingCardsHeight
        guard bubbleVisible else {
            return max(PetSettings.currentSize.height, cards + 4 + moleHeight + 6)
        }
        let nav: CGFloat = bus.showingTaskAnswer && bus.taskAnswerCount > 1 ? 30 : 0
        return max(PetSettings.currentSize.height,
                   bubbleCardHeight + nav + cards + 4 + moleHeight + 6)
    }

    private var targetPanelSize: CGSize {
        CGSize(width: targetPanelWidth, height: targetPanelHeight)
    }

    /// Resize the hosting panel so the layout's target size becomes real. The
    /// RIGHT edge and BOTTOM stay pinned — the panel grows leftward and
    /// upward, into the empty desktop area. Horizontally the pet rides the
    /// panel's center (it must sit mid-bubble), so a wide answer glides it
    /// left; the pinned right edge keeps the whole bubble on screen.
    ///
    /// The frame change is ANIMATED: an instant snap shrinks the window before
    /// the bubble's fade-out has played, clipping the card mid-animation —
    /// the vanish read as a choppy collapse. A short ease matches the
    /// bubble's spring closely enough that card and window move as one.
    private func syncPanelSize(_ size: CGSize) {
        guard let panel else { return }
        let frame = panel.frame
        guard abs(frame.width - size.width) > 0.5 || abs(frame.height - size.height) > 0.5 else { return }
        // A size change (Settings slider) is anchored on the pet itself:
        // feet and horizontal centre stay put, the panel grows/shrinks around
        // them. Pin the right edge only for layout changes (bubble opening
        // or closing), where the pet rides the panel centre by design.
        if let anchor = PetPanelController.shared.consumeScaleAnchor() {
            let target = NSRect(x: anchor.x - size.width / 2, y: anchor.y,
                                width: size.width, height: size.height)
            // Instant: animating each slider tick would lag behind the drag
            // and read as the pet drifting. No screen-edge clamping either —
            // that was what shoved the pet sideways when it grew near a
            // display edge; with the centre anchored the pet stays visible.
            panel.setFrame(target, display: true)
            PetSettings.savedFrame = target
            return
        }
        let target = NSRect(x: frame.maxX - size.width, y: frame.minY,
                            width: size.width, height: size.height)
        // Streaming answers resize the panel repeatedly — an in-flight window
        // animation is superseded by the next target, never queued up.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            panel.setFrame(target, display: true)
        }
        PetSettings.savedFrame = panel.frame
    }

    /// Viewport height for a long answer when the screen itself is the limit
    /// (kept for the bubble probe / smoke test).
    static func bubbleHeightCap(panelHeight: CGFloat) -> CGFloat {
        max(96, min(208, panelHeight * 0.62))
    }

    private var taskAnswerStatusIcon: String {
        switch bus.currentTaskAnswer?.status {
        case "completed": "checkmark.circle.fill"
        case "failed": "xmark.octagon.fill"
        default: "stop.circle.fill"
        }
    }

    private var taskAnswerStatusColor: Color {
        switch bus.currentTaskAnswer?.status {
        case "completed": Airi.success
        case "failed": Airi.danger
        default: Airi.neutral400
        }
    }

    /// 任务结果队列导航：仅在有多条结果时出现，一次只看一条。
    private var taskAnswerNav: some View {
        HStack(spacing: 8) {
            Image(systemName: taskAnswerStatusIcon)
                .font(Airi.caption2Font.weight(.semibold))
                .foregroundStyle(taskAnswerStatusColor)

            Button { bus.previousTaskAnswer() } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!bus.canGoPreviousTaskAnswer)
            .help(L("Previous task result"))

            Text("\(bus.taskAnswerIndex + 1) / \(bus.taskAnswerCount)")
                .font(Airi.caption2Font.weight(.medium))
                .monospacedDigit()
                .contentTransition(.numericText())

            Button { bus.nextTaskAnswer() } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!bus.canGoNextTaskAnswer)
            .help(L("Next task result"))
            .accessibilityLabel(Text(L("Next task result")))
        }
        .foregroundStyle(Airi.neutral700)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        // The nav sits outside the card, so it needs its own hit region —
        // otherwise the pet panel's pass-through hitTest treats it as empty
        // desktop and the next/prev buttons never receive the click.
        .background(HitRegion())
        .airiGlassPanel(cornerRadius: 16)
    }

    private var bubble: some View {
        Group {
            if bubbleVisible {
                VStack(spacing: 4) {
                    if bus.showingTaskAnswer && bus.taskAnswerCount > 1 {
                        taskAnswerNav
                    }
                    // Markdown rendering — AI answers arrive as markdown
                    // (bold, lists, code) and leaked literal markers as plain
                    // Text ("**最快的办法：**"). Same engine as the chat
                    // window's transcript.
                    // Full answer, never clipped: a lineLimit(12) cut long
                    // answers mid-sentence (read as "the bubble is broken").
                    // ViewThatFits keeps short messages hugging their content
                    // and only switches to a scrolling viewport when the text
                    // would overflow the height budget.
                    PetBubbleCard(message: bubbleMessage,
                                  width: bubbleWidth,
                                  maxHeight: bubbleCardHeight)
                        .frame(maxHeight: bubbleCardHeight, alignment: .bottom)
                }
                // Double-click the bubble → full chat window (which has a
                // real close button in its header). contentShape keeps the
                // hit target alive now that the body is a ViewThatFits.
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    WindowRouter.shared.showChat()
                }
            } else {
                Color.clear.frame(height: 1)
            }
        }
        // Dissolve toward the pet: the card fades while shrinking slightly
        // into the center bottom, where the mole's head is (the pet is
        // centered under the bubble). A bare removal just blinks — with no
        // anchor the collapse reads as the bubble being sucked sideways by
        // the window resize.
        .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
        .airiAnimation(Airi.controlAnimation, value: bubbleVisible)
    }

    // MARK: Inline model questions (pet-side mirror of the chat sheet)

    /// request_user_input on the pet panel: compact option chips per
    /// question; the full free-text "Other" flow lives in the chat sheet.
    /// Answers accumulate locally; the last question's answer submits all.
    @State private var petAnswers: [String: String] = [:]
    @State private var answeredRequestID: UUID?

    private var userInputCard: some View {
        Group {
            if let request = UserInputCenter.shared.pending {
                VStack(alignment: .leading, spacing: 4) {
                    Label(L("Quick question"), systemImage: "questionmark.bubble.fill")
                        .font(Airi.caption2Font.weight(.medium))
                        .foregroundStyle(Airi.neutral900)
                    ForEach(request.questions) { question in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(question.question)
                                .font(Airi.caption2Font.weight(.medium))
                                .foregroundStyle(Airi.neutral800)
                                .lineLimit(2)
                            HStack(spacing: 4) {
                                ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                                    Button {
                                        answerPet(question: question, answer: option.label, request: request)
                                    } label: {
                                        Text(option.label)
                                            .font(Airi.caption2Font.weight(.medium))
                                            .lineLimit(1)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 3)
                                            .background(
                                                Capsule().fill(petAnswers[question.id] == option.label
                                                    ? Airi.primary.opacity(0.2) : Airi.neutral100)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    Button {
                        WindowRouter.shared.showChat()
                    } label: {
                        Label(L("Answer in chat…"), systemImage: "bubble.left.and.bubble.right")
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.primary)
                    }
                    .buttonStyle(.plain)
                    Text(L("Auto-dismisses after 5 minutes"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                }
                .padding(8)
                .frame(width: 236, alignment: .leading)
                .petCardSurface(border: Airi.primary.opacity(0.4))
                .transition(.scale(scale: 0.9, anchor: .top).combined(with: .opacity))
                .onAppear {
                    if answeredRequestID != request.id {
                        petAnswers = [:]
                        answeredRequestID = request.id
                    }
                }
            }
        }
        .airiAnimation(.spring(response: 0.25, dampingFraction: 0.8),
                   value: UserInputCenter.shared.pending == nil)
        // 队列换卡不经卸载：presentNext 在同一主线程事务里 pending=nil→下一个
        // present（BrainUserInput.swift:265-273），SwiftUI 合并为一次渲染，卡片
        // 结构身份不变、onAppear 永不再触发——上一请求的答案（按 question.id
        // 键控，id 由模型自拟且典型复用）会泄漏进下一请求：旧芯片显示为已选
        // 中，点任意一个芯片就可能带着旧答案 allSatisfy 通过，把用户在本请求
        // 中从未作答的问题静默提交。重置不能挂在视图出现时机上：pending id
        // 一变就清空作答状态；变为 nil（清场）不动，交给下一次挂载的 onAppear 门。
        .onChange(of: UserInputCenter.shared.pending?.id) { _, newID in
            guard let newID else { return }
            if answeredRequestID != newID {
                petAnswers = [:]
                answeredRequestID = newID
            }
        }
    }

    private func answerPet(question: UserInputQuestion, answer: String, request: UserInputRequest) {
        petAnswers[question.id] = answer
        // All questions answered → submit; otherwise wait for the rest.
        let answered = request.questions.allSatisfy { petAnswers[$0.id]?.isEmpty == false }
        if answered {
            request.respond(petAnswers)
        }
    }

    // MARK: Inline approval (pet-side mirror of the chat approval sheet)

    private var approvalCard: some View {
        Group {
            if let request = ApprovalCenter.shared.pending {
                VStack(alignment: .leading, spacing: 4) {
                    Label(request.title, systemImage: "shield.lefthalf.filled")
                        .font(Airi.footnoteFont.weight(.medium))
                        .foregroundStyle(Airi.neutral900)
                        .lineLimit(2)
                    Text(request.detail)
                        .font(Airi.monoCaption2Font)
                        .foregroundStyle(Airi.neutral700)
                        .lineLimit(4)
                    HStack(spacing: Airi.space2) {
                        // Approve is the affirmative action — primary color.
                        // The old destructive-red Approve read as "dangerous"
                        // and invited misclicks against macOS conventions
                        // (confirm = main color); risk lives in the title,
                        // detail and the red hairline.
                        AiriButton(title: L("Deny"), variant: .secondary) { request.respond(false) }
                        AiriButton(title: L("Approve"), variant: .primary) { request.respond(true) }
                    }
                }
                .padding(8)
                .frame(width: 236, alignment: .leading)
                .petCardSurface(border: Airi.danger.opacity(0.4))
                .transition(.scale(scale: 0.9, anchor: .top).combined(with: .opacity))
            }
        }
        .airiAnimation(.spring(response: 0.25, dampingFraction: 0.8),
                   value: ApprovalCenter.shared.pending == nil)
    }
}

// MARK: - Pet card surface

/// 真·半透明底：`NSVisualEffectView` 用 `.behindWindow` 混合，直接采样窗口
/// 背后的桌面做高斯模糊。
///
/// 为什么不能只靠 SwiftUI 的半透明色：面板窗口本身是透明的，`Color` 的
/// alpha 只在「窗口这一层」里混色，混出来的是一层纯色再整体贴到壁纸上，
/// 读起来就是一块实心深色药丸（用户反馈「气泡不是半透明」）。behind-window
/// 混合才会真的把壁纸的颜色与明暗磨进卡片里。
private final class PetGlassView: NSVisualEffectView {
    /// 玻璃只是装饰：点击要落到下面那层 HitRegionView，交给宿主判断
    /// 是否穿透给下层 App。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct PetGlassBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = PetGlassView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        view.maskImage = Self.mask(cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.maskImage = Self.mask(cornerRadius: cornerRadius)
    }

    /// 圆角蒙版：`layer.cornerRadius` 裁不到 effect view 自己绘制的那层
    /// 材质，`maskImage` 才是官方路径（capInsets 保证四角不被拉伸）。
    private static func mask(cornerRadius radius: CGFloat) -> NSImage {
        let r = max(0, radius)
        let edge = r * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }
}

/// Shared chrome for the floating pet cards: click-through hit region,
/// wallpaper blur, a colour-coded border and a directional edge highlight.
private struct PetCardSurface: ViewModifier {
    let border: Color
    var radius: CGFloat = Airi.radiusCard
    var fill: Color = Airi.cardBackground

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(HitRegion())
            .background {
                glass(shape)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            .overlay {
                shape.strokeBorder(contrast == .increased ? Color.primary : border,
                                   lineWidth: contrast == .increased ? 1.5 : 0.75)
                    .allowsHitTesting(false)
                AiriLensEdge(radius: radius)
            }
    }

    @ViewBuilder
    private func glass(_ shape: RoundedRectangle) -> some View {
        if reduceTransparency || contrast == .increased {
            shape.fill(Airi.prototypeOpaqueCardBackground)
                .overlay(shape.fill(fill))
        } else {
            // Behind-window sampling is necessary on a transparent, borderless
            // pet panel. Keep the central reading area clear of highlights.
            let night = colorScheme == .dark
            ZStack {
                PetGlassBackdrop(cornerRadius: radius)
                shape.fill(LinearGradient(colors: [
                    MoppetGlass.pearl.opacity(0.90), MoppetGlass.silver.opacity(0.80),
                    MoppetGlass.sky.opacity(0.73)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(night ? 0.15 : 0.46), location: 0),
                    .init(color: .clear, location: 0.17),
                    .init(color: .clear, location: 0.88),
                    .init(color: MoppetGlass.ink.opacity(0.045), location: 1)
                ], startPoint: .top, endPoint: .bottom))
            }
        }
    }
}

private extension View {
    func petCardSurface(border: Color,
                        radius: CGFloat = Airi.radiusCard,
                        fill: Color = Airi.cardBackground) -> some View {
        modifier(PetCardSurface(border: border, radius: radius, fill: fill))
    }
}

