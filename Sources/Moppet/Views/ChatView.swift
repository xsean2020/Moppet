import SwiftUI
import MarkdownUI
import AppKit
import UniformTypeIdentifiers

/// One user-attached image (chip above the composer until sent).
struct ChatAttachment: Identifiable {
    let id = UUID()
    let dataURL: String
    let image: NSImage

    init?(data: Data) {
        guard let mime = BrainTools.imageMIME(data),
              let image = NSImage(data: data) else { return nil }
        self.image = image
        self.dataURL = "data:\(mime);base64," + data.base64EncodedString()
    }

    init?(fileURL: URL) {
        guard let data = try? Data(contentsOf: fileURL), data.count <= 10 * 1_048_576 else { return nil }
        self.init(data: data)
    }
}

/// A slash command (codex TUI commands, expressed as chat-UI actions).
struct SlashCommand {
    let name: String          // "/compact"
    let summary: String
    let icon: String

    // Computed (not stored) so a language switch re-resolves L() — a stored
    // static would keep the first language's summaries for the whole run.
    static var all: [SlashCommand] {
        [
            SlashCommand(name: "/help", summary: L("list commands"), icon: "questionmark.circle"),
            SlashCommand(name: "/status", summary: L("session config + token usage"), icon: "info.circle"),
            SlashCommand(name: "/mcp", summary: L("connected MCP servers & tools"), icon: "server.rack"),
            SlashCommand(name: "/new", summary: L("start a new chat"), icon: "plus.circle"),
            SlashCommand(name: "/compact", summary: L("summarize history to free context"), icon: "square.compress.vertical"),
            SlashCommand(name: "/init", summary: L("have the agent write AGENTS.md for this folder"), icon: "doc.badge.plus"),
            SlashCommand(name: "/diff", summary: L("git diff of the workspace"), icon: "arrow.triangle.branch"),
            SlashCommand(name: "/pwd", summary: L("print working directory"), icon: "folder"),
            SlashCommand(name: "/cd", summary: L("/cd <path> — change working directory"), icon: "folder.badge.gear"),
            SlashCommand(name: "/ps", summary: L("running exec sessions"), icon: "terminal"),
            SlashCommand(name: "/stop", summary: L("/stop [id] — stop exec sessions"), icon: "stop.circle"),
            SlashCommand(name: "/tasks", summary: L("parallel task status"), icon: "list.bullet.rectangle"),
            SlashCommand(name: "/export", summary: L("export chat as Markdown"), icon: "square.and.arrow.up"),
            SlashCommand(name: "/copy", summary: L("copy last reply"), icon: "doc.on.doc"),
        ]
    }
}

/// Ephemeral command output (TUI popups → chat cards; never persisted to
/// the rollout, matching how codex slash results are UI-only).
struct ChatNotice: Identifiable {
    let id = UUID()
    let icon: String
    let text: String
}

/// 切换会话的待确认动作（§5.10：有运行中任务/排队消息时先弹确认 sheet）。
enum SessionSwitchIntent: Identifiable {
    case new
    case resume(ChatSessionStore.SessionInfo)

    var id: String {
        switch self {
        case .new: "new"
        case .resume(let info): info.id
        }
    }
}

/// AI chat window — full session management over agent rollouts:
/// sidebar (new / switch / delete sessions) + the ported Codex agent,
/// streaming markdown, native approval dialogs for destructive tools,
/// slash commands, image attachments and structured model questions.
struct ChatView: View {
    @State private var store = ChatSessionStore.shared
    @State private var aiSettings = AISettings.load()
    @State private var draft = ""
    @State private var sessionToDelete: ChatSessionStore.SessionInfo?
    /// Sidebar batch-delete: checklist toggle in the header puts rows into
    /// selection mode (tap toggles instead of resuming).
    @State private var selectMode = false
    @State private var selectedSessions: Set<String> = []
    @State private var confirmingBatchDelete = false
    /// True while a deletion is in flight — disables the confirm button and
    /// shows a spinner so the user knows the click registered.
    @State private var isDeleting = false
    /// Pending user-attached images (sent with the next message).
    @State private var attachments: [ChatAttachment] = []
    /// Ephemeral slash-command output cards.
    @State private var notices: [ChatNotice] = []
    /// Transcript auto-follow (off while the user reads above the fold).
    @State private var autoFollow = true
    /// Captured from the transcript's ScrollViewReader — session switches
    /// need to reset scroll from OUTSIDE that reader's scope.
    @State private var scrollProxy: ScrollViewProxy?
    /// Expanded tool-output blocks (lineLimit off).
    @State private var expandedOutputs: Set<Int> = []
    /// Task result cards expanded by taskID (multi-task answers can be long).
    @State private var expandedTaskResults: Set<String> = []
    /// 任务条折叠（显示优化）：多任务并行时收起普通行，只留「等你处理」
    /// 的行——需要动手的任务不折叠，其余一眼计数。
    @State private var taskStripExpanded = true
    /// 任务收件箱横幅的展开态（默认收起：一行摘要，不占正文空间）。
    @State private var inboxExpanded = false
    /// Expanded reasoning summaries.
    @State private var expandedReasoning: Set<Int> = []
    /// 「任务」chip 已移除：super-agent 的入口只有一条——
    /// 主 turn 流式中提交自动升级为并行任务，空闲时就是普通对话。
    /// 不再需要用户手动切换车道。
    /// 切会话确认（§5.10）：有运行中任务/排队人消息时先弹 sheet。
    @State private var confirmingSessionSwitch: SessionSwitchIntent?
    /// User-defined provider profiles, snapshotted once per change instead of
    /// re-read per render: `providerOptions` used to call
    /// `AIProviderRegistry.load()` — open + JSON-decode a file — from inside
    /// the composer's body, and the chat body re-evaluates on every streamed
    /// token (dozens of times per second while an answer is being written).
    @State private var providerProfiles: [AIProviderProfile] = []
    @State private var sidebarVisible = true
    @State private var sessionSearch = ""
    @State private var showingAgentSettings = false
    @State private var confirmingStopAll = false
    @AppStorage(L10n.languageKey) private var assistantLanguage = "system"
    @FocusState private var inputFocused: Bool
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    /// The chat IS the pet's Brain — one engine (the ported Codex agent),
    /// no separate "assistant" mode.
    private var brain: BrainAgent { store.brain }

    private var slashMatches: [SlashCommand] {
        let trimmed = draft.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/") else { return [] }
        return SlashCommand.all.filter { $0.name.hasPrefix(trimmed) || trimmed.hasPrefix($0.name) }
    }

    var body: some View {
        HStack(spacing: 0) {
            if sidebarVisible {
                sessionSidebar
                Divider()
            }
            mainColumn
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(.accentColor)
        .background(WindowIdentifierTagger(id: WindowRouter.chatWindowID))
        .frame(minWidth: 760, minHeight: 560)
        .sheet(item: $sessionToDelete) { info in
            deletionConfirm(info)
        }
        .sheet(isPresented: $confirmingBatchDelete) {
            batchDeletionConfirm()
        }
        .sheet(item: $confirmingSessionSwitch) { intent in
            sessionSwitchConfirm()
        }
        .confirmationDialog(assistantText("Stop work in all chats?", "停止所有会话中的工作？"),
                            isPresented: $confirmingStopAll, titleVisibility: .visible) {
            Button(assistantText("Stop all chats and tasks", "停止全部会话与任务"), role: .destructive) {
                stopAssistantWork()
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(assistantText("This cancels the current conversation, all parallel tasks (including other chats), and queued follow-ups.",
                               "将取消当前对话、所有并行任务（包括其它会话的任务）及排队追问。"))
        }
        .sheet(item: approvalBinding) { request in
            ApprovalSheet(request: request,
                          // §5.7 来源徽标：「任务：标题」/「对话」。
                          sourceLabel: request.source == nil
                              ? L("Chat") : store.scheduler.sourceLabel(for: request.source))
        }
        .sheet(item: userInputBinding) { request in
            UserInputSheet(request: request,
                           sourceLabel: request.source == nil
                               ? L("Chat") : store.scheduler.sourceLabel(for: request.source))
        }
        .onAppear {
            // Next runloop: openWindow creates the window asynchronously —
            // focusing synchronously during onAppear can reach IMK while the
            // window isn't key yet (IMKCFRunLoopWakeUpReliable log noise).
            // Focus only once Moppet is active AND this window is key.
            // Focusing from a background context starts an IME session the
            // app doesn't own yet — macOS logs the IMK/TSM diagnostics and
            // the first Chinese keystroke can be dropped (see TextFocus).
            TextFocus.whenReady({
                NSApp.isActive
                    && NSApp.keyWindow?.identifier?.rawValue == WindowRouter.chatWindowID
                    && NSApp.keyWindow?.isKeyWindow == true
            }) {
                inputFocused = true
            }
            aiSettings = AISettings.load()
            providerProfiles = AIProviderRegistry.load()
            UserInputCenter.chatSurfaceVisible = true
            // 任务收件箱启动提醒（一次性）：上次退出/切换遗留的未完成问题
            // 在横幅之外再给宠物说一句，避免用户只盯对话不看横幅。
            let pendingAttention = TaskLedger.shared.unacknowledgedCount
            if pendingAttention > 0 {
                PetBus.shared.say(
                    String(format: L("Last time %lld question(s) never finished — see the banner in chat."),
                           pendingAttention),
                    state: .sad)
            }
            // While the chat window lives, it can also reopen both windows
            // for the router (pet panel / menu bar).
            WindowRouter.shared.openMainHandler = { openWindow(id: "main") }
            WindowRouter.shared.openChatHandler = { openWindow(id: "chat") }
            // Pet announcements (error/approval) are wired in
            // ChatSessionStore.makeAgent so they survive session switches;
            // turnCompleted is never announced (BrainAgent.runLoop already
            // speaks the answer's tail — double-broadcast bug).
        }
        .onDisappear {
            UserInputCenter.chatSurfaceVisible = false
            // §5.10：关窗即终止一切在跑工作（任务 + 排队人消息 + 对话 turn）。
            store.shutdownForClose()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: AIProviderRegistry.changedNotification)) { _ in
            // Settings added/renamed/removed a provider profile — refresh the
            // snapshot the picker reads (see `providerProfiles`).
            providerProfiles = AIProviderRegistry.load()
        }
        .onChange(of: brain.sessionID) { _, _ in
            draft = ""
            attachments = []
        }
        .onChange(of: store.currentSessionID) { _, _ in
            notices = []
            // Per-offset expand/collapse state must not leak into the next
            // session (ids are offsets, not content)…
            expandedOutputs = []
            expandedReasoning = []
            expandedTaskResults = []
            // …and the scroll position belongs to the previous transcript.
            autoFollow = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                scrollProxy?.scrollTo("brain-bottom", anchor: .bottom)
            }
        }
    }

