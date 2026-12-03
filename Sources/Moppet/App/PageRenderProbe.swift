import AppKit
import SwiftUI

/// Set by the render probes: macOS 26's Glass `NSSwitch` paints no ON fill
/// into an offscreen layer tree (`cacheDisplay` draws only the knob-less
/// track), so every probe render showed enabled switches stuck off — a bug
/// report against the app that is really a report against the probe. Toggle
/// call sites render the hand-drawn `ProbeSwitch` stand-in while this is on;
/// on screen the system control is untouched.
@MainActor
enum ProbeRendering {
    nonisolated(unsafe) static var enabled = false
}

/// Offscreen stand-in for `.toggleStyle(.switch)`: capsule track + white knob
/// at the system `.small` metrics, drawn from colors that survive
/// `cacheDisplay` (Airi tokens — the same ones every other card renders with).
struct ProbeSwitch: View {
    let isOn: Bool
    var tint: Color = .accentColor
    var controlSize: ControlSize = .small

    var body: some View {
        let trackSize: (CGFloat, CGFloat) = {
            switch controlSize {
            case .mini: return (36, 18)
            case .small: return (38, 22)
            default: return (44, 26)
            }
        }()
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(0.10)))
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            Circle()
                .fill(Color.white)
                .frame(width: trackSize.1 - 4, height: trackSize.1 - 4)
                .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
                .padding(2)
        }
        .frame(width: trackSize.0, height: trackSize.1)
        .animation(.easeInOut(duration: 0.15), value: isOn)
    }
}

/// `--probe-render <page> <png> [light|dark] [expanded] [h=N] [w=N]`: renders a
/// page into a PNG offscreen. Existing home/cleanup/status probes are kept;
/// DEBUG builds also support `chat` (`assistant`) and `analyze` fixtures.
/// `expanded` selects a conversation or an in-flight delete respectively;
/// `chat-conversation` and `analyze-deleting` select those states explicitly.
///
/// Same rationale as `AnalyzeRenderProbe`: a terminal-launched binary often
/// lacks screen-recording permission, so `screencapture` fails. Rendering the
/// hosting view's own layer tree needs no permission and no visible window —
/// the only way to check a layout (grouped lists, row density, alignment)
/// without driving the real UI by hand.
@MainActor
enum PageRenderProbe {

    static let supportedPages = "home|dashboard|chat|assistant|assistant-sidebar-check|assistant-separation-check|assistant-work-empty|assistant-workspace|assistant-directory|assistant-inspector|assistant-task-result|assistant-task-transcript|assistant-capabilities|skillsmcp|chat-conversation|assistant-conversation|assistant-thinking|assistant-stopped|chat-activity|chat-activity-results|chat-retrieval|assistant-tasks|analyze|analyze-deleting|clean|optimize|status|network|spacehogs|startup|settings|tasks"

    /// Chat is a separate 900pt window in MoppetApp, not a sidebar route.
    static func isAssistantPage(_ page: String) -> Bool {
        switch page {
        case "chat", "assistant", "chat-conversation", "assistant-conversation",
             "assistant-thinking", "assistant-stopped", "chat-activity", "chat-activity-results",
             "chat-retrieval",
             "assistant-tasks",
             "assistant-work-empty", "assistant-workspace", "assistant-directory",
             "assistant-inspector", "assistant-task-result", "assistant-task-transcript",
             "assistant-capabilities": true
        default: false
        }
    }

    static func run(page: String, outputPath: String, appearance: String = "dark",
                    expandFirst: Bool = false, height: CGFloat = 860, width: CGFloat? = nil) {
        #if DEBUG
        if page == "assistant-sidebar-check" {
            Task { await AssistantSidebarProbe.run(outputPath: outputPath) }
            return
        }
        if page == "assistant-separation-check" {
            Task { await AssistantSeparationProbe.run(outputPath: outputPath) }
            return
        }
        #endif
        let root = makeRoot(page: page, expandFirst: expandFirst)
        // Keep the default canvas; w=N also exercises narrower assistant layouts.
        let defaultWidth: CGFloat = isAssistantPage(page) ? 1240 : 1180
        let renderWidth = width.flatMap { $0.isFinite && $0 > 0 ? max(600, $0) : nil }
            ?? defaultWidth
        render(root, outputPath: outputPath, appearance: appearance,
               width: renderWidth, height: max(600, height))
    }

