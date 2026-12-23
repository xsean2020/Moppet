import SwiftUI
import MarkdownUI
import AppKit
import UniformTypeIdentifiers

/// The offline navigation driver exists only in debug fixtures. A no-op
/// release shape keeps shared view declarations buildable without shipping
/// probe behavior or state.
#if !DEBUG
@MainActor
final class AssistantNavigationProbe {
    var actions: [String: () -> Void] = [:]
    var openCapabilities: (() -> Void)?
    var page = ""
    var selectedSkillID = ""
    var tab = ""
    var surfaceMode = ""
    var disappearances = 0
    var managingHistory = false
    var selectedSessionIDs: Set<String> = []
    var expandedSessionTaskIDs: Set<String> = []
    var pendingDeletionIDs: [String] = []
    var displayedSessionIDs: [String] = []
    var historyCount = 0
    var railVisible = true
    var draft = ""
    var brainID: ObjectIdentifier?
    var activeWorkspaceID = ""
    var setDraft: ((String) -> Void)?
    var setWorkDraft: ((String) -> Void)?
    var workDraft = ""
    var setChatAttachments: (([ChatAttachment]) -> Void)?
    var setWorkAttachments: (([AssistantWorkAttachment]) -> Void)?
    var chatAttachmentNames: [String] = []
    var workAttachmentNames: [String] = []
    var setChatModel: ((String) -> Void)?
    var setWorkModel: ((String) -> Void)?
    var chatModel = ""
    var workModel = ""
    var activeProjectID = ""
    var workConversationID = ""
    var workMessageTexts: [String] = []
    var workTaskProjectIDs: [String] = []
    var canSendChat = false
    var canSendWork = false

    @discardableResult
    func press(_ id: String) -> Bool {
        guard let action = actions[id] else { return false }
        action()
        return true
    }
}
#endif

/// 智能助手页（原型 assistant.html 的 Swift 版）：普通聊天 / Workspace
/// 双模式 + 会话栏 + 能力选择（Skills/MCP）+ 能力管理页入口。
///
/// - 普通聊天：真实引擎（ChatSessionStore + BrainAgent），流式 markdown、
///   沙盒/审批、slash 命令、图片附件全部保留；选中的 Skill 指令注入
///   当回合 developer 消息（真实生效）。
/// - Work：真实项目目录上的独立编码会话；任务使用项目授权、沙盒与运行记录，
///   Chat 与 Work 的草稿、附件和会话模型配置分别保存。
/// - 页面级路由：chat ⇄ capabilities（Skills 与 MCP 管理页）。
/// 主线程隔离说明（P1-18）：View 协议本身就是 @MainActor，这里不重复标
/// 注——显式标注还会把 11 个 debug* 静态开关也变成 MainActor 隔离，
/// 可能打断非主线程的探针调用点。P1-18 真正要改的是 Task / DispatchQueue
/// 混用的调用点，不是这个 struct 的声明。
struct AssistantView: View {
    enum Page: String { case chat, capabilities }

    struct DirectoryRevocation: Identifiable {
        let id = UUID()
        let projectID: String
        let path: String
    }

    /// Work 会话管理目标：侧栏的重命名/删除都指向「项目 + 会话」。
    struct WorkSessionRef: Identifiable {
        let projectID: String
        let sessionID: String
        let title: String
        var id: String { "\(projectID)/\(sessionID)" }
    }

    /// 离屏探针（PageRenderProbe）用：强制初始展示面，验收截图走真实
    /// 组件与种子数据，不伪造会话内容。
    /// 探针收拢规矩（P0-2）：这 11 个 debug* 声明本身不包 #if DEBUG——
    /// 赋值点（PageRenderProbe）与使用点（onAppearOnce、
    /// assistantActivityForcedExpanded 等）全部在用点包 #if DEBUG。
    /// 新增使用点必须沿用此惯例，禁止在 Release 路径读这些开关。
    static var debugForceWorkspace = false
    static var debugForceCapabilities = false
    static var debugSeedWorkspaceTasks = false
    /// 离屏探针用：种子任务里选中已完成的那条，验收结果卡片（分析 + markdown）。
    static var debugSelectCompletedTask = false
    /// 探针专用：种子任务把计划胶囊收起，让转录卡完整可见。
    static var debugCollapsePlan = false
    /// 探针专用（`expanded` 参数）：把执行过程折叠行默认展开，用于验收
    /// 步骤/工具调用列表；不加这个参数时渲染的就是用户看到的默认态。
    static var debugExpandWorkProcess = false
    /// 探针专用（同一个 `expanded` 参数）：Work 转录卡里的工具活动卡也默认
    /// 展开，用于验收「和 Chat 同款」的命令行与输出开关。
    static var debugExpandWorkTools = false
    static var debugOpenDirectoryManager = false
    static var debugInspectorTabOverride: String?
    /// 离屏探针用：强制展开 transcript 里的活动分组，便于截图验证展开态。
    static var debugExpandActivity = false
    /// 离屏探针用：连活动分组里的工具结果也一并展开（二级展开态）。
    static var debugExpandActivityResults = false

    /// Injected, read-only transcript state for isolated render probes/previews.
    var preview: AssistantPreviewSnapshot? = nil
    /// Optional hosted-smoke driver; preview navigation stays inert by default.
    var navigationProbe: AssistantNavigationProbe? = nil

    // 状态收敛规矩（P1-2）：共享 Store 的持有方式按类型分流，不是一刀切。
    // ChatSessionStore 是 @Observable（@Observable 类型用 @State 持有是
    // SwiftUI 的标准写法），改成 @StateObject 编译不过，不要“修复”它。
    // AssistantWorkspaceStore / SkillsStore / MCPCapabilityCenter 是
    // ObservableObject，才用 @StateObject。两者不要混用、不要互换。
    @State var store: ChatSessionStore
    @StateObject var wsStore: AssistantWorkspaceStore
    /// transcript 投影缓存（A1）：items 等值时跳过重投影与派生值重算。
    @State var projectionStore = TranscriptProjectionStore()
    @StateObject var skills = SkillsStore.shared
    @StateObject var mcp = MCPCapabilityCenter.shared
    @State var chatSettings: AISettings
    @State var chatPresentation = AssistantChatPresentation()
    @State var presentationSessionID = ""
    @State var workConfiguration = AssistantWorkConfiguration()
    @State var previewWorkConfigurations: [String: AssistantWorkConfiguration] = [:]
    @State var inspectorSheetPresented = false
    @State var workInspectorInline = false
    @State var workInspectorIsCompact = false
    @State var directoryRevocation: DirectoryRevocation?
    @State var workspaceAvailableWidth: CGFloat = 1_200
    @State var providerProfiles: [AIProviderProfile] = []
    @State var page = Page.chat

