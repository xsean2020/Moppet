import SwiftUI
import AppKit

@main
struct MoppetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // Bitmap probes must not launch the real workspace, migrate settings, or
    // restore background services before their offscreen window has rendered.
    static let isOffscreenRenderProbe: Bool = {
        let flags: Set<String> = ["--probe-render", "--probe-window", "--probe-live", "--probe-glass",
                                  "--probe-home",
                                  "--probe-sidebar", "--probe-analyze-render", "--probe-a2ui",
                                  "--pet-shot-check"]
        return !flags.isDisjoint(with: CommandLine.arguments)
    }()

    init() {
        // Writing to a dead child's pipe (exec sessions, MCP servers) kills
        // this whole process with SIGPIPE — ignore it process-wide so the
        // write returns an error instead (verified: exit 141 without this).
        signal(SIGPIPE, SIG_IGN)

        // Flag hardening: a typo'd headless flag used to fall through to a
        // FULL GUI launch (pet panel + persisted MCP HTTP listener).
        let knownFlags: Set<String> = ["--smoke", "--brain-smoke", "--mcp", "--mcp-http", "--mcp-client",
                                       "--brain-exec", "--yes", "--probe-floater",
                                       "--probe-models", "--probe-pet-bubble",
                                       "--probe-pet-panel", "--probe-pet-scale",
                                       "--probe-imk", "--probe-analyze",
                                       "--probe-analyze-render", "--probe-render", "--probe-sidebar", "--probe-home",
                                       "--probe-live",
                                       "--probe-glass",
                                       "--probe-a2ui",
                                       "--net-probe",
                                       "--samples", "--hosts", "--json", "--throughput", "--jobs",
                                       "--compare", "--run", "--rounds", "--control-ip", "--no-record",
                                       "--net-fix", "--action", "--dns", "--mtu", "--dry-run", "--host",
                                       "--net-report", "--net-trend", "--net-checkup",
                                       "--processes", "--interval", "--app-path",
                                       "--weekday", "--hour",
                                       "--route-perf", "--win-debug", "--scheduled-clean",
                                       "--probe-imk", "--probe-chat-send",
                                       "--probe-pet-shot", "--probe-pet-matrix",
                                       "--pet-shot-check", "--quick", "--full",
                                       "--probe-window", "--spin"]
        let args = CommandLine.arguments
        // A bare "--" is the conventional separator (`swift run Moppet -- --smoke`)
        // and must not count as an unknown flag.
        let unknown = args.dropFirst().filter {
            $0.hasPrefix("--") && $0 != "--" && !knownFlags.contains($0)
        }
        if !unknown.isEmpty {
            FileHandle.standardError.write(Data("error: unknown flag(s): \(unknown.joined(separator: " "))\n".utf8))
            exit(2)
        }

        // Relocate pre-rename settings before any normal app or CLI reader.
        // Offscreen renderers use local fixtures, not migrated user data.
        if !Self.isOffscreenRenderProbe { LegacyMigration.runIfNeeded() }

        // Headless self-test: `Moppet --smoke` exercises the core engine and exits.
        if args.contains("--smoke") {
            SmokeTest.run()
        }
        // Pixel check for a PNG produced by --probe-pet-shot. Pure file/alpha
        // analysis, so it is safe in CI without a window or screen grant.
        if args.contains("--pet-shot-check") {
            PetShotCheckCLI.run(arguments: args)
        }
        // Page layout render: `--probe-render <clean|optimize> <png>
        // [light|dark] [expanded] [h=N] [w=N]` writes a PNG offscreen (no real scan, no
        // deletion) so a layout can be checked without screen recording.
        if let index = args.firstIndex(of: "--probe-render") {
            guard args.count > index + 2 else {
                FileHandle.standardError.write(
                    Data("error: --probe-render needs <page> <png>\n".utf8))
                exit(2)
            }
            let page = args[index + 1]
            let output = args[index + 2]
            let appearance = args.count > index + 3 ? args[index + 3] : "dark"
            let expand = args.contains("expanded")
            // `h=1400` renders a taller viewport — long pages (Space Hogs,
            // Status) are clipped by the default 860pt window, and checking
            // only the top half is how a broken bottom half ships.
            let height = args.compactMap { arg -> CGFloat? in
                guard arg.hasPrefix("h=") else { return nil }
                return CGFloat(Double(arg.dropFirst(2)) ?? 0)
            }.first ?? 860
            let width = args.compactMap { arg -> CGFloat? in
                guard arg.hasPrefix("w=") else { return nil }
                return CGFloat(Double(arg.dropFirst(2)) ?? 0)
            }.first
            Task { @MainActor in
                PageRenderProbe.run(page: page, outputPath: output,
                                    appearance: appearance, expandFirst: expand,
                                    height: height, width: width)
            }
        }
        // Glass isolation experiment: `--probe-glass <dir>` renders the four
        // reference surfaces over a saturated gradient and captures both the
        // window composite and the view's own layer tree, so "flat" can be
        // attributed to the material or to the capture path.
        if let index = args.firstIndex(of: "--probe-glass") {
            let directory = args.count > index + 1 ? args[index + 1] : "/tmp/moppet-glass"
            GlassProbe.run(directory: directory, opaque: args.contains("opaque"))
        }
        // Live window render: `--probe-live <page> <png> [light|dark] [h=N] [w=N]`
        // hosts the page in a real onscreen window and captures that window's
        // composited surface. The only probe that shows Liquid Glass: the
        // material is composited by the window server against the real
        // backdrop, so `--probe-render`'s offscreen path draws it as nothing.
        if let index = args.firstIndex(of: "--probe-live") {
            guard args.count > index + 2 else {
                FileHandle.standardError.write(
                    Data("error: --probe-live needs <page> <png>\n".utf8))
                exit(2)
            }
            let page = args[index + 1]
            let output = args[index + 2]
            let appearance = args.count > index + 3 ? args[index + 3] : "dark"
            let height = args.compactMap { arg -> CGFloat? in
                guard arg.hasPrefix("h=") else { return nil }
                return CGFloat(Double(arg.dropFirst(2)) ?? 0)
            }.first ?? 760
            let width = args.compactMap { arg -> CGFloat? in
                guard arg.hasPrefix("w=") else { return nil }
                return CGFloat(Double(arg.dropFirst(2)) ?? 0)
            }.first ?? 1240
            LiveWindowProbe.run(page: page, outputPath: output,
                                appearance: appearance, width: width, height: height)
        }
        // Analyze ring render: writes a PNG of the page with a synthetic
        // in-flight delete, so the overlay can be checked without screen
        // recording permission and without deleting real files.
        if let index = args.firstIndex(of: "--probe-analyze-render") {
            let output = args.count > index + 1 ? args[index + 1] : "/tmp/moppet-analyze.png"
            let appearance = args.count > index + 2 ? args[index + 2] : "light"
            Task { @MainActor in AnalyzeRenderProbe.run(outputPath: output, appearance: appearance) }
        }
        // Headless network probe: the measurement kernel, validated in a
        // terminal before any UI exists. `Moppet --net-probe [--json]`.
        if args.contains("--net-probe") {
            NetworkProbeCLI.run()
        }
        // Headless network fix: the optimizer's write path (plan → apply →
        // verify → measure → keep or roll back). Without `--yes` it only
        // prints the plan, so the default run changes nothing.
        // `Moppet --net-fix [--action dns-switch --dns 1.1.1.1 --yes]`
        if args.contains("--net-fix") {
            NetworkFixCLI.run()
        }
        // P4 weekly checkup: probe → trend → findings, printed. The
        // LaunchAgent runs exactly this; it never writes network config.
        if args.contains("--net-report") {
            NetworkProbeCLI.runReport()
        }
        // Sample history by day — the textual trend chart.
        if args.contains("--net-trend") {
            NetworkProbeCLI.runTrend()
        }
        // Weekly checkup agent: `--net-checkup install|uninstall|status`.
        if args.contains("--net-checkup") {
            NetworkCheckupCLI.run()
        }
        // Sidebar render: writes a PNG of the nav panel so its spacing and
        // icon work can be checked without a screen-recording grant.
        // `Moppet --probe-sidebar out.png dark 700`
        if let index = args.firstIndex(of: "--probe-sidebar") {
            let output = args.count > index + 1 ? args[index + 1] : "/tmp/moppet-sidebar.png"
            let appearance = args.count > index + 2 ? args[index + 2] : "light"
            let height = args.count > index + 3 ? (Double(args[index + 3]) ?? 700) : 700
            Task { @MainActor in
                SidebarRenderProbe.runPanel(outputPath: output, appearance: appearance,
                                            height: height)
            }
        }
        // Dashboard render: writes a PNG of the landing page so card layout
        // and metric legibility can be checked without screen recording.
        // `Moppet --probe-home out.png dark 780 640`
        if let index = args.firstIndex(of: "--probe-home") {
            let output = args.count > index + 1 ? args[index + 1] : "/tmp/moppet-home.png"
            let appearance = args.count > index + 2 ? args[index + 2] : "light"
            let width = args.count > index + 3 ? (Double(args[index + 3]) ?? 780) : 780
            let height = args.count > index + 4 ? (Double(args[index + 4]) ?? 640) : 640
            Task { @MainActor in
                HomeRenderProbe.run(outputPath: output, appearance: appearance,
                                    width: width, height: height)
            }
        }
        // LaunchAgent entry: the scheduled safe clean. Runs headless, records
        // to history with source .scheduled, exits.
        // A2UI 卡片按钮样式验收：`--probe-a2ui <png> [light|dark] [width]`
        if let index = args.firstIndex(of: "--probe-a2ui") {
            let output = args.count > index + 1 ? args[index + 1] : "/tmp/moppet-a2ui.png"
            let appearance = args.count > index + 2 ? args[index + 2] : "light"
            let width = args.count > index + 3 ? (Double(args[index + 3]) ?? 640) : 640
            Task { @MainActor in
                A2UIRenderProbe.run(outputPath: output, appearance: appearance, width: width)
            }
        }
        if args.contains("--scheduled-clean") {
            Scheduler.runScheduledClean()
        }
        // IMK focus probe: opens the chat window while the app is inactive,
        // the exact situation that logs the IMKCFRunLoopWakeUpReliable /
        // TSM caps-lock diagnostics.
        if args.contains("--probe-imk") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                NSApp.hide(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    WindowRouter.shared.showChat()
                }
            }
            // Observable evidence for the IMK/TSM focus race: any focus
            // request that arrived after foreground/key state changed is
            // dropped by TextFocus instead of opening an IMK session from
            // a background context.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                let responder = NSApp.keyWindow?.firstResponder
                    .map { String(describing: type(of: $0)) } ?? "none"
                print("probe-imk: deferredFocus=\(TextFocus.deferredCount) "
                      + "keyWindow=\(NSApp.keyWindow?.identifier?.rawValue ?? "none") "
                      + "firstResponder=\(responder)")
            }
        }
        // Pet bubble sizing probe: measures real laid-out heights.
        #if DEBUG
        if args.contains("--probe-pet-bubble"), !args.contains("live") {
            PetBubbleProbe.run()
        }
        #endif
        // Pet PANEL probe: posts a long answer and checks the window actually
        // widens AND grows upward while staying under the screen's top edge —
        // the "wide answer swallowed the pet" regression, at runtime.
        if args.contains("--probe-pet-panel") {
            PetView.debugLongAnswerOnAppear = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                func check(_ attempts: Int) {
                    guard let panel = NSApp.windows.first(where: { $0 is PetPanel }) else {
                        if attempts < 40 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { check(attempts + 1) }
                        } else {
                            print("probe-pet-panel: no pet panel")
                            exit(3)
                        }
                        return
                    }
                    let frame = panel.frame
                    let base = PetSettings.currentSize
                    let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
                    // Growth is relative to the user's pet scale. HEIGHT must
                    // grow at every scale, but by how much depends on the
                    // scale: the bubble branch = bubbleCard + 10 over the
                    // mole's 130pt reserve, so a ~137pt card only adds ~17pt
                    // at scale 2.55 — assert real growth (+10), not a fixed
                    // +20 that assumes the default scale. WIDTH only can grow
                    // while the bubble's capped text width exceeds the base —
                    // at a large scale (base 637pt at 2.55) the cap is smaller
                    // than the base, so the width can never exceed it: assert
                    // it merely didn't shrink.
                    let grew = frame.height > base.height + 10
                        && frame.width >= base.width - 0.5
                    let inside = visible.map { frame.maxY <= $0.maxY + 0.5 } ?? true
                    guard grew || attempts >= 40 else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { check(attempts + 1) }
                        return
                    }
                    print("probe-pet-panel: frame=\(frame) base=\(base) grew=\(grew) insideScreen=\(inside)")
                    exit(grew && inside ? 0 : 2)
                }
                check(0)
            }
        }
        // Pet SCALE probe: with a wide bubble up (panel width owned by the
        // bubble, not the pet's base size), push the Settings slider through
        // several scales and assert the pet's screen anchor — feet + horizontal
        // centre — does not move. This is the "dragging the size slider makes
        // the pet wander across the screen" regression, end to end.
        if args.contains("--probe-pet-scale") {
            PetView.debugLongAnswerOnAppear = true
            let anchorTolerance: CGFloat = 1.0
            // Probe touches persisted prefs — restore them on every exit path.
            let scaleBackup = PetSettings.sizeScale
            let followBackup = PetSettings.followScreen
            let frameBackup = PetSettings.savedFrame
            func finish(_ code: Int32, _ message: String) -> Never {
                PetSettings.sizeScale = scaleBackup
                PetSettings.followScreen = followBackup
                PetSettings.savedFrame = frameBackup
                print(message)
                exit(code)
            }
            // Startup's screen-follow repair passes can re-home the pet at
            // 1s/3s and would read as scale drift; wait past them, then set a
            // known scale so the bubble reliably owns the panel width.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
                MainActor.assumeIsolated {
                    PetPanelController.shared.applySizeScale(1.0)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    func panel() -> NSPanel? {
                        NSApp.windows.first { $0 is PetPanel } as? NSPanel
                    }
                    func check(_ attempts: Int) {
                        guard let pet = panel() else {
                            if attempts < 40 {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { check(attempts + 1) }
                            } else {
                                finish(3, "probe-pet-scale: no pet panel")
                            }
                            return
                        }
                        // The wide answer must already own the panel width, or
                        // the probe would pass without exercising the
                        // bubble/scale race.
                        let bubbleWide = pet.frame.width > PetSettings.currentSize.width + 20
                        guard bubbleWide || attempts >= 40 else {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { check(attempts + 1) }
                            return
                        }
                        let anchor = NSPoint(x: pet.frame.midX, y: pet.frame.minY)
                        // Deliberately spans up, down and past 100% so both
                        // layout directions and the bubble-width crossover run.
                        let scales: [CGFloat] = [1.45, 0.75, 2.4, 1.0]
                        func apply(_ index: Int) {
                            guard index < scales.count else {
                                finish(0, "probe-pet-scale: anchor=\(anchor) final=\(pet.frame) "
                                          + "bubbleWide=\(bubbleWide) PASS")
                            }
                            MainActor.assumeIsolated {
                                PetPanelController.shared.applySizeScale(scales[index])
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                let now = NSPoint(x: pet.frame.midX, y: pet.frame.minY)
                                print("probe-pet-scale: step scale=\(scales[index]) frame=\(pet.frame) "
                                      + "anchorNow=\(now)")
                                let drift = max(abs(now.x - anchor.x), abs(now.y - anchor.y))
                                guard drift <= anchorTolerance else {
                                    finish(2, "probe-pet-scale: scale=\(scales[index]) anchor=\(anchor) "
                                              + "moved=\(now) drift=\(drift) frame=\(pet.frame) FAIL")
                                }
                                apply(index + 1)
                            }
                        }
                        apply(0)
                    }
                    check(0)
                }
            }
        }
        // Floater color diagnostics: see Airi.probeFloaterColors.
        if args.contains("--probe-floater") {
            Airi.probeFloaterColors()
        }
        // Pet character render runs from `applicationDidFinishLaunching`
        // instead of here: WKWebView needs a launched NSApplication, and a
        // probe that spins its own run loop before launch never gets a
        // compositor. See AppDelegate.
        // Full-window render: `--probe-window <page> <png> [light|dark] [h=N] [w=N]`
        // draws the real sidebar beside the real page — the README gallery
        // format (see WindowRenderProbe).
        if let index = args.firstIndex(of: "--probe-window") {
            guard args.count > index + 2 else {
                FileHandle.standardError.write(
                    Data("error: --probe-window needs <page> <png>\n".utf8))
                exit(2)
            }
            let page = args[index + 1]
            let output = args[index + 2]
            let appearance = args.count > index + 3 ? args[index + 3] : "light"
            let height = args.compactMap { arg -> CGFloat? in
                guard arg.hasPrefix("h=") else { return nil }
                return CGFloat(Double(arg.dropFirst(2)) ?? 0)
            }.first ?? 820
            let width = args.compactMap { arg -> CGFloat? in
                guard arg.hasPrefix("w=") else { return nil }
                return CGFloat(Double(arg.dropFirst(2)) ?? 0)
            }.first
            let expand = args.contains("expanded")
            Task { @MainActor in
                WindowRenderProbe.run(page: page, outputPath: output,
                                      appearance: appearance, height: height,
                                      expandFirst: expand, width: width)
            }
        }
        // Subscription backend diagnostics: `Moppet --probe-models` dumps
        // GET {codex backend}/models with the stored token.
        if args.contains("--probe-models") {
            CodexSubscription.probeModels()
        }
        // MCP server: `Moppet --mcp` serves all built-in tools over stdio JSON-RPC.
        if args.contains("--mcp") {
            MCPServer.run()
        }
        // Brain headless verification: `Moppet --brain-smoke`.
        if args.contains("--brain-smoke") {
            BrainSmokeTest.run()
        }
        // codex exec parity: one-shot headless agent run.
        // `Moppet --brain-exec "clean my browser caches and report"`
        if let index = args.firstIndex(of: "--brain-exec") {
            guard index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                FileHandle.standardError.write(Data("error: --brain-exec needs a quoted prompt\n".utf8))
                exit(2)
            }
            BrainExec.run(prompt: args[index + 1])
        }
        // Foreground HTTP MCP client: `Moppet --mcp-client <url>` runs the same
        // Streamable HTTP handshake the capabilities page uses, prints the tool
        // list and exits — the quickest way to tell a bad address from a bad
        // server without opening the UI.
        if let index = args.firstIndex(of: "--mcp-client") {
            guard index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                FileHandle.standardError.write(Data("error: --mcp-client needs a URL\n".utf8))
                exit(2)
            }
            let url = args[index + 1]
            // Same shape as the server flags below: park on the dispatch loop
            // instead of blocking the main thread, or the client task can't run.
            Task {
                exit(await MCPHTTPClient.runCLI(url: url))
            }
            dispatchMain()
        }
        // Foreground HTTP MCP server: `Moppet --mcp-http [port]`
        if let index = args.firstIndex(of: "--mcp-http") {
            var port = MCPHTTPServer.defaultPort
            if index + 1 < args.count, !args[index + 1].hasPrefix("--"),
               let parsed = UInt16(args[index + 1]), parsed > 0 {
                port = parsed
            } else if index + 1 < args.count, !args[index + 1].hasPrefix("--") {
                FileHandle.standardError.write(Data("error: invalid port '\(args[index + 1])'\n".utf8))
                exit(2)
            }
            let server = MCPHTTPServer()
            do {
                try server.start(port: port)
                print("moppet MCP (HTTP) listening on http://127.0.0.1:\(port)/mcp")
                setvbuf(stdout, nil, _IONBF, 0)
                dispatchMain()
            } catch {
                FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
    }

    var body: some Scene {
        // Window (not WindowGroup): singleton scenes — openWindow(id:) then
        // reuses/activates the existing window instead of spawning a fresh
        // duplicate on every "Ask the Brain" / "Open Main Window" click.
        Window("Moppet", id: "main") {
            if Self.isOffscreenRenderProbe {
                Color.clear.frame(width: 1, height: 1)
            } else {
                RootView()
                    .frame(minWidth: 980, minHeight: 640)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 700)
        // 菜单栏挂在主窗口场景上：⌘1…⌘9、⌘K、⌘, 等命令即使在聊天窗口里
        // 也能用（Mac 用户期望菜单栏是全局的）。
        .commands { MoppetCommands() }

        Window("Pet Chat", id: "chat") {
            if !Self.isOffscreenRenderProbe { AssistantView() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)

        // Menu-bar item lives in the SwiftUI scene world, so it keeps a
        // working `openWindow` even when every document window is closed —
        // the missing piece that made "Open Main Window" a no-op.
        MenuBarExtra {
            MenuBarContent()
        } label: {
            // The prototype's dialogue-M mark (core.js `logoHTML` / menu-bar
            // template), rendered as a monochrome TEMPLATE image so the
            // system tints it for light/dark/selected like every other
            // menu-bar symbol.
            Image(nsImage: MoppetBrandIcon.image)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Brand mark for the sidebar / title bar / menu bar — the prototype's
/// dialogue-M. The menu bar loads the design-repo VECTOR PDF template
/// (design/menu-icon/moppet-menu-template.pdf): Template semantics let
/// macOS tint it per appearance and selection, at any Retina scale.
/// (A hand-rendered NSBitmapImageRep was tried first and mis-mapped —
/// the PDF is the design spec's own integration path, so use it.)
enum MoppetBrandIcon {
    static let image: NSImage = {
        if let url = Bundle.module.url(forResource: "moppet-menu-template",
                                       withExtension: "pdf"),
           let vector = NSImage(contentsOf: url) {
            vector.size = NSSize(width: 18, height: 18)
            vector.isTemplate = true
            return vector
        }
        return NSImage(systemSymbolName: "bubble.left.and.bubble.right.fill",
                       accessibilityDescription: "Moppet") ?? NSImage()
    }()
}

/// Menu-bar quick actions (replaces the hand-rolled NSStatusItem).
private struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(L("Show / Hide Pet")) {
            let controller = PetPanelController.shared
            controller.isVisible ? controller.hide() : controller.show()
        }
        .keyboardShortcut("p", modifiers: .command)
        .onAppear {
            WindowRouter.shared.openMainHandler = { openWindow(id: "main") }
            WindowRouter.shared.openChatHandler = { openWindow(id: "chat") }
        }
        Divider()
        Button(L("Open Main Window")) { WindowRouter.shared.showMain() }
            .keyboardShortcut("m", modifiers: .command)
        Button(L("Open AI Chat")) { WindowRouter.shared.showChat() }
            .keyboardShortcut("c", modifiers: .command)
        // Settings lives on a main-window route; ⌘, is the macOS convention
        // every user tries first.
        Button(L("Settings…")) { WindowRouter.shared.showMain(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { NotificationCenter.default.post(name: .moppetNavigateSettings, object: nil) } }
            .keyboardShortcut(",", modifiers: .command)
        // Same route as the sidebar's Insights row — the menu bar is the
        // entry point when the main window is closed (monitoring check-ins).
        Button(L("Network Diagnostics…")) { WindowRouter.shared.showMain(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { NotificationCenter.default.post(name: .moppetNavigateNetwork, object: nil) } }
        Divider()
        Button(L("Quick Scan & Clean…")) { QuickScan.run() }
            .keyboardShortcut("s", modifiers: .command)
        Divider()
        Button(L("Quit")) { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }
}

/// Tags the hosting window with a stable identifier so WindowRouter (and the
/// pet menu) can find/focus it from AppKit.
struct WindowIdentifierTagger: NSViewRepresentable {
    let id: String

    func makeNSView(context: Context) -> NSView { TaggerView(id: id) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class TaggerView: NSView {
        private let id: String
        init(id: String) { self.id = id; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError("unsupported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, window.identifier?.rawValue != id {
                window.identifier = NSUserInterfaceItemIdentifier(id)
            }
        }
    }
}

/// Cross-window navigation: the menu bar can't reach RootView's route
/// binding, so ⌘, broadcasts and RootView listens (main window may not be
/// open yet — showMain() above reopens it first).
extension Notification.Name {
    static let moppetNavigateSettings = Notification.Name("moppet.navigate.settings")
    static let moppetNavigateNetwork = Notification.Name("moppet.navigate.network")
    static let moppetNavigateClean = Notification.Name("moppet.navigate.clean")
    static let moppetNavigateChat = Notification.Name("moppet.navigate.chat")
    static let moppetLanguageChanged = Notification.Name("moppet.language.changed")
}

// MARK: - Sidebar navigation

enum Route: String, Hashable, CaseIterable, Identifiable {
    case dashboard, clean, orphans, uninstall, optimize, startup, analyze, status,
         purge, slim, hogs, largeFiles, history, tasks, skillsMcp, network, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: L("Dashboard")
        // Concrete row names: the band header already says "Space Cleanup",
        // so a row also called "Clean" read as the same thing twice.
        case .clean: L("Cache Clean")
        case .uninstall: L("App Uninstall")
        case .optimize: L("Optimize")
        case .startup: L("Startup")
        case .analyze: L("Analyze")
        case .status: L("Status")
        case .purge: L("Project Cleanup")
        case .slim: L("Slim")
        case .hogs: L("Space Hogs")
        case .largeFiles: L("Large Files")
        case .orphans: L("Orphans")
        case .history: L("History")
        case .tasks: PrototypeShell.text("Task Records", "任务记录")
        case .skillsMcp: PrototypeShell.text("Skills & MCP", "Skills 与 MCP")
        case .network: L("Network")
        case .settings: L("Settings")
        }
    }

    var icon: String {
        switch self {
        // One glyph family, all outline: every symbol below is a linear SF
        // Symbol at the same optical weight. `tray.full` (a filled stack) and
        // `square.and.arrow.down.on.square` (a dense double-frame) were the
        // two marks that read as a different icon set.
        case .dashboard: "square.grid.2x2"
        case .clean: "paintbrush"
        case .uninstall: "trash"
        case .optimize: "wand.and.rays"
        case .startup: "power"
        case .analyze: "chart.bar.xaxis"
        case .status: "cpu"
        case .purge: "shippingbox"
        case .slim: "scissors"
        case .hogs: "internaldrive"
        case .largeFiles: "doc.text.magnifyingglass"
        case .orphans: "tray"
        case .history: "clock.arrow.circlepath"
        case .tasks: "doc.badge.clock"
        case .network: "wifi"
        case .skillsMcp: "puzzlepiece.extension"
        case .settings: "gearshape"
        }
    }

    // Keep the route identities and shared feature titles stable. The shell
    // uses more explicit labels where the shorter titles need context.
    var shellTitle: String {
        switch self {
        case .dashboard: PrototypeShell.text("Space Overview", "空间总览")
        case .optimize: PrototypeShell.text("System Optimization", "系统优化")
        case .status: PrototypeShell.text("System Status", "系统状态")
        case .analyze: PrototypeShell.text("Disk Analysis", "磁盘分析")
        case .slim: PrototypeShell.text("App Slimming", "应用瘦身")
        case .history: PrototypeShell.text("Operation History", "操作历史")
        case .tasks: PrototypeShell.text("Task Records", "任务记录")
        case .network: PrototypeShell.text("Network Diagnostics", "网络诊断")
        default: title
        }
    }
}

struct RootView: View {
    @SceneStorage("route.selected") private var route: Route = .dashboard
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// Bumped on language change — .id() on the split view forces every
    /// visible L() call to re-resolve (sidebar included).
    @State private var languageRevision = 0
    @State private var palettePresented = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        splitShell
            .onAppear {
                WindowRouter.shared.openMainHandler = { openWindow(id: "main") }
                WindowRouter.shared.openChatHandler = { openWindow(id: "chat") }
            }
            .onReceive(NotificationCenter.default.publisher(for: .moppetNavigateClean)) { _ in
                route = .clean
            }
            .onReceive(NotificationCenter.default.publisher(for: .moppetLanguageChanged)) { _ in
                // Force the whole tree (sidebar included) to re-evaluate L().
                languageRevision += 1
            }
            .id(languageRevision)
            .onReceive(NotificationCenter.default.publisher(for: .moppetNavigateSettings)) { _ in
                route = .settings
            }
            .onReceive(NotificationCenter.default.publisher(for: .moppetNavigateNetwork)) { _ in
                route = .network
            }
            // 菜单栏与命令面板都走这条通用导航通知。
            .onReceive(NotificationCenter.default.publisher(for: .moppetNavigateRoute)) { note in
                if let target = note.object as? Route { route = target }
            }
            .onReceive(NotificationCenter.default.publisher(for: .moppetToggleSidebar)) { _ in
                columnVisibility = columnVisibility == .all ? .detailOnly : .all
            }
            .onReceive(NotificationCenter.default.publisher(for: .moppetOpenPalette)) { _ in
                palettePresented = true
            }
            .sheet(isPresented: $palettePresented) {
                CommandPalette(commands: paletteCommands)
                    .presentationBackground(.clear)
            }
            .task {
                await routePerfProbe()
                await analyzeRingProbe()
            }
    }

    /// 命令面板的条目：每个页面 + 每个高频动作。快捷键提示只是展示，
    /// 真正的按键在菜单栏里（`MoppetCommands`），两边保持同一套键位。
    private var paletteCommands: [PaletteCommand] {
        var commands: [PaletteCommand] = []
        for (index, item) in Self.numberedRoutes.enumerated() {
            commands.append(PaletteCommand(
                id: "route.\(item.rawValue)",
                title: item.shellTitle,
                shortcut: "⌘\(index + 1)",
                icon: item.icon,
                group: L("Pages"),
                keywords: [item.title, item.rawValue],
                action: { route = item }))
        }
        for item in Route.allCases where !Self.numberedRoutes.contains(item) {
            commands.append(PaletteCommand(
                id: "route.\(item.rawValue)",
                title: item.shellTitle,
                icon: item.icon,
                group: L("Pages"),
                keywords: [item.title, item.rawValue],
                action: { route = item }))
        }
        commands.append(PaletteCommand(
            id: "action.scan",
            title: L("Quick Scan & Clean"),
            shortcut: "⌘S",
            icon: "sparkles",
            group: L("Actions"),
            keywords: ["scan", "clean", "扫描", "清理"],
            action: { QuickScan.run() }))
        commands.append(PaletteCommand(
            id: "action.chat",
            title: L("Open AI Chat"),
            shortcut: "⌘⇧K",
            icon: "bubble.left.and.bubble.right",
            group: L("Actions"),
            keywords: ["ai", "chat", "assistant", "对话", "助手"],
            action: { WindowRouter.shared.showChat() }))
        commands.append(PaletteCommand(
            id: "action.settings",
            title: L("Settings"),
            shortcut: "⌘,",
            icon: "gearshape",
            group: L("Actions"),
            keywords: ["settings", "preferences", "设置"],
            action: { route = .settings }))
        commands.append(PaletteCommand(
            id: "pet.toggle",
            title: L("Show / Hide Pet"),
            shortcut: "⌘P",
            icon: "pawprint",
            group: L("Pet"),
            keywords: ["pet", "desktop", "桌宠", "宠物"],
            action: {
                let controller = PetPanelController.shared
                controller.isVisible ? controller.hide() : controller.show()
            }))
        return commands
    }

    private var splitShell: some View {
        // Keep the system's sidebar toggle, traffic lights and split divider.
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        }         detail: {
            // Heavy pages keep their existing deferred build and lifetimes.
            DeferredView {
                detail
            }
            // A soft wash in front of the canvas: the floating glass bars need a
            // gradient behind them or the material reads as a flat tint.
            .background { AiriGlowBackdrop() }
            .background(PrototypeShell.canvas.opacity(reduceTransparency ? 1 : 0.42))
        }
        .navigationSplitViewStyle(.balanced)
        .background(shellMaterial)
        .background(WindowIdentifierTagger(id: WindowRouter.mainWindowID))
    }

    @ViewBuilder
    private var shellMaterial: some View {
        if reduceTransparency {
            PrototypeShell.chrome
        } else {
            WindowVibrancy()
        }
    }

    /// `--probe-analyze`: jump straight to the Analyze page so the centered
    /// delete ring (seeded by `AnalyzeView` under the same flag) can be
    /// inspected without deleting anything real.
    private func analyzeRingProbe() async {
        guard CommandLine.arguments.contains("--probe-analyze") else { return }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        route = .analyze
    }

    /// `--route-perf`: cycle through every route and log commit/render cost
    /// to stderr — measures sidebar-switch latency on this machine.
    private func routePerfProbe() async {
        guard CommandLine.arguments.contains("--route-perf") else { return }
        let routes: [Route] = [.clean, .uninstall, .optimize, .analyze,
                               .status, .purge, .history, .settings, .dashboard]
        for lap in 1...2 {
            for probe in routes {
                try? await Task.sleep(nanoseconds: 1_200_000_000)   // settle
                let t0 = CFAbsoluteTimeGetCurrent()
                route = probe
                DispatchQueue.main.async {
                    let commit = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                    DispatchQueue.main.async {
                        let render = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                        FileHandle.standardError.write(Data(
                            "route-perf lap\(lap) \(probe.rawValue): commit \(Int(commit))ms render \(Int(render))ms\n".utf8))
                    }
                }
            }
        }
    }

    // MARK: - Sidebar
    /// The panel itself lives in SidebarPanel.swift (brand header, grouped
    /// route list, pet footer) so its spacing ladder is testable on its own.
    private var sidebar: some View {
        SidebarPanel(route: $route)
    }

    private func backToDashboard() {
        route = .dashboard
    }

    // Preserve the existing key assignments even as the visual groups change.
    static let numberedRoutes: [Route] = [
        .dashboard, .clean, .uninstall, .orphans, .purge, .slim, .hogs, .largeFiles, .optimize
    ]
    static func routeShortcut(_ route: Route) -> KeyboardShortcut? {
        guard let index = numberedRoutes.firstIndex(of: route) else { return nil }
        return KeyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch route {
        case .dashboard:
            HomeView(navigate: { route = $0 }, openChat: { WindowRouter.shared.showChat() })
        case .clean:
            CleanView(onClose: backToDashboard)
        case .orphans:
            OrphansView(onClose: backToDashboard)
        case .uninstall:
            UninstallView(onClose: backToDashboard)
        case .optimize:
            OptimizeView(onClose: backToDashboard)
        case .startup:
            LaunchItemsView(onClose: backToDashboard)
        case .analyze:
            AnalyzeView(onClose: backToDashboard)
        case .status:
            StatusView(onClose: backToDashboard, onAnalyzeDisk: { route = .analyze })
        case .purge:
            PurgeView(onClose: backToDashboard)
        case .slim:
            SlimView(onClose: backToDashboard)
        case .hogs:
            SystemHogsView(onClose: backToDashboard)
        case .largeFiles:
            LargeFilesView(onClose: backToDashboard)
        case .history:
            HistoryView(onClose: backToDashboard)
        case .tasks:
            TaskRecordsView(onClose: backToDashboard)
        case .network:
            NetworkView(onClose: backToDashboard)
        case .skillsMcp:
            CapabilitiesView(onBack: { WindowRouter.shared.showChat() })
        case .settings:
            SettingsView(onClose: backToDashboard)
        }
    }
}

/// Builds its content one transaction after insertion: the route switch
/// commits instantly (sidebar highlight + light placeholder), the heavy view
/// tree constructs on the next frame. Full construction measured 80–750ms
/// per module on this Intel/debug build — deferring keeps clicks feeling
/// immediate instead of "stuck".
struct DeferredView<V: View>: View {
    @State private var ready = false
    let content: () -> V

    var body: some View {
        Group {
            if ready {
                content()
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Sleep guarantees the placeholder paints before the heavy build —
        // a bare task can coalesce into the first transaction.
        .task {
            try? await Task.sleep(nanoseconds: 30_000_000)
            ready = true
        }
    }
}