    /// Shared page builder: `--probe-render` (bare page) and `--probe-window`
    /// (sidebar + page) both come through here, so a new probe page only
    /// lands once.
    static func makeRoot(page: String, expandFirst: Bool) -> AnyView {
        switch page {
        case "home", "dashboard":
            // Demo identity + demo numbers: a published screenshot must not
            // carry the local account name, provider roster or audit log.
            HomeView.debugSeed = true
            HomeView.debugUserName = "Alex"
            return AnyView(HomeView(navigate: { _ in }, openChat: {}))
        case "chat", "assistant":
            #if DEBUG
            // Isolate screenshot data before initializing any Assistant services.
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            return AnyView(AssistantView(preview: AssistantPreviewSnapshot(items: []),
                isolatedWorkspaceStore: AssistantPreviewFixtures.makeWorkspaceStore(in: root)))
            #else
            unavailableFixture(page)
            #endif
        case "chat-conversation", "assistant-conversation", "assistant-thinking", "assistant-stopped",
             "chat-activity", "chat-activity-results", "chat-retrieval":
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            let snapshot: AssistantPreviewSnapshot
            AssistantView.debugExpandActivity = ["chat-activity", "chat-activity-results", "chat-retrieval"].contains(page)
            AssistantView.debugExpandActivityResults = page == "chat-activity-results"
            switch page {
            case "assistant-thinking": snapshot = .thinking
            case "assistant-stopped": snapshot = .stopped
            case "chat-retrieval": snapshot = .retrieval
            default: snapshot = .conversation
            }
            return AnyView(AssistantView(preview: snapshot,
                isolatedWorkspaceStore: AssistantPreviewFixtures.makeWorkspaceStore(in: root)))
            #else
            unavailableFixture(page)
            #endif
        case "skillsmcp":
            return AnyView(CapabilitiesView())
        case "assistant-work-empty", "assistant-workspace", "assistant-directory", "assistant-inspector",
             "assistant-task-result", "assistant-task-transcript", "assistant-capabilities":
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            let workspace = AssistantPreviewFixtures.makeWorkspaceStore(in: root)
            AssistantView.debugForceWorkspace = page != "assistant-capabilities"
            AssistantView.debugForceCapabilities = page == "assistant-capabilities"
            AssistantView.debugSeedWorkspaceTasks = ["assistant-inspector", "assistant-task-result",
                "assistant-task-transcript"].contains(page)
            AssistantView.debugSelectCompletedTask = ["assistant-task-result",
                "assistant-task-transcript"].contains(page)
            // 转录卡要看清就得让胶囊收起：展开的胶囊会把消息区顶到折叠线以下。
            AssistantView.debugCollapsePlan = page == "assistant-task-transcript"
            // `expanded` 参数才展开执行过程：默认渲染的是用户实际看到的折叠态。
            AssistantView.debugExpandWorkProcess = expandFirst
            AssistantView.debugExpandWorkTools = expandFirst
            AssistantView.debugOpenDirectoryManager = page == "assistant-directory"
            AssistantView.debugInspectorTabOverride = page == "assistant-inspector" ? "terminal" : nil
            if ["assistant-workspace", "assistant-directory", "assistant-inspector",
                "assistant-task-result", "assistant-task-transcript"].contains(page) {
                do {
                    let directory = try AssistantPreviewFixtures.prepareProjectDirectory(named: "Offline-Work", in: root)
                    _ = try workspace.openProject(at: directory, named: "Offline Work")
                } catch {
                    FileHandle.standardError.write(Data("probe-render: Work fixture failed — \(error)\n".utf8))
                    exit(1)
                }
            }
            if page == "assistant-capabilities" {
                CapabilitiesView.debugForceMCPTab = true
                CapabilitiesView.debugSeedServers = true
            }
            return AnyView(AssistantView(preview: AssistantPreviewSnapshot(items: []),
                isolatedWorkspaceStore: workspace))
            #else
            unavailableFixture(page)
            #endif
        case "analyze", "analyze-deleting":
            #if DEBUG
            let scenario = expandFirst || page == "analyze-deleting"
                ? "deleting" : "results"
            // The legacy progress seed alone still runs the real scan.
            // This fixture seeds the actual explorer and skips scan/SizeCache.
            return AnyView(AnalyzeView.debugFixture(scenario: scenario))
            #else
            unavailableFixture(page)
            #endif
        case "tasks":
            // 任务记录页：隔离存储里种子两条会话 + 若干账本记录（含成功/失败/
            // 未完成），只读渲染，不碰真实 ~/.moppet。
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            TaskRecordsView.debugSeed(in: root)
            return AnyView(TaskRecordsView())
            #else
            unavailableFixture(page)
            #endif
        case "clean":
            // Synthetic review stage: never consumes the dashboard's pending
            // scan request, reads no user selection, touches no disk.
            #if DEBUG
            if expandFirst { CleanView.debugExpandFirstSection = true }
            return AnyView(CleanView.debugFixture())
            #else
            unavailableFixture(page)
            #endif
        case "optimize":
            return AnyView(OptimizeView())
        case "status":
            StatusView.debugSeed = true
            // `expanded` pre-selects the CPU quadrant so the render also
            // covers the click-through detail card.
            if expandFirst { StatusView.debugSelectedQuadrant = .cpu }
            return AnyView(StatusView())
        case "network":
            // Synthetic measurements only: the probe must never touch the
            // network or the user's sample store just to draw a screenshot.
            return AnyView(NetworkView(fixture: NetworkView.debugReport()))
        case "spacehogs":
            SystemHogsView.debugSeed = true
            return AnyView(SystemHogsView())
        case "startup":
            LaunchItemsView.debugSeed = true
            return AnyView(LaunchItemsView())
        case "settings":
            return AnyView(SettingsView())
        default:
            FileHandle.standardError.write(
                Data("probe-render: unknown page '\(page)' — use \(supportedPages)\n".utf8))
            exit(2)
        }
    }

