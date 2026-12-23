import AppKit
import SwiftUI

/// AppKit interaction layer that sits on top of the WKWebView. It owns every
/// pointer gesture so the pet behaves identically whether Moppet is active or
/// in the background (the panel is a non-activating floater):
///
/// - drag → moves the NSPanel and feeds velocity to the page's sway spring
/// - move → feeds normalized coordinates to the page's head/eye look-at
/// - click / double-click / right-click → host closures + poke reactions
/// - cursor → pointing hand, deterministically in every app-activation state
public struct MatePetInteractionView: NSViewRepresentable {
    public weak var panel: NSPanel?
    public let engine: any MatePetRendering
    public var onTap: () -> Void
    public var onDoubleTap: () -> Void
    public var onInteraction: (() -> Void)?
    public var onAffection: ((MatePetAction) -> Void)?
    public var buildMenu: () -> NSMenu

    public init(panel: NSPanel?,
                engine: any MatePetRendering,
                onTap: @escaping () -> Void,
                onDoubleTap: @escaping () -> Void,
                onInteraction: (() -> Void)? = nil,
                onAffection: ((MatePetAction) -> Void)? = nil,
                buildMenu: @escaping () -> NSMenu) {
        self.panel = panel
        self.engine = engine
        self.onTap = onTap
        self.onDoubleTap = onDoubleTap
        self.onInteraction = onInteraction
        self.onAffection = onAffection
        self.buildMenu = buildMenu
    }

    public func makeNSView(context: Context) -> MatePetInteractionNSView {
        let view = MatePetInteractionNSView()
        configure(view)
        return view
    }

    public func updateNSView(_ view: MatePetInteractionNSView, context: Context) {
        configure(view)
    }

    private func configure(_ view: MatePetInteractionNSView) {
        view.panel = panel
        view.engine = engine
        view.onTap = onTap
        view.onDoubleTap = onDoubleTap
        view.onInteraction = onInteraction
        view.onAffection = onAffection
        view.buildMenu = buildMenu
    }
}

public final class MatePetInteractionNSView: NSView {
    weak var panel: NSPanel?
    var engine: (any MatePetRendering)?
    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onInteraction: (() -> Void)?
    var onAffection: ((MatePetAction) -> Void)?
    var buildMenu: (() -> NSMenu)?

    /// Identity is the token: an async hit result may only finish this gesture.
    private final class Gesture {
        let engine: any MatePetRendering
        let downPoint: NSPoint
        let dragOrigin: NSPoint?
        var lastSampleTime: TimeInterval
        var lastSamplePoint: NSPoint
        var lastSentTime: TimeInterval = 0
        var lastSentPoint: NSPoint
        var velocity: (x: Double, y: Double) = (0, 0)
        var hitResolved = false
        var hit = false
        var region: MatePetHitRegion?
        let downTime: TimeInterval
        var nearHand = false
        var dragStarted = false
        var up: (moved: CGFloat, timestamp: TimeInterval, clickCount: Int)?

        init(engine: any MatePetRendering, point: NSPoint, origin: NSPoint?, timestamp: TimeInterval) {
            self.engine = engine
            downPoint = point
            downTime = timestamp
            dragOrigin = origin
            lastSampleTime = timestamp
            lastSamplePoint = point
            lastSentPoint = point
        }
    }

