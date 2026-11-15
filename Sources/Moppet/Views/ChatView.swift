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
            sessionSidebar
            Divider().overlay(Airi.neutral200)
            mainColumn
        }
        .background(WindowVibrancy())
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
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.primary)
                Text(L("Chats"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Airi.neutral950)
                Spacer()
                Button {
                    selectMode.toggle()
                    selectedSessions = []
                } label: {
                    Image(systemName: "checklist")
                        .font(Airi.captionFont)
                        .foregroundStyle(selectMode ? Airi.primary : Airi.neutral400)
                }
                .buttonStyle(.plain)
                .help(L("Select sessions"))
                Button {
                    confirmSessionSwitch(.new)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Airi.primary)
                }
                .buttonStyle(.plain)
                .help(L("New chat"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider().overlay(Airi.neutral200.opacity(0.5))
            if selectMode {
                batchActionBar
                Divider().overlay(Airi.neutral200.opacity(0.5))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(store.sessions) { info in
                        sessionRow(info)
                    }
                    if store.sessions.isEmpty {
                        Text(L("No sessions yet"))
                            .font(Airi.captionFont)
                            .foregroundStyle(Airi.neutral500)
                            .padding(12)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            Spacer()
            Divider().overlay(Airi.neutral200.opacity(0.5))
            Text(footerCountText)
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral500)
                .padding(.vertical, 8)
        }
        .frame(width: 208)
        .background(.ultraThinMaterial)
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
                .font(.system(size: 10, weight: .medium))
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
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Airi.primary)
            if !selectedSessions.isEmpty {
                Button(L("Delete")) { confirmingBatchDelete = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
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
            VStack(alignment: .leading, spacing: 1) {
                Text(info.title)
                    .font(.system(size: 11, weight: isActive || isSelected ? .medium : .regular))
                    .foregroundStyle(isActive || isSelected ? Airi.primary : Airi.neutral800)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(L10n.date(info.date))
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
            }
            Spacer(minLength: 0)
            let attention = TaskLedger.shared.attentionCount(for: info.id)
            if attention > 0, !selectMode {
                Text("\(attention)")
                    .font(.system(size: 9, weight: .semibold))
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
                }
                .buttonStyle(.plain)
                .help(L("Delete session"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isActive ? Airi.primary.opacity(0.1)
                      : isSelected ? Airi.primary.opacity(0.06) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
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
                .font(.system(size: 14, weight: .medium))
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
        if store.scheduler.hasActive {
            confirmingSessionSwitch = intent
        } else {
            performSessionSwitch(intent)
        }
    }

    private func performSessionSwitch(_ intent: SessionSwitchIntent) {
        switch intent {
        case .new: store.newSession()
        case .resume(let info): store.resume(info)
        }
    }

    private func sessionSwitchConfirm() -> some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            Label(L("Switch chat?"), systemImage: "arrow.triangle.swap")
                .font(.system(size: 14, weight: .medium))
            Text(L("Parallel tasks keep running and deliver their results to their original chat. Queued draft follow-ups are dropped (and logged in the task inbox)."))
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
                .font(.system(size: 14, weight: .medium))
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
            // Sandbox / approval live directly above the composer: they are
            // per-turn run controls, not header identity chrome.
            brainControls
            composer
        }
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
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
        HStack(spacing: Airi.space2) {
            PetStickerAvatar(size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(PetIdentity.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Airi.neutral950)
                Text(headerSubtitle)
                    .font(Airi.caption2Font)
                    .foregroundStyle(Airi.neutral500)
                    .lineLimit(1)
            }
            Spacer()
            // §5.11：对话运行或任务/队列活跃时都显示进行中状态。
            if brain.isRunning || store.scheduler.hasActive {
                ProgressView().controlSize(.mini)
            }
            if !store.scheduler.tasks.isEmpty {
                // 「N 任务」徽标：任务车道非空才有，不与流式状态混淆。
                Text(String(format: L("%lld tasks"), store.scheduler.tasks.count))
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Airi.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Airi.primary.opacity(0.1)))
            }
            // The window style is hiddenTitleBar, so there are no traffic
            // lights — provide an explicit close button.
            CircleIconButton(icon: "xmark.circle.fill") { dismiss() }
                .help(L("Close"))
        }
        .padding(Airi.space3)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) { Divider().overlay(Airi.neutral200.opacity(0.5)) }
    }

    private var headerSubtitle: String {
        var parts: [String] = []
        parts.append(aiSettings.isConfigured ? aiSettings.model : L("set an API key in Settings"))
        parts.append(L("sandbox") + " \(brain.sandboxMode.rawValue)")
        if let usage = brain.lastUsage {
            parts.append("\(usage.totalTokens) tk")
        }
        return parts.joined(separator: " · ")
    }

    /// Per-turn run controls, docked right above the composer so they read as
    /// "how this next message runs" rather than window chrome. Provider/model
    /// pickers write through `AISettingsCoordinator` so Settings and the
    /// quick-chat panel cascade to the same choice (and vice versa). Menus
    /// hug their content — fixed widths truncated values ("De…",
    /// "On request (model…"), so keep them flexible and put the full
    /// semantics in tooltips.
    private var brainControls: some View {
        HStack(spacing: Airi.space2) {
            Picker("Provider", selection: chatProviderBinding) {
                ForEach(providerOptions) { option in
                    switch option {
                    case .builtin(let vendor): Text(vendor.shortName).tag(option)
                    case .profile: Text(option.label).tag(option)
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: 140)
            .help(L("AI provider — applies app-wide (Settings syncs)"))

            Picker("Model", selection: chatModelBinding) {
                ForEach(chatModelOptions, id: \.self) { model in
                    Text(model).tag(model)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: 220)
            .help(L("Model — type a custom id in Settings → AI Provider"))

            Spacer(minLength: Airi.space2)

            // codex sandbox_workspace_write.network_access — only meaningful
            // in workspace-write; toggling rebuilds the seatbelt profile.
            if brain.sandboxMode == .workspaceWrite {
                Button {
                    store.brain.networkAccess.toggle()
                } label: {
                    Image(systemName: brain.networkAccess ? "network" : "network.slash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(brain.networkAccess ? Airi.primary : Airi.neutral400)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Sandbox network — on: commands may reach the network in workspace-write; off: fully offline"))
            }

            // Hosted web search (codex web_search) — Responses backend only.
            if brain.settings.vendor.usesCodexResponsesTransport {
                Button {
                    store.brain.setWebSearch(!store.brain.webSearchEnabled)
                } label: {
                    Image(systemName: "magnifyingglass.circle\(store.brain.webSearchEnabled ? ".fill" : "")")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(store.brain.webSearchEnabled ? Airi.primary : Airi.neutral400)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Web search — server-side search on the ChatGPT backend (codex hosted web_search)"))
            }

            Picker("Approval", selection: Binding(
                get: { brain.approvalPolicy },
                set: { store.brain.approvalPolicy = $0 }
            )) {
                ForEach(BrainApprovalPolicy.allCases) { policy in
                    Text(policy.shortName).tag(policy)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .help(L("Approval — Ask always: confirm every command · On request: the model decides when to escalate · Never ask: auto-run"))

            Picker("Sandbox", selection: Binding(
                get: { brain.sandboxMode },
                set: { store.brain.sandboxMode = $0 }
            )) {
                ForEach(BrainSandboxMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .help(L("Sandbox — Read-only · Workspace write: edits limited to the working directory · Full access (danger)"))

            // Stop lives at the far right so its appearance never shifts the
            // Approval / Sandbox controls beside it while a run is active.
            if brain.isRunning || store.scheduler.hasActive {
                AiriButton(title: L("Stop"), icon: "stop.fill", variant: .destructive) {
                    // §5.2/§5.11（rev.3 #6）：先 stopEverything（清排队人消息 +
                    // 取消任务）再 brain.cancel()——否则 cancel 的 .turnSettled
                    // 会把尚未清空的队列立即续发，违背"全部停止"意图。
                    store.scheduler.stopEverything()
                    // 主 agent 空闲（仅任务/排队活跃）时不 cancel：idle 上
                    // cancel 无 turn 可停，只会写 lastError="cancelled"——
                    // transcript 尾部多出一条无对应 turn 的「Turn cancelled」
                    // 幻影 note（残留到下一次提交才清位）。按钮扩为 hasActive
                    // 可见后必须门控，恢复 HEAD 的一一对应。
                    if brain.isRunning { brain.cancel() }
                }
            }
        }
        .padding(.horizontal, Airi.space3)
        .padding(.vertical, Airi.space2)
        .overlay(alignment: .top) { Divider().overlay(Airi.neutral200.opacity(0.4)) }
        .onReceive(NotificationCenter.default.publisher(
            for: AISettingsCoordinator.changedNotification)) { _ in
            // Another surface (quick panel / Settings) changed the model —
            // cascade into this window's live agent and refresh the header
            // subtitle, which reads the settings snapshot directly.
            aiSettings = AISettings.load()
            store.brain.refreshModel()
        }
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
                ScrollView {
                    VStack(spacing: Airi.space2) {
                        brainTranscript
                        // Visibility sentinel: scrolled to (or past) the
                        // bottom → follow; user scrolled up → pause. The old
                        // code force-scrolled on EVERY streaming delta, so a
                        // long answer could never be read while streaming.
                        Color.clear.frame(height: 1)
                            .id("brain-bottom")
                            .onAppear { autoFollow = true }
                            .onDisappear { autoFollow = false }
                    }
                    .padding(Airi.space3)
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
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(Airi.controlAnimation, value: autoFollow)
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
        if brain.items.isEmpty && brain.streamingText.isEmpty && notices.isEmpty
            && !store.scheduler.hasActive && TaskLedger.shared.unacknowledgedCount == 0 {
            emptyHint(String(format: L("Chat with %@ — the desktop pet with a Codex-grade agent brain: shell, resumable exec, file patches, images, plans, cleaning tools, MCP. Type / for commands."),
                             PetIdentity.name))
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
                            .foregroundStyle(Airi.neutral400)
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
                        .foregroundStyle(Airi.neutral400)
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

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .font(Airi.captionFont)
            .foregroundStyle(Airi.neutral500)
            .multilineTextAlignment(.center)
            .padding(.top, 28)
            .padding(.horizontal, 24)
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(spacing: 0) {
            if !slashMatches.isEmpty {
                slashPalette
            }
            if !attachments.isEmpty {
                attachmentChips
            }
            HStack(spacing: Airi.space2) {
                CircleIconButton(icon: "paperclip") { pickImageAttachment() }
                    .help(L("Attach image (or drag & drop / paste)"))
                TextField(String(format: L("Chat with %@ — clean, build, fix, analyze…  ( / for commands )"),
                                 PetIdentity.name),
                          text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Airi.bodyFont)
                    .lineLimit(1...4)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: Airi.radiusControl)
                            .fill(Airi.neutral50)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Airi.radiusControl)
                            .strokeBorder(Airi.neutral200, lineWidth: 2)
                    )
                    .focused($inputFocused)
                    // Explicit focus: click-derived first responder can be flaky
                    // for terminal-launched apps (isActive=false at launch).
                    .onTapGesture { inputFocused = true }
                    // Vertical-axis TextFields never fire onSubmit on macOS
                    // (Return inserts a newline) — intercept the key itself:
                    // Return sends, Shift+Return inserts a newline.
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        send()
                        return .handled
                    }
                    .onSubmit { send() }
                // Send is the primary action — rightmost, always enabled.
                AiriButton(title: L("Send"), icon: "arrow.up.circle.fill") { send() }
            }
            .padding(Airi.space3)
        }
        .background(.ultraThinMaterial)
        // Separate the run controls strip from the composer — without this
        // the two rows read as one dense block.
        .overlay(alignment: .top) { Divider().overlay(Airi.neutral200.opacity(0.5)) }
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
                    }
                    .buttonStyle(.plain)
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
                        .foregroundStyle(Airi.neutral400)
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
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Airi.neutral500)
                if let image = NSImage(contentsOfDataURL: dataURL) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 240, maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous))
                        .onTapGesture { openImageDataURL(dataURL) }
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
                .font(.system(size: 8, weight: .bold))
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
                        .foregroundStyle(Airi.neutral400)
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
                .font(.system(size: 15, weight: .medium))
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
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Airi.neutral950)

            ForEach(request.questions) { question in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(question.header)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Airi.primary.opacity(0.12)))
                            .foregroundStyle(Airi.primary)
                        Text(question.question)
                            .font(.system(size: 12, weight: .medium))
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
                                        .font(.system(size: 11, weight: .medium))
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
                .foregroundStyle(Airi.neutral400)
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