    // 普通聊天界面态（对应旧 ChatView，逐项保留）
    @State var draft = ""
    @State var attachments: [ChatAttachment] = []
    @State var notices: [ChatNotice] = []
    /// UI-only command/error feedback stays with its Work project and conversation.
    @State var workNotices: [String: [ChatNotice]] = [:]
    @State var chatTranscriptNavigation = AssistantTranscriptNavigationStore()
    @State var workTranscriptNavigation = AssistantTranscriptNavigationStore()
    /// 由 AssistantStreamingSection 在空↔非空切换时回填。父视图不再读取
    /// 流式 token，避免每个 token 重算整棵 AssistantView。
    @State var hasStreamingText = false
    /// R3 思考耗时起点：isWorking 上升沿记录，回落清零。
    @State var thinkingStartedAt: Date?
    @State var expandedTaskResults: Set<String> = []
    @State var expandedActivity: Set<String> = []
    /// 活动分组里已展开的工具输出（二级展开）。
    @State var expandedActivityResults: Set<String> = []
    @State var expandedWorkProcess: Set<String> = []
    /// 计划胶囊正文的自然高度。胶囊是 chrome：正文再长也只能在卡内滚动，
    /// 不能把窗口顶走（否则折叠按钮和输入框都会被挤出可视区域）。
    @State var planBodyHeight: CGFloat = 0
    /// Per-project disclosure in the Work sidebar: nil → active project opens.
    @State var projectExpansion: [String: Bool] = [:]
    /// Projects whose long session list is fully expanded in the sidebar.
    @State var expandedProjectSessionLists: Set<String> = []
    /// 会话管理：重命名/删除的目标与输入草稿。
    @State var workSessionRename: WorkSessionRef?
    @State var workSessionDelete: WorkSessionRef?
    @State var workSessionRenameDraft = ""
    @State var taskStripExpanded = true
    @State var inboxExpanded = false
    @State var showingAgentSettings = false
    @State var showingWorkSettings = false
    @State var sessionToDelete: ChatSessionStore.SessionInfo?
    @State var managingHistory = false
    @State var sessionSearch = ""
    /// 侧栏里已展开「任务」子列表的会话。
    @State var expandedSessionTasks: Set<String> = []
    /// 跨会话锚点跳转：目标会话 + 锚点（任务结果行 = "task-<taskID>"）。
    @State var pendingAnchor: String?
    @State var pendingAnchorSessionID: String?
    /// 刚被定位到的行（短暂高亮，方便在长会话里认出落点）。
    @State var selectedSessionIDs: Set<String> = []
    @State var batchDeletion: HistoryDeletion?

    /// Snapshot the destructive scope before presenting its confirmation.
    struct HistoryDeletion: Identifiable {
        let id = UUID()
        let sessionIDs: [String]
    }
    @State var confirmingSessionSwitch: SessionSwitchIntent?
    @State var railVisible = true
    /// Persisted collapse state for the rail. Owned here (not inside
    /// `AssistantRailWidthModifier`) so the chevron and the drag handle drive
    /// the same flag — and therefore the same morph.
    @AppStorage(AssistantPaneMetrics.railCollapsedKey) var railCollapsed = false
    // Workspace 弹窗与检查器（原型 openDirectoryManager / creator / inspector tab）
    @State var directoryManagerPresented = false
    @State var directoryManagerOtherProject = false
    @State var workspaceCreatorPresented = false
    @State var directoriesOpenFallback = false
    @State var inspectorTab = "changes"
    @State var workSkillsPresented = false
    @State var chatCapabilitiesPresented = false
    /// 上一条注入的技能来源（渲染在用户气泡下方）。
    @State var lastChatProvenance = ""

    // 会话级 agent 配置（原型 sessionAgentConfig）：模型跟随全局设置，
    // 推理档位为原型能力演示（当前传输层不发送档位）。
    @State var agentDepths: [String: String] = [:]