    // MARK: - Session sidebar

    private var sessionSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label(assistantText("Assistant", "智能助手"), systemImage: "bubble.left.and.bubble.right")
                    .font(Airi.captionFont.weight(.semibold))
                Spacer(minLength: 0)
                Button { sidebarVisible = false } label: {
                    Image(systemName: "sidebar.left")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(assistantText("Hide conversations", "收起会话栏"))
                .accessibilityLabel(assistantText("Hide conversations", "收起会话栏"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 16)

            Button { confirmSessionSwitch(.new) } label: {
                Label(L("New chat"), systemImage: "square.and.pencil")
                    .font(Airi.captionFont.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .padding(.horizontal, 12)
            .keyboardShortcut("n", modifiers: [.command])

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(assistantText("Search recent chats", "搜索最近会话"), text: $sessionSearch)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(assistantText("Search recent chats", "搜索最近会话"))
                if !sessionSearch.isEmpty {
                    Button { sessionSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(assistantText("Clear search", "清除搜索"))
                }
            }
            .font(Airi.footnoteFont)
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 12)
            .padding(.top, 10)

            HStack {
                Text(assistantText("Recent conversations", "最近会话"))
                    .font(Airi.footnoteFont.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    selectMode.toggle()
                    selectedSessions = []
                } label: {
                    Image(systemName: selectMode ? "checkmark.circle.fill" : "checklist")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .foregroundStyle(selectMode ? Color.accentColor : Color.secondary)
                .help(L("Select sessions"))
                .accessibilityLabel(L("Select sessions"))
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            if selectMode { batchActionBar }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(filteredSessions) { info in sessionRow(info) }
                    if filteredSessions.isEmpty {
                        Text(sessionSearch.isEmpty ? L("No sessions yet")
                             : assistantText("No matching recent chats", "没有匹配的最近会话"))
                            .font(Airi.footnoteFont)
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: .infinity)
            Divider()
            directorySummary
            Divider()
            Text(footerCountText)
                .font(Airi.caption2Font)
                .foregroundStyle(.secondary)
                .padding(12)
        }
        .frame(width: 224)
        .background(.regularMaterial)
    }

    private var filteredSessions: [ChatSessionStore.SessionInfo] {
        let query = sessionSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? store.sessions : store.sessions.filter {
            $0.title.localizedStandardContains(query)
        }
    }

    private var directorySummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(assistantText("Working directory", "当前工作目录"), systemImage: "folder")
                .font(Airi.footnoteFont.weight(.medium))
            Text(brain.cwd)
                .font(Airi.monoCaption2Font)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(brain.cwd)
            Button(assistantText("Choose directory…", "选择目录…")) { chooseWorkingDirectory() }
                .font(Airi.footnoteFont)
                .disabled(brain.isRunning || store.scheduler.hasActive)
            Text(assistantText("Single directory · Workspace projects are not connected.",
                               "单一工作目录 · 尚未接入 Workspace 项目管理。"))
                .font(Airi.caption2Font)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
    }

    /// True on-disk session count; the sidebar list is only the recent
    /// window — with more sessions than the cap, showing the list count
    /// made deletions look like no-ops ("still 50").
    private var footerCountText: String {
        var text = String(format: L("%lld sessions"), store.totalSessions)
        if store.totalSessions > store.sessions.count {
            text += " · " + String(format: L("recent %lld"), store.sessions.count)
        }
        return text + " · " + L("Chat history")
    }

    /// Selection-mode toolbar: count + select-all + delete entry.
    private var batchActionBar: some View {
        HStack(spacing: 10) {
            Text("\(selectedSessions.count)/\(store.sessions.count)")
                .font(Airi.caption2Font.weight(.medium))
                .foregroundStyle(Airi.neutral500)
                .monospacedDigit()
            Spacer()
            Button(selectedSessions.count == store.sessions.count
                   && !store.sessions.isEmpty ? L("Deselect all") : L("Select all")) {
                if selectedSessions.count == store.sessions.count {
                    selectedSessions = []
                } else {
                    selectedSessions = Set(store.sessions.map(\.id))
                }
            }
            .buttonStyle(.plain)
            .font(Airi.caption2Font.weight(.medium))
            .foregroundStyle(Airi.primary)
            if !selectedSessions.isEmpty {
                Button(L("Delete")) { confirmingBatchDelete = true }
                    .buttonStyle(.plain)
                    .font(Airi.caption2Font.weight(.semibold))
                    .foregroundStyle(Airi.danger)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func sessionRow(_ info: ChatSessionStore.SessionInfo) -> some View {
        let isActive = info.id == store.currentSessionID
        let isSelected = selectedSessions.contains(info.id)
        return HStack(spacing: 6) {
            if selectMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(Airi.footnoteFont)
                    .foregroundStyle(isSelected ? Airi.primary : Airi.neutral400)
            } else {
                Image(systemName: isActive ? "dot.radiowaves.left.and.right" : "message")
                    .font(Airi.caption2Font)
                    .foregroundStyle(isActive ? Airi.primary : Airi.neutral400)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(info.title)
                    .font(Airi.captionFont.weight(isActive || isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(L10n.relativeDate(info.date))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            let attention = TaskLedger.shared.attentionCount(for: info.id)
            if attention > 0, !selectMode {
                Text("\(attention)")
                    .font(Airi.caption2Font.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Airi.danger))
                    .help(L("Unfinished questions in this chat"))
            }
            if !selectMode {
                Button {
                    sessionToDelete = info
                } label: {
                    Image(systemName: "trash")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral400)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Delete session"))
                .accessibilityLabel(Text(L("Delete session")))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isActive ? Color.accentColor.opacity(0.12)
                      : isSelected ? Color.accentColor.opacity(0.06) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if selectMode {
                if isSelected { selectedSessions.remove(info.id) } else { selectedSessions.insert(info.id) }
            } else {
                confirmSessionSwitch(.resume(info))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(info.title))
        .accessibilityValue(Text(L10n.relativeDate(info.date)))
        .accessibilityHint(Text(selectMode
                                ? (isSelected ? L("Deselect") : L("Select"))
                                : L("Open session")))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if selectMode {
                if isSelected { selectedSessions.remove(info.id) } else { selectedSessions.insert(info.id) }
            } else {
                confirmSessionSwitch(.resume(info))
            }
        }
    }

    private func deletionConfirm(_ info: ChatSessionStore.SessionInfo) -> some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            Label(L("Delete chat?"), systemImage: "trash")
                .font(Airi.cardTitleFont)
            Text(String(format: L("\"%@\" and its rollout history will be removed. This cannot be undone."),
                        info.title))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
            HStack {
                Spacer()
                AiriButton(title: L("Cancel"), variant: .secondary) { sessionToDelete = nil }
                AiriButton(title: L("Delete"), variant: .destructive, disabled: isDeleting, busy: isDeleting) {
                    isDeleting = true
                    Task {
                        store.delete(info)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        isDeleting = false
                        sessionToDelete = nil
                    }
                }
            }
        }
        .padding(Airi.space4)
        .frame(width: 380)
    }

    /// 切会话确认（§5.10，复用 deletionConfirm 模式）：有运行中任务/排队
    /// 人消息时，切换/新建先把"切换即取消"讲清楚。
    private func confirmSessionSwitch(_ intent: SessionSwitchIntent) {
        if case .resume(let info) = intent, info.id == store.currentSessionID { return }
        if brain.isRunning || store.scheduler.hasActive || !draft.isEmpty || !attachments.isEmpty {
            confirmingSessionSwitch = intent
        } else {
            performSessionSwitch(intent)
        }
    }

    private func performSessionSwitch(_ intent: SessionSwitchIntent) {
        // Drafts and images must never silently enter another conversation.
        draft = ""
        attachments = []
        sessionSearch = ""
        switch intent {
        case .new: store.newSession()
        case .resume(let info): store.resume(info)
        }
    }

    private func sessionSwitchConfirm() -> some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            Label(L("Switch chat?"), systemImage: "arrow.triangle.swap")
                .font(Airi.cardTitleFont)
            Text(assistantText(
                "Switching stops the current conversation turn and clears its unsent draft and images. Parallel tasks continue in their original chats. Queued follow-ups are dropped and recorded in the task inbox.",
                "切换会停止当前对话回合，并清空未发送的草稿和图片。并行任务继续运行，结果回到原会话；排队追问会丢弃并记录在任务收件箱中。"))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
            HStack {
                Spacer()
                AiriButton(title: L("Cancel"), variant: .secondary) { confirmingSessionSwitch = nil }
                AiriButton(title: L("Switch"), variant: .destructive) {
                    let intent = confirmingSessionSwitch
                    confirmingSessionSwitch = nil
                    if let intent { performSessionSwitch(intent) }
                }
            }
        }
        .padding(Airi.space4)
        .frame(width: 380)
    }

    private func batchDeletionConfirm() -> some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            Label(L("Delete chats?"), systemImage: "trash")
                .font(Airi.cardTitleFont)
            Text(String(format: L("%lld chats and their rollout history will be removed. This cannot be undone."),
                        selectedSessions.count))
                .font(Airi.captionFont)
                .foregroundStyle(Airi.neutral500)
            HStack {
                Spacer()
                AiriButton(title: L("Cancel"), variant: .secondary) { confirmingBatchDelete = false }
                AiriButton(title: L("Delete"), variant: .destructive, disabled: isDeleting, busy: isDeleting) {
                    isDeleting = true
                    Task {
                        store.deleteAll(Array(selectedSessions))
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        selectedSessions = []
                        selectMode = false
                        isDeleting = false
                        confirmingBatchDelete = false
                    }
                }
            }
        }
        .padding(Airi.space4)
        .frame(width: 380)
    }

    // MARK: - Main column

    private var mainColumn: some View {
        VStack(spacing: 0) {
            header
            transcript
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .onReceive(NotificationCenter.default.publisher(
            for: AISettingsCoordinator.changedNotification)) { _ in
            aiSettings = AISettings.load()
            store.brain.refreshModel()
        }
    }

    /// Drag & drop of image files anywhere in the chat column. File drops
    /// arrive as public.file-url providers (NOT public.image), so URLs are
    /// loaded and filtered by extension; in-pasteboard image data takes the
    /// direct path.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(for: UTType.image) { data, _ in
                    guard let data, let attachment = ChatAttachment(data: data) else { return }
                    DispatchQueue.main.async {
                        if attachments.count < 4 { attachments.append(attachment) }
                    }
                }
                accepted = true
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadDataRepresentation(for: UTType.fileURL) { data, _ in
                    guard let data,
                          let url = URL(dataRepresentation: data, relativeTo: nil),
                          ["png", "jpg", "jpeg", "gif", "webp"]
                              .contains(url.pathExtension.lowercased()),
                          let attachment = ChatAttachment(fileURL: url) else { return }
                    DispatchQueue.main.async {
                        if attachments.count < 4 { attachments.append(attachment) }
                    }
                }
                accepted = true
            }
        }
        return accepted
    }

    private var header: some View {
        HStack(spacing: 10) {
            if !sidebarVisible {
                Button { sidebarVisible = true } label: {
                    Image(systemName: "sidebar.left").frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help(assistantText("Show conversations", "显示会话栏"))
                .accessibilityLabel(assistantText("Show conversations", "显示会话栏"))
            }
            Image(systemName: "bubble.left.and.bubble.right")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(currentSessionTitle)
                    .font(Airi.cardTitleFont.weight(.semibold))
                    .lineLimit(1)
                Text(headerSubtitle)
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if brain.isRunning || store.scheduler.hasActive {
                ProgressView().controlSize(.mini)
                    .accessibilityLabel(L("Running"))
            }
            if !store.scheduler.tasks.isEmpty {
                Text(String(format: L("%lld tasks"), store.scheduler.tasks.count))
                    .font(Airi.footnoteFont)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Button { showingAgentSettings.toggle() } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help(assistantText("Model and agent settings", "模型与 Agent 设置"))
            .accessibilityLabel(assistantText("Model and agent settings", "模型与 Agent 设置"))
            .popover(isPresented: $showingAgentSettings, arrowEdge: .bottom) { agentSettings }
            Button { dismiss() } label: {
                Image(systemName: "xmark").frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(L("Close"))
            .accessibilityLabel(L("Close"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.regularMaterial)
    }

    private var currentSessionTitle: String {
        store.sessions.first { $0.id == store.currentSessionID }?.title
            ?? assistantText("Assistant · New chat", "智能助手 · 新对话")
    }

    private var headerSubtitle: String {
        var parts = [assistantText("Agent conversation", "Agent 对话"), sandboxLabel(brain.sandboxMode)]
        if let usage = brain.lastUsage { parts.append("\(usage.totalTokens) tokens") }
        return parts.joined(separator: " · ")
    }

    /// Controls reflect existing agent settings. There is no tool-free chat
    /// mode or Workspace/project backend to select in this surface yet.
    /// Prototype-composer controls row (assistant.html): work mode, model and
    /// reasoning sit inside the composer card. Real pickers only — reasoning
    /// shows the honest provider-default state until the transport supports it.
    private var composerControls: some View {
        HStack(spacing: 8) {
            workModeControl
            modelMenuControl
            reasoningControl
            Spacer(minLength: 0)
        }
    }

    private var modelMenuControl: some View {
        Picker(selection: chatModelBinding) {
            ForEach(chatModelOptions, id: \.self) { model in Text(model).tag(model) }
        } label: {
            HStack(spacing: 4) {
                Text(assistantText("Model", "模型"))
                    .foregroundStyle(.secondary)
                Text(aiSettings.isConfigured ? brain.settings.model
                     : assistantText("Configure", "配置"))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(Airi.footnoteFont)
        }
        .pickerStyle(.menu)
        .fixedSize()
        .disabled(brain.isRunning || store.scheduler.hasActive || !aiSettings.isConfigured)
        .help(assistantText("Provider and model changes sync app-wide and apply to subsequent turns.",
                            "服务商与模型在全应用同步，后续回合使用新设置。"))
        .accessibilityLabel(assistantText("Model", "模型"))
    }

    private var reasoningControl: some View {
        Label(assistantText("Reasoning · provider default", "推理 · 服务商默认"),
              systemImage: "bolt")
            .font(Airi.footnoteFont)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help(assistantText("Reasoning depth is not configurable in the current transport. No simulated setting is sent.",
                                "当前传输层尚未接入推理深度配置，不发送模拟档位。"))
    }

    private var workModeControl: some View {
        Menu {
            sandboxPicker
            Divider()
            Text(assistantText("These are agent sandbox modes; read-only still permits file access.",
                               "此处为 Agent 沙盒模式；只读仍允许读取文件。"))
        } label: {
            Label(assistantText("Agent", "Agent") + " · " + sandboxLabel(brain.sandboxMode),
                  systemImage: "shield.lefthalf.filled")
                .font(Airi.footnoteFont.weight(.medium))
                .padding(.vertical, 4)
        }
        .fixedSize()
        .disabled(brain.isRunning || store.scheduler.hasActive)
        .help(assistantText("Work mode — changes the sandbox for the next turn", "工作模式 — 设置后续回合的沙盒"))
    }

    private var sandboxPicker: some View {
        Picker(assistantText("Sandbox", "沙盒"), selection: Binding(
            get: { brain.sandboxMode },
            set: { store.brain.sandboxMode = $0 }
        )) {
            ForEach(BrainSandboxMode.allCases) { mode in Text(sandboxLabel(mode)).tag(mode) }
        }
        .pickerStyle(.menu)
    }

    private var agentSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(assistantText("Model & agent", "模型与 Agent"), systemImage: "slider.horizontal.3")
                .font(Airi.cardTitleFont.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                Picker(assistantText("Provider", "服务商"), selection: chatProviderBinding) {
                    ForEach(providerOptions) { option in
                        switch option {
                        case .builtin(let vendor): Text(vendor.shortName).tag(option)
                        case .profile: Text(option.label).tag(option)
                        }
                    }
                }
                Picker(assistantText("Model", "模型"), selection: chatModelBinding) {
                    ForEach(chatModelOptions, id: \.self) { model in Text(model).tag(model) }
                }
                HStack {
                    Text(assistantText("Reasoning", "推理"))
                    Spacer()
                    Text(assistantText("Provider default", "服务商默认"))
                        .foregroundStyle(.secondary)
                }
                Text(assistantText("Reasoning depth is not configurable in the current transport. No simulated setting is sent.",
                                   "当前传输层尚未接入推理深度配置，不发送模拟档位。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
                Text(assistantText("Provider and model changes sync app-wide and apply to subsequent turns.",
                                   "服务商与模型在全应用同步，后续回合使用新设置。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
            }
            .disabled(brain.isRunning || store.scheduler.hasActive)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                sandboxPicker
                Picker(assistantText("Approval", "审批"), selection: Binding(
                    get: { brain.approvalPolicy },
                    set: { store.brain.approvalPolicy = $0 }
                )) {
                    ForEach(BrainApprovalPolicy.allCases) { policy in
                        Text(approvalLabel(policy)).tag(policy)
                    }
                }
                .help(assistantText("Always ask · Let the model request approval · Never ask (auto-run)",
                                    "每次询问 · 由模型申请审批 · 从不询问（自动执行）"))
                if brain.sandboxMode == .workspaceWrite {
                    Toggle(assistantText("Command network access", "命令网络访问"), isOn: Binding(
                        get: { brain.networkAccess }, set: { store.brain.networkAccess = $0 }
                    ))
                    .help(assistantText("Controls workspace-write shell commands only; model, MCP and hosted search connections are separate.",
                                        "仅控制可写沙盒中的命令联网；模型、MCP 与托管搜索的连接独立。"))
                }
                if brain.settings.vendor.usesCodexResponsesTransport {
                    Toggle(assistantText("Hosted web search", "托管网页搜索"), isOn: Binding(
                        get: { brain.webSearchEnabled }, set: { store.brain.setWebSearch($0) }
                    ))
                }
                Text(assistantText("Read-only is not a tool-free chat. Existing sandbox and approval rules remain in force.",
                                   "只读不等于无工具聊天；执行仍遵循现有沙盒与审批规则。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(.secondary)
            }
            .disabled(brain.isRunning || store.scheduler.hasActive)
            if brain.isRunning || store.scheduler.hasActive {
                Text(assistantText("Stop or finish active work before changing these settings.", "请先停止或完成正在进行的工作，再修改设置。"))
                    .font(Airi.footnoteFont)
                    .foregroundStyle(.secondary)
            }
            if !aiSettings.isConfigured {
                Text(assistantText("Configure credentials or a local provider in Settings → AI Provider.",
                                   "请在设置 → AI 服务商中配置凭据或本地服务。"))
                    .font(Airi.footnoteFont)
                    .foregroundStyle(.secondary)
            }
        }
        .pickerStyle(.menu)
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(Airi.captionFont)
        .padding(20)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sandboxLabel(_ mode: BrainSandboxMode) -> String {
        switch mode {
        case .readOnly: assistantText("Read-only", "只读")
        case .workspaceWrite: assistantText("Workspace write", "目录内可写")
        case .dangerFullAccess: assistantText("Full access (danger)", "完全访问（危险）")
        }
    }

    private func approvalLabel(_ policy: BrainApprovalPolicy) -> String {
        switch policy {
        case .untrusted: assistantText("Ask always", "每次询问")
        case .onRequest: assistantText("On request", "按需审批")
        case .never: assistantText("Never ask (auto-run)", "从不询问（自动执行）")
        }
    }

    private func assistantText(_ english: String, _ chinese: String) -> String {
        _ = assistantLanguage // Observe the same app-language key without editing shared localization.
        return AssistantCopy.text(english, chinese)
    }

    private func chooseWorkingDirectory() {
        guard !brain.isRunning, !store.scheduler.hasActive else { return }
        let target = brain
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: brain.cwd, isDirectory: true)
        panel.prompt = assistantText("Use directory", "使用此目录")
        panel.message = assistantText(
            "Sets the agent's current directory. In workspace-write mode this is the write scope, alongside any existing extra roots. This does not create a Workspace or grant macOS access.",
            "设置 Agent 当前目录。可写沙盒以此目录和已有额外根目录为写入范围；不会创建 Workspace，也不会授予 macOS 权限。")
        guard panel.runModal() == .OK, let url = panel.url,
              target === brain, !brain.isRunning, !store.scheduler.hasActive else { return }
        // Same existing cwd capability as /cd. Do not modify writableRoots,
        // sandbox mode, approval policy or security-scoped authorizations.
        brain.cwd = url.standardizedFileURL.path
        notice("folder", assistantText("Working directory", "工作目录") + " → " + brain.cwd)
    }

    /// Built-in vendors + user-defined provider profiles (ZCode-style
    /// providerId/modelId — see AIProviders.swift).
    private var providerOptions: [AIProviderOption] {
        AIVendor.allCases.map(AIProviderOption.builtin)
            + providerProfiles.map { AIProviderOption.profile($0.id) }
    }

    private var chatProviderBinding: Binding<AIProviderOption> {
        Binding(
            get: { brain.settings.providerOption },
            set: { AISettingsCoordinator.apply(option: $0) }
        )
    }

    private var chatModelBinding: Binding<String> {
        Binding(
            get: { brain.settings.model },
            set: { AISettingsCoordinator.apply(model: $0) }
        )
    }

    /// The active provider's model catalog (API-refreshed, user-editable in
    /// Settings), plus the current value when it is a custom (free-typed) id.
    private var chatModelOptions: [String] {
        var options: [String]
        if let profileID = brain.settings.activeProfileID {
            options = AIModelCatalog.models(forProfile: profileID)
        } else {
            options = AIModelCatalog.models(for: brain.settings.vendor)
        }
        let current = brain.settings.model
        if !current.isEmpty, !options.contains(current) {
            options.insert(current, at: 0)
        }
        return options
    }

    // MARK: - Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                GeometryReader { geometry in
                    ScrollView {
                        VStack(spacing: 18) {
                            if showsWelcome {
                                emptyHint(assistantText(
                                    "Think through a question, refine your writing, or work in the current directory.",
                                    "一起理清问题、润色文字，或处理当前目录中的工作。"))
                            } else {
                                brainTranscript
                            }
                            // Keep the existing opt-in auto-follow sentinel.
                            Color.clear.frame(height: 1)
                                .id("brain-bottom")
                                .onAppear { autoFollow = true }
                                .onDisappear { autoFollow = false }
                        }
                        .frame(maxWidth: 780)
                        .frame(minHeight: max(0, geometry.size.height - 40),
                               alignment: showsWelcome ? .center : .top)
                        .frame(maxWidth: .infinity)
                        .padding(20)
                    }
                }
                if !autoFollow {
                    Button {
                        autoFollow = true
                        withAnimation(Airi.controlAnimation) {
                            proxy.scrollTo("brain-bottom", anchor: .bottom)
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Airi.primary)
                            .background(Circle().fill(Airi.cardBackground))
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, Airi.space3)
                    .padding(.bottom, Airi.space2)
                    .help(L("Back to bottom"))
                    .accessibilityLabel(Text(L("Back to bottom")))
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .airiAnimation(Airi.controlAnimation, value: autoFollow)
            .onAppear { scrollProxy = proxy }
            .onChange(of: brain.items.count) { _, _ in
                scrollToLatest(proxy)
            }
            .onChange(of: brain.streamingText) { _, newValue in
                guard !newValue.isEmpty else { return }
                if autoFollow {
                    proxy.scrollTo("brain-streaming", anchor: .bottom)
                }
            }
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        guard autoFollow else { return }
        if let last = brain.items.indices.last {
            withAnimation(Airi.controlAnimation) {
                proxy.scrollTo("brain-\(last + 1)", anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private var brainTranscript: some View {
        // 任务收件箱横幅（常驻，不随 notice 清理）：任何「未完成但没确认」
        // 的提问都在这里出现——切换/退出/丢弃都查得到，并可就地重新提交。
        if !TaskLedger.shared.unacknowledged().isEmpty {
            taskInboxBanner
        }
        ForEach(Array(brain.items.enumerated()), id: \.offset) { index, item in
            brainBubble(item, index: index)
                .id("brain-\(index + 1)")
        }
        // 任务条（§5.11）：ForEach 之后、streaming bubble 之前——任务卡不进
        // offset ForEach（.taskResult 是尾部追加，offset 键不错位）。
        // 显示优化：摘要头（计数）+ 折叠——收起时只保留「等你处理」的行，
        // 普通进行中/排队行让位给对话正文。
        if !store.scheduler.tasks.isEmpty {
            taskStripHeader
        }
        let visibleTasks = taskStripExpanded || store.scheduler.tasks.count < 2
            ? store.scheduler.tasks
            : store.scheduler.tasks.filter { store.scheduler.stage(of: $0) == .awaitingUser }
        ForEach(visibleTasks) { task in
            BrainTaskCard(
                task: task,
                stage: store.scheduler.stage(of: task),
                onCancel: { store.scheduler.cancelTask(id: task.id) }
            )
        }
        ForEach(store.scheduler.pendingPerson) { message in
            pendingPersonRow(message)
        }
        if !brain.streamingText.isEmpty {
            streamingBubble(brain.streamingText)
                .id("brain-streaming")
        }
        if let toolLine = brain.lastToolLine, brain.isRunning {
            Text(toolLine)
                .font(Airi.monoCaption2Font)
                .foregroundStyle(Airi.neutral500)
                .id("brain-tool")
        }
        if let error = brain.lastError {
            // "cancelled" (user pressed Stop) is not a failure — render it as
            // a neutral note instead of a red error row.
            let cancelled = error == "cancelled"
            Label(cancelled ? L("Turn cancelled") : error,
                  systemImage: cancelled ? "stop.circle" : "exclamationmark.triangle.fill")
                .font(Airi.footnoteFont)
                .foregroundStyle(cancelled ? Airi.neutral500 : Airi.danger)
                .id("brain-error")
        }
        ForEach(notices) { notice in
            noticeCard(notice)
        }
    }

    /// Slash-command output card (ephemeral, rollout-free).
    private func noticeCard(_ notice: ChatNotice) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: notice.icon)
                .font(Airi.footnoteFont)
                .foregroundStyle(Airi.primary)
            Text(notice.text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Airi.neutral700)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard)
                .fill(Airi.primary.opacity(0.06))
        )
    }

    /// 任务条摘要头（显示优化）：一行计数（N 运行 · M 等你 · K 排队）+
    /// 折叠开关。多任务并行时任务条不再无声地吃掉半屏对话——收起后普通
    /// 行让位，唯独「等你处理」的行保留（需要动手的事不折叠）。
    private var taskStripHeader: some View {
        let tasks = store.scheduler.tasks
        let running = tasks.filter { store.scheduler.stage(of: $0) == .running }.count
        let awaiting = tasks.filter { store.scheduler.stage(of: $0) == .awaitingUser }.count
        let queued = tasks.filter { store.scheduler.stage(of: $0) == .queued }.count
        var parts: [String] = []
        if running > 0 { parts.append("\(running) " + L("Running")) }
        if awaiting > 0 { parts.append("\(awaiting) " + L("Waiting for you")) }
        if queued > 0 { parts.append("\(queued) " + L("Queued")) }
        return HStack(spacing: 6) {
            Image(systemName: "list.bullet.rectangle")
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
            Text(parts.isEmpty ? L("Tasks") : L("Tasks") + " · " + parts.joined(separator: " · "))
                .font(Airi.caption2Font.weight(.medium))
                .foregroundStyle(Airi.neutral500)
            Spacer(minLength: 0)
            if tasks.count > 1 {
                Button {
                    withAnimation(Airi.controlAnimation) { taskStripExpanded.toggle() }
                } label: {
                    Image(systemName: taskStripExpanded ? "chevron.up" : "chevron.down")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral400)
                }
                .buttonStyle(.plain)
                .help(taskStripExpanded ? L("Collapse") : L("Expand"))
                .accessibilityLabel(Text(taskStripExpanded ? L("Collapse") : L("Expand")))
            }
        }
        .padding(.horizontal, 4)
    }

    /// 排队中的人消息「待发送」行（§5.3）：pendingPerson 驱动，✕ 撤回。
    /// 已 claim（flush 发起、占位成功即已开跑）的消息转「发送中」态：
    /// 实线边框 + 纸飞机图标，无 ✕——撤回不了执行中的 turn，不给出假入口。
    private func pendingPersonRow(_ message: BrainTaskScheduler.PendingPersonMessage) -> some View {
        HStack(spacing: 6) {
            Image(systemName: message.claimed ? "paperplane.fill" : "clock.arrow.circlepath")
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral400)
            Text(message.text.isEmpty ? L("(image message)") : message.text)
                .font(Airi.footnoteFont)
                .foregroundStyle(Airi.neutral500)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !message.claimed {
                Button {
                    store.scheduler.recallPendingPerson(id: message.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Airi.footnoteFont)
                        .foregroundStyle(Airi.neutral400)
                }
                .buttonStyle(.plain)
                .help(L("Recall"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .fill(Airi.neutral100.opacity(0.5))
                .strokeBorder(Airi.neutral200,
                              style: StrokeStyle(lineWidth: 1, dash: message.claimed ? [] : [4, 3]))
        )
    }

    /// 任务收件箱横幅：持久账本里「未完成且未确认」的提问。回答用户的
    /// 「不知道处理没有」——每条都写明离场原因与时间，可就地重新提交。
    @ViewBuilder
    private var taskInboxBanner: some View {
        let attention = TaskLedger.shared.unacknowledged()
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "tray.full.fill")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.danger)
                Text(String(format: L("%lld question(s) never finished"), attention.count))
                    .font(Airi.footnoteFont.weight(.medium))
                    .foregroundStyle(Airi.neutral800)
                Spacer(minLength: 0)
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { inboxExpanded.toggle() }
                } label: {
                    Image(systemName: inboxExpanded ? "chevron.up" : "chevron.down")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                }
                .buttonStyle(.plain)
                .help(inboxExpanded ? L("Collapse") : L("Expand"))
                .accessibilityLabel(Text(inboxExpanded ? L("Collapse") : L("Expand")))
                Button(L("Got it")) {
                    TaskLedger.shared.acknowledge(ids: attention.map(\.id))
                }
                .buttonStyle(.plain)
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.primary)
            }
            if inboxExpanded {
                ForEach(attention.prefix(12)) { record in
                    HStack(spacing: 6) {
                        Text(record.title.isEmpty ? L("(image message)") : record.title)
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral800)
                            .lineLimit(1)
                        Text(inboxReasonLabel(record))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(L10n.relativeDate(record.endedAt ?? record.submittedAt))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                        Button(L("Retry")) {
                            if store.scheduler.retry(taskID: record.id) != nil {
                                TaskLedger.shared.acknowledge(ids: [record.id])
                            }
                        }
                        .buttonStyle(.plain)
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.primary)
                    }
                }
                if attention.count > 12 {
                    Text("… +\(attention.count - 12)")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .fill(Airi.danger.opacity(0.06))
                .strokeBorder(Airi.danger.opacity(0.35), lineWidth: 1)
        )
    }

    /// 账本 reason → 人话（未识别的原样显示，后端补新 reason 不会静默）。
    private func inboxReasonLabel(_ record: TaskRecord) -> String {
        let key: String
        switch record.outcome {
        case "interrupted": key = "Interrupted (app quit / relaunch)"
        case "dropped":
            switch record.reason {
            case "session-switch": key = "Dropped (session switched)"
            case "user-recalled": key = "Recalled by you"
            default: key = "Dropped (app quit)"
            }
        case "cancelled":
            switch record.reason {
            case "session-deleted": key = "Cancelled (chat deleted)"
            case "dependency-cancelled": key = "Cancelled (prerequisite stopped)"
            case "app-close": key = "Cancelled (app quit)"
            default: key = "Cancelled by you"
            }
        default: key = record.reason ?? record.outcome ?? "?"
        }
        return L(key)
    }

    private var showsWelcome: Bool {
        brain.items.isEmpty && brain.streamingText.isEmpty && brain.lastError == nil && notices.isEmpty
            && !brain.isRunning && !store.scheduler.hasActive && store.scheduler.tasks.isEmpty
            && store.scheduler.pendingPerson.isEmpty && TaskLedger.shared.unacknowledgedCount == 0
    }

    private func emptyHint(_ text: String) -> some View {
        AssistantWelcome(copy: text) { prompt in
            draft = prompt
            inputFocused = true
        }
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !slashMatches.isEmpty { slashPalette }
            if !attachments.isEmpty { attachmentChips }
            TextField(assistantText("Ask a question or describe the work…", "提出问题，或描述想完成的工作…"),
                      text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Airi.bodyFont)
                .lineLimit(2...5)
                .padding(.horizontal, 4)
                .padding(.top, 4)
                .focused($inputFocused)
                .accessibilityLabel(assistantText("Message", "消息"))
                .onTapGesture { inputFocused = true }
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    send()
                    return .handled
                }
                .onSubmit { send() }
            composerControls
            HStack(spacing: 10) {
                Button { pickImageAttachment() } label: {
                    Image(systemName: "paperclip").frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(attachments.count >= 4)
                .help(L("Attach image (or drag & drop / paste)"))
                .accessibilityLabel(assistantText("Attach image", "添加图片"))
                Button { chooseWorkingDirectory() } label: {
                    Label(URL(fileURLWithPath: brain.cwd).lastPathComponent, systemImage: "folder")
                        .font(Airi.footnoteFont)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(brain.isRunning || store.scheduler.hasActive)
                .help(brain.cwd)
                .accessibilityLabel(assistantText("Working directory: ", "工作目录：") + brain.cwd)
                Spacer(minLength: 8)
                if brain.isRunning || !store.scheduler.pendingPerson.isEmpty {
                    Button { stopCurrentConversation() } label: {
                        Image(systemName: "stop.fill")
                            .font(Airi.footnoteFont)
                            .frame(width: 30, height: 30)
                            .background(Color(nsColor: .controlBackgroundColor), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(assistantText("Stop this conversation and its queued follow-ups; parallel tasks continue", "停止当前对话及其排队追问；并行任务继续运行"))
                    .accessibilityLabel(assistantText("Stop this conversation", "停止当前对话"))
                }
                if brain.isRunning || store.scheduler.hasActive {
                    Menu {
                        Text(assistantText("Stop individual tasks on their cards.", "可在任务卡片上单独停止任务。"))
                        Button(assistantText("Stop all chats and tasks…", "停止全部会话与任务…"), role: .destructive) {
                            confirmingStopAll = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 24, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(assistantText("Task stop options", "任务停止选项"))
                }
                Button { send() } label: {
                    Image(systemName: "arrow.up")
                        .font(Airi.bodyFont.weight(.semibold))
                        .foregroundStyle(canSend ? Color(nsColor: .selectedMenuItemTextColor) : Color.secondary)
                        .frame(width: 32, height: 32)
                        .background(canSend ? Color.accentColor : Color(nsColor: .quaternaryLabelColor), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(L("Send"))
                .accessibilityLabel(L("Send"))
            }
            Text(composerHint)
                .font(Airi.caption2Font)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(inputFocused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: 1)
        }
        .frame(maxWidth: 780)
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
        .onPasteCommand(of: [.image]) { providers in
            for provider in providers {
                _ = provider.loadDataRepresentation(for: UTType.image) { data, _ in
                    guard let data, let attachment = ChatAttachment(data: data) else { return }
                    DispatchQueue.main.async {
                        if attachments.count < 4 { attachments.append(attachment) }
                    }
                }
            }
        }
    }

    private var canSend: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("/") || (aiSettings.isConfigured && (!text.isEmpty || !attachments.isEmpty))
    }

    private var composerHint: String {
        if !aiSettings.isConfigured {
            return assistantText("Configure a model in Settings → AI Provider. Local /commands remain available.",
                                 "请在设置 → AI 服务商中配置模型；本地 /命令仍可使用。")
        }
        if brain.isRunning {
            return assistantText("Sending now starts a parallel task; a short “continue” follow-up is queued. Stop affects this conversation; task cards stop individual tasks.",
                                 "运行中发送会创建并行任务；简短“继续”追问会排队。停止仅影响当前对话；可在任务卡上单独停止任务。")
        }
        return assistantText("Return to send · Shift+Return for a new line · / commands · Up to 4 images",
                             "Return 发送 · Shift+Return 换行 · / 命令 · 最多 4 张图片")
    }

    private func stopCurrentConversation() {
        // Existing queue-only operation; parallel tasks in every chat survive.
        // Clear follow-ups before cancellation can emit turnSettled.
        store.scheduler.resumeTasksAcrossSessions()
        if brain.isRunning { brain.cancel() }
    }

    private func stopAssistantWork() {
        // Global action is available only after an explicit confirmation.
        // Clear every queue before cancellation emits turnSettled.
        store.scheduler.stopEverything()
        if brain.isRunning { brain.cancel() }
    }

    /// Command palette filtered by the draft (codex slash popup equivalent).
    private var slashPalette: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(slashMatches, id: \.name) { command in
                Button {
                    draft = command.name + " "
                    inputFocused = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: command.icon)
                            .font(Airi.footnoteFont)
                            .foregroundStyle(Airi.primary)
                            .frame(width: 16)
                        Text(command.name)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(Airi.neutral900)
                        Text(command.summary)
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Divider().overlay(Airi.neutral200.opacity(0.5)) }
    }

    private var attachmentChips: some View {
        HStack(spacing: 8) {
            ForEach(attachments) { attachment in
                HStack(spacing: 4) {
                    Image(nsImage: attachment.image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Button {
                        attachments.removeAll { $0.id == attachment.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Airi.footnoteFont)
                            .foregroundStyle(Airi.neutral400)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(L("Remove")))
                }
                .help(L("attached image"))
            }
            Spacer()
        }
        .padding(.horizontal, Airi.space3)
        .padding(.top, 8)
    }

    private func pickImageAttachment() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let attachment = ChatAttachment(fileURL: url), attachments.count < 4 {
                attachments.append(attachment)
            }
        }
    }

    private func send() {
        guard canSend else { return }
        // Slash command? Handle locally, never as a model turn.
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") {
            draft = ""
            handleSlash(trimmed)
            return
        }
        let images = attachments.map(\.dataURL)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        draft = ""
        attachments = []
        // 单入口：主 turn 流式中 → 新提交自动升并行任务（默认并行，不再排队
        // 干等），纯续接词除外——≤6 字的「继续/接着」几乎必然指当前对话上下文，
        // 排队人车道语义才正确；空闲 → 普通对话。
        if store.brain.isRunning {
            let isShortFollowUp = trimmed.count <= 6
                && BrainTaskScheduler.dependencyMarkers.contains { trimmed.contains($0) }
            if isShortFollowUp {
                store.scheduler.submitPerson(trimmed, images: images)
            } else {
                store.scheduler.submitTask(trimmed, images: images)
                store.syncCurrentSession()
            }
        } else {
            store.scheduler.submitPerson(trimmed, images: images)
        }
    }

    // MARK: - Slash commands (codex TUI parity, chat-native)

    private func notice(_ icon: String, _ text: String) {
        notices.append(ChatNotice(icon: icon, text: text))
        if notices.count > 8 { notices.removeFirst(notices.count - 8) }
    }

    private func handleSlash(_ raw: String) {
        let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
        let command = parts[0].lowercased()

        // UI-owned commands stay here; everything else runs in the shared
        // BrainSlash runner (also used by the quick bar).
        switch command {
        case "/new":
            confirmSessionSwitch(.new)
            return
        case "/export":
            if let url = brain.exportMarkdown() {
                notice("square.and.arrow.up", url.path)
                NSApp.activate(ignoringOtherApps: true)
                NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
            } else {
                notice("exclamationmark.triangle", L("export failed"))
            }
            return
        case "/copy":
            let last = brain.items.last {
                if case .message("assistant", _) = $0 { return true }
                return false
            }
            if case .message(_, let copiedText) = last {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copiedText, forType: .string)
                notice("doc.on.doc", String(format: L("copied %lld chars"), copiedText.count))
            } else {
                notice("exclamationmark.triangle", L("no assistant reply to copy yet"))
            }
            return
        default:
            break
        }

        let icon = SlashCommand.all.first { $0.name == command }?.icon ?? "terminal"
        if command == "/compact" { notice(icon, L("compacting…")) }
        Task {
            let result = await BrainSlash.run(raw, brain: brain, tasks: store.scheduler)
                ?? String(format: L("%@ is chat-window only"), command)
            notice(icon, result)
            if command == "/init" { store.syncCurrentSession() }
        }
    }

    // MARK: - Bubbles

    private var approvalBinding: Binding<ApprovalRequest?> {
        Binding(
            get: { ApprovalCenter.shared.pending },
            set: { newValue in
                if newValue == nil, let current = ApprovalCenter.shared.pending {
                    // The sheet was dismissed without a button (Esc) — if we
                    // just drop the request the awaiting tool call hangs
                    // forever (brain stuck running, composer locked). Treat
                    // dismissal as deny. A button-driven dismissal already
                    // cleared `pending`, so this never double-resumes.
                    current.respond(false)
                } else {
                    ApprovalCenter.shared.dismissPendingAsDenied()
                }
            }
        )
    }

    /// Model-asked structured questions (request_user_input) — same
    /// dismiss-means-cancelled contract as approvals.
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

    private func userBubble(_ content: String) -> some View {
        HStack {
            Spacer(minLength: 48)
            Text(content)
                .font(Airi.bodyFont)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                        .fill(Airi.primary.opacity(0.9))
                )
        }
    }

    private func markdownBubble(_ content: String) -> some View {
        // A blank assistant item (aborted turn, empty model output) used to
        // render as an empty card — say so instead.
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L("(empty response)") : content
        return HStack {
            Markdown(text)
                .markdownTheme(.basic)
                .markdownTextStyle { FontSize(13) }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                        .fill(Airi.neutral100)
                )
            Spacer(minLength: 48)
        }
    }

    @ViewBuilder
    private func brainBubble(_ item: BrainResponseItem, index: Int) -> some View {
        switch item {
        case .message(let role, let content):
            if role == "user" {
                userBubble(content)
            } else {
                markdownBubble(content)
            }
        case .reasoning(let summary):
            reasoningBlock(summary, index: index)
        case .functionCall(_, let name, _):
            toolCallChip(name)
        case .functionCallOutput(_, let output):
            toolResultBlock(output, isError: output.hasPrefix("error:"), index: index)
        case .plan(let steps):
            planCard(steps)
        case .imageItem(let callID, let dataURL):
            imageBubble(callID: callID, dataURL: dataURL)
        case .taskResult(let taskID, let title, let status, let summary, let usageTokens):
            taskResultCard(taskID: taskID, title: title, status: status,
                           summary: summary, usageTokens: usageTokens)
        }
    }

    /// 任务结果卡（§5.11）：status 图标 + summary + failed/cancelled 时的
    /// 「重试」按钮（查 scheduler.recentEnded 重发同 prompt）。
    private func taskResultCard(taskID: String, title: String, status: String,
                                summary: String, usageTokens: Int?) -> some View {
        let ended = store.scheduler.recentEnded.first { $0.id == taskID }
        let isExpanded = expandedTaskResults.contains(taskID)
        let canExpand = summary.count > 160
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: status == "completed" ? "checkmark.circle.fill"
                      : status == "failed" ? "xmark.octagon.fill" : "stop.circle.fill")
                    .font(Airi.footnoteFont)
                    .foregroundStyle(status == "completed" ? Airi.success
                                     : status == "failed" ? Airi.danger : Airi.neutral400)
                Text(title)
                    .font(Airi.captionFont.weight(.medium))
                    .foregroundStyle(Airi.neutral900)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let usageTokens {
                    Text("\(usageTokens) tk")
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                        .monospacedDigit()
                }
            }
            Markdown(summary)
                .markdownTheme(.basic)
                .markdownTextStyle {
                    FontSize(12)
                    ForegroundColor(Airi.neutral700)
                }
                .lineLimit(isExpanded ? nil : 6)
            if canExpand {
                Button {
                    if isExpanded { expandedTaskResults.remove(taskID) }
                    else { expandedTaskResults.insert(taskID) }
                } label: {
                    Text(isExpanded ? L("Show less") : L("Show more"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.primary)
                }
                .buttonStyle(.plain)
            }
            if let ended, ended.canRetry {
                AiriButton(title: L("Retry"), icon: "arrow.clockwise", variant: .secondary) {
                    _ = store.scheduler.retry(taskID: taskID)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard)
                .fill(Airi.neutral100.opacity(0.7))
        )
    }

    /// Reasoning summaries used to be dropped entirely (EmptyView) — they
    /// now render as a collapsed, low-key block the user can expand.
    private func reasoningBlock(_ summary: String, index: Int) -> some View {
        let isExpanded = expandedReasoning.contains(index)
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                if isExpanded { expandedReasoning.remove(index) }
                else { expandedReasoning.insert(index) }
            } label: {
                Label(L("Reasoning"), systemImage: "lightbulb")
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral400)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded {
                Text(summary)
                    .font(Airi.footnoteFont)
                    .foregroundStyle(Airi.neutral500)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Image in the conversation — view_image results and user attachments
    /// alike (click to open the pixels at full size in Preview).
    private func imageBubble(callID: String, dataURL: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Label(callID == "user" ? L("attached image") : "view_image",
                      systemImage: callID == "user" ? "photo" : "eye")
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(Airi.neutral500)
                if let image = NSImage(contentsOfDataURL: dataURL) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 240, maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous))
                        .contentShape(Rectangle())
                        .onTapGesture { openImageDataURL(dataURL) }
                        .accessibilityLabel(Text(L("Attached image")))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { openImageDataURL(dataURL) }
                } else {
                    Text(L("(unreadable image)"))
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral500)
                }
            }
            Spacer(minLength: 48)
        }
    }

    private func openImageDataURL(_ dataURL: String) {
        guard let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else { return }
        let name = "moppet-\(UUID().uuidString.prefix(6)).png"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? data.write(to: url)
        NSWorkspace.shared.open(url)
    }

    /// Completed tool call: name chip + a ✓ — the previous chip was a bare
    /// name with no state, indistinguishable from the row still running.
    private func toolCallChip(_ name: String) -> some View {
        HStack(spacing: 4) {
            Label(name, systemImage: "wrench.and.screwdriver")
                .font(Airi.footnoteFont.weight(.medium))
                .foregroundStyle(Airi.primary)
            Image(systemName: "checkmark")
                .font(Airi.caption2Font.weight(.bold))
                .foregroundStyle(Airi.success)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(Airi.primary.opacity(0.08)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toolResultBlock(_ output: String, isError: Bool, index: Int) -> some View {
        let isExpanded = expandedOutputs.contains(index)
        return VStack(alignment: .leading, spacing: 3) {
            Label(isError ? L("failed") : L("output"),
                  systemImage: isError ? "xmark.octagon" : "checkmark.circle")
                .font(Airi.caption2Font.weight(.medium))
                .foregroundStyle(isError ? Airi.danger : Airi.success)
            Markdown(output)
                .markdownTheme(.basic)
                .markdownTextStyle {
                    FontSize(11)
                    ForegroundColor(isError ? Airi.danger : Airi.neutral700)
                }
                .textSelection(.enabled)
                .lineLimit(isExpanded ? nil : 14)
            Button {
                if isExpanded { expandedOutputs.remove(index) }
                else { expandedOutputs.insert(index) }
            } label: {
                Text(isExpanded ? L("Show less") : L("Show more"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard)
                .fill(Airi.neutral100.opacity(0.7))
        )
    }

    private func planCard(_ steps: [BrainPlanStep]) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 4) {
                Label(L("Plan"), systemImage: "list.clipboard")
                    .font(Airi.cardTitleFont)
                ForEach(steps) { step in
                    HStack(spacing: 6) {
                        Image(systemName: step.status == "completed" ? "checkmark.circle.fill"
                              : step.status == "in_progress" ? "arrow.right.circle.fill" : "circle")
                            .foregroundStyle(step.status == "completed" ? Airi.success : Airi.neutral400)
                        Text(step.step).font(Airi.captionFont)
                            .strikethrough(step.status == "completed")
                            .foregroundStyle(step.status == "completed" ? Airi.neutral500 : Airi.neutral900)
                    }
                }
            }
        }
    }

    private func streamingBubble(_ text: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Markdown(text)
                    .markdownTheme(.basic)
                    .markdownTextStyle { FontSize(13) }
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(Airi.neutral400)
                            .frame(width: 4, height: 4)
                            .opacity(0.5)
                    }
                    Text(L("writing"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(Airi.neutral500)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                    .fill(Airi.neutral100.opacity(0.6))
                    .strokeBorder(Airi.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            Spacer(minLength: 48)
        }
    }
}

/// Local copy keeps this assistant-only pass within its file ownership.
/// Uses the app language, including the system-language choice.
private enum AssistantCopy {
    static func text(_ english: String, _ chinese: String) -> String {
        L10n.locale.identifier.hasPrefix("zh") ? chinese : english
    }
}

private struct AssistantWelcome: View {
    let copy: String
    var onSuggestion: (String) -> Void
    @AppStorage(L10n.languageKey) private var language = "system"

    private var suggestions: [String] {
        [AssistantCopy.text("Plan my day", "帮我规划今天的工作"),
         AssistantCopy.text("Polish a paragraph", "润色一段文字"),
         AssistantCopy.text("Explain a system metric", "解释一个系统指标")]
    }

    var body: some View {
        let _ = language
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text(AssistantCopy.text("Assistant · Agent conversation", "智能助手 · Agent 对话"))
                .font(Airi.captionFont)
                .foregroundStyle(.secondary)
            Text(AssistantCopy.text("What would you like to work on?", "有什么想一起完成？"))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            Text(copy)
                .font(Airi.bodyFont)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { suggestionButtons }
                VStack(spacing: 8) { suggestionButtons }
            }
            .padding(.vertical, 8)
            Text(AssistantCopy.text(
                "Suggestions fill your draft. This agent can use tools; files and commands follow the sandbox and approval settings.",
                "点击建议仅填入草稿。此 Agent 可使用工具；文件与命令遵循沙盒和审批设置。"))
                .font(Airi.footnoteFont)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 570)
        .padding(.vertical, 20)
    }

    private var suggestionButtons: some View {
        ForEach(suggestions, id: \.self) { prompt in
            Button { onSuggestion(prompt) } label: {
                HStack(spacing: 10) {
                    Text(prompt)
                    Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                }
                .font(Airi.captionFont)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .help(AssistantCopy.text("Use as a draft", "填入草稿"))
        }
    }
}

#if DEBUG
extension ChatView {
    /// Offline visual fixture. Calling this static method never initializes
    /// ChatView, ChatSessionStore, AISettings, a provider or the task ledger.
    /// All example content is visibly labelled and every action is disabled.
    static func debugSeed(scenario: String = "empty") -> some View {
        AssistantDebugSurface(scenario: scenario)
    }
}

private struct AssistantDebugSurface: View {
    let scenario: String
    private func text(_ en: String, _ zh: String) -> String { AssistantCopy.text(en, zh) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Label(text("Assistant", "智能助手"), systemImage: "bubble.left.and.bubble.right")
                    .font(Airi.captionFont.weight(.semibold))
                Button(text("New chat", "新对话"), systemImage: "square.and.pencil") {}
                    .buttonStyle(.bordered)
                Text(text("Recent conversations", "最近会话"))
                    .font(Airi.footnoteFont).foregroundStyle(.secondary)
                if scenario != "empty" {
                    Label(text("Preview conversation", "预览会话"), systemImage: "message")
                        .font(Airi.captionFont)
                        .padding(10)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
                Spacer()
                Divider()
                Label(text("Working directory", "当前工作目录"), systemImage: "folder")
                    .font(Airi.footnoteFont)
                Text("/preview/project").font(Airi.monoCaption2Font).foregroundStyle(.secondary)
                Text(text("Static preview · No real sessions or credentials", "静态预览 · 不读取真实会话或凭据"))
                    .font(Airi.caption2Font).foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(width: 196)
            .background(.regularMaterial)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(text("Assistant · Preview", "智能助手 · 预览")).font(Airi.cardTitleFont.weight(.semibold))
                    Spacer()
                    Image(systemName: "slider.horizontal.3")
                }
                .padding(20)
                .background(.regularMaterial)
                HStack {
                    Label(text("Agent · Workspace write", "Agent · 目录内可写"), systemImage: "shield.lefthalf.filled")
                    Text("Preview provider · example-model").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .font(Airi.footnoteFont)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                Divider()
                ScrollView {
                    if scenario == "empty" {
                        AssistantWelcome(copy: text(
                            "Think through a question, refine your writing, or work in the current directory.",
                            "一起理清问题、润色文字，或处理当前目录中的工作。"), onSuggestion: { _ in })
                            .frame(maxWidth: .infinity, minHeight: 300)
                            .padding(20)
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            Text(text("Help me plan today's work.", "帮我规划今天的工作。"))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            Text(text("This is static sample content for layout checks. No model or task was started.",
                                      "这是用于检查布局的静态示例，未启动模型或任务。"))
                                .padding(14)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .font(Airi.bodyFont)
                        .padding(24)
                    }
                }
                .frame(maxHeight: .infinity)
                VStack(alignment: .leading, spacing: 18) {
                    Text(text("Ask a question or describe the work…", "提出问题，或描述想完成的工作…"))
                        .foregroundStyle(.secondary)
                    // Same row layout as the real composer's controls.
                    HStack(spacing: 8) {
                        Label(text("Agent · Directory writable", "Agent · 目录内可写"),
                              systemImage: "shield.lefthalf.filled")
                        Label(text("Model example-model", "模型 example-model"), systemImage: "cpu")
                        Label(text("Reasoning · provider default", "推理 · 服务商默认"),
                              systemImage: "bolt")
                    }
                    .font(Airi.footnoteFont)
                    .foregroundStyle(.secondary)
                    HStack {
                        Image(systemName: "paperclip")
                        Label("project", systemImage: "folder")
                        Spacer()
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                    }
                    Text(text("Static fixture — actions disabled", "静态样本 — 所有操作已禁用"))
                        .font(Airi.caption2Font).foregroundStyle(.secondary)
                }
                .font(Airi.bodyFont)
                .padding(14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Color(nsColor: .separatorColor)) }
                .padding(20)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 760, minHeight: 560)
        .disabled(true)
    }
}
#endif

