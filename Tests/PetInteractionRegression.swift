import AppKit
import SwiftUI

/// Compiled with the production sources by scripts/test-matepet-interaction.sh.
/// No real renderer, WebKit, mouse movement, window activation, or package build.
@MainActor
private final class FakeRenderer: MatePetRendering {
    var onEvent: ((MatePetEvent) -> Void)?
    var isPageReady = true
    var hasPixelHitMask = true
    var immediate = false
    var replies: [(Bool, MatePetHitRegion?) -> Void] = []
    var calls: [String] = []
    var moves: [(Double, Double)] = []
    var releases: [(Double, Double)] = []
    var pokes: [MatePetHitRegion] = []
    var hitY: Double?

    func hitTest(ndcX: Double, ndcY: Double, aspect: Double,
                 completion: @escaping (Bool, MatePetHitRegion?) -> Void) {
        hitY = ndcY
        replies.append(completion)
        if immediate { completion(true, .head) }
    }
    func isModelPixel(x: Double, yFromTop: Double) -> Bool { x >= 0.4 && yFromTop <= 0.6 }
    func dragBegan() { calls.append("begin") }
    func dragMoved(dx: Double, dy: Double) { calls.append("move"); moves.append((dx, dy)) }
    func dragEnded(vx: Double, vy: Double) { calls.append("end"); releases.append((vx, vy)) }
    func poke(region: MatePetHitRegion, count: Int) { calls.append("poke"); pokes.append(region) }
    func startIfNeeded() {}
    func setState(_ state: MatePetState) {}
    func setTalking(_ talking: Bool) {}
    func say(_ text: String, seconds: Double?) {}
    func look(atNormalizedX x: Double, y: Double) {}
    func play(_ action: MatePetAction) {}
    func setChibi(_ on: Bool) {}
    func setWalking(_ direction: Int) {}
    func setMuted(_ muted: Bool) {}
    func setPaused(_ paused: Bool) {}
    func audioUnlock() {}
    func syncPreferences() {}
}