    @AppStorage(L10n.languageKey) var assistantLanguage = "system"
    @FocusState var inputFocused: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.colorSchemeContrast) var assistantContrast

    /// Keep the reading column and composer on the same horizontal rhythm.
    var assistantColumnWidth: CGFloat { 720 }
    var assistantHairline: Color {
        assistantContrast == .increased
            ? PrototypeShell.separator(increasedContrast: true) : Airi.hairline
    }
    var assistantUsesOpaqueSurfaces: Bool {
        reduceTransparency || assistantContrast == .increased
    }
    var assistantComposerFill: Color {
        PrototypeShell.surface.opacity(assistantUsesOpaqueSurfaces ? 1 : 0.88)
    }
    var assistantControlFill: Color {
        assistantUsesOpaqueSurfaces ? PrototypeShell.canvas : PrototypeShell.ink.opacity(0.04)
    }
    var assistantComposerBorder: Color {
        inputFocused && assistantContrast != .increased ? Color.accentColor : assistantHairline
    }
    var assistantComposerRadius: CGFloat { 16 }

    /// Quiet rule that groups related composer controls without another container.
    var composerToolbarDivider: some View {
        Rectangle()
            .fill(assistantHairline)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 4)
            .accessibilityHidden(true)
    }

    /// The chat window's rail backing and its toolbars.
    ///
    /// Deliberately MATERIAL, not glass. A full-height column has no rounded
    /// edge to lens at, and these toolbars sit on a flat canvas — `glassEffect`
    /// there renders correctly and is completely invisible, so glass is spent
    /// on the floating composer instead.
    @ViewBuilder
    var assistantChrome: some View {
        if assistantUsesOpaqueSurfaces { PrototypeShell.chrome }
        else { Rectangle().fill(.ultraThinMaterial) }
    }
    // MARK: - Composer focus

    /// The ONLY entrance for programmatic composer focus. Welcome/slash
    /// suggestions, workspace session creation and `onAppear` all used to
    /// set `inputFocused` directly; any of them could land while the chat
    /// window was opening in the background, which is what produced the
    /// IMK mach-port / TSM caps-lock diagnostics (and swallowed the first
    /// Chinese keystroke). `TextFocus` waits for real foreground + key state
    /// and drops stale requests.
    func focusChatComposer() {
        TextFocus.whenReady({
            NSApp.isActive
                && !NSApp.isHidden
                && NSApp.keyWindow?.identifier?.rawValue == WindowRouter.chatWindowID
                && NSApp.keyWindow?.isKeyWindow == true
        }) {
            inputFocused = true
        }
    }

    // MARK: - Composer field

    /// One text field for both composer surfaces: roomy padding, a placeholder
    /// that follows the body type ramp (the system prompt ignores the design
    /// tokens), Enter to send and Shift+Enter to wrap.
    @ViewBuilder
    func assistantComposerField(_ placeholder: String,
                                text: Binding<String>,
                                lines: ClosedRange<Int>,
                                accessibility: String,
                                onSend: @escaping () -> Void) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(Airi.bodyFont)
                    .foregroundStyle(PrototypeShell.muted.opacity(0.9))
                    .allowsHitTesting(false)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
            }
            TextField("", text: text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.ink)
                .lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 13)
                .padding(.bottom, 5)
                .frame(minHeight: 44, alignment: .topLeading)
                .focused($inputFocused)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    onSend()
                    return .handled
                }
                .onSubmit(onSend)
                .accessibilityLabel(Text(accessibility))
        }
    }

    /// Footer line under the input. Short, quiet, and only shown when it has
    /// something actionable to say.
    func assistantComposerHint(_ text: String, warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.warning)
            }
            Text(text)
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
    }

    init(preview: AssistantPreviewSnapshot? = nil,
         navigationProbe: AssistantNavigationProbe? = nil,
         isolatedStore: ChatSessionStore? = nil,
         isolatedWorkspaceStore: AssistantWorkspaceStore? = nil) {
        self.preview = preview
        self.navigationProbe = navigationProbe
        _store = State(initialValue: preview == nil
            ? (isolatedStore ?? ChatSessionStore.shared)
            : (isolatedStore ?? ChatSessionStore(isolatedForPreview: true)))
        _wsStore = StateObject(wrappedValue: isolatedWorkspaceStore ?? AssistantWorkspaceStore.shared)
        _skills = StateObject(wrappedValue: SkillsStore.shared)
        _mcp = StateObject(wrappedValue: MCPCapabilityCenter.shared)
        _chatSettings = State(initialValue: preview == nil ? AISettings.load() : AISettings())
        _chatPresentation = State(initialValue: AssistantChatPresentation())
        _presentationSessionID = State(initialValue: "")
    }

    var brain: BrainAgent { store.brain }

    // MARK: - Mode surface (chat vs workspace)

    var isWorkspaceSurface: Bool {
        page == .chat && surfaceMode == "workspace"
    }

    /// Navigation changes presentation only; chat and Workspace retain their state.
    @State var surfaceMode = "chat"

    func slashMatches(for text: String, workspaceMode: Bool = false) -> [SlashCommand] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/") else { return [] }
        let commands = workspaceMode ? workSlashCommands : SlashCommand.all
        if workspaceMode {
            let command = trimmed.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? trimmed
            return commands.filter { $0.name.hasPrefix(command.lowercased()) }
        }
        return commands.filter { $0.name.hasPrefix(trimmed) || trimmed.hasPrefix($0.name) }
    }

    func addWorkNotice(_ icon: String, _ text: String) {
        let key = activeWorkNoticeKey
        var messages = workNotices[key, default: []]
        messages.append(ChatNotice(icon: icon, text: text))
        if messages.count > 8 { messages.removeFirst(messages.count - 8) }
        workNotices[key] = messages
        captureNavigation()
    }

    func clearWorkNotices(for projectID: String, conversationID: String) {
        workNotices.removeValue(forKey: "\(projectID):\(conversationID)")
    }

    var workSlashCommands: [SlashCommand] {
        [
            SlashCommand(name: "/new", summary: PrototypeShell.text(
                "start a new session in this project", "在此项目中新建会话"), icon: "plus.circle"),
            SlashCommand(name: "/cd", summary: PrototypeShell.text(
                "choose a working folder within authorized roots", "选择已授权根目录中的工作目录"), icon: "folder.badge.gear"),
            SlashCommand(name: "/diff", summary: PrototypeShell.text(
                "open this Work task's change inspector", "打开当前 Work 任务的变更检查器"), icon: "arrow.triangle.branch"),
            SlashCommand(name: "/pwd", summary: PrototypeShell.text(
                "show the current Work directory", "显示当前 Work 目录"), icon: "folder"),
            SlashCommand(name: "/skill", summary: PrototypeShell.text(
                "select a Work-compatible skill", "选择适用于 Work 的 Skill"), icon: "wand")
        ]
    }

    var activeWorkNoticeKey: String {
        guard let project = wsStore.activeProject,
              let conversation = wsStore.activeConversation else {
            return "workspace:\(wsStore.activeWorkspaceID):landing"
        }
        return "\(project.id):\(conversation.id)"
    }

    var activeWorkNotices: [ChatNotice] { workNotices[activeWorkNoticeKey, default: []] }

    func directoryRevocationPresented(inManager: Bool) -> Binding<Bool> {
        Binding(
            get: { directoryRevocation != nil && directoryManagerPresented == inManager },
            set: { if !$0 { directoryRevocation = nil } })
    }

    @ViewBuilder
    func directoryRevocationActions(_ revocation: DirectoryRevocation) -> some View {
        Button(PrototypeShell.text("Remove directory", "移除目录"), role: .destructive) {
            wsStore.removeRoot(revocation.path, from: revocation.projectID)
            directoryRevocation = nil
            addWorkNotice("folder", PrototypeShell.text(
                "Directory access removed. Tasks using it have been stopped.",
                "目录权限已移除，使用该目录的任务已停止。"))
        }
        Button(L("Cancel"), role: .cancel) { directoryRevocation = nil }
    }

    var chatSlashMatches: [SlashCommand] { slashMatches(for: draft) }

    var slashMatches: [SlashCommand] {
        isWorkspaceSurface
            ? slashMatches(for: wsStore.activeConversation?.draft ?? "", workspaceMode: true)
            : chatSlashMatches
    }

    private var presentationSurface: some View {
        Group {
            switch page {
            case .chat:
                chatRoot.accessibilityIdentifier("assistant.chat")
            case .capabilities:
                CapabilitiesView(embedded: true, onBack: returnToChat,
                                 navigationProbe: navigationProbe)
                    .accessibilityIdentifier("assistant.capabilities")
            }
        }
        // The chat window used to paint an opaque `windowBackgroundColor` behind
        // everything. That single flat fill is why the glass composer read as a
        // tint: there was nothing behind it to refract. Window vibrancy + a soft
        // wash instead, matching the main window's language.
        // 窗口这一层只放材质，和主窗口的 `shellMaterial` 一模一样。
        // canvas 0.42 + glow 属于「内容列」，在 chatRoot 里铺。
        .background {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                WindowVibrancy()
            }
        }
        // 顶部要有系统标题栏，而不是「内容区之上一条裸窗口」：主窗口的
        // NavigationSplitView 自带工具栏（52pt 标题栏），助手窗口什么都不装
        // 就只剩 32pt 裸条，壁纸原样透出来。用 `.toolbar` 交给 SwiftUI 建一个
        // 工具栏，标题栏就和主窗口同高（52pt），材质也由系统画。
        // 工具栏里放侧栏开关，和主窗口标题栏左侧那个对应。
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    withAnimation(Airi.controlAnimation) { railVisible.toggle() }
                } label: {
                    Image(systemName: "sidebar.leading")
                }
                .help(railVisible ? L("Hide Sidebar") : L("Show Sidebar"))
                .accessibilityLabel(railVisible ? L("Hide Sidebar") : L("Show Sidebar"))
            }
        }
        .tint(.accentColor)
        .background(WindowIdentifierTagger(id: WindowRouter.chatWindowID))
        .frame(minWidth: 980, minHeight: 620)
        .sheet(item: $sessionToDelete) { info in deletionConfirm(info) }
        .sheet(item: $batchDeletion) { deletion in historyDeletionConfirm(deletion) }
        .sheet(item: $confirmingSessionSwitch) { intent in sessionSwitchConfirm(intent) }
        .confirmationDialog(
            PrototypeShell.text("Remove this Work directory?", "移除此 Work 目录？"),
            isPresented: directoryRevocationPresented(inManager: false),
            titleVisibility: .visible,
            presenting: directoryRevocation) { revocation in
                directoryRevocationActions(revocation)
            } message: { revocation in
                Text(revocation.path)
            }
        .sheet(item: userInputBinding) { request in
            UserInputSheet(request: request, sourceLabel: assistantSourceLabel(request.source))
        }
        // 审批不再弹窗：`ApprovalSheet` 内联在聊天流里（AssistantViewChat
        // 的 brainTranscript），用户在图 2 式的卡片上点按钮；做出选择后
        // ApprovalCenter.pending 清空，卡片随 @Observable 自动消失。
    }

    func assistantSourceLabel(_ source: String?) -> String? {
        guard let source else { return L("Chat") }
        if source.hasPrefix("work-") { return L("Work") }
        return store.scheduler.sourceLabel(for: source)
    }

    private var chatObservedSurface: some View {
        lifecycleSurface
            .onChange(of: surfaceMode) { _, _ in
                finishManagingHistory()
                captureNavigation()
            }
            .onChange(of: store.sessions) { _, sessions in
                selectedSessionIDs.formIntersection(Set(sessions.map(\.id)))
                captureNavigation()
            }
            .onChange(of: selectedSessionIDs) { _, _ in captureNavigation() }
            .onChange(of: expandedSessionTasks) { _, _ in captureNavigation() }
            .onChange(of: managingHistory) { _, _ in captureNavigation() }
            .onChange(of: batchDeletion?.id) { _, _ in captureNavigation() }
            .onChange(of: draft) { _, value in
                chatPresentation.draft = value
                persistChatPresentation()
                captureNavigation()
            }
            .onChange(of: attachments.map(\.dataURL)) { _, value in
                chatPresentation.attachmentDataURLs = value
                persistChatPresentation()
                captureNavigation()
            }
            .onChange(of: railVisible) { _, _ in captureNavigation() }
    }

    private var workspaceObservedSurface: some View {
        Group {
            if navigationProbe != nil {
                // These onChange values map/serialize whole conversations and
                // task lists on EVERY body pass (including every streaming
                // token). `captureNavigation` is a no-op without a probe, so
                // only pay for them in probe/preview hosts.
                baseWorkspaceSurface
                    .onChange(of: wsStore.activeConversation?.messages.map(\.text) ?? []) { _, _ in
                        captureNavigation()
                    }
                    .onChange(of: wsStore.tasks.map {
                        "\($0.id)|\($0.status.rawValue)|\($0.response)|\($0.toolRecords.count)|\($0.changedFiles.count)"
                    }) { _, _ in captureNavigation() }
            } else {
                baseWorkspaceSurface
            }
        }
    }

    private var baseWorkspaceSurface: some View {
        chatObservedSurface
            .onChange(of: wsStore.activeWorkspaceID) { _, _ in
                restoreWorkConfiguration(for: wsStore.activeConversation?.id)
                captureNavigation()
            }
            .onChange(of: wsStore.activeConversation?.id) { _, conversationID in
                restoreWorkConfiguration(for: conversationID)
            }
            .onChange(of: wsStore.activeConversation?.draft ?? "") { _, _ in captureNavigation() }
            .onChange(of: wsStore.activeConversation?.attachments.map(\.name) ?? []) { _, _ in
                captureNavigation()
            }
    }

    var body: some View {
        workspaceObservedSurface
    }

    private var lifecycleSurface: some View {
        presentationSurface
        .onAppear(perform: onAppearOnce)
        .onDisappear {
            navigationProbe?.disappearances += 1
            guard preview == nil else { return }
            // 不在这里清 A2UI 钩子：窗口短暂让位（切页/隐藏）也会触发
            // onDisappear，之后回来看历史卡片就「点了没反应」。钩子只在
            // 下一次 onAppear 覆盖安装；捕获的 store 是全局会话存储，安全。
            UserInputCenter.chatSurfaceVisible = false
            // Debounced draft persistence: flush before the view goes away so
            // the last keystrokes survive an immediate quit.
            AssistantChatPresentationStore.flush()
            // §5.10：关窗即终止一切在跑工作（任务 + 排队人消息 + 对话 turn）。
            store.shutdownForClose()
            wsStore.closeWork()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: AISettingsCoordinator.changedNotification)) { _ in
            guard preview == nil else { return }
            if !chatPresentation.hasLocalProviderSelection {
                refreshChatSettingsFromSharedCatalog(applyToAgent: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: AIProviderRegistry.changedNotification)) { _ in
            guard preview == nil else { return }
            providerProfiles = AIProviderRegistry.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .moppetNavigateChat)) { _ in
            guard preview == nil || navigationProbe != nil else { return }
            returnToChat()
        }
        .onReceive(NotificationCenter.default.publisher(for: ChatDeepLink.notification)) { _ in
            guard preview == nil else { return }
            consumeDeepLinkIfNeeded()
        }
        .onChange(of: page) { _, _ in captureNavigation() }
        .onChange(of: chatSelection) { _, _ in captureNavigation() }
        .onChange(of: brain.sessionID) { _, newValue in
            guard preview == nil else { return }
            if !presentationSessionID.isEmpty, presentationSessionID != newValue {
                persistChatPresentation(sessionID: presentationSessionID)
                AssistantChatPresentationStore.flush()
            }
            restoreChatConfiguration(for: newValue, applyToAgent: true)
        }
        .onChange(of: chatSelection) { _, selection in
            chatPresentation.skillID = selection.skillID
            persistChatPresentation()
            captureNavigation()
        }
        .onChange(of: chatDisabledSkillIDs) { _, _ in
            chatPresentation.disabledSkillIDs = chatDisabledSkillIDs.sorted()
            persistChatPresentation()
            captureNavigation()
        }
        .onChange(of: chatDisabledMCPServerIDs) { _, _ in
            chatPresentation.disabledMCPServerIDs = chatDisabledMCPServerIDs.sorted()
            applyChatMCPPolicy()
            persistChatPresentation()
            captureNavigation()
        }
        .onChange(of: skills.pendingSkillID) { _, _ in
            guard preview == nil || navigationProbe != nil else { return }
            returnToChat()
        }
        .onChange(of: store.currentSessionID) { _, _ in
            notices = []
            expandedTaskResults = []
            expandedActivity = []
            expandedActivityResults = []
            if let anchor = pendingAnchor,
               let target = pendingAnchorSessionID,
               target == store.currentSessionID {
                pendingAnchor = nil
                pendingAnchorSessionID = nil
                scrollToAnchor(anchor)
            }
        }
    }

    // MARK: - Root layout: rail + surface

    @ViewBuilder
    private var chatRoot: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if railVisible {
                    rail.modifier(AssistantRailWidthModifier(
                        collapsed: $railCollapsed,
                        windowWidth: geometry.size.width,
                        inspectorVisible: isWorkspaceSurface && inspectorOpenFlag,
                        compactContent: { expand in compactRail(onExpand: expand) }))

                    // 主窗口侧栏与内容之间没有硬分割线；这里同样只留一条
                    // 发丝线，避免窗口被切成「两块板」。
                    Rectangle()
                        .fill(Airi.surfaceBorder)
                        .frame(width: 1)
                        .allowsHitTesting(false)
                }
                Group {
                    if isWorkspaceSurface { workspaceSurface }
                    else { normalChatSurface }
                }
                // 内容列的画布染色 + 柔光，与主窗口 detail 列完全同一套。
                .background { AiriGlowBackdrop() }
                .background(PrototypeShell.canvas.opacity(reduceTransparency ? 1 : 0.42))
            }
        }
    }

    // MARK: - Shared navigation rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                MoppetLogo(size: 19)
                    .foregroundStyle(PrototypeShell.ink)
                Text(PrototypeShell.text("Assistant", "智能助手"))
                    .font(Airi.bodyFont.weight(.semibold))
                    .foregroundStyle(PrototypeShell.ink)
                Spacer(minLength: 0)
                assistantAction("assistant.rail.collapse", action: {
                    // Collapse to the 56pt strip rather than removing the rail:
                    // the surface stays in the hierarchy, so the width
                    // interpolates and the content crossfades instead of the
                    // whole column cutting out.
                    railCollapsed = true
                }) {
                    PrototypeIcon(name: .chevrondown, size: 14)
                        .rotationEffect(.degrees(90))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(PrototypeShell.muted)
                .help(PrototypeShell.text("Collapse sidebar", "收起侧栏"))
                .accessibilityLabel(PrototypeShell.text("Collapse sidebar", "收起侧栏"))
            }
            .padding(.horizontal, Airi.sidebarEdgeInset)
            .padding(.top, Airi.sidebarBrandTopInset)
            .padding(.bottom, 12)
            .background(WindowDragArea())

            surfaceTabs
                .padding(.horizontal, 10)
                .padding(.bottom, 12)

            if isWorkspaceSurface {
                newWorkspaceButton
                workspaceNav
            } else {
                Button { confirmSessionSwitch(.new) } label: {
                    railNewLabel(PrototypeShell.text("New chat", "新对话"))
                }
                .buttonStyle(.plain)
                // ⌘K 现在是命令面板（App 级），「新建对话」按 Mac 约定走 ⌘N。
                .keyboardShortcut("n", modifiers: .command)
                .help(PrototypeShell.text("Start a new chat (⌘N)", "新建普通聊天（⌘N）"))
                .accessibilityIdentifier("assistant.chat.new")
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                chatHistory
            }
        }
        // The glass lives in AssistantRailWidthModifier, not here: the rail and
        // its compact form are one surface that never leaves the hierarchy, so
        // the collapse can morph instead of cutting.
        .accessibilityIdentifier("assistant.rail")
    }

    private func compactRail(onExpand: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            assistantAction("assistant.rail.expand", action: onExpand) {
                PrototypeIcon(name: .menu, size: 17)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .help(PrototypeShell.text("Expand sidebar", "展开侧栏"))
            .accessibilityLabel(PrototypeShell.text("Expand sidebar", "展开侧栏"))

            compactSurfaceTab("chat", title: PrototypeShell.text("Chat", "聊天"), icon: .chat)
            compactSurfaceTab("workspace", title: PrototypeShell.text("Workspace", "工作区"), icon: .folder)

            assistantAction("assistant.rail.compact.new", action: {
                if isWorkspaceSurface { workspaceCreatorPresented = true }
                else { confirmSessionSwitch(.new) }
            }) {
                PrototypeIcon(name: .plus, size: 17)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .keyboardShortcut(isWorkspaceSurface ? nil : KeyboardShortcut("n", modifiers: .command))
            .help(isWorkspaceSurface
                  ? PrototypeShell.text("New Workspace", "新建工作区")
                  : PrototypeShell.text("New chat (⌘N)", "新对话（⌘N）"))
            .accessibilityLabel(isWorkspaceSurface
                                ? PrototypeShell.text("New Workspace", "新建工作区")
                                : PrototypeShell.text("New chat", "新对话"))
            Spacer(minLength: 0)
        }
        .foregroundStyle(PrototypeShell.muted)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Glass is supplied by AssistantRailWidthModifier (see the full rail).
        .accessibilityIdentifier("assistant.rail.compact")
    }

    private func compactSurfaceTab(_ mode: String, title: String,
                                   icon: PrototypeIconName) -> some View {
        let selected = surfaceMode == mode
        return assistantAction("assistant.compact.tab.\(mode)", action: {
            if mode == "workspace" { enterWorkspace() }
            else { surfaceMode = "chat" }
        }) {
            PrototypeIcon(name: icon, size: 17)
                .frame(width: 36, height: 36)
                .foregroundStyle(selected ? Color.accentColor : PrototypeShell.muted)
                .background(selected ? PrototypeShell.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var newWorkspaceButton: some View {
        Button { workspaceCreatorPresented = true } label: {
            railNewLabel(PrototypeShell.text("New Workspace", "新建工作区"))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("assistant.workspace.new")
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private func railNewLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            PrototypeIcon(name: .plus, size: 14)
            Text(title).lineLimit(1)
        }
        .font(Airi.footnoteFont.weight(.medium))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .foregroundStyle(MoppetGlass.ink)
        .airiGlassPanel(cornerRadius: 10, tint: Airi.primary.opacity(0.06), interactive: true)
    }

    private var surfaceTabs: some View {
        HStack(spacing: 3) {
            surfaceTab("chat", title: PrototypeShell.text("Chat", "聊天"), icon: .chat)
            surfaceTab("workspace", title: PrototypeShell.text("Workspace", "工作区"), icon: .folder)
        }
        .padding(3)
        .background(Airi.neutral500.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PrototypeShell.text("Assistant mode", "助手模式"))
    }

    private func surfaceTab(_ mode: String, title: String, icon: PrototypeIconName) -> some View {
        let selected = surfaceMode == mode
        return assistantAction("assistant.tab.\(mode)", action: {
            if mode == "workspace" { enterWorkspace() }
            else { surfaceMode = "chat" }
        }) {
            HStack(spacing: 5) {
                PrototypeIcon(name: icon, size: 13)
                Text(title)
                    .font(Airi.captionFont.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(selected ? MoppetGlass.ink : PrototypeShell.muted)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Airi.surfaceCardTop)
                        .overlay(AiriLensEdge(radius: 7))
                        .shadow(color: .black.opacity(0.11), radius: 2, y: 1)
                }
            }
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Register the exact mounted button closure for isolated hosted smoke drives.
    func assistantAction<Label: View>(_ id: String, action: @escaping () -> Void,
                                     @ViewBuilder label: () -> Label) -> some View {
        Button(action: action, label: label)
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
            .onAppear { navigationProbe?.actions[id] = action }
            .onDisappear { navigationProbe?.actions.removeValue(forKey: id) }
    }

    var railReopenButton: some View {
        assistantAction("assistant.rail.show", action: {
            withAnimation(Airi.controlAnimation) { railVisible = true }
        }) {
            PrototypeIcon(name: .menu, size: 15)
                .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
        }
        .foregroundStyle(PrototypeShell.muted)
        .help(PrototypeShell.text("Show sidebar · Chat / Workspace", "显示侧栏 · Chat / Workspace"))
        .accessibilityLabel(PrototypeShell.text("Show sidebar · Chat / Workspace", "显示侧栏 · Chat / Workspace"))
    }

    private var chatHistory: some View {
        ChatHistoryPane(
            sessions: store.sessions,
            totalSessions: store.totalSessions,
            currentSessionID: store.currentSessionID,
            isRunning: store.brain.isRunning,
            search: sessionSearch,
            selectedIDs: selectedSessionIDs,
            managing: managingHistory,
            expandedTaskIDs: expandedSessionTasks,
            hairline: assistantHairline,
            probe: navigationProbe,
            onSearchChange: { sessionSearch = $0 },
            onManage: {
                selectedSessionIDs = []
                managingHistory = true
            },
            onSelect: { confirmSessionSwitch(.resume($0)) },
            onToggleSelect: { id in
                if selectedSessionIDs.contains(id) { selectedSessionIDs.remove(id) }
                else { selectedSessionIDs.insert(id) }
            },
            onToggleTasks: { id in
                if expandedSessionTasks.contains(id) { expandedSessionTasks.remove(id) }
                else { expandedSessionTasks.insert(id) }
            },
            onRequestDelete: { sessionToDelete = $0 },
            onJump: { anchor, sessionID in jumpToAnchor(anchor, sessionID: sessionID) },
            onSelectAll: {
                if selectedSessionIDs.isEmpty {
                    selectedSessionIDs = Set(store.sessions.map(\.id))
                } else {
                    selectedSessionIDs = []
                }
            },
            onDone: finishManagingHistory,
            onDeleteSelected: { ids in
                guard !ids.isEmpty else { return }
                batchDeletion = HistoryDeletion(sessionIDs: ids)
            }
        )
        .equatable()
    }

    private func finishManagingHistory() {
        managingHistory = false
        selectedSessionIDs = []
    }

    // MARK: - Normal chat surface

    private var normalChatSurface: some View {
        VStack(spacing: 0) {
            conversationHead(
                title: currentSessionTitle,
                subtitle: PrototypeShell.text("Normal chat", "普通聊天") + " · " + modelSummary)
            // The composer floats over the transcript instead of sitting below
            // it. Glass needs content behind it to refract, and message text
            // scrolling under the card is the only detailed content in this
            // window — without it the material renders as a plain tint.
            transcript
                .safeAreaInset(edge: .bottom, spacing: 0) { chatComposer }
        }
    }

    func enterWorkspace() {
        surfaceMode = "workspace"
        if wsStore.activeWorkspace == nil, let first = wsStore.workspaces.first {
            wsStore.selectWorkspace(first.id)
        }
    }

    private var currentSessionTitle: String {
        store.sessions.first { $0.id == store.currentSessionID }?.title
            ?? PrototypeShell.text("New chat", "新对话")
    }

    private var modelSummary: String {
        if preview != nil {
            return PrototypeShell.text("Preview", "预览")
        }
        return "\(providerName) · \(brain.settings.model)"
    }

    var agentDepthKey: String {
        agentDepths[store.currentSessionID ?? "-"] ?? "auto"
    }

    var providerName: String { chatSettings.transportName }

    /// Built-in vendors + user-defined provider profiles, shared as a catalog
    /// while selection remains local to this Chat session.
    var providerOptions: [AIProviderOption] {
        AIVendor.allCases.map(AIProviderOption.builtin)
            + providerProfiles.map { AIProviderOption.profile($0.id) }
    }

    /// Current Chat provider model catalog, with the custom ID kept visible.
    var chatModelOptions: [String] {
        var options: [String]
        if let profileID = chatSettings.activeProfileID {
            options = AIModelCatalog.models(forProfile: profileID)
        } else {
            options = AIModelCatalog.models(for: chatSettings.vendor)
        }
        let current = chatSettings.model
        if !current.isEmpty, !options.contains(current) {
            options.insert(current, at: 0)
        }
        return options
    }

    func depthLabel(_ key: String) -> String {
        switch key {
        case "low": "快速"
        case "medium": "标准"
        case "high": "深度"
        default: "Auto"
        }
    }

    // MARK: - Conversation head (shared chrome)

    /// 会话头。形状与主窗口的页头一致（`HomeView.header`）：大标题 + 一行
    /// 次要说明，右侧放动作；不再铺一层 material 底、也不再画下边线——
    /// 主窗口的页头就是直接坐在窗口材质上的。
    private func conversationHead(title: String, subtitle: String) -> some View {
        HStack(alignment: .center, spacing: Airi.space4) {
            if !railVisible { railReopenButton }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Airi.pageTitleFont)
                    .foregroundStyle(Airi.neutral950)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: Airi.space2) {
                    Text(subtitle)
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    statusPill
                        .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                Button {
                    showingAgentSettings.toggle()
                } label: {
                    PrototypeIcon(name: .settings, size: 14)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PrototypeShell.muted)
                .popover(isPresented: $showingAgentSettings, arrowEdge: .bottom) {
                    agentSettings
                }
                .help(PrototypeShell.text("Model & agent settings", "模型与 Agent 设置"))
                .accessibilityLabel(Text(PrototypeShell.text("Model & agent settings", "模型与 Agent 设置")))
                Button {
                    page = .capabilities
                } label: {
                    PrototypeIcon(name: .box, size: 14)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PrototypeShell.muted)
                .help(PrototypeShell.text("Skills & MCP", "Skills 与 MCP"))
                .accessibilityLabel(Text(PrototypeShell.text("Skills & MCP", "Skills 与 MCP")))
                Button { dismiss() } label: {
                    PrototypeIcon(name: .close, size: 14)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PrototypeShell.muted)
                .help(L("Close"))
                .accessibilityLabel(L("Close"))
            }
            .padding(2)
            .background(assistantControlFill,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, Airi.pageInset)
        .padding(.top, Airi.space3)
        .padding(.bottom, Airi.space2)
    }

    private var statusPill: some View {
        let generating = displayIsWorking || store.scheduler.hasActive
        return HStack(spacing: 5) {
            Circle()
                .fill(generating ? Airi.warning : Airi.success)
                .frame(width: 6, height: 6)
            Text(generating ? PrototypeShell.text("Working", "生成中")
                             : PrototypeShell.text("Ready", "就绪"))
                .font(Airi.footnoteFont)
                .foregroundStyle(Airi.neutral500)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .airiSurface(.inset, cornerRadius: 999)
    }

    // MARK: - Lifecycle

    private func onAppearOnce() {
        if preview == nil { wsStore.reopenWork() }
        // P0-2 收拢：探针强制面只在 DEBUG 构建生效。声明本身保留（调用点
        // 全部按本文件 assistantActivityForcedExpanded 的惯例在用点包
        // #if DEBUG），PageRenderProbe 的赋值点也已在 #if DEBUG 内。
        #if DEBUG
        if Self.debugForceCapabilities { page = .capabilities }
        if Self.debugForceWorkspace { surfaceMode = "workspace" }
        if Self.debugSeedWorkspaceTasks {
            Self.seedWorkspaceDemoTasks(in: wsStore)
            // Probe-only: the execution log opens when the render asks for it.
            if Self.debugExpandWorkProcess {
                expandedWorkProcess.insert("task-probe-success")
            }
        }
        if Self.debugOpenDirectoryManager { directoryManagerPresented = true }
        if let tabOverride = Self.debugInspectorTabOverride { inspectorTab = tabOverride }
        #endif
        if let navigationProbe {
            navigationProbe.openCapabilities = { page = .capabilities }
            navigationProbe.setDraft = { draft = $0; captureNavigation() }
            navigationProbe.setWorkDraft = { value in
                guard let conversation = wsStore.activeConversation,
                      let project = wsStore.activeProject else { return }
                wsStore.mutateConversation(conversation.id, in: project.id) { $0.draft = value }
                captureNavigation()
            }
            navigationProbe.setChatAttachments = { attachments = $0; captureNavigation() }
            navigationProbe.setWorkAttachments = { values in
                guard let conversation = wsStore.activeConversation,
                      let project = wsStore.activeProject else { return }
                wsStore.mutateConversation(conversation.id, in: project.id) { $0.attachments = values }
                captureNavigation()
            }
            navigationProbe.setChatModel = { selectChatModel($0) }
            navigationProbe.setWorkModel = { model in
                var configuration = currentWorkConfiguration
                configuration.model = model
                setWorkConfiguration(configuration)
            }
            if preview != nil { consumePendingSkill() }
            captureNavigation()
        }
        guard preview == nil else { return }
        focusChatComposer()
        if preview == nil {
            restoreChatConfiguration(for: brain.sessionID, applyToAgent: true)
            providerProfiles = AIProviderRegistry.load()
            UserInputCenter.chatSurfaceVisible = true
            installA2UIActionHook()
            let pendingAttention = TaskLedger.shared.unacknowledgedCount
            if pendingAttention > 0 {
                PetBus.shared.say(
                    String(format: L("Last time %lld question(s) never finished — see the banner in chat."),
                           pendingAttention),
                    state: .sad)
            }
            WindowRouter.shared.openMainHandler = { openWindow(id: "main") }
            WindowRouter.shared.openChatHandler = { openWindow(id: "chat") }
            consumePendingSkill()
            consumeDeepLinkIfNeeded()
            // 调试入口（仅显式传参时生效）：窗口出现后自动发一条消息，
            // 用于复现「发送后卡死」并配合 `sample <pid>` 抓主线程栈。
            // P0-2：必须包在 #if DEBUG 里——Release 构建中启动参数就能
            // 让应用以用户身份自动发消息，属于后门级风险。
            #if DEBUG
            if let index = CommandLine.arguments.firstIndex(of: "--probe-chat-send"),
               index + 1 < CommandLine.arguments.count {
                let text = CommandLine.arguments[index + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    store.scheduler.submitPerson(text, images: [], instructions: nil)
                }
            }
            #endif
        }
    }

    /// P2：A2UI 卡片的按钮点击 → 一条用户消息 → Brain 继续回答。
    ///
    /// 钩子是静态的（MarkdownUI 的 codeBlock 渲染链没有环境对象通道），所以
    /// 由聊天窗口负责安装/清除，且整份 app 只保留当前窗口的这一个。消息文案
    /// 固定成「你在卡片里点击了：<label>（动作 <name>）」，模型能从动作名和
    /// 标签推断意图；context 里其余键值一并附上，避免信息丢失。
    private func installA2UIActionHook() {
        let scheduler = store.scheduler
        A2UIActionBridge.onAction = { name, context in
            let label = context["label"] ?? name
            let extras = context
                .filter { $0.key != "label" }
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "，")
            let suffix = extras.isEmpty ? "" : "（\(extras)）"
            let text = PrototypeShell.text(
                "I tapped “\(label)” on the card (action \(name))\(suffix).",
                "你在卡片里点击了：\(label)（动作 \(name)）\(suffix)")
            scheduler.submitPerson(text, images: [], instructions: nil)
        }
    }

    /// 返回聊天页并消费管理页传来的 Skill。这个动作不能只依赖 onAppear：
    /// 助手窗口可能已经存在，能力页只是同一棵视图树里的内部页面。
    private func returnToChat() {
        page = .chat
        consumePendingSkill()
        consumeDeepLinkIfNeeded()
        captureNavigation()
    }

    func captureNavigation() {
        guard let navigationProbe else { return }
        navigationProbe.page = page.rawValue
        navigationProbe.selectedSkillID = chatSelection.skillID
        navigationProbe.surfaceMode = surfaceMode
        navigationProbe.managingHistory = managingHistory
        navigationProbe.selectedSessionIDs = selectedSessionIDs
        navigationProbe.expandedSessionTaskIDs = expandedSessionTasks
        navigationProbe.pendingDeletionIDs = batchDeletion?.sessionIDs ?? []
        navigationProbe.displayedSessionIDs = store.sessions.map(\.id)
        navigationProbe.historyCount = store.totalSessions
        navigationProbe.railVisible = railVisible
        navigationProbe.draft = draft
        navigationProbe.brainID = ObjectIdentifier(brain)
        navigationProbe.activeWorkspaceID = wsStore.activeWorkspaceID
        navigationProbe.workDraft = wsStore.activeConversation?.draft ?? ""
        navigationProbe.chatAttachmentNames = attachments.map { "image-\($0.id.uuidString.prefix(6))" }
        navigationProbe.workAttachmentNames = wsStore.activeConversation?.attachments.map(\.name) ?? []
        navigationProbe.chatModel = chatSettings.model
        navigationProbe.workModel = currentWorkConfiguration.model
        navigationProbe.activeProjectID = wsStore.activeProject?.id ?? ""
        navigationProbe.workConversationID = wsStore.activeConversation?.id ?? ""
        navigationProbe.workMessageTexts = wsStore.activeConversation?.messages.map { message in
            message.taskID.flatMap { taskID in
                wsStore.tasks.first(where: { $0.id == taskID })?.response
            } ?? message.text
        } ?? []
        navigationProbe.workTaskProjectIDs = wsStore.tasks.map { $0.config.projectID }
        navigationProbe.canSendChat = canSendChat
        navigationProbe.canSendWork = canSendWork
    }

    private func consumePendingSkill() {
        guard let pending = skills.takePendingSkill() else { return }
        selectPendingSkill(pending)
    }

    /// 原型 use-skill：符合当前会话范围才选中（workspace-only 技能在
    /// 普通聊天不自动选中，等待进入 Workspace）。
    private func selectPendingSkill(_ id: String) {
        guard let skill = skills.skill(id), skill.enabled else { return }
        if skill.isWorkspaceOnly { surfaceMode = "workspace" }
        if isWorkspaceSurface || skill.isWorkspaceOnly {
            workSkillsPresented = wsStore.activeProject != nil
        } else {
            focusChatSkill(skill.id)
        }
    }

    /// 普通聊天的能力选择（原型 session.capabilitySelection）。
    @State var chatSelection = CapabilitySelection()
    /// Chat 会话级开关；空集合表示默认全部启用。
    @State var chatDisabledSkillIDs: Set<String> = []
    @State var chatDisabledMCPServerIDs: Set<String> = []

    // MARK: - Session switching (§5.10 confirm port)

    func confirmSessionSwitch(_ intent: SessionSwitchIntent) {
        if brain.isRunning || !store.scheduler.pendingPerson.isEmpty {
            confirmingSessionSwitch = intent
        } else {
            performSessionSwitch(intent)
        }
    }

    func performSessionSwitch(_ intent: SessionSwitchIntent) {
        switch intent {
        case .new:
            store.newSession()
            chatSelection = CapabilitySelection()
            chatDisabledSkillIDs = []
            chatDisabledMCPServerIDs = []
        case .resume(let info):
            store.resume(info)
        }
    }

    // MARK: - 锚点跳转（任务 ↔ 会话位置）

    /// 任务记录/侧栏任务 → 会话里的具体位置。会话不同就先切过去，切换完成后
    /// 由 `transcript` 的 onChange 消费 `pendingAnchor` 再滚动 + 高亮。
    func jumpToAnchor(_ anchor: String, sessionID: String) {
        surfaceMode = "chat"
        if store.currentSessionID == sessionID {
            pendingAnchor = nil
            pendingAnchorSessionID = nil
            scrollToAnchor(anchor)
            return
        }
        guard let info = sessionInfo(for: sessionID) else { return }
        pendingAnchor = anchor
        pendingAnchorSessionID = sessionID
        confirmSessionSwitch(.resume(info))
    }

    /// 会话可能已滑出侧栏的最近 50 条窗口——直接按 id 读 rollout 兜底，
    /// 否则「点任务却跳不过去」。
    func sessionInfo(for sessionID: String) -> ChatSessionStore.SessionInfo? {
        if let info = store.sessions.first(where: { $0.id == sessionID }) { return info }
        guard let session = BrainRollout.load(sessionID: sessionID) else { return nil }
        return ChatSessionStore.SessionInfo(
            id: sessionID,
            title: BrainRollout.titleForSession(sessionID: sessionID) ?? sessionID,
            date: session.meta.timestamp,
            itemCount: session.items.count)
    }

    func consumeDeepLinkIfNeeded() {
        guard let jump = ChatDeepLink.take() else { return }
        page = .chat
        jumpToAnchor(jump.anchor, sessionID: jump.sessionID)
    }

    /// The transcript host retries after layout and cancels on user input or session changes.
    func scrollToAnchor(_ anchor: String) {
        chatTranscriptNavigation.jump(to: anchor, sessionID: store.currentSessionID ?? "chat-empty")
    }

    private func sessionSwitchConfirm(_ intent: SessionSwitchIntent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PrototypeShell.text("Switch conversation?", "切换会话？"))
                .font(.system(size: 16, weight: .semibold))
            Text(PrototypeShell.text(
                "The current conversation is still working. Switching stops this conversation; parallel tasks keep running and queued follow-ups are dropped.",
                "当前会话仍在工作。切换将停止当前对话；并行任务继续运行，排队追问会被丢弃。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
            HStack {
                Spacer()
                Button(L("Cancel")) { confirmingSessionSwitch = nil }
                    .keyboardShortcut(.cancelAction)
                Button(PrototypeShell.text("Switch", "切换")) {
                    confirmingSessionSwitch = nil
                    performSessionSwitch(intent)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func historyDeletionConfirm(_ deletion: HistoryDeletion) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PrototypeShell.text("Delete \(deletion.sessionIDs.count) chats?", "删除 \(deletion.sessionIDs.count) 条聊天记录？"))
                .font(.system(size: 16, weight: .semibold))
            Text(PrototypeShell.text(
                "The selected chat history will be permanently deleted and its sessions’ tasks cancelled. This cannot be undone.",
                "将永久删除所选聊天记录，并取消这些会话的任务。此操作无法撤销。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
            HStack {
                Spacer()
                assistantAction("assistant.history.confirm.cancel", action: {
                    batchDeletion = nil
                }) { Text(L("Cancel")) }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(PrototypeShell.text("Cancel deletion", "取消删除"))
                assistantAction("assistant.history.confirm.delete", action: {
                    store.deleteAll(deletion.sessionIDs)
                    batchDeletion = nil
                    finishManagingHistory()
                    captureNavigation()
                }) {
                    Text(PrototypeShell.text("Delete \(deletion.sessionIDs.count) chats", "删除 \(deletion.sessionIDs.count) 条"))
                        .foregroundStyle(Airi.danger)
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel(PrototypeShell.text("Permanently delete \(deletion.sessionIDs.count) chats", "永久删除 \(deletion.sessionIDs.count) 条聊天记录"))
            }
        }
        .padding(20)
        .frame(width: 400)
        .accessibilityIdentifier("assistant.history.confirmation")
    }

    private func deletionConfirm(_ info: ChatSessionStore.SessionInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PrototypeShell.text("Delete chat history?", "删除聊天记录？"))
                .font(.system(size: 16, weight: .semibold))
            Text(info.title)
                .font(Airi.bodyFont.weight(.medium))
            Text(PrototypeShell.text(
                "This chat history will be permanently deleted and its session’s tasks cancelled. This cannot be undone.",
                "将永久删除该聊天记录，并取消此会话的任务。此操作无法撤销。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
            HStack {
                Spacer()
                Button(L("Cancel")) { sessionToDelete = nil }
                    .keyboardShortcut(.cancelAction)
                Button(PrototypeShell.text("Delete", "删除"), role: .destructive) {
                    store.delete(info)
                    sessionToDelete = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    // MARK: - User input binding (§ dismissal contract)
    // P0-1：这里原来还有一个 approvalBinding，它的 set 在 newValue != nil
    //（新审批弹出）时也会调 dismissPendingAsDenied()，等价于“审批刚出现
    // 就被否决”。它是死代码（无任何引用），已直接删除，不要按名复活。
    // 审批的唯一回答通道是 ApprovalSheet 里的 request.respond(_:)。

    private var userInputBinding: Binding<UserInputRequest?> {
        Binding(
            get: { UserInputCenter.shared.pending },
            set: { newValue in
                if newValue == nil, let current = UserInputCenter.shared.pending {
                    current.respond(nil)
                }
            }
        )
    }
}

// MARK: - Composer surface (shared by the chat and workspace composers)

/// The composer's floating card. On macOS 26 this is real glass; below that
/// it keeps the near-opaque surface the app shipped (a 0.88 white card, which
/// is what kept 12pt prose readable over a bright wallpaper).
///
/// The focus ring survives both branches — it is a state cue, not a decorative
/// edge. The drop shadow exists only in the pre-26 branch: glass owns its own
/// edge treatment, and a hand-added shadow fights it and does not adapt under
/// Increase Contrast.
struct ComposerSurface: ViewModifier {
    var focused: Bool
    var fill: Color
    var border: Color
    var radius: CGFloat

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .airiSurface(.card, cornerRadius: radius, raised: focused)
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(border.opacity(0.52), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            content
                .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(border, lineWidth: focused ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
                .shadow(color: Color.black.opacity(0.05), radius: 10, y: 3)
        }
    }
}

extension View {
    func assistantComposerSurface(focused: Bool, fill: Color, border: Color,
                                  radius: CGFloat) -> some View {
        modifier(ComposerSurface(focused: focused, fill: fill, border: border, radius: radius))
    }
}

/// Use a vertical list when the translated prompts cannot fit side by side.
struct AssistantSuggestions: View {
    let prompts: [String]
    let choose: (String) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 6) { buttons }
        }
    }

    private var buttons: some View {
        ForEach(prompts, id: \.self) { prompt in
            Button { choose(prompt) } label: {
                HStack(spacing: 10) {
                    Text(prompt).font(Airi.footnoteFont.weight(.medium))
                    PrototypeIcon(name: .arrow, size: 13)
                        .foregroundStyle(MoppetGlass.ink)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(PrototypeShell.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .airiSurface(.card, cornerRadius: 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
