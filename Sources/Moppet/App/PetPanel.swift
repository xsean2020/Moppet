import SwiftUI
import AppKit
import Observation
import Pet

/// Borderless panels refuse key status by default, which would starve the
/// quick-chat input of keyboard focus — override it (spotlight-style).
final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Reactive mirror of the pet panel's visibility for SwiftUI (the sidebar
/// footer's eye button). `PetPanelController.isVisible` is a plain computed
/// property on a non-observable class — reading it in a View body never
/// invalidates, so the icon went stale. Controllers call `set()` on show/hide.
@Observable
final class PetPanelVisibilityFlag {
    static let shared = PetPanelVisibilityFlag()
    var visible = false
}

/// Reactive mirror of the pet's size scale for SwiftUI (same shape as
/// PetPanelVisibilityFlag). PetSettings.currentSize used to derive straight
/// from the UserDefaults-backed static — a View body reads that without ever
/// invalidating, so after applySizeScale the panel frame changed while the
/// mole and bubble stayed at the OLD scale until the next observable bubble
/// event, leaving a transparent dead zone around stale content.
/// PetSettings writes this mirror on every scale change so bodies reading
/// currentSize re-evaluate, and the existing onChange(of: targetPanelSize) →
/// syncPanelSize path re-lays-out the real panel.
@Observable
final class PetPanelSizeFlag {
    static let shared = PetPanelSizeFlag()
    var sizeScale: CGFloat = PetSettings.sizeScale
}

/// Persistent pet-window preferences: scale, last frame, screen-following.
/// The pet used to reset to 250×400 in the bottom-right on every launch,
/// overwriting wherever the user had dragged it.
enum PetSettings {
    static let baseSize = NSSize(width: 250, height: 400)

    static var sizeScale: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "pet.sizeScale")
            return v > 0 ? CGFloat(v) : 1.0
        }
        set {
            UserDefaults.standard.set(Double(newValue), forKey: "pet.sizeScale")
            // Mirror into the observable: a UserDefaults write alone never
            // invalidates a View body reading currentSize (see
            // PetPanelSizeFlag above).
            PetPanelSizeFlag.shared.sizeScale = newValue
        }
    }

    static var followScreen: Bool {
        get { UserDefaults.standard.object(forKey: "pet.followScreen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "pet.followScreen") }
    }

    static var savedFrame: NSRect? {
        get {
            guard let data = UserDefaults.standard.data(forKey: "pet.frame"),
                  let frame = try? JSONDecoder().decode(NSRect.self, from: data) else { return nil }
            return frame
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: "pet.frame")
            } else {
                UserDefaults.standard.removeObject(forKey: "pet.frame")
            }
        }
    }

    static var currentSize: NSSize {
        // Read the OBSERVABLE mirror, not the raw default: currentSize feeds
        // View bodies (PetView frames, mole strip) — this read must be
        // observable for a scale change to re-evaluate them.
        let scale = PetPanelSizeFlag.shared.sizeScale
        return NSSize(width: baseSize.width * scale, height: baseSize.height * scale)
    }
}

/// airi-style desktop pet: a transparent, borderless, always-on-top panel
/// (stage-tamagotchi's window config: no frame, no shadow, floating level,
/// visible on all spaces) hosting the MatePet avatar. The panel is pure AppKit
/// and fully independent of the SwiftUI scene lifecycle — the pet keeps
/// running when every document window is closed, and can reopen them via
/// `WindowRouter`.
@MainActor
final class PetPanelController {

    static let shared = PetPanelController()

    private var panel: NSPanel?

