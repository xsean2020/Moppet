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
    public var buildMenu: () -> NSMenu

    public init(panel: NSPanel?,
                engine: any MatePetRendering,
                onTap: @escaping () -> Void,
                onDoubleTap: @escaping () -> Void,
                onInteraction: (() -> Void)? = nil,
                buildMenu: @escaping () -> NSMenu) {
        self.panel = panel
        self.engine = engine
        self.onTap = onTap
        self.onDoubleTap = onDoubleTap
        self.onInteraction = onInteraction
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
        view.buildMenu = buildMenu
    }
}

public final class MatePetInteractionNSView: NSView {
    weak var panel: NSPanel?
    var engine: (any MatePetRendering)?
    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onInteraction: (() -> Void)?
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
        var dragStarted = false
        var up: (moved: CGFloat, timestamp: TimeInterval, clickCount: Int)?

        init(engine: any MatePetRendering, point: NSPoint, origin: NSPoint?, timestamp: TimeInterval) {
            self.engine = engine
            downPoint = point
            dragOrigin = origin
            lastSampleTime = timestamp
            lastSamplePoint = point
            lastSentPoint = point
        }
    }

    private var gesture: Gesture?
    private var pendingSingleClick: DispatchWorkItem?
    private var lastPokeTime: TimeInterval = 0
    private var headPokeCount = 0

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }

    /// 头像矩形内的点击归属：有轮廓网格（web 渲染器，页面 800ms 回传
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
        // mouseMoved only reaches a view whose window opted in.
        window?.acceptsMouseMovedEvents = true
        updateTrackingAreas()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeAlways, .mouseMoved, .cursorUpdate],
            owner: self,
            userInfo: nil
        ))
    }

    public override func cursorUpdate(with event: NSEvent) {
        NSCursor.pointingHand.set()
    }

    public override func mouseMoved(with event: NSEvent) {
        feedLook(event)
    }

    public override func mouseEntered(with event: NSEvent) {
        window?.acceptsMouseMovedEvents = true
        feedLook(event)
    }

    public override func mouseExited(with event: NSEvent) {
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
        let ndcY = (1 - Double(point.y / h)) * 2 - 1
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
        guard let menu = buildMenu?() else { return }
        menu.popUp(positioning: nil,
                   at: convert(event.locationInWindow, from: nil), in: self)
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