struct ApprovalSheet: View {
    let request: ApprovalRequest
    /// 来源徽标（§5.7）：「任务：标题」/「对话」。nil = 无来源信息（兼容
    /// 旧构造点）则不显示。
    var sourceLabel: String? = nil
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            if let sourceLabel {
                Label(sourceLabel, systemImage: sourceLabel.contains(L("Task")) ? "list.bullet.rectangle" : "bubble.left")
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(Airi.primary)
            }
            Label(request.title, systemImage: "shield.lefthalf.filled")
                .font(Airi.emphasisFont)
                .foregroundStyle(Airi.neutral950)
            Text(request.detail)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Airi.neutral700)
                .textSelection(.enabled)
                .lineLimit(8)
            HStack {
                Spacer()
                AiriButton(title: L("Deny"), variant: .secondary) { request.respond(false) }
                AiriButton(title: L("Approve"), variant: .primary) { request.respond(true) }
            }
        }
        .padding(Airi.space4)
        .frame(width: 440)
    }
}

/// Structured questions from the model (codex request_user_input): each
/// question offers 2–3 options plus a free-text "Other" answer.
struct UserInputSheet: View {
    let request: UserInputRequest
    /// 来源徽标（§5.7）：「任务：标题」/「对话」。nil = 不显示（兼容旧构造点）。
    var sourceLabel: String? = nil
    /// answers[question.id] — option label or free text.
    @State private var answers: [String: String] = [:]
    @State private var others: [String: String] = [:]