    /// Native RealityKit on macOS 15+, WKWebView + three-vrm otherwise.
    ///
    /// x86_64 defaults to the WKWebView renderer: on this Mac (Radeon Pro
    /// 5500M, GFX10) macOS 26's Metal compiler service segfaults inside
    /// `AMDGFX10MTLCompilerPlugin::compileShaders` while building RealityKit's
    /// own SurfaceShaderTransparent / fsSurfacePbr pipelines, so
    /// `makeRenderPipelineState` fails and the native scene never draws the
    /// model — the panel just flashes empty. three-vrm in a WKWebView uses a
    /// different shader path and renders Zome correctly. This is an Apple
    /// driver crash, not an Intel/Metal limitation (the web renderer itself
    /// runs on Metal via ANGLE).
    ///
    /// Overrides: `MOPPET_PET_WEBVIEW=1` forces the web renderer,
    /// `MOPPET_PET_NATIVE=1` forces RealityKit (Apple Silicon default, or
    /// once the Metal compiler crash is fixed).
    private lazy var engine: any MatePetRendering = {
        let env = ProcessInfo.processInfo.environment
        let forceWeb = env["MOPPET_PET_WEBVIEW"] == "1"
        let forceNative = env["MOPPET_PET_NATIVE"] == "1"
        let wantsNative = forceNative || (!forceWeb && Self.nativeRendererSupported)
        let engine: any MatePetRendering
        if wantsNative, #available(macOS 15.0, *) {
            engine = MatePetNativeEngine()
        } else {
            engine = MatePetEngine()
        }
        engine.onEvent = { [weak self] event in
            self?.handle(event)
        }
        return engine
    }()

    /// This machine's AMD Metal compiler (AMDGFX10MTLCompilerPlugin) crashes
    /// on RealityKit's built-in pipelines under macOS 26 (see `engine`), so
    /// x86_64 takes the web path by default; Apple Silicon uses native.
    private static var nativeRendererSupported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private func handle(_ event: MatePetEvent) {
        switch event {
        case .ready:
            revealPanel()
            engine.syncPreferences()
        case .modelReady:
            MatePetWander.shared.refresh()
        case .loadError(let message):
            FileHandle.standardError.write(Data("mate-pet: \(message)\n".utf8))
            revealPanel()
        case .hideFinished:
            hide()
        case .log, .petted:
            break
        }
    }

    private func revealPanel() {
        guard let panel else { return }
        if panel.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    func show() {
        if panel == nil { buildPanel() }
        panel?.orderFrontRegardless()
        engine.setPaused(false)
        if engine.isPageReady { revealPanel() }
        MatePetWander.shared.refresh()
        if panel == nil { buildPanel() }
        panel?.orderFrontRegardless()
        PetPanelVisibilityFlag.shared.visible = true
        // The pet panel can present model questions (request_user_input).
        UserInputCenter.petSurfaceVisible = true
        // Safety net: if the page-ready event never fires (WKWebView failure,
        // unusual display setup), never leave the panel stuck invisible.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            self.revealPanel()
        }
    }

    /// Menu-facing hide: let the avatar crouch out of frame first, then
    /// order the panel out (the page also emits hideFinished as a backup).
    func hideWithAnimation() {
        engine.play(.hide)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.hide()
        }
    }

    func hide() {
        QuickChat.shared.hideInput()
        engine.setPaused(true)
        MatePetWander.shared.suspend()
        panel?.orderOut(nil)
        UserInputCenter.petSurfaceVisible = false
        PetPanelVisibilityFlag.shared.visible = false
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Host accessors for the locomotion helper (MatePetWander).
    var petPanel: NSPanel? { panel }

    func setPetWalking(_ direction: Int) {
        engine.setWalking(direction)
    }

    /// Screen the pet panel currently sits on (for sibling floaters like the
    /// quick-chat bar that must appear next to the pet, not on NSScreen.main).
    var panelScreen: NSScreen? { panel?.screen }

    /// Multi-screen: the pet belongs on the same display as the app's main
    /// window — a pet stranded on another monitor reads as a bug. Moves the
    /// pet to the bottom-right of `target`; no-op when it's already there
    /// (keeps a user-dragged position on the matching screen untouched).
    /// Honors the user's "follow screen" setting (can be turned off so a
    /// hand-placed pet stays put).
    func relocateToScreen(_ target: NSScreen?) {
        guard PetSettings.followScreen else { return }
        guard let panel, panel.isVisible else { return }
        guard let screen = target ?? NSScreen.main, panel.screen !== screen else { return }
        Self.placeAtBottomRight(panel: panel, of: screen)
        PetSettings.savedFrame = panel.frame
    }

    /// The pet's anchor screen: whichever screen hosts the visible main/chat
    /// window (key window first), falling back to NSScreen.main at launch
    /// before any window exists.
    private func anchorScreen() -> NSScreen? {
        let tagged = NSApp.windows.filter {
            let id = $0.identifier?.rawValue
            return (id == WindowRouter.mainWindowID || id == WindowRouter.chatWindowID) && $0.isVisible
        }
        if let window = tagged.first(where: { $0.isKeyWindow }) ?? tagged.first {
            return window.screen ?? Self.bestScreen(for: window.frame)
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private static func placeAtBottomRight(panel: NSPanel, of screen: NSScreen) {
        let visible = screen.visibleFrame
        let margin: CGFloat = 16
        let origin = NSPoint(
            x: visible.maxX - panel.frame.width - margin,
            y: visible.minY + margin   // visibleFrame already excludes Dock + menu bar
        )
        panel.setFrameOrigin(origin)
    }

    /// Screen with the largest overlap for a frame that misses every display
    /// (`window.screen` is nil for restored-onto-dead-space frames).
    private static func bestScreen(for frame: NSRect) -> NSScreen? {
        NSScreen.screens.max {
            $0.frame.intersection(frame).width * $0.frame.intersection(frame).height
                < $1.frame.intersection(frame).width * $1.frame.intersection(frame).height
        }
    }

    private func buildPanel() {
        let size = PetSettings.currentSize
        let panel = PetPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        // fullScreenAuxiliary: visible over OTHER apps' fullscreen spaces
        // (canJoinAllSpaces alone doesn't cross fullscreen boundaries).
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                     .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false

        // PetPanelHostingView (not plain NSHostingView): the panel can be
        // much wider than the avatar while a wide answer is showing, and its
        // hitTest falls through everywhere except real content (avatar,
        // bubble, cards) — see PetPanelHostingView.
        let view = PetPanelHostingView(rootView: PetView(panel: panel, engine: engine))
        panel.contentView = view
        // 真正的点击穿透：内容视图 hitTest 返回 nil 只是「没有视图接」，窗口
        // 仍会吃掉这次点击，下面的 App 收不到。按光标位置动态开
        // ignoresMouseEvents 才能让透明区的点击落到下层窗口。
        installClickThroughMonitoring()

        // Restore the last dragged position when it still overlaps a real
        // display; otherwise park bottom-right of the anchor screen. The
        // saved frame can be WIDE/TALL (a big answer was showing at quit) —
        // bubble size is re-derived at runtime, so restore only the position
        // and the base size (right edge + bottom pinned, pet doesn't move).
        if let frame = PetSettings.savedFrame,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
            var restored = frame
            let size = PetSettings.currentSize
            restored.size = size
            restored.origin.x = frame.maxX - size.width
            restored.origin.y = frame.minY
            // 保存的底边可能离屏幕顶太近（宠物被拖到上方，或退出时气泡正
            // 撑着面板），按当前尺寸恢复后窗口会顶出屏幕——气泡正好坐在
            // 窗口最上缘，于是被切掉一截。把整块面板往下压回可见范围。
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(restored) })
                ?? Self.bestScreen(for: restored) {
                let visible = screen.visibleFrame
                restored.origin.y = min(restored.origin.y,
                                        visible.maxY - size.height)
                restored.origin.y = max(restored.origin.y, visible.minY)
                restored.origin.x = min(restored.origin.x,
                                        visible.maxX - size.width)
                restored.origin.x = max(restored.origin.x, visible.minX)
            }
            panel.setFrame(restored, display: false)
        } else if let screen = anchorScreen() {
            Self.placeAtBottomRight(panel: panel, of: screen)
        }
        self.panel = panel
        // Persist drags so relaunch keeps the pet where the user put it.
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self, weak panel] _ in
            Task { @MainActor in
                guard let self, let panel else { return }
                // Locomotion moves the window at 30 Hz; persisting every step
                // would encode JSON into UserDefaults sixty times a second.
                let now = Date()
                guard now.timeIntervalSince(self.lastFrameSave) > 0.4 else { return }
                self.lastFrameSave = now
                PetSettings.savedFrame = panel.frame
            }
        }
        // Reveal on the page-ready event (see `handle`) so the transparent
        // panel never flashes its backing store while WKWebView warms up.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
    }

    private var moveObserver: Any?
    private var lastFrameSave = Date.distantPast

    /// Re-apply a new size scale (Settings): keep the pet's feet planted and
    /// its horizontal centre fixed, so scaling only changes its size.
    ///
    /// The panel is NOT resized here. Its width is owned by `PetView`'s
    /// layout: while a bubble is up the panel is wider than the pet (bubble
    /// width), so resizing to `base × scale` here disagreed with the layout's
    /// target and the next `syncPanelSize` pass re-expanded/contracted the
    /// panel with its right edge pinned — moving the pet sideways. Instead we
    /// record the pet's screen anchor; the layout-driven resize consumes it
    /// and grows/shrinks the panel symmetrically around that point.
    func applySizeScale(_ scale: CGFloat) {
        if let panel {
            pendingScaleAnchor = ScaleAnchor(
                point: NSPoint(x: panel.frame.midX, y: panel.frame.minY),
                at: Date()
            )
        }
        PetSettings.sizeScale = scale
    }

    private struct ScaleAnchor {
        let point: NSPoint
        let at: Date
    }

    /// Anchor captured at the start of a scale change. One-shot (the next
    /// layout resize consumes it) and short-lived, so a bubble resize seconds
    /// later still pins the panel's right edge as before.
    private var pendingScaleAnchor: ScaleAnchor?

    /// Returns the pet anchor this layout pass must preserve, if the resize
    /// was caused by a scale change. `nil` means "use the normal bubble
    /// placement" (right edge + bottom pinned).
    func consumeScaleAnchor() -> NSPoint? {
        guard let anchor = pendingScaleAnchor else { return nil }
        pendingScaleAnchor = nil
        // SwiftUI runs the layout pass in the same update cycle; anything
        // older than this is a stale anchor from a scale change that did not
        // alter the panel (bubble covered the whole layout).
        guard Date().timeIntervalSince(anchor.at) < 0.5 else { return nil }
        return anchor.point
    }

    // MARK: - Click-through

    private var clickThroughMonitors: [Any] = []

    /// 监听光标位置，把面板在「可点击」和「穿透」之间切换。透明区（模型轮廓
    /// 以外、气泡以外）的点击落到下面的 App，宠物自身仍能点、能拖。
    private func installClickThroughMonitoring() {
        guard clickThroughMonitors.isEmpty else { return }
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.updateClickThrough() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved],
                                                          handler: handler) {
            clickThroughMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { event in
            handler(event)
            return event
        }) {
            clickThroughMonitors.append(local)
        }
    }

    private func updateClickThrough() {
        guard let panel, panel.isVisible else { return }
        // 按住鼠标时不要切换：拖拽中光标短暂离开轮廓会把拖拽打断。
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let point = NSEvent.mouseLocation
        guard panel.frame.contains(point) else {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        let windowPoint = panel.convertPoint(fromScreen: point)
        let accepts = (panel.contentView as? PetHitRegionProviding)?
            .acceptsClick(atWindowPoint: windowPoint) ?? false
        panel.ignoresMouseEvents = !accepts
    }
}

