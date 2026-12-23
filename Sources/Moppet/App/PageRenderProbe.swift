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

    static let supportedPages = "home|dashboard|chat|assistant|assistant-sidebar-check|assistant-separation-check|assistant-card-selected|assistant-work-empty|assistant-workspace|assistant-directory|assistant-inspector|assistant-project-skills|assistant-task-result|assistant-task-transcript|assistant-capabilities|assistant-capsule-progress|assistant-capsule-directory|assistant-capsule-ended|assistant-capsule-single|skillsmcp|chat-history|chat-capabilities-panel|assistant-work-history|assistant-history-check|chat-conversation|assistant-conversation|assistant-thinking|assistant-stopped|chat-activity|chat-activity-results|chat-retrieval|assistant-tasks|analyze|analyze-deleting|clean|uninstall|orphans|purge|largefiles|slim|history|optimize|status|network|spacehogs|startup|settings|settings-ai|settings-growth|settings-data|settings-about|settings-model-context|tasks|pet-bubble|pet-ui|home-window"

    /// Chat is a separate 900pt window in MoppetApp, not a sidebar route.
    static func isAssistantPage(_ page: String) -> Bool {
        switch page {
        case "chat-history", "chat-capabilities-panel", "assistant-work-history", "chat", "assistant", "chat-conversation", "assistant-conversation",
             "assistant-thinking", "assistant-stopped", "chat-activity", "chat-activity-results",
             "chat-retrieval", "assistant-card-selected",
             "assistant-tasks",
             "assistant-work-empty", "assistant-workspace", "assistant-directory",
             "assistant-inspector", "assistant-project-skills", "assistant-task-result", "assistant-task-transcript",
             "assistant-capabilities", "assistant-capsule-progress", "assistant-capsule-directory",
             "assistant-capsule-ended", "assistant-capsule-single": true
        default: false
        }
    }

    static func run(page: String, outputPath: String, appearance: String = "dark",
                    expandFirst: Bool = false, height: CGFloat = 860, width: CGFloat? = nil) {
        #if DEBUG
        if page == "assistant-history-check" {
            Task { await AssistantHistoryProbe.run(outputPath: outputPath) }
            return
        }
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
        #if DEBUG
        if page == "chat-history" || page == "assistant-work-history" {
            Task {
                await AssistantHistoryProbe.renderPage(root, outputPath: outputPath,
                    appearance: appearance, width: renderWidth, height: max(600, height))
            }
            return
        }
        #endif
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
            case "assistant-thinking":
                snapshot = AssistantPreviewSnapshot(items: [
                    .message(role: "user", content: "总结最近一次检查的发现。"),
                    .reasoning(summary: "这段思考不应出现在 Chat 正文。"),
                    .message(role: "assistant", content: """
                    我先读取检查记录，这段过程文字不应显示。
                    ```a2ui
                    card "检查范围"
                      text "是否需要把历史检查记录一起纳入？"
                      row
                        button primary "包含历史记录" -> include_history
                        button ghost "仅本次检查" -> current_only
                    ```
                    卡片后的过程说明也不应显示。
                    """),
                    .functionCall(callID: "chat-hidden-process", name: "read_file",
                                  arguments: "{\"path\":\"fixture.log\"}"),
                    .functionCallOutput(callID: "chat-hidden-process", output: "检查记录已读取。"),
                ], isWorking: true, streamingText: "这段生成中的过渡文字也不应显示。")
            case "assistant-stopped": snapshot = .stopped
            case "chat-retrieval": snapshot = .retrieval
            default: snapshot = .conversation
            }
            return AnyView(AssistantView(preview: snapshot,
                isolatedWorkspaceStore: AssistantPreviewFixtures.makeWorkspaceStore(in: root)))
            #else
            unavailableFixture(page)
            #endif
        case "chat-history":
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            let items: [BrainResponseItem] = (1...18).flatMap { index in
                [.message(role: "user", content: "历史任务 \(index)：检查项目配置与验证结果"),
                 .message(role: "assistant", content: "已完成第 \(index) 次检查。\n\n" +
                    String(repeating: "项目配置已核对，相关结果已保留，可通过左侧时间轴快速回看。", count: index % 3 + 1))]
            }
            return AnyView(AssistantView(preview: AssistantPreviewSnapshot(items: items),
                isolatedWorkspaceStore: AssistantPreviewFixtures.makeWorkspaceStore(in: root)))
            #else
            unavailableFixture(page)
            #endif
        case "chat-capabilities-panel":
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            do {
                // Configuration-only server: no connection is attempted.
                let http = ["clickhouse": MCPCapabilityCenter.HTTPEndpoint(
                    url: "https://example.invalid/mcp")]
                try JSONEncoder().encode(http)
                    .write(to: root.appendingPathComponent("mcp-http.json"))
                MCPCapabilityCenter.shared.reload()
            } catch {
                FileHandle.standardError.write(
                    Data("probe-render: Chat capability fixture failed — \(error)\n".utf8))
                exit(1)
            }
            let workspace = AssistantPreviewFixtures.makeWorkspaceStore(in: root)
            return AnyView(AssistantView(preview: AssistantPreviewSnapshot(items: []),
                isolatedWorkspaceStore: workspace).debugChatCapabilityPolicyFixture())
            #else
            unavailableFixture(page)
            #endif
        case "assistant-work-history":
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            let workspace = AssistantPreviewFixtures.makeWorkspaceStore(in: root)
            do {
                let directory = try AssistantPreviewFixtures.prepareProjectDirectory(named: "History-Work", in: root)
                _ = try workspace.openProject(at: directory, named: "History Work")
                AssistantView.seedWorkspaceDemoTasks(in: workspace)
                if let conversation = workspace.activeConversation, let project = workspace.activeProject {
                    let template = workspace.tasks.first!
                    let tasks = (1...12).map { index in
                        var task = AssistantWorkspaceStore.WorkTask(id: "history-task-\(index)",
                            title: "历史任务 \(index)：检查项目配置", prompt: "检查项目配置", status: .success,
                            steps: [], response: "第 \(index) 次检查完成。\n\n验证结果已保留，配置与预期一致。",
                            config: template.config, snapshotRoots: template.snapshotRoots, capabilitySnapshot: nil)
                        task.stepIndex = 0
                        return task
                    }
                    workspace.tasks = tasks
                    workspace.mutateConversation(conversation.id, in: project.id) {
                        $0.messages = tasks.flatMap { task in
                            [.init(role: "user", text: task.title), .init(role: "assistant", taskID: task.id)]
                        }
                        $0.selectedTaskID = tasks.last?.id ?? ""
                        $0.inspectorOpen = false
                    }
                }
                AssistantView.debugForceWorkspace = true
            } catch {
                FileHandle.standardError.write(Data("history fixture failed: \(error)\n".utf8)); exit(1)
            }
            return AnyView(AssistantView(preview: AssistantPreviewSnapshot(items: []), isolatedWorkspaceStore: workspace))
            #else
            unavailableFixture(page)
            #endif
        case "assistant-card-selected":
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            let card = """
            ```a2ui
            card "MTU 已排除，往下怎么走"
              text "问题锁定在握手重传，且只对特定目标发生。"
              row
                button primary "对比代理 / 直连两条路" -> compare_routes
                button ghost "先修 89ms 的 DNS" -> fix_dns
            ```
            """
            let items = A2UICardState.restoringLegacySelections(in: [
                .message(role: "assistant", content: card),
                .message(role: "user", content: "你在卡片里点击了：先修 89ms 的 DNS（动作 fix_dns）"),
            ])
            return AnyView(AssistantView(preview: AssistantPreviewSnapshot(items: items),
                isolatedWorkspaceStore: AssistantPreviewFixtures.makeWorkspaceStore(in: root)))
            #else
            unavailableFixture(page)
            #endif
        case "assistant-capsule-progress", "assistant-capsule-directory",
             "assistant-capsule-ended", "assistant-capsule-single":
            #if DEBUG
            return AnyView(WorkCapsuleRenderFixture(page: page))
            #else
            unavailableFixture(page)
            #endif
        case "skillsmcp":
            return AnyView(CapabilitiesView())
        case "assistant-project-skills", "assistant-project-skills-disabled":
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            let workspace = AssistantPreviewFixtures.makeWorkspaceStore(in: root)
            do {
                // Configuration-only servers exercise both rows without starting connections.
                let stdio = ["workspace-files": BrainMCPClient.ServerConfig(
                    command: "/usr/bin/false", args: [])]
                let http = ["project-context": MCPCapabilityCenter.HTTPEndpoint(
                    url: "https://example.invalid/mcp")]
                try JSONEncoder().encode(stdio).write(to: root.appendingPathComponent("mcp.json"))
                try JSONEncoder().encode(http).write(to: root.appendingPathComponent("mcp-http.json"))
                SkillsStore.shared.reload()
                MCPCapabilityCenter.shared.reload()
                let directory = try AssistantPreviewFixtures.prepareProjectDirectory(named: "Offline-Work", in: root)
                _ = try workspace.openProject(at: directory, named: "Offline Work")
            } catch {
                FileHandle.standardError.write(Data("probe-render: policy fixture failed — \(error)\n".utf8))
                exit(1)
            }
            guard let baseProject = workspace.activeProject else {
                FileHandle.standardError.write(Data("probe-render: policy fixture has no project\n".utf8))
                exit(1)
            }
            var project = baseProject
            if page == "assistant-project-skills-disabled" {
                project.skillPolicy = .init(mode: .blocklist,
                    ids: ["clear-writing", AssistantWorkspaceStore.SkillPolicy.mcpID("workspace-files")])
            }
            let assistant = AssistantView(preview: AssistantPreviewSnapshot(items: []),
                isolatedWorkspaceStore: workspace)
            return AnyView(
                assistant.debugProjectSkillPolicyFixture(project: project)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(PrototypeShell.canvas))
            #else
            unavailableFixture(page)
            #endif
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
        case "tasks", "assistant-tasks":
            // 任务记录页：隔离存储里种子两条会话 + 若干账本记录（含成功/失败/
            // 未完成），只读渲染，不碰真实 ~/.moppet。
            #if DEBUG
            let root = AssistantPreviewFixtures.prepareIsolatedStores()
            TaskRecordsView.debugSeed(in: root)
            return AnyView(TaskRecordsView())
            #else
            unavailableFixture(page)
            #endif
        case "palette":
            // 命令面板：分组、选中态、快捷键提示在一张图里。
            return AnyView(CommandPalettePreview())
        #if DEBUG
        case "pet-ui":
            return AnyView(VStack(spacing: 32) {
                PetBubbleCard(message: "嗨！我是 Zome，今天有什么想一起做的？",
                              width: 300, maxHeight: 140)
                QuickChatInputView()
            }.frame(maxWidth: .infinity, maxHeight: .infinity))
        case "home-window":
            // The normal startup path installs this before presenting the sidebar.
            ScrollbarTuner.install()
            let home = makeRoot(page: "home", expandFirst: false)
            return AnyView(HStack(spacing: 0) {
                SidebarPanel(route: .constant(.dashboard))
                    .frame(width: 218)
                    .background(.ultraThinMaterial)
                home
            })
        #endif
        case "pet-bubble":
            // Desktop speech bubble over a split wallpaper (light | dark):
            // contrast, corner softness and the error badge in one shot.
            return AnyView(PetBubblePreview())
        case "clean":
            // Synthetic review stage: never consumes the dashboard's pending
            // scan request, reads no user selection, touches no disk.
            #if DEBUG
            if expandFirst { CleanView.debugExpandFirstSection = true }
            return AnyView(CleanView.debugFixture())
            #else
            unavailableFixture(page)
            #endif
        #if DEBUG
        case "uninstall": return AnyView(UninstallView())
        case "orphans": return AnyView(OrphansView())
        case "purge": return AnyView(PurgeView())
        case "largefiles": return AnyView(LargeFilesView())
        case "slim": return AnyView(SlimView())
        case "history": return AnyView(HistoryView())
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
            #if DEBUG
            SystemHogsView.debugSeed = true
            #endif
            return AnyView(SystemHogsView())
        case "startup":
            #if DEBUG
            LaunchItemsView.debugSeed = true
            #endif
            return AnyView(LaunchItemsView())
        case "settings-model-context":
            #if DEBUG
            return AnyView(SettingsView.debugModelContextFixture())
            #else
            unavailableFixture(page)
            #endif
        case "settings", "settings-ai", "settings-growth", "settings-data", "settings-about":
            #if DEBUG
            _ = AssistantPreviewFixtures.prepareIsolatedStores()
            return AnyView(SettingsView.previewSection(String(page.dropFirst("settings-".count))))
            #else
            unavailableFixture(page)
            #endif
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
        // `MOPPET_PROBE_DESK=1` 把页面叠在一张合成的「桌面」上再渲染。真实窗口
        // 是透明窗口 + vibrancy，卡片填充只有 0.78–0.92 的白（浅色）/ 0.76–0.82
        // 的深灰（深色），纯白或纯黑底上这些半透明表面会糊成一片，截图看起来
        // 比实际更平。叠一张明暗渐变的桌面后，卡片层次、描边和投影才和用户看到
        // 的一致。
        var root = root
        if ProcessInfo.processInfo.environment["MOPPET_PROBE_DESK"] == "1" {
            root = AnyView(ZStack { ProbeDeskBackdrop(dark: appearance != "light"); root })
        }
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
        case "uninstall": route = .uninstall
        case "orphans": route = .orphans
        case "purge": route = .purge
        case "largefiles": route = .largeFiles
        case "slim": route = .slim
        case "history": route = .history
        case "tasks": route = .tasks
        case "optimize": route = .optimize
        case "status": route = .status
        case "network": route = .network
        case "spacehogs": route = .hogs
        case "startup": route = .startup
        case "settings", "settings-ai", "settings-growth", "settings-data", "settings-about", "settings-model-context": route = .settings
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
                        PrototypeShell.canvas.opacity(0.42)
                        AiriGlowBackdrop()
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