@main
@MainActor
private enum MatePetInteractionRegression {
    private static var assertions = 0
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        guard condition() else { fatalError("FAIL: \(message)") }
    }
    private static func event(_ type: NSEvent.EventType, x: CGFloat = 50,
                              y: CGFloat = 50, time: TimeInterval = 10,
                              clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                           timestamp: time, windowNumber: 0, context: nil,
                           eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    private static func makeView(_ engine: FakeRenderer) -> MatePetInteractionNSView {
        let view = MatePetInteractionNSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.engine = engine
        return view
    }
    private static func drainClicks() {
        RunLoop.main.run(until: Date().addingTimeInterval(NSEvent.doubleClickInterval + 0.05))
    }

    static func main() {
        _ = NSApplication.shared
        hostingHitTest()
        companionGestures()
        pendingTap()
        pendingShortDrag()
        pendingPanelDrag()
        staleReply()
        immediateReply()
        missAndRendererSwap()
        print("PASS: Pet interaction regression (\(assertions) assertions)")
    }

    private static func hostingHitTest() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        let host = PetPanelHostingView(rootView: Color.clear)
        host.frame = NSRect(x: 20, y: 30, width: 300, height: 250)
        root.addSubview(host)
        let nested = NSView(frame: NSRect(x: 35, y: 20, width: 180, height: 180))
        host.addSubview(nested)
        let engine = FakeRenderer()
        let avatar = makeView(engine)
        avatar.frame.origin = NSPoint(x: 10, y: 15)
        nested.addSubview(avatar)
        let transparent = root.convert(NSPoint(x: 10, y: 80), from: avatar)
        let opaque = root.convert(NSPoint(x: 80, y: 80), from: avatar)
        expect(host.hitTest(transparent) == nil, "host must pass transparent avatar pixel through")
        expect(host.hitTest(opaque) === avatar, "host must accept opaque avatar pixel through nested offsets")
        let bottom = root.convert(NSPoint(x: 80, y: 10), from: avatar)
        expect(host.hitTest(bottom) == nil, "pixel test must preserve top-origin y coordinates")
        engine.hasPixelHitMask = false
        expect(host.hitTest(transparent) === avatar, "renderer without mask retains rectangular fallback")
        engine.hasPixelHitMask = true
        let card = HitRegionView(frame: NSRect(x: 230, y: 100, width: 40, height: 40))
        host.addSubview(card)
        expect(host.hitTest(root.convert(NSPoint(x: 20, y: 20), from: card)) != nil,
               "real card marker remains clickable")
    }

    private static func companionGestures() {
        let engine = FakeRenderer()
        engine.immediate = true
        let view = makeView(engine)
        var actions: [MatePetAction] = []
        view.onAffection = { actions.append($0) }
        view.mouseMoved(with: event(.mouseMoved, x: 44, y: 88))
        view.mouseMoved(with: event(.mouseMoved, x: 56, y: 88, time: 10.1))
        expect(actions.isEmpty, "a single pointer pass must not activate petting")
        view.mouseMoved(with: event(.mouseMoved, x: 44, y: 87, time: 10.2))
        expect(actions == [.pet], "a stroke and reversal on visible hair should pet once")
        view.mouseMoved(with: event(.mouseMoved, x: 56, y: 87, time: 10.3))
        view.mouseMoved(with: event(.mouseMoved, x: 44, y: 87, time: 10.4))
        expect(actions == [.pet], "continuous strokes must not spam a reaction")
        view.mouseDown(with: event(.leftMouseDown, x: 50, y: 85, time: 11))
        expect((engine.hitY ?? 0) > 0.6, "top of unflipped AppKit view is positive camera Y")
        view.mouseUp(with: event(.leftMouseUp, x: 50, y: 85, time: 11.05))
        view.mouseDown(with: event(.leftMouseDown, x: 68, y: 53, time: 11.1))
        view.mouseUp(with: event(.leftMouseUp, x: 68, y: 53, time: 11.6))
        expect(actions == [.pet, .wave] && engine.pokes.count == 1,
               "a stationary hand hold should wave without a second poke")
    }

    private static func pendingTap() {
        let engine = FakeRenderer()
        let view = makeView(engine)
        var taps = 0
        view.onTap = { taps += 1 }
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp, time: 10.01))
        expect(engine.calls.isEmpty, "pending quick tap must not start an unconfirmed hold")
        engine.replies[0](true, .head)
        expect(engine.calls == ["begin", "end", "poke"], "late quick tap must balance hold and preserve poke")
        engine.replies[0](true, .body)
        expect(engine.pokes == [.head], "duplicate callback must not finish gesture twice")
        drainClicks()
        expect(taps == 1, "late quick tap must deliver host onTap once")
    }

    private static func pendingShortDrag() {
        let engine = FakeRenderer()
        let view = makeView(engine)
        var taps = 0
        view.onTap = { taps += 1 }
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseDragged(with: event(.leftMouseDragged, x: 62, y: 54, time: 10.02))
        view.mouseUp(with: event(.leftMouseUp, x: 62, y: 54, time: 10.03))
        engine.replies[0](true, .body)
        expect(engine.calls == ["begin", "move", "end"], "late short drag must replay motion and end hold")
        expect(engine.moves.count == 1 && engine.moves[0].0 == 12 && engine.moves[0].1 == 4,
               "pending drag must preserve accumulated motion")
        expect(engine.releases.count == 1 && engine.releases[0].0 > 0 && engine.releases[0].1 > 0,
               "pending drag must preserve release velocity")
        drainClicks()
        expect(taps == 0 && engine.pokes.isEmpty, "short drag must not become a tap")
    }

    private static func pendingPanelDrag() {
        let engine = FakeRenderer()
        let view = makeView(engine)
        // A real, never-ordered panel exercises event.window and both coordinate
        // conversions without displaying or activating a window.
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let origin = NSPoint(x: visible.minX + 100, y: visible.minY + 100)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: NSSize(width: 100, height: 100)),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        view.panel = panel
        defer { panel.close() }
        let initial = panel.frame.origin
        var taps = 0
        var doubles = 0
        view.onTap = { taps += 1 }
        view.onDoubleTap = { doubles += 1 }

        func panelEvent(_ type: NSEvent.EventType, dx: CGFloat, dy: CGFloat,
                        time: TimeInterval) -> NSEvent {
            // Screen position is independent of the moving panel. Converting
            // afresh makes the second drag/up's window point differ from the
            // first drag's even though the pointer is at the same screen point.
            let screen = NSPoint(x: initial.x + 50 + dx, y: initial.y + 50 + dy)
            return NSEvent.mouseEvent(with: type, location: panel.convertPoint(fromScreen: screen),
                                      modifierFlags: [], timestamp: time,
                                      windowNumber: panel.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 2, pressure: 1)!
        }
        let down = panelEvent(.leftMouseDown, dx: 0, dy: 0, time: 20)
        expect(view.window === panel && down.window === panel && initial != .zero,
               "panel regression must attach real event/window at nonzero screen origin")
        view.mouseDown(with: down)
        view.mouseDragged(with: panelEvent(.leftMouseDragged, dx: 12, dy: 4, time: 20.02))
        expect(panel.frame.origin == NSPoint(x: initial.x + 12, y: initial.y + 4),
               "pending drag must move real panel by screen-space 12/4 delta")
        let repeatedDrag = panelEvent(.leftMouseDragged, dx: 12, dy: 4, time: 20.04)
        expect(repeatedDrag.locationInWindow == down.locationInWindow,
               "event window coordinates must compensate for the moved panel")
        view.mouseDragged(with: repeatedDrag)
        expect(panel.frame.origin == NSPoint(x: initial.x + 12, y: initial.y + 4),
               "repeated drag at same screen point must not drift or snap panel back")
        view.mouseUp(with: panelEvent(.leftMouseUp, dx: 12, dy: 4, time: 20.05))
        expect(engine.calls.isEmpty, "panel release must wait for pending hit result")
        engine.replies[0](true, .body)
        expect(engine.calls == ["begin", "move", "end"] && engine.pokes.isEmpty,
               "late panel hit must recognize screen-space drag despite unchanged up window coordinates")
        expect(engine.moves.count == 1 && engine.moves[0].0 == 12 && engine.moves[0].1 == 4,
               "late panel hit must replay actual screen-space motion once")
        // First sample: 0.65 * (600, 200). Stationary second sample decays
        // velocity by 0.35, preserving a real release rather than zeroing it.
        expect(engine.releases.count == 1
               && abs(engine.releases[0].0 - 136.5) < 0.000001
               && abs(engine.releases[0].1 - 45.5) < 0.000001,
               "panel drag release must retain velocity sampled before hit completion")
        drainClicks()
        expect(taps == 0 && doubles == 0, "late panel drag must not dispatch click semantics")
        expect(!panel.isVisible, "panel regression must never order a window onscreen")
    }

    private static func staleReply() {
        let engine = FakeRenderer()
        let view = makeView(engine)
        var doubles = 0
        view.onDoubleTap = { doubles += 1 }
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp, time: 10.01))
        view.mouseDown(with: event(.leftMouseDown, time: 10.1, clicks: 2))
        engine.replies[0](true, .head)
        expect(engine.calls.isEmpty, "stale result must not begin hold on next gesture")
        engine.replies[1](true, .body)
        view.mouseUp(with: event(.leftMouseUp, time: 10.11, clicks: 2))
        engine.replies[0](true, .head)
        expect(engine.calls == ["begin", "end", "poke"] && engine.pokes == [.body],
               "stale hit and region must not contaminate new gesture")
        expect(doubles == 1, "next double tap must deliver exactly once")

        // Superseding an already resolved down must also balance its hold.
        view.mouseDown(with: event(.leftMouseDown, time: 11))
        engine.replies[2](true, .head)
        view.mouseDown(with: event(.leftMouseDown, time: 12))
        expect(engine.calls.suffix(2) == ["begin", "end"], "replacement down must close previous active hold")
        engine.replies[3](false, nil)
        view.mouseUp(with: event(.leftMouseUp, time: 12.1))
    }

    private static func immediateReply() {
        let engine = FakeRenderer()
        engine.immediate = true
        let view = makeView(engine)
        var doubles = 0
        view.onDoubleTap = { doubles += 1 }
        view.mouseDown(with: event(.leftMouseDown, clicks: 2))
        expect(engine.calls == ["begin"], "synchronous native hit starts hold immediately")
        view.mouseUp(with: event(.leftMouseUp, time: 10.01, clicks: 2))
        expect(engine.calls == ["begin", "end", "poke"] && doubles == 1,
               "synchronous native hit preserves normal click behavior")
        view.mouseUp(with: event(.leftMouseUp, time: 10.02, clicks: 2))
        expect(engine.releases.count == 1 && doubles == 1, "duplicate up must be inert")
    }

    private static func missAndRendererSwap() {
        let engine = FakeRenderer()
        let view = makeView(engine)
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp, time: 10.01))
        engine.replies[0](false, nil)
        expect(engine.calls.isEmpty, "late miss must not emit drag or poke")
        let replacement = FakeRenderer()
        view.mouseDown(with: event(.leftMouseDown, time: 11))
        view.engine = replacement
        view.mouseUp(with: event(.leftMouseUp, time: 11.01, clicks: 2))
        engine.replies[1](true, .body)
        expect(engine.calls == ["begin", "end", "poke"] && replacement.calls.isEmpty,
               "gesture must finish on the renderer that answered its down")
    }
}