/// Central "open a SwiftUI window from anywhere" relay.
///
/// `openWindow` only exists inside SwiftUI scene contexts (RootView, ChatView,
/// MenuBarExtra content). Those register their closures here at `onAppear`;
/// AppKit surfaces (pet panel, notifications, Dock reopen) then route through
/// `showMain`/`showChat`. `openWindow(id:)` focuses an existing window or
/// **recreates** it when the user closed it — the fix for "main window never
/// comes back".
@MainActor
final class WindowRouter {
    static let shared = WindowRouter()

    // nonisolated: window tags are immutable Sendable strings read from
    // AppKit contexts (pet panel placement, notification observers) too.
    nonisolated static let mainWindowID = "moppet-main"
    nonisolated static let chatWindowID = "moppet-chat"

    var openMainHandler: (() -> Void)?
    var openChatHandler: (() -> Void)?

    private var moveObservers: [NSObjectProtocol] = []

    init() {
        // Multi-screen follow: whenever a main/chat window moves or changes
        // display, bring the pet along so pet and window share a screen.
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
            moveObservers.append(center.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                guard let window = note.object as? NSWindow,
                      let id = window.identifier?.rawValue,
                      id == Self.mainWindowID || id == Self.chatWindowID else { return }
                // queue: .main already delivers on the main thread; the Task
                // hop is for the isolation checker.
                Task { @MainActor in self?.syncPetScreen() }
            })
        }
    }

    func showMain() {
        NSApp.activate(ignoringOtherApps: true)
        if let openMainHandler {
            openMainHandler()
        } else {
            focusExisting(Self.mainWindowID)
        }
        scheduleRepair()
    }

    func showChat() {
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.post(name: .moppetNavigateChat, object: nil)
        if let openChatHandler {
            openChatHandler()
        } else {
            focusExisting(Self.chatWindowID)
        }
        scheduleRepair()
    }

    /// Move the pet to the display of the visible main/chat window (key
    /// window first). SwiftUI materializes `openWindow` targets a beat later,
    /// so callers run this after the repair delay too.
    func syncPetScreen() {
        let tagged = NSApp.windows.filter {
            let id = $0.identifier?.rawValue
            return (id == Self.mainWindowID || id == Self.chatWindowID) && $0.isVisible
        }
        guard let window = tagged.first(where: { $0.isKeyWindow }) ?? tagged.first else { return }
        let screen = window.screen
            ?? NSScreen.screens.max {
                $0.frame.intersection(window.frame).width * $0.frame.intersection(window.frame).height
                    < $1.frame.intersection(window.frame).width * $1.frame.intersection(window.frame).height
            }
        PetPanelController.shared.relocateToScreen(screen)
    }

    private func focusExisting(_ id: String) {
        for window in NSApp.windows
        where window.identifier?.rawValue == id && window.isVisible {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// macOS restores window frames by autosave name; if a display was
    /// disconnected since the last run, the restored frame points at dead
    /// space and the window "opens" invisibly. After any open/focus pass,
    /// drag such windows back onto a real screen.
    private func scheduleRepair() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.repairWindows()
            self?.syncPetScreen()
        }
    }

    func repairWindows() {
        for window in NSApp.windows
        where window.identifier?.rawValue == Self.mainWindowID
            || window.identifier?.rawValue == Self.chatWindowID {
            ensureOnScreen(window)
        }
    }

    /// True visibility check is geometry-only on purpose: a window on a
    /// background Space (normal for terminal-launched apps) is "not drawn"
    /// but perfectly fine — activating the app switches to its Space. Only a
    /// frame that misses every registered display (monitor unplugged since
    /// the frame was saved) needs rescuing; SwiftUI re-asserts its own
    /// geometry otherwise, so don't fight it.
    private func ensureOnScreen(_ window: NSWindow) {
        let overlapsScreen = NSScreen.screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(window.frame)
            return overlap.width > 120 && overlap.height > 40
        }
        if debugWindows {
            FileHandle.standardError.write(Data((
                "win-debug repair? id=\(window.identifier?.rawValue ?? "?") overlaps=\(overlapsScreen)\n"
            ).utf8))
        }
        guard !overlapsScreen else { return }

        window.deminiaturize(nil)
        if let anchor = NSScreen.main ?? NSScreen.screens.first {
            var frame = window.frame
            frame.origin.x = anchor.visibleFrame.midX - frame.width / 2
            frame.origin.y = anchor.visibleFrame.midY - frame.height / 2
            window.setFrame(frame, display: true)
        }
        window.makeKeyAndOrderFront(nil)
    }

    /// `--win-debug`: dump the AppKit view of window state to stderr.
    func debugDump() {
        let screens = NSScreen.screens.map { "\($0.frame)" }.joined(separator: " | ")
        FileHandle.standardError.write(Data((
            "win-debug screens: \(screens) | OcclusionState.visible raw=\(NSWindow.OcclusionState.visible.rawValue)\n"
        ).utf8))
        FileHandle.standardError.write(Data((
            "win-debug app: isActive=\(NSApp.isActive) keyWindow=\(NSApp.keyWindow?.identifier?.rawValue ?? String(describing: NSApp.keyWindow)) "
            + "firstResponder=\(String(describing: NSApp.keyWindow?.firstResponder))\n"
        ).utf8))
        for window in NSApp.windows {
            let id = window.identifier?.rawValue ?? "(none)"
            guard id == Self.mainWindowID || id == Self.chatWindowID || window is PetPanel else { continue }
            FileHandle.standardError.write(Data((
                "win-debug id=\(id) frame=\(window.frame) visible=\(window.isVisible) "
                + "occlusion=\(window.occlusionState.rawValue) activeSpace=\(window.isOnActiveSpace) "
                + "mini=\(window.isMiniaturized) key=\(window.isKeyWindow) "
                + "opaque=\(window.isOpaque) bgAlpha=\(window.backgroundColor.alphaComponent)\n"
            ).utf8))
        }
    }

    /// `--win-debug` support: verbose repair decisions.
    private var debugWindows: Bool { CommandLine.arguments.contains("--win-debug") }
}