/// `--probe-render pet-bubble`: the pet's speech card over a split wallpaper
/// (light | dark). The real bubble floats over an arbitrary desktop, so the
/// render deliberately crosses both extremes to keep its fill/border/text
/// contrast honest — a uniform white probe background hid the old muddy
/// translucent card.
private struct PetBubblePreview: View {
    private let error = "✗ Required context exceeds the input budget (13441 > 5735); "
        + "shorten the submission or use a larger context window."
    private let short = String(format: L("Hi, I’m %@. Right-click to play!"), "Zome")
    private let answer = """
        **最快的办法**是直接用 `swift run Moppet` 启动：

        - 打开 Package.swift 确认 macOS 版本
        - 检查签名与辅助功能权限
        - 需要完整窗口时双击气泡
        """

    var body: some View {
        VStack(spacing: 22) {
            PetBubbleCard(message: error, width: PetView.bubbleWidth(for: error, maxWidth: 248), maxHeight: 220)
            PetBubbleCard(message: short, width: PetView.bubbleWidth(for: short, maxWidth: 332), maxHeight: 140)
            PetBubbleCard(message: answer, width: PetView.bubbleWidth(for: answer, maxWidth: 332), maxHeight: 240)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            HStack(spacing: 0) {
                Color(nsColor: NSColor(hex: "#E9EAEC"))
                Color(nsColor: NSColor(hex: "#0C2A37"))
            }
        )
    }
}

/// `MOPPET_PROBE_DESK=1` 用的合成桌面：一片柔和的斜向渐变 + 两团柔光，
/// 明度跨度足够让半透明卡片读得出层次，又不至于花到干扰对排版的判断。
private struct ProbeDeskBackdrop: View {
    let dark: Bool

    var body: some View {
        ZStack {
            LinearGradient(
                colors: dark
                    ? [Color(nsColor: NSColor(hex: "#101A22")),
                       Color(nsColor: NSColor(hex: "#1B2A33"))]
                    : [Color(nsColor: NSColor(hex: "#E8EDF2")),
                       Color(nsColor: NSColor(hex: "#F7F4EF"))],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(
                colors: [Color(nsColor: NSColor(hex: dark ? "#20566B" : "#CFE3F5")).opacity(0.55),
                         .clear],
                center: .topTrailing, startRadius: 8, endRadius: 520)
            RadialGradient(
                colors: [Color(nsColor: NSColor(hex: dark ? "#3B2F55" : "#F6DFC8")).opacity(0.45),
                         .clear],
                center: .bottomLeading, startRadius: 4, endRadius: 560)
        }
        .ignoresSafeArea()
    }
}