    private var complete: Bool {
        request.questions.allSatisfy { answers[$0.id]?.isEmpty == false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            if let sourceLabel {
                Label(sourceLabel, systemImage: sourceLabel.contains(L("Task")) ? "list.bullet.rectangle" : "bubble.left")
                    .font(Airi.caption2Font.weight(.medium))
                    .foregroundStyle(Airi.primary)
            }
            Label(L("A quick question"), systemImage: "questionmark.bubble.fill")
                .font(Airi.emphasisFont)
                .foregroundStyle(Airi.neutral950)

            ForEach(request.questions) { question in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(question.header)
                            .font(Airi.caption2Font.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Airi.primary.opacity(0.12)))
                            .foregroundStyle(Airi.primary)
                        Text(question.question)
                            .font(Airi.captionFont.weight(.medium))
                            .foregroundStyle(Airi.neutral900)
                    }
                    HStack(spacing: 6) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                            Button {
                                answers[question.id] = option.label
                                others[question.id] = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.label)
                                        .font(Airi.footnoteFont.weight(.medium))
                                    if !option.description.isEmpty {
                                        Text(option.description)
                                            .font(Airi.caption2Font)
                                            .foregroundStyle(Airi.neutral500)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(answers[question.id] == option.label
                                              ? Airi.primary.opacity(0.15) : Airi.neutral100)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(answers[question.id] == option.label
                                                      ? Airi.primary : Color.clear, lineWidth: 1.5)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack(spacing: 4) {
                        Text(L("Other"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(Airi.neutral500)
                        TextField(L("type your own answer…"), text: Binding(
                            get: { others[question.id] ?? "" },
                            set: { newValue in
                                others[question.id] = newValue
                                answers[question.id] = newValue
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(Airi.footnoteFont)
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: Airi.radiusCard)
                        .fill(Airi.neutral50.opacity(0.7))
                )
            }

            HStack {
                Spacer()
                AiriButton(title: L("Skip"), variant: .secondary) { request.respond(nil) }
                AiriButton(title: L("Answer"), variant: .primary) {
                    request.respond(answers.filter { !$0.value.isEmpty })
                }
                .disabled(!complete)
            }
            Text(L("Auto-dismisses after 5 minutes"))
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
        }
        .padding(Airi.space4)
        .frame(width: 480)
    }
}

extension NSImage {
    /// "data:image/png;base64,…" → NSImage (nil on malformed input).
    convenience init?(contentsOfDataURL dataURL: String) {
        guard let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) else {
            return nil
        }
        self.init(data: data)
    }
}