/// Quick scan shared by the menu-bar extra and the pet's quick menu.
enum QuickScan {
    @MainActor
    static func run() {
        PetBus.shared.say(L("Scanning…"), state: .scanning)
        Task {
            // Respect the user's Clean-page selection — this used to scan the
            // rule defaults, i.e. every item they had unchecked.
            var items = CleanSelectionStore.selectedItems()
            // Quick scan also covers the Trash. The rule is default-OFF in the
            // library (emptying it is destructive), but a quick scan is
            // READ-ONLY — it only sizes and reports, never deletes. A
            // deliberate untick of the Trash item is still respected.
            if CleanSelectionStore.all()["trash"] != false,
               let trash = RuleLibrary.sections.flatMap(\.items).first(where: { $0.id == "trash" }),
               !items.contains(where: { $0.id == "trash" }) {
                items.append(trash)
            }
            guard !items.isEmpty else {
                PetBus.shared.say(L("Nothing selected — open Clean and pick what to scan."), state: .idle)
                return
            }
            let findings = (await ScanEngine.scan(items: items)).flatMap(\.findings)
            let total = findings.reduce(0) { $0 + $1.bytes }
            let trashBytes = findings.filter { $0.itemID == "trash" }.reduce(0) { $0 + $1.bytes }
            // Report the scope so "only what I ticked" is visible, not assumed.
            // Trash is called out separately so its share is visible.
            var message = String(format: L("Scanned %1$lld categories · found %2$lld paths (%3$@)"),
                                 items.count, findings.count, total.bytesFormatted)
            if trashBytes > 0 {
                message += " · " + String(format: L("Trash %@"), trashBytes.bytesFormatted)
            }
            PetBus.shared.say(message, state: .celebrating)
        }
    }
}