    private var wheel: PetWheelPanel?
    private var gesture: Gesture?
    private var pendingSingleClick: DispatchWorkItem?
    private var lastPokeTime: TimeInterval = 0
    private var headPokeCount = 0
    private var strokeOrigin: CGFloat?
    private var strokeTurn: CGFloat?
    private var strokeTime: TimeInterval = 0
    private var nextStroke: TimeInterval = 0

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    /// 头像矩形内的点击归属：有轮廓网格（web 渲染器，页面定期回传
    /// canvas alpha 低采样）时只有模型不透明像素归属宠物，透明像素返回
    /// nil——PetPanelHostingView 把整条点击链放行，事件落到下层 App，面板
    /// 不再吞掉它盖住的按钮。无网格（native 渲染器 / 页面预热期）保持旧
    /// 的整块可点行为。
    public override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        guard let engine, engine.hasPixelHitMask else { return self }  // 未接线/无网格 → 旧行为
        return engine.isModelPixel(x: Double(local.x / bounds.width),
                                   yFromTop: Double(1 - local.y / bounds.height)) ? self : nil
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { wheel?.dismiss(); wheel = nil }
        // mouseMoved only reaches a view whose window opted in.
        window?.acceptsMouseMovedEvents = true
        updateTrackingAreas()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
            owner: self,
            userInfo: nil
        ))
    }

    public override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    public override func mouseMoved(with event: NSEvent) {
        feedLook(event)
        guard let engine, let onAffection, gesture == nil, event.timestamp >= nextStroke else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let x = pt.x / max(1, bounds.width)
        let y = 1 - pt.y / max(1, bounds.height)
        // A deliberate horizontal stroke and reversal. Passing the pointer once
        // over the head, or across transparent pixels, shouldn't interrupt a turn.
        guard (0.31...0.69).contains(x), (0.02...0.27).contains(y),
              engine.isModelPixel(x: x, yFromTop: y) else {
            strokeOrigin = nil
            return
        }
        if strokeOrigin == nil || event.timestamp - strokeTime > 1.15 {
            strokeOrigin = x
            strokeTurn = nil
            strokeTime = event.timestamp
            return
        }
        guard let start = strokeOrigin else { return }
        if let turn = strokeTurn {
            let direction: CGFloat = turn > start ? 1 : -1
            if (x - turn) * direction > 0 { strokeTurn = x }
            if (turn - x) * direction > 0.065 {
                strokeOrigin = nil
                nextStroke = event.timestamp + 3
                onInteraction?()
                onAffection(.pet)
            }
        } else if abs(x - start) > 0.065 { strokeTurn = x }
    }

    public override func mouseEntered(with event: NSEvent) {
        window?.acceptsMouseMovedEvents = true
        feedLook(event)
    }

    public override func mouseExited(with event: NSEvent) {
        strokeOrigin = nil
        // Drift back to camera centre instead of snapping the head.
        engine?.look(atNormalizedX: 0.5, y: 0.5)
    }

    private func feedLook(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        engine?.look(atNormalizedX: Double(point.x / w), y: Double(point.y / h))
    }

    public override func mouseDown(with event: NSEvent) {
        strokeOrigin = nil
        // Superseding a gesture invalidates its pending hit result and balances
        // any hold already started on that gesture's renderer.
        if let previous = gesture, previous.dragStarted {
            previous.engine.dragEnded(vx: 0, vy: 0)
        }
        gesture = nil
        pendingSingleClick?.cancel()
        onInteraction?()
        guard let engine else { return }
        engine.audioUnlock()
        let current = Gesture(engine: engine, point: screenPoint(for: event),
                              origin: panel?.frame.origin, timestamp: event.timestamp)
        gesture = current
        let point = convert(event.locationInWindow, from: nil)
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let ndcX = Double(point.x / w) * 2 - 1
        // This unflipped NSView and the two renderer rays all use positive Y up.
        let ndcY = Double(point.y / h) * 2 - 1
        current.nearHand = abs(ndcX) > 0.21 && (-0.21...0.34).contains(ndcY)
        let aspect = Double(w / h)
        engine.hitTest(ndcX: ndcX, ndcY: ndcY, aspect: aspect) { [weak self, weak current] hit, region in
            guard let self, let current, self.gesture === current,
                  !current.hitResolved else { return }
            current.hitResolved = true
            current.hit = hit
            current.region = hit ? region : nil
            if hit {
                current.dragStarted = true
                current.engine.dragBegan()
                // Movement can precede a WebKit reply. Replay its accumulated
                // delta before the pending release so a short drag keeps sway.
                let dx = current.lastSamplePoint.x - current.lastSentPoint.x
                let dy = current.lastSamplePoint.y - current.lastSentPoint.y
                if dx != 0 || dy != 0 {
                    current.engine.dragMoved(dx: Double(dx), dy: Double(dy))
                    current.lastSentPoint = current.lastSamplePoint
                }
            }
            if current.up != nil { self.finishGesture(current) }
        }
    }

    /// Event coordinates stay deterministic for queued/synthetic events and
    /// remain in screen space when dragging moves the panel underneath them.
    private func screenPoint(for event: NSEvent) -> NSPoint {
        if let window = event.window ?? window {
            return window.convertPoint(toScreen: event.locationInWindow)
        }
        return event.locationInWindow
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let current = gesture, current.up == nil else { return }
        let now = screenPoint(for: event)
        if let panel, let origin = current.dragOrigin {
            panel.setFrameOrigin(NSPoint(x: origin.x + now.x - current.downPoint.x,
                                        y: origin.y + now.y - current.downPoint.y))
        }
        // Sample even while hitTest is pending, otherwise a drag that ends
        // before the reply loses its release velocity.
        let dt = event.timestamp - current.lastSampleTime
        if dt > 0.0001 {
            let vx = Double((now.x - current.lastSamplePoint.x) / CGFloat(dt))
            let vy = Double((now.y - current.lastSamplePoint.y) / CGFloat(dt))
            current.velocity = (current.velocity.x * 0.35 + vx * 0.65,
                                current.velocity.y * 0.35 + vy * 0.65)
        }
        current.lastSampleTime = event.timestamp
        current.lastSamplePoint = now
        guard current.dragStarted else { return }

        // 60 Hz is plenty for the sway spring.
        if current.lastSentTime == 0 || event.timestamp - current.lastSentTime >= 1.0 / 60.0 {
            current.lastSentTime = event.timestamp
            current.engine.dragMoved(dx: Double(now.x - current.lastSentPoint.x),
                                     dy: Double(now.y - current.lastSentPoint.y))
            current.lastSentPoint = now
        }
    }

    public override func mouseUp(with event: NSEvent) {
        guard let current = gesture, current.up == nil else { return }
        pendingSingleClick?.cancel()
        let point = screenPoint(for: event)
        current.up = (hypot(point.x - current.downPoint.x, point.y - current.downPoint.y),
                      event.timestamp, event.clickCount)
        clampPanelOnScreen()
        // A quick up must wait for its own hit result, not discard the tap or
        // leave a late dragBegan without a matching dragEnded.
        if current.hitResolved { finishGesture(current) }
    }

    private func finishGesture(_ current: Gesture) {
        guard gesture === current, let up = current.up else { return }
        gesture = nil
        if current.dragStarted {
            current.engine.dragEnded(vx: up.moved >= 6 ? current.velocity.x : 0,
                                     vy: up.moved >= 6 ? current.velocity.y : 0)
        }
        guard up.moved < 6, current.hit, let region = current.region else { return }
        if current.nearHand, up.clickCount == 1, up.timestamp - current.downTime >= 0.35,
           let onAffection {
            onAffection(.wave)
            return
        }
        if region == .head && up.timestamp - lastPokeTime < 1.6 {
            headPokeCount += 1
        } else {
            headPokeCount = 1
        }
        lastPokeTime = up.timestamp
        current.engine.poke(region: region, count: headPokeCount)
        if headPokeCount >= 3 {
            current.engine.play(.pet)
        }

        if up.clickCount >= 2 {
            onDoubleTap?()
        } else {
            let task = DispatchWorkItem { [weak self] in self?.onTap?() }
            pendingSingleClick = task
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval,
                                          execute: task)
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        guard let menu = buildMenu?(), menu.numberOfItems > 0 else { return }
        pendingSingleClick?.cancel()
        onInteraction?()
        engine?.audioUnlock()
        let panel = wheel ?? PetWheelPanel()
        wheel = panel
        panel.present(menu, at: screenPoint(for: event), over: window)
    }

    /// Keep a dragged pet recoverable: at least a sliver stays inside the
    /// current screen's visible frame. Applied on mouse-up only so dragging
    /// itself never feels sticky.
    private func clampPanelOnScreen() {
        guard let panel, let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let sliver: CGFloat = 56
        var frame = panel.frame
        frame.origin.x = min(max(frame.origin.x, visible.minX - frame.width + sliver),
                             visible.maxX - sliver)
        frame.origin.y = min(max(frame.origin.y, visible.minY - frame.height + sliver),
                             visible.maxY - sliver)
        if frame.origin != panel.frame.origin {
            panel.setFrameOrigin(frame.origin)
        }
    }
}