    private static func unavailableFixture(_ page: String) -> Never {
        FileHandle.standardError.write(
            Data("probe-render: page '\(page)' requires a DEBUG build for its isolated fixture\n".utf8))
        exit(2)
    }

    /// Offscreen window + bitmap + PNG write, shared by both probes.
    static func render(_ root: AnyView, outputPath: String, appearance: String,
                       width: CGFloat, height: CGFloat) {
        ProbeRendering.enabled = true   // NSSwitch paints no ON fill offscreen
        let size = NSSize(width: width, height: max(600, height))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled], backing: .buffered, defer: false)
        // Dynamic tokens resolve inconsistently without an explicit
        // appearance, so pin it — otherwise the render lies about the theme.
        window.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
        // The page fill is near-transparent (the real window sits on dark
        // vibrancy), so an offscreen host would composite over the default
        // WHITE window and every light-mode text token would vanish. Paint the
        // page colour behind the content to reproduce the app's backdrop.
        window.backgroundColor = appearance == "light"
            ? NSColor.white : NSColor(hex: "#121212")
        window.isOpaque = true
        let host = NSHostingView(rootView: root)
        host.appearance = window.appearance
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        host.layer?.backgroundColor = window.backgroundColor.cgColor
        window.contentView = host
        window.setContentSize(size)

        // SwiftUI builds its tree on the next runloop passes; the phase
        // animation needs one more beat to settle, and the status page's first
        // ps sample has to land or the process list renders empty.
        RunLoop.main.run(until: Date().addingTimeInterval(2.4))
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            FileHandle.standardError.write(Data("probe-render: no bitmap rep\n".utf8))
            exit(1)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("probe-render: PNG encode failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: outputPath))
        } catch {
            FileHandle.standardError.write(
                Data("probe-render: write failed — \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        print("probe-render: \(rep.pixelsWide)x\(rep.pixelsHigh) → \(outputPath)")
        exit(0)
    }
}

/// `--probe-window <page> <png> [light|dark] [h=N] [w=N]`: renders the complete
/// window — sidebar navigation beside the page — into a PNG offscreen.
/// Chat pages render their standalone assistant window without a sidebar;
/// use `h=640` to match its default content height.
///
/// `NavigationSplitView` never lays out its sidebar column offscreen (see
/// SidebarRenderProbe for that investigation), so the window is assembled by
/// hand: the real `SidebarPanel` beside the real page over the app's page
/// background. This is the shape the README gallery uses, where readers need
/// to see where each page lives in the navigation.
@MainActor
enum WindowRenderProbe {

    static func run(page: String, outputPath: String, appearance: String = "light",
                    height: CGFloat = 820, expandFirst: Bool = false, width: CGFloat? = nil) {
        if PageRenderProbe.isAssistantPage(page) {
            PageRenderProbe.run(page: page, outputPath: outputPath, appearance: appearance,
                                expandFirst: expandFirst, height: height, width: width)
            return
        }

        let route: Route
        switch page {
        case "home", "dashboard": route = .dashboard
        case "analyze", "analyze-deleting": route = .analyze
        case "clean": route = .clean
        case "optimize": route = .optimize
        case "status": route = .status
        case "network": route = .network
        case "spacehogs": route = .hogs
        case "startup": route = .startup
        case "settings": route = .settings
        case "skillsmcp": route = .skillsMcp
        default:
            FileHandle.standardError.write(
                Data("probe-window: unknown page '\(page)' — use \(PageRenderProbe.supportedPages)\n".utf8))
            exit(2)
        }

        let root = PageRenderProbe.makeRoot(page: page, expandFirst: expandFirst)
        let sidebarWidth: CGFloat = 224
        let contentWidth: CGFloat = 960
        let totalWidth = width.flatMap { $0.isFinite && $0 > 0 ? max(600, $0) : nil }
            ?? (sidebarWidth + contentWidth)
        let totalHeight = max(600, height)
        PageRenderProbe.render(
            AnyView(
                HStack(spacing: 0) {
                    SidebarPanel(route: .constant(route))
                        .frame(width: sidebarWidth)
                    Divider()
                    ZStack {
                        Airi.pageBackground
                        root
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: totalWidth, height: totalHeight)
            ),
            outputPath: outputPath, appearance: appearance,
            width: totalWidth, height: totalHeight)
    }
}