/// App delegate: keeps the pet panel alive across scene lifecycle changes and
/// restores the MCP server at launch. The menu-bar item itself is a SwiftUI
/// `MenuBarExtra` (see MoppetApp) so it can reopen closed windows via
/// `openWindow`.
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var activateMonitor: Any?

    override init() {
        super.init()
        // 比所有 SwiftUI Window scene 都早：窗口必须带着用户选的外观创建，
        // 否则深色偏好下会出现「内容深色 / 标题栏白色」的拼贴。
        AppAppearance.applyBeforeWindows()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !MoppetApp.isOffscreenRenderProbe else { return }

        // 主题偏好必须在建窗口之前落地：所有窗口（含桌宠面板与它的玻璃）
        // 都从 NSApp 继承外观，晚设会让先建好的窗口闪一下默认外观。
        AppAppearance.apply(AppAppearance.current)

        // Character render probe: WKWebView only gets a compositor once the
        // application has launched, so this must run here, not in App.init.
        let launchArgs = CommandLine.arguments
        #if DEBUG
        if launchArgs.contains("--probe-pet-bubble"), launchArgs.contains("live") {
            Task { await PetBubbleProbe.checkLive() }
            return
        }
        #endif
        if let index = launchArgs.firstIndex(of: "--probe-pet-matrix") {
            let output = launchArgs.count > index + 1 ? launchArgs[index + 1] : "/tmp/moppet-pet-matrix"
            let quick = launchArgs.contains("--quick") && !launchArgs.contains("--full")
            guard #available(macOS 15.0, *) else {
                FileHandle.standardError.write(Data(
                    "probe-pet-matrix: needs macOS 15+\n".utf8))
                exit(2)
            }
            if ProcessInfo.processInfo.environment["MOPPET_PET_WEBVIEW"] == "1" {
                FileHandle.standardError.write(Data(
                    "probe-pet-matrix: native-only; unset MOPPET_PET_WEBVIEW\n".utf8))
                exit(2)
            }
            #if !arch(arm64)
            if ProcessInfo.processInfo.environment["MOPPET_PET_NATIVE"] != "1" {
                FileHandle.standardError.write(Data(
                    "probe-pet-matrix: x86_64 requires MOPPET_PET_NATIVE=1\n".utf8))
                exit(2)
            }
            #endif
            PetNativeShotProbe.runMatrix(outputDir: output, quick: quick)
        }
        if let index = launchArgs.firstIndex(of: "--probe-pet-shot") {
            let output = launchArgs.count > index + 1 ? launchArgs[index + 1] : "/tmp/moppet-pet.png"
            let width = launchArgs.count > index + 2 ? (CGFloat(Double(launchArgs[index + 2]) ?? 460)) : 460
            let height = launchArgs.count > index + 3 ? (CGFloat(Double(launchArgs[index + 3]) ?? 540)) : 540
            let state = launchArgs.count > index + 4 ? launchArgs[index + 4] : nil
            // 旗标位置无关：剩下任意位置的 chibi/procedural/…/nocollide/allgrav 都认。
            let flags = Set(launchArgs.dropFirst(index + 1).prefix(8))
            let chibi = flags.contains("chibi")
            let procedural = flags.contains("procedural")
            let walkCycle = flags.contains("walkCycle")
            let chibiToggle = flags.contains("chibiToggle")
            let noCollide = flags.contains("nocollide")
            let allGrav = flags.contains("allgrav")
            let noArmCollide = flags.contains("noarmcollide")
            let capr = launchArgs.first(where: { $0.hasPrefix("capr=") })
                .flatMap { Double($0.dropFirst("capr=".count)) }
            // 定格环绕：yaw=<deg>（0 正面 / 90 左 / 180 背 / 270 右）。
            let yaw = launchArgs.first(where: { $0.hasPrefix("yaw=") })
                .flatMap { Double($0.dropFirst("yaw=".count)) }
            let dedupe = flags.contains("dedupe")
            let reseed = flags.contains("reseed")
            let capture = launchArgs.first(where: { $0.hasPrefix("capture=") })
                .map { String($0.dropFirst("capture=".count)) } ?? "reality"
            let check = flags.contains("check")
            PetShotProbe.run(outputPath: output, width: width, height: height,
                             state: state, chibi: chibi, procedural: procedural,
                             walkCycle: walkCycle, chibiToggle: chibiToggle,
                             noCollide: noCollide, allGrav: allGrav,
                             noArmCollide: noArmCollide, capr: capr, dedupe: dedupe,
                             reseed: reseed, yaw: yaw, capture: capture, check: check)
        }
        // Bare SPM binaries (no .app bundle) launched from a terminal never
        // get activated by the system: windows render and clicks pass
        // through, but the app never becomes "active" — so keyboard input is
        // never delivered (fields show a caret, typing does nothing) and the
        // first click after context-switching gets consumed by the failed
        // activation (the pet quick bar "sometimes opens"). Policy +
        // click-to-activate fixes both.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Modern minimal scrollbars app-wide (hairline indicator, hover/scroll
        // fade-in) — replaces the legacy gray track+knob look everywhere.
        ScrollbarTuner.install()
        activateMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            if !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            return event
        }
        PetPanelController.shared.show()
        MCPAppService.shared.restoreAtLaunch()
        // First launch: materialise the harness tree from the compiled-in seed
        // so the prompt is a file the user can read, diff and (later) edit.
        // Idempotent — an existing tree is never overwritten (design doc §9, P0).
        HarnessStore.ensureSeeded()
        // P3: the only timer that ever calls Evolver.tick. Both growth
        // switches default to off, so this is a no-op until the user opts in
        // (design doc §9.4 question 1).
        BrainGrowthScheduler.start()
        // Terminal-launched GUI apps start WITHOUT activation (isActive=false,
        // keyWindow=nil — verified via --win-debug): clicks still land
        // (click-through) but keyboard input goes nowhere. Activate properly
        // and key the main window.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.identifier?.rawValue == WindowRouter.mainWindowID }?
                .makeKeyAndOrderFront(nil)
        }
        // Repair windows restored onto disconnected displays (a restored
        // frame can point into dead space after a monitor unplug). Two
        // passes: the space assignment can settle after the first second.
        // Each pass also re-syncs the pet's screen: at show() time the main
        // window doesn't exist yet, so the pet parks on NSScreen.main while
        // macOS may put the main window on another display.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            WindowRouter.shared.repairWindows()
            WindowRouter.shared.syncPetScreen()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            WindowRouter.shared.repairWindows()
            WindowRouter.shared.syncPetScreen()
        }
        if CommandLine.arguments.contains("--win-debug") {
            // Periodic dump so post-click focus state (key window /
            // first responder) is captured for keyboard-focus debugging.
            func scheduleDump(_ delay: TimeInterval) {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    WindowRouter.shared.debugDump()
                    scheduleDump(4.0)
                }
            }
            scheduleDump(5.0)
        }
    }

    /// The pet (and menu bar) outlive all document windows.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Dock-click reopen brings the main window back even after it was closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowRouter.shared.showMain() }
        return true
    }
}