/// Keep NSMenu as the action model so the host owns the verbs, state and localization.
/// A separate nonactivating panel lets the wheel extend beyond a small avatar.
@MainActor
private final class PetWheelPanel: NSPanel {
    private var monitors: [Any] = []
    private var pages: [NSMenu] = []
    private var selection: Int?
    override var canBecomeKey: Bool { true }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.transient, .fullScreenAuxiliary]
        acceptsMouseMovedEvents = true
    }

    func present(_ menu: NSMenu, at point: CGPoint, over owner: NSWindow?) {
        dismiss()
        let area = NSScreen.screens.first { $0.frame.contains(point) }?.visibleFrame
            ?? owner?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let side = PetWheel.side
        let x = min(max(area.minX, point.x - side / 2), area.maxX - side)
        let y = min(max(area.minY, point.y - side / 2), area.maxY - side)
        setFrame(NSRect(x: x, y: y, width: side, height: side), display: false)
        pages = [menu]
        render()
        owner?.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        let down: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let token = NSEvent.addLocalMonitorForEvents(matching: down, handler: { [weak self] event in
            if let self, event.window !== self { self.dismiss() }
            return event
        }) { monitors.append(token) }
        if let token = NSEvent.addGlobalMonitorForEvents(matching: down, handler: { [weak self] _ in
            self?.dismiss()
        }) { monitors.append(token) }
    }

    func dismiss() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        parent?.removeChildWindow(self)
        orderOut(nil)
        contentView = nil
        pages.removeAll()
        selection = nil
    }

    private func render() {
        guard let menu = pages.last else { return }
        let wheel = PetWheel(menu: menu, back: pages.count > 1, selection: selection) { [weak self] index in
            self?.choose(index)
        }
        if let host = contentView as? NSHostingView<PetWheel> { host.rootView = wheel }
        else { contentView = NSHostingView(rootView: wheel) }
    }

    private func choose(_ index: Int?) {
        guard let menu = pages.last else { return }
        selection = nil
        guard let index, let item = menu.item(at: index) else {
            if pages.count == 1 { dismiss() }
            else { pages.removeLast(); render() }
            return
        }
        if let child = item.submenu {
            pages.append(child)
            render()
        } else {
            dismiss()
            menu.performActionForItem(at: index)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let count = pages.last?.numberOfItems, count > 0 else { return }
        switch event.keyCode {
        case 53: dismiss()
        case 36, 76, 49: choose(selection)
        case 123, 126: selection = ((selection ?? 0) + count - 1) % count; render()
        case 124, 125, 48: selection = ((selection ?? -1) + 1) % count; render()
        default: super.keyDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) { dismiss() }
}

/// Each control has its own lens. Keep the desktop and character visible in the gaps.
private struct PetLens: ViewModifier {
    let active: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var ice: Color {
        scheme == .dark ? Color(red: 0.09, green: 0.17, blue: 0.25)
            : Color(red: 0.91, green: 0.97, blue: 1)
    }

    @ViewBuilder func body(content: Content) -> some View {
        let tint = active ? Color(red: 0.23, green: 0.65, blue: 1) : ice
        ZStack {
            if opaque || contrast == .increased {
                Circle().fill(ice)
            } else {
                #if compiler(>=6.2)
                if #available(macOS 26, *) {
                    Circle().fill(ice.opacity(0.20))
                        .glassEffect(.regular.tint(tint.opacity(active ? 0.46 : 0.26)).interactive(), in: .circle)
                } else {
                    legacyLens(tint)
                }
                #else
                legacyLens(tint)
                #endif
            }
            // Preserve label contrast over busy wallpaper and offscreen glass.
            Circle().fill(LinearGradient(colors: [ice.opacity(0.74), ice.opacity(0.48), ice.opacity(0.60)],
                                         startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(active ? 0.28 : 0.20), radius: active ? 6 : 3, y: 3)
            Circle().strokeBorder(LinearGradient(
                colors: [.white.opacity(0.93), .white.opacity(0.16), .cyan.opacity(0.28), .white.opacity(0.68)],
                startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            Circle().inset(by: 3.5).trim(from: 0.595, to: 0.715)
                .stroke(.white.opacity(scheme == .dark ? 0.32 : 0.76),
                        style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
            content
        }
        .contentShape(Circle())
    }

    private func legacyLens(_ tint: Color) -> some View {
        Circle().fill(.regularMaterial).overlay(Circle().fill(tint.opacity(0.46)))
    }
}

@MainActor
private struct PetWheel: View {
    // Keep the panel center fixed when switching between six and seven items.
    static let side: CGFloat = 240
    private var diameter: CGFloat { menu.numberOfItems > 6 ? 62 : 66 }
    private var radius: CGFloat {
        // Adjacent centers form a chord. Reserve six points between glass rims.
        (diameter + 6) / (2 * sin(.pi / CGFloat(max(2, menu.numberOfItems))))
    }
    let menu: NSMenu
    let back: Bool
    let selection: Int?
    let choose: (Int?) -> Void
    @State private var hover: Int?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { choose(nil) }
            ForEach(0..<menu.numberOfItems, id: \.self) { i in
                if let item = menu.item(at: i) { slice(item, index: i) }
            }
            Button { choose(nil) } label: {
                Image(systemName: back ? "chevron.left" : "xmark")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .modifier(PetLens(active: hover == -1))
                    .frame(width: 58, height: 58)
            }
            .buttonStyle(.plain)
            .onHover { inside in highlight(-1, inside) }
            .accessibilityLabel(Text(menu.title))
        }
        .frame(width: Self.side, height: Self.side)
        .onChange(of: menu.title) { _, _ in hover = nil }
    }

    private func highlight(_ index: Int, _ inside: Bool) {
        if inside { hover = index } else if hover == index { hover = nil }
    }

    private func slice(_ item: NSMenuItem, index: Int) -> some View {
        let angle = 2 * Double.pi * Double(index) / Double(menu.numberOfItems)
        let active = (hover ?? selection) == index
        let checked = item.state == .on
        let tint = scheme == .dark ? Color(red: 0.55, green: 0.84, blue: 1)
            : Color(red: 0.03, green: 0.30, blue: 0.60)
        return Button { choose(index) } label: {
            VStack(spacing: 3) {
                if let icon = item.image {
                    Image(nsImage: icon).renderingMode(.template)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(active || checked ? tint : .primary)
                        .frame(height: 20)
                }
                Text(item.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: 52)
            }
            .modifier(PetLens(active: active || checked))
            .frame(width: diameter, height: diameter)
            .overlay(alignment: .topTrailing) {
                if checked {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 14))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .blue)
                        .offset(x: -3, y: 2).allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.toolTip ?? item.title))
        .onHover { inside in highlight(index, inside) }
        .scaleEffect(active && !still ? 1.045 : 1)
        .animation(still ? nil : .easeOut(duration: 0.13), value: active)
        .offset(x: sin(angle) * radius, y: -cos(angle) * radius)
    }
}
