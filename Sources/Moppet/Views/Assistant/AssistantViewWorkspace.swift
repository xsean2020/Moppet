import SwiftUI
import AppKit
import MarkdownUI
import UniformTypeIdentifiers

// MARK: - Work surface

extension AssistantView {

    // MARK: Root

    var workspaceSurface: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 760
            VStack(spacing: 0) {
                if wsStore.drawerOpen {
                    workspaceToolbar
                    inboxDrawer
                } else {
                    workspaceToolbar
                    HStack(alignment: .top, spacing: 0) {
                        workspaceCenter
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if inspectorOpenFlag && !compact {
                            Divider().overlay(PrototypeShell.separator(increasedContrast: false))
                            workspaceInspector
                                .modifier(AssistantInspectorWidthModifier(
                                    availableWidth: geometry.size.width,
                                    onCollapse: { closeWorkInspector() }))
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
            .onAppear {
                workspaceAvailableWidth = geometry.size.width
                workInspectorIsCompact = compact
            }
            .onChange(of: geometry.size.width) { _, width in
                workspaceAvailableWidth = width
                workInspectorIsCompact = width < 760
                if width >= 760 { inspectorSheetPresented = false }
            }
        }
        .sheet(isPresented: $workspaceCreatorPresented) { workspaceCreatorSheet }
        .sheet(isPresented: $directoryManagerPresented) {
            directoryManagerSheet(otherProject: directoryManagerOtherProject)
        }
        .sheet(isPresented: $inspectorSheetPresented) {
            workspaceInspector
                .frame(minWidth: 360, minHeight: 420)
        }
        .sheet(item: $workSessionRename) { ref in
            sessionRenameSheet(ref)
        }
        .confirmationDialog(
            PrototypeShell.text("Delete this session?", "删除此会话？"),
            isPresented: sessionDeletionPresented,
            titleVisibility: .visible,
            presenting: workSessionDelete) { ref in
                Button(PrototypeShell.text("Delete session", "删除会话"), role: .destructive) {
                    wsStore.deleteConversation(ref.sessionID, in: ref.projectID)
                    workSessionDelete = nil
                    // The fallback session carries its own model configuration.
                    restoreWorkConfiguration(for: wsStore.activeConversation?.id)
                    captureNavigation()
                }
                Button(L("Cancel"), role: .cancel) { workSessionDelete = nil }
            } message: { ref in
                Text(PrototypeShell.text(
                    "“\(ref.title)” and its tasks will be removed. This cannot be undone.",
                    "「\(ref.title)」及其任务将被删除，此操作不可撤销。"))
            }
    }

    private var sessionDeletionPresented: Binding<Bool> {
        Binding(get: { workSessionDelete != nil },
                set: { if !$0 { workSessionDelete = nil } })
    }

    /// Session rename sheet — the counterpart of Chat's history rename.
    private func sessionRenameSheet(_ ref: WorkSessionRef) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PrototypeShell.text("Rename session", "重命名会话"))
                .font(Airi.bodyFont.weight(.semibold))
                .foregroundStyle(PrototypeShell.ink)
            TextField(PrototypeShell.text("Session name", "会话名称"), text: $workSessionRenameDraft)
                .textFieldStyle(.roundedBorder)
                .font(Airi.bodyFont)
                .accessibilityIdentifier("assistant.work.session.rename.field")
            HStack {
                Button(L("Cancel")) {
                    workSessionRename = nil
                }
                Spacer()
                Button(PrototypeShell.text("Save", "保存")) {
                    wsStore.renameConversation(ref.sessionID, in: ref.projectID,
                                               title: workSessionRenameDraft)
                    workSessionRename = nil
                    captureNavigation()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(workSessionRenameDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    var inspectorOpenFlag: Bool {
        wsStore.activeConversation?.inspectorOpen ?? true
    }

    // MARK: Toolbar (原型 assistant-workspace-toolbar)

    private var workspaceToolbar: some View {
        HStack(spacing: 10) {
            if !railVisible { railReopenButton }
            PrototypeIcon(name: .folder, size: 15)
                .foregroundStyle(PrototypeShell.muted)
            VStack(alignment: .leading, spacing: 4) {
                Text(PrototypeShell.text("Work", "Work"))
                    .font(Airi.bodyFont.weight(.semibold))
                    .foregroundStyle(PrototypeShell.ink)
                if let workspace = wsStore.activeWorkspace, let project = wsStore.activeProject {
                    Text("\(workspace.name) › \(project.name)")
                        .font(Airi.footnoteFont)
                        .foregroundStyle(PrototypeShell.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 2) {
                toolbarChip(PrototypeShell.text("Inspector", "检查器"),
                            active: inspectorSheetPresented || inspectorOpenFlag) {
                    toggleInspector()
                }
                .accessibilityIdentifier("assistant.work.inspector.toggle")
                toolbarChip(PrototypeShell.text("Task log", "任务记录"),
                            active: wsStore.drawerOpen) {
                    wsStore.drawerOpen.toggle()
                    wsStore.drawerAll = false
                }
            }
            .padding(2)
            .background(assistantControlFill,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 2) {
                Button {
                    showingWorkSettings.toggle()
                } label: {
                    PrototypeIcon(name: .settings, size: 14)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PrototypeShell.muted)
                .popover(isPresented: $showingWorkSettings, arrowEdge: .bottom) {
                    workAgentSettings
                }
                .help(PrototypeShell.text("Work settings", "Work 设置"))
                .accessibilityLabel(PrototypeShell.text("Work settings", "Work 设置"))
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
                .accessibilityLabel(PrototypeShell.text("Skills & MCP", "Skills 与 MCP"))
            }
            .padding(2)
            .background(assistantControlFill,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background { assistantChrome }
        .overlay(alignment: .bottom) { AiriLegacyHairline(color: assistantHairline) }
    }

    private func toolbarChip(_ label: String, active: Bool = false,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(Airi.captionFont)
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(active ? PrototypeShell.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .foregroundStyle(active ? PrototypeShell.ink : PrototypeShell.muted)
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(active ? assistantHairline : .clear, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    private func toggleInspector() {
        if workInspectorIsCompact {
            inspectorSheetPresented.toggle()
            return
        }
        guard let conversation = wsStore.activeConversation,
              let project = wsStore.activeProject else { return }
        wsStore.setInspectorOpen(!inspectorOpenFlag,
                                 conversationID: conversation.id,
                                 projectID: project.id)
        captureNavigation()
    }

    /// Dragging the inline inspector below its collapse threshold closes it,
    /// matching the existing toggle instead of leaving a 60pt sliver.
    private func closeWorkInspector() {
        guard let conversation = wsStore.activeConversation,
              let project = wsStore.activeProject else { return }
        wsStore.setInspectorOpen(false, conversationID: conversation.id, projectID: project.id)
        captureNavigation()
    }

    func showWorkInspector(tab: String? = nil) {
        if let tab { inspectorTab = tab }
        if workInspectorIsCompact {
            inspectorSheetPresented = true
        } else if let conversation = wsStore.activeConversation,
                  let project = wsStore.activeProject {
            wsStore.setInspectorOpen(true, conversationID: conversation.id, projectID: project.id)
            captureNavigation()
        }
    }

    /// `/new` and the toolbar: a fresh session in the active project.
    func startNewWorkConversation() {
        guard let project = wsStore.activeProject else {
            openWorkProjectPanel()
            return
        }
        startNewSession(in: project)
    }

    /// New session inside a specific project (sidebar plus). Session
    /// management, not a new task: the session starts empty and the caret
    /// lands in the composer.
    func startNewSession(in project: AssistantWorkspaceStore.Project) {
        wsStore.selectProject(project.id, in: wsStore.activeWorkspaceID)
        projectExpansion[project.id] = true
        let conversation = wsStore.newConversation(
            in: project, titled: PrototypeShell.text("New session", "新会话"))
        restoreWorkConfiguration(for: conversation.id)
        addWorkNotice("plus.circle", PrototypeShell.text(
            "New session in \(project.name). Describe the task below and press Enter.",
            "已在 \(project.name) 中新建会话，在下方描述任务后按回车即可。"))
        captureNavigation()
        focusChatComposer()
    }

    /// Another turn in the current session: focus the composer instead of
    /// opening a new session, so a follow-up stays in the same conversation.
    func focusWorkComposer(in project: AssistantWorkspaceStore.Project) {
        wsStore.selectProject(project.id, in: wsStore.activeWorkspaceID)
        if let conversation = wsStore.activeConversation {
            wsStore.mutateConversation(conversation.id, in: project.id) { $0.sendKind = "new" }
        }
        restoreWorkConfiguration(for: wsStore.activeConversation?.id)
        captureNavigation()
        focusChatComposer()
    }

    // MARK: Nav sidebar (原型 assistant-project-sidebar)

    var workspaceNav: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    ChipPicker(fixed: false, label: { AnyView(workspaceChip) },
                               items: wsStore.workspaces.map { workspace in
                        ChipPicker.Item(id: workspace.id, title: workspace.name,
                                        selected: workspace.id == wsStore.activeWorkspaceID)
                    }, onSelect: { id in
                        wsStore.selectWorkspace(id)
                    })
                    .frame(maxWidth: .infinity)

                    navPlusButton(PrototypeShell.text("New workspace", "新建工作区")) {
                        workspaceCreatorPresented = true
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)

                // Workspace aggregate: how many projects it isolates and how
                // many sessions they hold. Tasks live inside a session, so the
                // count here is sessions — Work navigates by session.
                let projects = wsStore.activeWorkspace?.projects ?? []
                let sessionCount = projects.reduce(0) { $0 + $1.conversations.count }
                Text(PrototypeShell.text(
                    "\(projects.count) projects · \(sessionCount) sessions",
                    "\(projects.count) 个项目 · \(sessionCount) 个会话"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                    .padding(.horizontal, 14)
                    .padding(.top, 4)

                navSectionHead(PrototypeShell.text("Projects", "项目")) {
                    openWorkProjectPanel()
                }
                ForEach(wsStore.activeWorkspace?.projects ?? []) { project in
                    projectSidebarRow(project)
                }

                directoryScope

                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    Text(PrototypeShell.text(
                        "Directories selected here are authorized for this project.",
                        "此处选择的目录已授权给当前项目。"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: openWorkProjectPanel) {
                        Text(PrototypeShell.text("Open another project", "打开其他项目"))
                            .font(Airi.captionFont)
                            .foregroundStyle(PrototypeShell.muted)
                    }
                    .buttonStyle(.plain)
                    Text(PrototypeShell.text("Workspace → projects → sessions",
                                             "Workspace → 项目 → 会话"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("assistant.workspace.navigation")
    }

    /// One project in the sidebar tree: workspace → project → sessions.
    /// The chevron is the disclosure, the row selects the project, the plus
    /// starts a session in that project. Tasks are never sibling rows: they
    /// belong to the session that produced them and render in its transcript.
    @ViewBuilder
    private func projectSidebarRow(_ project: AssistantWorkspaceStore.Project) -> some View {
        let isActive = project.id == wsStore.activeProject?.id
        let isExpanded = projectExpansion[project.id] ?? isActive
        let sessions = project.conversations
        let running = wsStore.projectTasks(in: project.id).filter { $0.status == .running }.count
        let showAll = expandedProjectSessionLists.contains(project.id)
        let visibleSessions = showAll ? sessions : Array(sessions.prefix(6))

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Button {
                    projectExpansion[project.id] = !isExpanded
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(Airi.caption2Font.weight(.semibold))
                        .foregroundStyle(PrototypeShell.muted)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(PrototypeShell.text("Show sessions", "显示会话"))
                .accessibilityLabel(Text(PrototypeShell.text(
                    isExpanded ? "Collapse project" : "Expand project",
                    isExpanded ? "收起项目" : "展开项目")))

                assistantAction("assistant.workspace.project.\(project.id)", action: {
                    wsStore.selectProject(project.id, in: wsStore.activeWorkspaceID)
                    projectExpansion[project.id] = true
                    restoreWorkConfiguration(for: wsStore.activeConversation?.id)
                }) {
                    HStack(spacing: 7) {
                        PrototypeIcon(name: .folder, size: 13)
                            .foregroundStyle(isActive ? Airi.primary : PrototypeShell.muted)
                        Text(project.name)
                            .font(Airi.captionFont.weight(isActive ? .medium : .regular))
                            .foregroundStyle(isActive ? PrototypeShell.ink : PrototypeShell.muted)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if running > 0 {
                            Circle().fill(Airi.warning).frame(width: 7, height: 7)
                        }
                        Text("\(sessions.count)")
                            .font(Airi.caption2Font)
                            .monospacedDigit()
                            .foregroundStyle(PrototypeShell.muted)
                            .help(PrototypeShell.text("\(sessions.count) sessions in this project",
                                                      "此项目有 \(sessions.count) 个会话"))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .padding(.trailing, 6)
                    .padding(.vertical, 7)
                    .background(
                        isActive ? Color.accentColor.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
                }

                Button {
                    startNewSession(in: project)
                } label: {
                    PrototypeIcon(name: .plus, size: 11)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PrototypeShell.muted)
                .help(PrototypeShell.text("New session in \(project.name)",
                                          "在 \(project.name) 中新建会话"))
                .accessibilityLabel(Text(PrototypeShell.text(
                    "New session in \(project.name)", "在 \(project.name) 中新建会话")))
            }
            .padding(.horizontal, 10)

            if isExpanded {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(visibleSessions) { conversation in
                        sessionSidebarRow(conversation, project: project, isActiveProject: isActive)
                    }
                    if sessions.count > 6 {
                        Button {
                            if showAll { expandedProjectSessionLists.remove(project.id) }
                            else { expandedProjectSessionLists.insert(project.id) }
                        } label: {
                            Text(showAll
                                 ? PrototypeShell.text("Show fewer", "收起")
                                 : PrototypeShell.text("+\(sessions.count - 6) more sessions",
                                                       "还有 \(sessions.count - 6) 个会话"))
                                .font(Airi.caption2Font)
                                .foregroundStyle(PrototypeShell.muted)
                                .padding(.leading, 8)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if sessions.isEmpty {
                        Text(PrototypeShell.text("No sessions yet", "暂无会话"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                            .padding(.leading, 8)
                            .padding(.vertical, 4)
                    }
                }
                .padding(.leading, 34)
                .padding(.trailing, 14)
                .padding(.bottom, 4)
            }
        }
    }

    /// One session under a project. The row selects the session — its tasks
    /// are the transcript's content, not siblings in the tree. Right-click
    /// renames or deletes the session (session management, like Chat history).
    private func sessionSidebarRow(_ conversation: AssistantWorkspaceStore.Conversation,
                                   project: AssistantWorkspaceStore.Project,
                                   isActiveProject: Bool) -> some View {
        let selected = isActiveProject && wsStore.activeConversation?.id == conversation.id
        let phase = wsStore.sessionPhase(for: conversation.id, in: project.id)
        let tasks = wsStore.sessionTasks(for: conversation, in: project.id)
        return Button {
            openWorkSession(conversation, in: project)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(sessionPhaseTint(phase))
                    .frame(width: 6, height: 6)
                Text(conversation.title)
                    .font(Airi.captionFont)
                    .foregroundStyle(selected ? PrototypeShell.ink : PrototypeShell.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(sessionPhaseLabel(phase))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.10) : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(PrototypeShell.text("Rename session…", "重命名会话…")) {
                beginRenameSession(conversation, in: project)
            }
            Button(PrototypeShell.text("Delete session", "删除会话"), role: .destructive) {
                workSessionDelete = WorkSessionRef(
                    projectID: project.id, sessionID: conversation.id, title: conversation.title)
            }
        }
        .help(PrototypeShell.text("\(tasks.count) tasks in this session",
                                  "此会话有 \(tasks.count) 个任务"))
        .accessibilityIdentifier("assistant.work.session.\(conversation.id)")
        .accessibilityLabel(Text(conversation.title))
        .accessibilityValue(Text(sessionPhaseLabel(phase)))
    }

    private func sessionPhaseTint(_ phase: AssistantWorkspaceStore.SessionPhase) -> Color {
        switch phase {
        case .draft: PrototypeShell.muted
        case .running: Airi.warning
        case .done: Airi.success
        case .attention: Airi.danger
        case .stopped: PrototypeShell.muted
        }
    }

    /// Bilingual label for the aggregate session state (the store enum is
    /// language-neutral so the sidebar can follow the UI language).
    private func sessionPhaseLabel(_ phase: AssistantWorkspaceStore.SessionPhase) -> String {
        switch phase {
        case .draft: PrototypeShell.text("Draft", "草稿")
        case .running: PrototypeShell.text("Running", "进行中")
        case .done: PrototypeShell.text("Done", "已完成")
        case .attention: PrototypeShell.text("Partial", "部分完成")
        case .stopped: PrototypeShell.text("Stopped", "已中断")
        }
    }

    /// Select a session: its project first (a session never leaves its
    /// project), then the conversation itself.
    func openWorkSession(_ conversation: AssistantWorkspaceStore.Conversation,
                         in project: AssistantWorkspaceStore.Project) {
        if wsStore.activeProject?.id != project.id {
            wsStore.selectProject(project.id, in: wsStore.activeWorkspaceID)
            projectExpansion[project.id] = true
        }
        wsStore.selectConversation(conversation.id)
        restoreWorkConfiguration(for: conversation.id)
        captureNavigation()
    }

    func beginRenameSession(_ conversation: AssistantWorkspaceStore.Conversation,
                            in project: AssistantWorkspaceStore.Project) {
        workSessionRenameDraft = conversation.title
        workSessionRename = WorkSessionRef(
            projectID: project.id, sessionID: conversation.id, title: conversation.title)
    }

    /// Select a task that may live in a different project conversation.
    func selectWorkTask(_ task: AssistantWorkspaceStore.WorkTask,
                        in project: AssistantWorkspaceStore.Project) {
        if wsStore.activeProject?.id != project.id {
            wsStore.selectProject(project.id, in: wsStore.activeWorkspaceID)
            projectExpansion[project.id] = true
        }
        wsStore.selectConversation(task.config.sessionID)
        guard let conversation = wsStore.activeConversation,
              conversation.id == task.config.sessionID else { return }
        wsStore.mutateConversation(conversation.id, in: project.id) {
            $0.selectedTaskID = task.id
        }
        restoreWorkConfiguration(for: conversation.id)
        captureNavigation()
    }

    private var workspaceChip: some View {
        HStack(spacing: 5) {
            Text(wsStore.activeWorkspace?.name ?? "")
                .font(Airi.footnoteFont.weight(.medium))
                .foregroundStyle(PrototypeShell.ink)
                .lineLimit(1)
            PrototypeIcon(name: .chevrondown, size: 10)
                .foregroundStyle(PrototypeShell.muted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(PrototypeShell.surface,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
        }
    }

    private func navSectionHead(_ label: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(label)
                .font(Airi.footnoteFont.weight(.semibold))
                .foregroundStyle(PrototypeShell.muted)
            Spacer(minLength: 0)
            navPlusButton(label, action: action)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func navPlusButton(_ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PrototypeIcon(name: .plus, size: 13)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .background(assistantComposerFill,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(PrototypeShell.muted)
        .help(help)
        .accessibilityLabel(Text(help))
    }

    /// 原型 assistant-project-scope（可折叠目录树）。
    @ViewBuilder
    private var directoryScope: some View {
        if let project = wsStore.activeProject {
            DisclosureGroup(isExpanded: Binding(
                get: { project.demoGrant ? true : directoriesOpenFallback },
                set: { directoriesOpenFallback = $0 })) {
                VStack(alignment: .leading, spacing: 4) {
            ForEach(project.authorizedRoots, id: \.self) { root in
                        HStack(spacing: 6) {
                            PrototypeIcon(name: .folder, size: 13)
                                .foregroundStyle(PrototypeShell.muted)
                            Text(root)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(PrototypeShell.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Button {
                                directoryRevocation = DirectoryRevocation(projectID: project.id, path: root)
                            } label: {
                                PrototypeIcon(name: .close, size: 11)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(PrototypeShell.muted)
                            .help(PrototypeShell.text("Remove directory access", "撤销目录权限"))
                            .accessibilityIdentifier("assistant.work.root.revoke.\(root)")
                        }
                    }
                    if project.authorizedRoots.isEmpty {
                        Text(PrototypeShell.text("No directory granted yet", "尚无目录授权"))
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                    }
                    Text(PrototypeShell.text("Access is limited to the selected directories and their subfolders.",
                                             "访问范围仅限所选目录及其子目录。"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                    Button(action: openWorkRootPanel) {
                        Text(PrototypeShell.text("Manage directory", "管理目录"))
                            .font(Airi.captionFont)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(PrototypeShell.surface,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .padding(.leading, 12)
            } label: {
                Text(PrototypeShell.text("Project directories · \(project.authorizedRoots.count)",
                                         "项目目录 · \(project.authorizedRoots.count)"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .font(Airi.captionFont)
            .padding(.horizontal, 14)
            .padding(.top, 10)
        }
    }

    // MARK: Center column

    private var workspaceCenter: some View {
        VStack(spacing: 0) {
            workspaceTitleRow
            let history = AssistantHistoryProjection.work(
                messages: wsStore.activeConversation?.messages ?? [], tasks: wsStore.tasks)
            AssistantHistoryScrollView(
                sessionID: "\(wsStore.activeProject?.id ?? "")/\(wsStore.activeConversation?.id ?? "")",
                coordinateSpace: "work-transcript-scroll", bottomID: "work-bottom",
                entries: history.entries, navigation: workTranscriptNavigation
            ) { height in
                VStack(spacing: 18) {
                    if let conversation = wsStore.activeConversation, let project = wsStore.activeProject {
                        let inspected = wsStore.inspectedTask(for: conversation, in: project.id)
                        if project.authorizedRoots.isEmpty && inspected == nil {
                            workspaceBlocked
                        } else if inspected == nil {
                            workspaceIntro
                        }
                        ForEach(conversation.messages) { message in
                            let anchor = AssistantHistoryProjection.workAnchor(message.id)
                            workspaceMessage(message, conversation: conversation, project: project)
                                .id(anchor)
                                .modifier(AssistantHistoryRowMarker(id: anchor,
                                    entryID: history.rowEntries[anchor], coordinateSpace: "work-transcript-scroll"))
                                .overlay {
                                    if workTranscriptNavigation.highlightedID == anchor {
                                        RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                                            .strokeBorder(Color.accentColor, lineWidth: 2)
                                            .allowsHitTesting(false)
                                    }
                                }
                        }
                    } else {
                        workspaceProjectLanding
                    }
                    ForEach(activeWorkNotices) { item in
                        noticeCard(item)
                    }
                    Color.clear.frame(height: 1).id("work-bottom")
                }
                .frame(maxWidth: assistantColumnWidth)
                .frame(minHeight: max(0, height - 40), alignment: .top)
                .frame(maxWidth: .infinity)
                .padding(20)
            }
            Rectangle().fill(assistantHairline).frame(height: 1).allowsHitTesting(false)
            if let conversation = wsStore.activeConversation,
               let project = wsStore.activeProject {
                let tasks = wsStore.sessionTasks(for: conversation, in: project.id)
                if !tasks.isEmpty {
                    WorkCapsuleHeader(
                        summary: WorkCapsuleReducer.summarize(
                            tasks: tasks, awaitingTaskIDs: wsStore.awaitingUserTaskIDs,
                            focusID: conversation.selectedTaskID),
                        tasks: tasks,
                        awaitingTaskIDs: wsStore.awaitingUserTaskIDs,
                        actions: { task in
                            taskCapsuleActions(task: task, conversation: conversation, project: project)
                        },
                        onSelect: { selectWorkTask($0, in: project) },
                        onShowDetails: { task in
                            selectWorkTask(task, in: project)
                            showWorkInspector(tab: "progress")
                        },
                        onShowChanges: { task in
                            selectWorkTask(task, in: project)
                            showWorkInspector(tab: "changes")
                        },
                        onShowDirectory: { showWorkInspector(tab: "tasks") })
                        .frame(maxWidth: assistantColumnWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                }
            }
            workspaceComposer
        }
    }

    private var workspaceProjectLanding: some View {
        VStack(spacing: 12) {
            PrototypeIcon(name: .folder, size: 28)
                .foregroundStyle(PrototypeShell.muted)
            Text(PrototypeShell.text("Open a project to start coding", "打开项目以开始编码"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(PrototypeShell.ink)
            Text(PrototypeShell.text("Work runs in a real folder you choose.", "Work 将在你选择的真实文件夹中运行。"))
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.muted)
            Button(action: openWorkProjectPanel) {
                Label(PrototypeShell.text("Open Project", "打开项目"), systemImage: "folder.badge.plus")
                    .font(Airi.footnoteFont.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(Airi.actionBlue, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var workspaceTitleRow: some View {
        let conversation = wsStore.activeConversation
        let project = wsStore.activeProject
        // The session is the title; its latest task only drives the capsule
        // and inspector. Tasks are turns inside the session, not the header.
        let phase = conversation.flatMap { conversation in
            project.map { wsStore.sessionPhase(for: conversation.id, in: $0.id) }
        }
        let sessionTaskCount = conversation.flatMap { conversation in
            project.map { wsStore.sessionTasks(for: conversation, in: $0.id).count }
        } ?? 0
        let title = conversation?.title
            ?? project?.name
            ?? PrototypeShell.text("New project session", "新项目会话")
        // Workspace → project, so the container hierarchy is visible even when
        // the sidebar is collapsed.
        let crumb = [wsStore.activeWorkspace?.name, project?.name]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " › ")
        let statusText: String
        if let phase {
            let taskWord = PrototypeShell.text("\(sessionTaskCount) tasks",
                                               "\(sessionTaskCount) 个任务")
            statusText = "\(sessionPhaseLabel(phase)) · \(taskWord)"
        } else {
            statusText = PrototypeShell.text("No session", "无会话")
        }
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Airi.emphasisFont)
                    .foregroundStyle(PrototypeShell.ink)
                    .lineLimit(1)
                Text("\(crumb) · \(workProviderOption(currentWorkConfiguration).label) · \(currentWorkConfiguration.model) · \(PrototypeShell.text("Provider default", "服务商默认"))")
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(statusText)
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func badgeFill(_ kind: String) -> Color {
        switch kind {
        case "success": Airi.success.opacity(0.15)
        case "warning": Airi.warning.opacity(0.18)
        case "danger": Airi.danger.opacity(0.15)
        default: PrototypeShell.muted.opacity(0.12)
        }
    }

    private func badgeText(_ kind: String) -> Color {
        switch kind {
        case "success": Airi.successStrong
        case "warning": Airi.warningStrong
        case "danger": PrototypeShell.danger
        default: PrototypeShell.muted
        }
    }

    /// 原型 assistant-workspace-intro。
    private var workspaceIntro: some View {
        VStack(spacing: 10) {
            Text(PrototypeShell.text("Start a session in the project", "在项目中开始会话"))
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(PrototypeShell.ink)
            Text(PrototypeShell.text("Every session keeps its own transcript; the tasks inside it run one after another.",
                                     "每个会话都有自己的对话记录，其中的任务按顺序执行。"))
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.muted)
                .multilineTextAlignment(.center)
            Text(PrototypeShell.text(
                "A workspace holds several projects, and each project can hold as many sessions as you need.",
                "一个 Workspace 可以包含多个项目；每个项目都可以创建任意多个会话。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 8) {
                ForEach([PrototypeShell.text("Implement project search", "实现项目搜索"),
                         PrototypeShell.text("Fix a failing test", "修复一个测试失败"),
                         PrototypeShell.text("Review the entry file", "检查项目入口文件")], id: \.self) { prompt in
                    Button {
                        setWorkDraft(prompt)
                        focusChatComposer()
                    } label: {
                        HStack(spacing: 14) {
                            Text(prompt)
                                .font(Airi.footnoteFont)
                                .foregroundStyle(PrototypeShell.ink)
                            PrototypeIcon(name: .arrow, size: 13)
                                .foregroundStyle(PrototypeShell.muted)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(PrototypeShell.surface,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    /// 原型 assistant-workspace-blocked（无授权目录）。
    private var workspaceBlocked: some View {
        VStack(spacing: 8) {
            PrototypeIcon(name: .folder, size: 24)
                .foregroundStyle(PrototypeShell.muted)
            Text(PrototypeShell.text("Add a directory to this project", "为此项目加入目录"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(PrototypeShell.ink)
            Text(PrototypeShell.text("After granting a directory you can start sessions in this project.",
                                     "加入目录并授权后，可在此项目创建多个会话。"))
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.muted)
            Button(action: openWorkRootPanel) {
                Text(PrototypeShell.text("Add directory", "加入目录"))
                    .font(Airi.footnoteFont.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .background(Airi.actionBlue, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    /// 分析（思维链）：模型动手前的判断。工具调用留在检查器里——这里只放
    /// 思考，读者先看到「为什么」，再看结果。
    private func analysisBlock(_ reasoning: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "lightbulb")
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                Text(PrototypeShell.text("Analysis", "分析"))
                    .font(Airi.caption2Font.weight(.semibold))
                    .foregroundStyle(PrototypeShell.muted)
                Spacer(minLength: 0)
            }
            Markdown(reasoning.joined(separator: "\n\n"))
                .markdownTheme(.airiChat)
                .markdownTextStyle {
                    FontSize(12)
                    ForegroundColor(PrototypeShell.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PrototypeShell.muted.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// 一步的结果。`detail` 是模型给的 markdown，必须按 markdown 渲染：直接
    /// Text 会原样吐出 `**…**` 和反引号。
    private func stepBlock(_ step: AssistantWorkspaceStore.Step, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                stepStatusGlyph(step.status, index: index)
                Text("\(step.label) · \(step.status.label)")
                    .font(Airi.captionFont.weight(.medium))
                    .foregroundStyle(PrototypeShell.ink)
                Spacer(minLength: 0)
            }
            if !step.detail.isEmpty {
                Markdown(step.detail)
                    .markdownTheme(.airiChat)
                    .markdownTextStyle {
                        FontSize(12)
                        ForegroundColor(PrototypeShell.ink.opacity(0.86))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 26)
            }
        }
    }

    private func stepStatusGlyph(_ status: AssistantWorkspaceStore.StepStatus, index: Int) -> some View {
        Group {
            if status == .success {
                PrototypeIcon(name: .check, size: 11)
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Airi.success))
            } else {
                Text("\(index + 1)")
                    .font(Airi.caption2Font.weight(.semibold))
                    .foregroundStyle(status == .running ? .white : PrototypeShell.muted)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(status == .running
                                              ? AnyShapeStyle(Airi.primary)
                                              : AnyShapeStyle(PrototypeShell.muted.opacity(0.15))))
            }
        }
    }

    private func stepDotColor(_ status: AssistantWorkspaceStore.StepStatus) -> Color {
        switch status {
        case .success: Airi.success
        case .running: Airi.primary
        case .failed: Airi.danger
        case .paused: Airi.warning
        case .pending: PrototypeShell.muted.opacity(0.4)
        case .cancelled: PrototypeShell.muted.opacity(0.25)
        }
    }

    @ViewBuilder
    private func taskCapsuleActions(task: AssistantWorkspaceStore.WorkTask,
                                    conversation: AssistantWorkspaceStore.Conversation,
                                    project: AssistantWorkspaceStore.Project) -> some View {
        switch task.status {
        case .running, .pending, .paused:
            capsuleAction(PrototypeShell.text("Cancel", "取消"), primary: false) {
                wsStore.cancelTask(task.id)
            }
        case .partial, .interrupted, .cancelled:
            if task.scopeRevoked {
                EmptyView()
            } else {
                capsuleAction(PrototypeShell.text("Run again", "重新运行"), primary: true) {
                    rerunWork(task, conversation: conversation, project: project)
                }
            }
        default:
            EmptyView()
        }
    }

    private func rerunWork(_ task: AssistantWorkspaceStore.WorkTask,
                           conversation: AssistantWorkspaceStore.Conversation,
                           project: AssistantWorkspaceStore.Project) {
        let currentAttachments = conversation.attachments
        do {
            _ = try wsStore.submitWork(
                prompt: task.prompt,
                conversationID: conversation.id,
                projectID: project.id,
                workspaceID: wsStore.activeWorkspaceID,
                attachments: task.attachmentRefs,
                configuration: task.config.workConfiguration,
                selection: conversation.capabilitySelection)
            wsStore.mutateConversation(conversation.id, in: project.id) {
                $0.attachments = currentAttachments
            }
            captureNavigation()
        } catch {
            addWorkNotice("exclamationmark.triangle", error.localizedDescription)
        }
    }

    private func capsuleAction(_ label: String, primary: Bool,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(Airi.captionFont)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundStyle(primary ? .white : PrototypeShell.ink)
                .background(primary ? AnyShapeStyle(Airi.actionBlue)
                                    : AnyShapeStyle(PrototypeShell.canvas),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// 时间线消息 + transcript 任务进程（对照参考图的紧凑行内样式）。
    @ViewBuilder
    private func workspaceMessage(_ message: AssistantWorkspaceStore.Message,
                                  conversation: AssistantWorkspaceStore.Conversation,
                                  project: AssistantWorkspaceStore.Project) -> some View {
        if let taskID = message.taskID,
           let task = wsStore.tasks.first(where: { $0.id == taskID }) {
            // 合并取舍：保留本地的 transcript 样式（正文分段 + 紧凑工具行 + 内联
            // diff），同时把远端新的 workProcessDisclosure 折叠行挂进它的 footer，
            // 执行过程仍可展开查看原始轨迹。
            WorkTranscriptTaskView(task: task, footer: workProcessDisclosure(task))
        } else {
            // 角色由气泡颜色区分，不再额外显示「你 / Moppet」标签。
            Text(message.text)
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(message.role == "user"
                            ? AnyShapeStyle(Color.accentColor.opacity(0.10))
                            : AnyShapeStyle(PrototypeShell.surface.opacity(0.8)),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    /// 执行过程：模型**怎么想的**（思维链）+ 计划 + 步骤。
    ///
    /// 这里曾经写的是模型的最终答案（`snapshot.text`），于是「执行过程」变成了
    /// 结论的第二个副本，读者看不到推理。现在正文只进「结果」，这一行收的是
    /// 思考；折叠态就把第一句思考摆在标题旁边，展开才铺全文。
    /// 工具轨迹不在这里：它和 Chat 共用同一张活动卡（见 `WorkTranscriptTaskView`）。
    /// Chat never renders this — only the Work transcript does.
    @ViewBuilder
    private func workProcessDisclosure(_ task: AssistantWorkspaceStore.WorkTask) -> some View {
        let planSteps = task.plan.steps
        let steps = task.steps
        let reasoning = task.reasoning
        if !planSteps.isEmpty || !steps.isEmpty || !reasoning.isEmpty {
            let expanded = expandedWorkProcess.contains(task.id)
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    if expanded { expandedWorkProcess.remove(task.id) }
                    else { expandedWorkProcess.insert(task.id) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(Airi.caption2Font.weight(.semibold))
                            .foregroundStyle(PrototypeShell.muted)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(PrototypeShell.text("Execution log", "执行过程"))
                                    .font(Airi.captionFont.weight(.medium))
                                    .foregroundStyle(PrototypeShell.ink)
                                Text(processSummary(steps: steps.count, plan: planSteps.count))
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(PrototypeShell.muted)
                                // 折叠态也要能看出这一步到底跑没跑：任务状态直接跟在
                                // 步数后面，运行中显示转圈，完成/失败用对应颜色区分。
                                WorkTaskStatusBadge(status: task.status)
                            }
                            // 折叠态也给一句「它在想什么」：标题行不能只报数字。
                            if let preview = Self.reasoningPreview(reasoning) {
                                Text(preview)
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(PrototypeShell.muted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(PrototypeShell.text("Execution log", "执行过程")))
                .accessibilityHint(Text(PrototypeShell.text(
                    "Show or hide the step details for this task",
                    "展开或收起此任务的步骤详情")))
                .accessibilityValue(Text(processSummary(steps: steps.count, plan: planSteps.count)))

                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        // 思考放在最前面：读者先看「为什么这么做」，再看步骤。
                        if !reasoning.isEmpty {
                            processGroupTitle(PrototypeShell.text("Reasoning", "思考"))
                            Markdown(reasoning.joined(separator: "\n\n"))
                                .markdownTheme(.airiChat)
                                .markdownTextStyle {
                                    FontSize(11)
                                    ForegroundColor(PrototypeShell.ink.opacity(0.86))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        if !planSteps.isEmpty {
                            processGroupTitle(PrototypeShell.text("Plan", "计划"))
                            ForEach(planSteps) { step in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: planSymbol(step.status))
                                        .font(Airi.caption2Font)
                                        .foregroundStyle(planTint(step.status))
                                        .frame(width: 14)
                                    Text(step.step)
                                        .font(Airi.captionFont)
                                        .foregroundStyle(PrototypeShell.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        if !steps.isEmpty {
                            processGroupTitle(PrototypeShell.text("Steps", "步骤"))
                            ForEach(Array(steps.enumerated()), id: \.element.id) { offset, step in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: stepSymbol(step.status))
                                        .font(Airi.caption2Font)
                                        .foregroundStyle(stepTint(step.status))
                                        .frame(width: 14)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(offset + 1). \(step.label)")
                                            .font(Airi.captionFont.weight(.medium))
                                            .foregroundStyle(PrototypeShell.ink)
                                        // 步骤详情是模型给的 markdown：直接 Text 会
                                        // 原样吐出 `**…**` 和反引号。
                                        Markdown(step.detail)
                                            .markdownTheme(.airiChat)
                                            .markdownTextStyle {
                                                FontSize(10)
                                                ForegroundColor(PrototypeShell.muted)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
            .background(PrototypeShell.canvas.opacity(assistantUsesOpaqueSurfaces ? 1 : 0.55),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(assistantHairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    /// 折叠态的一句思考：取第一条非空思考的首行，去掉 markdown 记号。
    static func reasoningPreview(_ reasoning: [String], limit: Int = 80) -> String? {
        for note in reasoning {
            let line = note
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.hasPrefix("```") }
            guard var line else { continue }
            line = line.replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "#>*-_ "))
            guard !line.isEmpty else { continue }
            return line.count > limit ? String(line.prefix(limit)) + "…" : line
        }
        return nil
    }

    private func processSummary(steps: Int, plan: Int) -> String {
        var parts: [String] = []
        if plan > 0 { parts.append(PrototypeShell.text("\(plan) planned", "\(plan) 项计划")) }
        if steps > 0 { parts.append(PrototypeShell.text("\(steps) steps", "\(steps) 步")) }
        return parts.joined(separator: " · ")
    }

    private func processGroupTitle(_ text: String) -> some View {
        Text(text)
            .font(Airi.caption2Font.weight(.semibold))
            .foregroundStyle(PrototypeShell.muted)
            .padding(.top, 2)
    }

    private func stepSymbol(_ status: AssistantWorkspaceStore.StepStatus) -> String {
        switch status {
        case .success: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "stop.circle.fill"
        case .running: "arrow.triangle.2.circlepath"
        case .paused: "pause.circle.fill"
        case .pending: "circle"
        }
    }

    private func stepTint(_ status: AssistantWorkspaceStore.StepStatus) -> Color {
        switch status {
        case .success: Airi.success
        case .failed: Airi.danger
        case .cancelled, .pending, .paused: PrototypeShell.muted
        case .running: Airi.warning
        }
    }

    private func planSymbol(_ status: String) -> String {
        switch status {
        case "completed": "checkmark.circle.fill"
        case "in_progress": "arrow.right.circle.fill"
        default: "circle"
        }
    }

    private func planTint(_ status: String) -> Color {
        switch status {
        case "completed": Airi.success
        case "in_progress": Airi.warning
        default: PrototypeShell.muted
        }
    }

    // MARK: Work project access and attachments

    func setWorkDraft(_ value: String) {
        guard let conversation = wsStore.activeConversation,
              let project = wsStore.activeProject else { return }
        wsStore.mutateConversation(conversation.id, in: project.id) { $0.draft = value }
        captureNavigation()
    }

    func openWorkProjectPanel() {
        let panel = NSOpenPanel()
        panel.title = PrototypeShell.text("Open project folder", "打开项目文件夹")
        panel.message = PrototypeShell.text(
            "Choose a real directory to authorize for Work.",
            "选择一个真实目录并授权给 Work。")
        panel.prompt = PrototypeShell.text("Open Project", "打开项目")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            _ = try wsStore.openProject(at: url, in: wsStore.activeWorkspaceID.isEmpty
                                        ? nil : wsStore.activeWorkspaceID)
            captureNavigation()
        } catch {
            addWorkNotice("exclamationmark.triangle", error.localizedDescription)
        }
    }

    func openWorkRootPanel() {
        guard let project = wsStore.activeProject else { return }
        let panel = NSOpenPanel()
        panel.title = PrototypeShell.text("Add project folder", "添加项目目录")
        panel.message = PrototypeShell.text(
            "Choose an existing directory to add as a Work root.",
            "选择一个现有目录作为 Work 项目根目录。")
        panel.prompt = PrototypeShell.text("Add Folder", "添加目录")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try wsStore.addRoot(at: url, to: project.id)
            captureNavigation()
        } catch {
            addWorkNotice("exclamationmark.triangle", error.localizedDescription)
        }
    }

    func pickWorkImageAttachment() {
        guard let conversation = wsStore.activeConversation,
              let project = wsStore.activeProject,
              conversation.attachments.count < 4 else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let additions = panel.urls.compactMap(AssistantWorkAttachment.init(fileURL:))
        wsStore.mutateConversation(conversation.id, in: project.id) { value in
            value.attachments = Array((value.attachments + additions).prefix(4))
        }
        captureNavigation()
    }

    // MARK: Composer (workspace)

    private func workAttachmentChips(_ values: [AssistantWorkAttachment]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(values) { attachment in
                    HStack(spacing: 6) {
                        PrototypeIcon(name: .file, size: 12)
                            .foregroundStyle(PrototypeShell.muted)
                        Text(attachment.name)
                            .font(Airi.captionFont)
                            .lineLimit(1)
                        Button {
                            guard let conversation = wsStore.activeConversation,
                                  let project = wsStore.activeProject else { return }
                            wsStore.mutateConversation(conversation.id, in: project.id) {
                                $0.attachments.removeAll { $0.id == attachment.id }
                            }
                        } label: {
                            PrototypeIcon(name: .close, size: 10)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(PrototypeShell.muted)
                        .accessibilityLabel(Text(PrototypeShell.text("Remove attachment", "移除附件")))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(PrototypeShell.canvas, in: Capsule())
                }
            }
        }
    }

    private var workspaceComposer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !workspaceComposerHint.isEmpty {
                assistantComposerHint(
                    workspaceComposerHint,
                    warning: wsStore.activeProject?.authorizedRoots.isEmpty ?? false)
            }
            workspaceComposerOptions
            VStack(alignment: .leading, spacing: 0) {
                if !slashMatches.isEmpty {
                    slashPalette(workspaceMode: true)
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                }
                if let attachments = wsStore.activeConversation?.attachments, !attachments.isEmpty {
                    workAttachmentChips(attachments)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                assistantComposerField(
                    PrototypeShell.text("Describe a coding task…", "描述编码任务…"),
                    text: Binding(
                        get: { wsStore.activeConversation?.draft ?? "" },
                        set: { setWorkDraft($0) }),
                    lines: 2...6,
                    accessibility: PrototypeShell.text("Task description", "任务描述"),
                    onSend: sendWork)
                workspaceComposerActions
            }
            .assistantComposerSurface(focused: inputFocused,
                                      fill: assistantComposerFill,
                                      border: assistantComposerBorder,
                                      radius: assistantComposerRadius)
            // Same as the chat composer: the card's height changes when the
            // slash palette or a chip appears, and glass must grow through the
            // system animation rather than snap.
            .animation(Airi.panel(reduceMotion), value: slashMatches.count)
            .animation(Airi.panel(reduceMotion), value: wsStore.activeConversation?.attachments.count)
        }
        .frame(maxWidth: assistantColumnWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    /// Project pickers sit above the card; the field keeps the full card so it
    /// reads as the writing surface.
    private var workspaceComposerOptions: some View {
        HStack(spacing: 2) {
            workModelMenu
            workAddFolderButton
            composerToolbarDivider
            workspaceSkillMenu
            manageCapabilitiesButton
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(assistantControlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var workspaceSkillMenu: some View {
        Button {
            workSkillsPresented = true
        } label: {
            HStack(spacing: 4) {
                PrototypeIcon(name: .code, size: 12)
                    .foregroundStyle(PrototypeShell.muted)
                Text("Skills / MCP")
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.ink)
                    .lineLimit(1)
                PrototypeIcon(name: .chevrondown, size: 10)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $workSkillsPresented, arrowEdge: .bottom) {
            if let project = wsStore.activeProject {
                ScrollView {
                    inspectorSkillPolicyContent(project: project)
                        .padding(14)
                }
                .frame(width: 380)
                .frame(maxHeight: 480)
                .background(PrototypeShell.surface)
            }
        }
        .disabled(wsStore.activeConversation == nil || wsStore.activeProject == nil)
        .help(PrototypeShell.text("Configure automatic Skill and MCP loading for new tasks",
                                  "设置新任务自动加载的 Skill 与 MCP"))
        .accessibilityLabel(PrototypeShell.text("Project Skill and MCP policy", "项目 Skill 与 MCP 策略"))
    }

    private var workspaceComposerActions: some View {
        HStack(spacing: 2) {
            Button {
                if let project = wsStore.activeProject {
                    focusWorkComposer(in: project)
                }
            } label: {
                PrototypeIcon(name: .plus, size: 13)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(PrototypeShell.muted)
            .disabled(wsStore.activeProject == nil)
            .help(PrototypeShell.text("New task in this session", "在此会话中新建任务"))
            .accessibilityLabel(Text(PrototypeShell.text("New task", "新建任务")))
            .accessibilityHint(Text(PrototypeShell.text(
                "Starts a new task in the current session.", "在当前会话中新建任务。")))
            Spacer(minLength: 8)
            AssistantComposerIconButton(
                systemName: "paperclip",
                help: L("Attach image (or drag & drop / paste)"),
                accessibilityLabel: PrototypeShell.text("Attach image", "添加图片")) {
                pickWorkImageAttachment()
            }
            .disabled((wsStore.activeConversation?.attachments.count ?? 0) >= 4)
            workspaceSendButton
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private var workspaceSendButton: some View {
        assistantAction("assistant.workspace.send", action: sendWork) {
            AssistantComposerSendGlyph(enabled: canSendWork)
        }
        .buttonStyle(.plain)
        .disabled(!canSendWork)
        .help(canSendWork
              ? PrototypeShell.text("Send project task", "发送项目任务")
              : PrototypeShell.text("Choose a project folder and write a task first.",
                                    "先选择项目目录并输入任务。"))
        .accessibilityLabel(Text(PrototypeShell.text("Send project task", "发送项目任务")))
        .accessibilityHint(canSendWork ? "" : PrototypeShell.text("Disabled until a folder and task exist",
                                                                  "选择目录并输入任务后才可发送"))
    }

    private var workspaceComposerHint: String {
        guard let project = wsStore.activeProject else { return "" }
        if project.authorizedRoots.isEmpty {
            return PrototypeShell.text("Add and authorize a directory for this project first.",
                                       "请先为此项目加入目录并授权。")
        }
        return PrototypeShell.text("Work will use the selected project directory.",
                                   "Work 将使用所选项目目录。")
    }

    // MARK: Inspector (原型 renderWorkspaceInspector)

    private var workspaceInspector: some View {
        Group {
            if let conversation = wsStore.activeConversation, let project = wsStore.activeProject {
                let task = wsStore.inspectedTask(for: conversation, in: project.id)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text(PrototypeShell.text("Inspector", "检查器"))
                            .font(Airi.captionFont.weight(.semibold))
                            .foregroundStyle(PrototypeShell.ink)
                        Spacer(minLength: 0)
                        Button {
                            toggleInspector()
                        } label: {
                            PrototypeIcon(name: .close, size: 12)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(PrototypeShell.muted)
                        .help(PrototypeShell.text("Close inspector", "关闭检查器"))
                    }
                    .padding(12)
                    if let task {
                        Text(task.metadata)
                            .font(Airi.caption2Font)
                            .foregroundStyle(PrototypeShell.muted)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                            .lineLimit(2)
                    } else {
                        Text(project.name)
                            .font(Airi.captionFont.weight(.medium))
                            .foregroundStyle(PrototypeShell.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 8)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            inspectorTabButton("tasks", PrototypeShell.text("Tasks", "任务"))
                            if task != nil {
                                inspectorTabButton("progress", PrototypeShell.text("Details", "详情"))
                                inspectorTabButton("changes", PrototypeShell.text("Changes", "变更"))
                                inspectorTabButton("terminal", PrototypeShell.text("Terminal", "终端"))
                                inspectorTabButton("files", PrototypeShell.text("Files", "文件"))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    ScrollView {
                        Group {
                            if inspectorTab == "tasks" {
                                WorkTaskDirectory(
                                    tasks: wsStore.sessionTasks(for: conversation, in: project.id),
                                    selectedTaskID: conversation.selectedTaskID,
                                    awaitingTaskIDs: wsStore.awaitingUserTaskIDs,
                                    actions: { task in
                                        taskCapsuleActions(task: task, conversation: conversation, project: project)
                                    },
                                    onSelect: { selectWorkTask($0, in: project) },
                                    onShowDetails: { task in
                                        selectWorkTask(task, in: project)
                                        showWorkInspector(tab: "progress")
                                    })
                            } else if inspectorTab == "progress", let task {
                                VStack(alignment: .leading, spacing: 14) {
                                    Text(task.title)
                                        .font(.system(size: 14, weight: .semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                    HStack {
                                        Text(task.status.label).foregroundStyle(PrototypeShell.muted)
                                        Spacer()
                                        taskCapsuleActions(task: task, conversation: conversation, project: project)
                                    }
                                    .font(Airi.captionFont)
                                    if !task.reasoning.isEmpty { analysisBlock(task.reasoning) }
                                    ForEach(Array(task.steps.enumerated()), id: \.element.id) { index, step in
                                        stepBlock(step, index: index)
                                    }
                                    if !task.response.isEmpty {
                                        Divider()
                                        Markdown(task.response)
                                            .markdownTheme(.airiChat)
                                            .textSelection(.enabled)
                                    }
                                }
                            } else if let task {
                                inspectorContent(task: task)
                            } else {
                                Text(PrototypeShell.text(
                                    "Select a task to view its changes, terminal and authorization snapshot.",
                                    "选择任务后即可查看变更、终端和授权快照。"))
                                    .font(Airi.captionFont)
                                    .foregroundStyle(PrototypeShell.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                }
                .background(PrototypeShell.chrome.opacity(assistantUsesOpaqueSurfaces ? 1 : 0.5))
            }
        }
    }

    private func inspectorTabButton(_ id: String, _ label: String) -> some View {
        Button {
            inspectorTab = id
        } label: {
            Text(label)
                .font(Airi.captionFont)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(inspectorTab == id ? PrototypeShell.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .foregroundStyle(inspectorTab == id ? PrototypeShell.ink : PrototypeShell.muted)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(inspectorTab == id ? [.isSelected] : [])
    }

    /// Offscreen probe entry for the real composer policy content; call only from DEBUG fixtures.
    func debugProjectSkillPolicyFixture(project: AssistantWorkspaceStore.Project) -> some View {
        inspectorSkillPolicyContent(project: project)
        .padding(16)
        .frame(width: 380, alignment: .topLeading)
        .background(PrototypeShell.chrome,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func inspectorSkillPolicyContent(project: AssistantWorkspaceStore.Project) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skills / MCP")
                .font(Airi.bodyFont.weight(.semibold))
                .foregroundStyle(PrototypeShell.ink)
            Text(PrototypeShell.text(
                "Enabled by default. Turn off anything you don't need for this project. Changes apply to new tasks.",
                "默认全部启用，关闭此项目不需要的项即可。更改对新任务生效。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .fixedSize(horizontal: false, vertical: true)

            if skills.skills.isEmpty && mcp.servers.isEmpty {
                Text(PrototypeShell.text("No Skills or MCP servers yet.", "暂无 Skill 或 MCP。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                    .padding(.vertical, 6)
            }
            VStack(spacing: 0) {
                ForEach(skills.skills, id: \.id) { skill in
                    inspectorSkillRow(skill, project: project)
                }
                ForEach(mcp.servers) { server in
                    workspaceMCPPolicyRow(server, project: project)
                }
            }
        }
        .padding(.top, 2)
    }

    private func workspaceMCPPolicyRow(_ server: MCPServerEntry,
                                       project: AssistantWorkspaceStore.Project) -> some View {
        let id = AssistantWorkspaceStore.SkillPolicy.mcpID(server.id)
        return capabilityToggle(
            name: server.name, detail: "MCP · \(server.transport.rawValue.uppercased())",
            enabled: Binding(
                get: { project.skillPolicy.permits(id) },
                set: { saveWorkCapabilityEnabled($0, id: id, project: project) }))
    }

    private func inspectorSkillRow(_ skill: AssistantSkill,
                                   project: AssistantWorkspaceStore.Project) -> some View {
        let eligible = skill.enabled && skill.allowed(inWorkspace: true)
        let detail: String
        if !skill.enabled {
            detail = PrototypeShell.text("Disabled in the Skill library", "已在 Skill 库停用")
        } else if !skill.allowed(inWorkspace: true) {
            detail = PrototypeShell.text("Not available in Work", "不适用于 Work")
        } else {
            detail = skills.isBuiltin(skill.id)
                ? PrototypeShell.text("Skill · Built-in", "Skill · 内置") : "Skill"
        }
        return capabilityToggle(
            name: skill.name, detail: detail,
            enabled: Binding(
                get: { eligible && project.skillPolicy.permits(skill.id) },
                set: { saveWorkCapabilityEnabled($0, id: skill.id, project: project) }))
            .disabled(!eligible)
    }

    /// Shared by the Work project policy and the Chat capability panel.
    @ViewBuilder
    func capabilityToggle(name: String, detail: String,
                          enabled: Binding<Bool>) -> some View {
        let label = VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .font(Airi.bodyFont.weight(.medium))
                .foregroundStyle(PrototypeShell.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if ProbeRendering.enabled {
            // Offscreen cacheDisplay does not paint the Glass NSSwitch's ON fill.
            HStack(spacing: 8) {
                label
                ProbeSwitch(isOn: enabled.wrappedValue, tint: Airi.successStrong)
            }
            .padding(.vertical, 9)
            .accessibilityLabel(Text("\(name) · \(detail)"))
        } else {
            Toggle(isOn: enabled) { label }
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(Airi.successStrong)
                .padding(.vertical, 9)
                .accessibilityLabel(Text("\(name) · \(detail)"))
        }
    }

    private func saveWorkCapabilityEnabled(_ enabled: Bool, id: String,
                                          project: AssistantWorkspaceStore.Project) {
        let knownIDs = Set(skills.skills.map(\.id)).union(
            mcp.servers.map { AssistantWorkspaceStore.SkillPolicy.mcpID($0.id) })
        do {
            try wsStore.setCapabilityEnabled(projectID: project.id, id: id,
                                             enabled: enabled, knownIDs: knownIDs)
            captureNavigation()
        } catch {
            addWorkNotice("exclamationmark.triangle", error.localizedDescription)
        }
    }

    @ViewBuilder
    private func inspectorContent(task: AssistantWorkspaceStore.WorkTask) -> some View {
        switch inspectorTab {
        case "terminal":
            VStack(alignment: .leading, spacing: 6) {
                Text(PrototypeShell.text("Tool activity · \(task.id)", "工具活动 · \(task.id)"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                if task.toolRecords.isEmpty {
                    Text(PrototypeShell.text("No tool activity yet.", "暂无工具活动。"))
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                ForEach(task.toolRecords) { record in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.command ?? record.name)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(PrototypeShell.ink)
                        if !record.output.isEmpty {
                            Text(record.output)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(record.isError ? PrototypeShell.danger : PrototypeShell.ink)
                                .textSelection(.enabled)
                        }
                        if let exitCode = record.exitCode {
                            Text("Exit \(exitCode)")
                                .font(Airi.caption2Font)
                                .foregroundStyle(record.isError ? PrototypeShell.danger : PrototypeShell.muted)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        case "files":
            VStack(alignment: .leading, spacing: 6) {
                Text(PrototypeShell.text("Project authorization snapshot at submit", "提交时的项目授权快照"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                ForEach(task.snapshotRoots, id: \.self) { root in
                    HStack(spacing: 6) {
                        PrototypeIcon(name: .folder, size: 13)
                            .foregroundStyle(PrototypeShell.muted)
                        Text(root)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(PrototypeShell.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if let snapshotNote = task.changeSnapshotNote {
                    Text(snapshotNote)
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                if task.changedFiles.isEmpty {
                    Text(PrototypeShell.text("No changed files recorded.", "尚无文件变更记录。"))
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                ForEach(task.changedFiles, id: \.path) { change in
                    fileRow(change.path, note: PrototypeShell.text("Changed", "已修改"), highlighted: true)
                }
                if task.scopeRevoked {
                    Text(PrototypeShell.text(
                        "The original grant was removed; this snapshot is read-only and cannot run again.",
                        "原授权已移除；此快照仅供检查，不能再次执行。"))
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.danger)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text(PrototypeShell.text("Changes · \(task.id)", "变更 · \(task.id)"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                if let snapshotNote = task.changeSnapshotNote {
                    Text(snapshotNote)
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                if task.changedFiles.isEmpty {
                    Text(PrototypeShell.text("No changes recorded for this task.", "此任务尚无变更记录。"))
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                ForEach(task.changedFiles, id: \.path) { diff in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(diff.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Airi.primary)
                        Text("- " + diff.before.replacingOccurrences(of: "\n", with: "\n- "))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Airi.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("+ " + diff.after.replacingOccurrences(of: "\n", with: "\n+ "))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Airi.success)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Airi.success.opacity(0.06))
                    }
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.6),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fileRow(_ path: String, note: String, highlighted: Bool) -> some View {
        HStack(spacing: 6) {
            PrototypeIcon(name: .file, size: 13)
                .foregroundStyle(highlighted ? Airi.primary : PrototypeShell.muted)
            Text(path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(PrototypeShell.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if !note.isEmpty {
                Text(note)
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(highlighted ? PrototypeShell.surface : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: Inbox drawer (原型 renderInbox)

    private var inboxDrawer: some View {
        let projectID = wsStore.activeProject?.id
        let rows = wsStore.inbox.filter { row in
            wsStore.projectTasks(in: projectID ?? "").contains { "outcome-\($0.id)" == row.id }
        }
        return VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(wsStore.activeProject?.name ?? PrototypeShell.text("Select a project", "选择项目")) · "
                         + PrototypeShell.text("Task log", "任务记录"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(PrototypeShell.ink)
                    Text("\(rows.count) 条结果，\(rows.filter { !$0.ack }.count) 条未确认；每条独立处理。")
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                Spacer(minLength: 0)
                Button {
                    wsStore.drawerOpen = false
                } label: {
                    PrototypeIcon(name: .close, size: 14)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(PrototypeShell.muted)
                .help(PrototypeShell.text("Close task log", "关闭任务记录"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            let ongoing = rows.compactMap { row in
                    wsStore.tasks.first { "outcome-\($0.id)" == row.id && $0.status == .running }

            }
            if !ongoing.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(PrototypeShell.text("In progress · \(ongoing.count)", "进行中的任务 · \(ongoing.count)"))
                        .font(Airi.footnoteFont.weight(.semibold))
                        .foregroundStyle(PrototypeShell.ink)
                    ForEach(ongoing) { task in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(task.title)
                                    .font(Airi.footnoteFont.weight(.medium))
                                    .foregroundStyle(PrototypeShell.ink)
                                    .lineLimit(1)
                                Text("\(task.status.label) · 页面切换后任务仍在后台运行，可随时取消")
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(PrototypeShell.muted)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Button {
                                wsStore.drawerOpen = false
                            } label: {
                                Text(PrototypeShell.text("View conversation", "查看对话"))
                                    .font(Airi.captionFont)
                            }
                            .buttonStyle(.plain)
                            Button {
                                wsStore.cancelTask(task.id)
                            } label: {
                                Text(PrototypeShell.text("Cancel", "取消"))
                                    .font(Airi.captionFont)
                                    .foregroundStyle(PrototypeShell.danger)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(PrototypeShell.surface,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            ScrollView {
                VStack(spacing: 8) {
                    let visible = wsStore.drawerAll ? rows : Array(rows.prefix(5))
                    if visible.isEmpty {
                        VStack(spacing: 6) {
                            Text(PrototypeShell.text("No task results yet", "暂无任务结果"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(PrototypeShell.ink)
                            Text(PrototypeShell.text(
                                "Finished or cancelled tasks appear here after you send a message.",
                                "发送消息后，完成或取消的任务会出现在这里。"))
                                .font(Airi.captionFont)
                                .foregroundStyle(PrototypeShell.muted)
                        }
                        .padding(.vertical, 40)
                        .frame(maxWidth: .infinity)
                    }
                    ForEach(visible) { row in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title)
                                    .font(Airi.footnoteFont.weight(.medium))
                                    .foregroundStyle(PrototypeShell.ink)
                                    .lineLimit(1)
                                Text(row.detail)
                                    .font(Airi.captionFont)
                                    .foregroundStyle(PrototypeShell.muted)
                                    .lineLimit(2)
                                if !row.metadata.isEmpty {
                                    Text(row.metadata)
                                        .font(Airi.caption2Font)
                                        .foregroundStyle(PrototypeShell.muted.opacity(0.8))
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(row.status.label)
                                .font(Airi.caption2Font)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(badgeFill(row.status.badgeKind), in: Capsule())
                                .foregroundStyle(badgeText(row.status.badgeKind))
                                .animation(Airi.motion(Airi.controlAnimation,
                                                       reduceMotion: reduceMotion),
                                           value: row.status)
                            if !row.ack {
                                Button {
                                    wsStore.acknowledge(row.id)
                                } label: {
                                    Text(L("Got it"))
                                        .font(Airi.captionFont)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text(PrototypeShell.text("Acknowledged", "已知晓"))
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(PrototypeShell.muted)
                            }
                        }
                        .padding(10)
                        .background(PrototypeShell.surface,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    if rows.count > 5 {
                        Button {
                            wsStore.drawerAll.toggle()
                        } label: {
                            Text(wsStore.drawerAll
                                 ? PrototypeShell.text("Collapse to latest 5", "收起为最近 5 条")
                                 : PrototypeShell.text("View all (\(rows.count))", "查看全部（\(rows.count)）"))
                                .font(Airi.captionFont)
                                .foregroundStyle(Airi.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PrototypeShell.canvas)
    }

    // MARK: Sheets (workspace creator + directory manager)

    private var workspaceCreatorSheet: some View {
        WorkspaceCreatorSheet { name in
            wsStore.createEmptyWorkspace(named: name)
            workspaceCreatorPresented = false
        } onCancel: {
            workspaceCreatorPresented = false
        }
    }

    private struct WorkspaceCreatorSheet: View {
        @State private var name = ""
        let onCreate: (String) -> Void
        let onCancel: () -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(PrototypeShell.text("New Workspace", "新建 Workspace"))
                    .font(.system(size: 17, weight: .semibold))
                Text(PrototypeShell.text(
                    "An independent project container; it never inherits other Workspaces' projects, directory grants or drafts.",
                    "独立的项目容器；不会继承其他 Workspace 的项目、目录授权或草稿。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                Text(PrototypeShell.text("Workspace name", "Workspace 名称"))
                    .font(Airi.captionFont.weight(.medium))
                TextField(PrototypeShell.text("e.g. Personal dev", "例如：个人开发"), text: $name)
                    .textFieldStyle(.plain)
                    .font(Airi.footnoteFont)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(PrototypeShell.canvas,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(PrototypeShell.text("Create the container first, then open real project directories.",
                                         "先建立容器，再通过文件选择器打开真实项目目录。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                HStack {
                    Spacer()
                    Button(L("Cancel"), action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    Button(PrototypeShell.text("Create Workspace", "创建 Workspace")) {
                        onCreate(name.trimmingCharacters(in: .whitespaces))
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 420)
        }
    }

    private func directoryManagerSheet(otherProject: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(otherProject
                 ? PrototypeShell.text("Open a project folder", "打开项目文件夹")
                 : PrototypeShell.text("Add a project folder", "添加项目目录"))
                .font(.system(size: 17, weight: .semibold))
            Text(PrototypeShell.text(
                "Choose a real directory with the system folder picker. Work can access only directories you explicitly select.",
                "请使用系统文件夹选择器选择真实目录。Work 只能访问你明确选择的目录。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let project = wsStore.activeProject {
                Text(PrototypeShell.text("Authorized folders", "已授权目录"))
                    .font(Airi.captionFont.weight(.medium))
                ForEach(project.authorizedRoots, id: \.self) { root in
                    HStack(spacing: 8) {
                        PrototypeIcon(name: .folder, size: 12)
                            .foregroundStyle(PrototypeShell.muted)
                        Text(root)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Button {
                            directoryRevocation = DirectoryRevocation(projectID: project.id, path: root)
                        } label: {
                            PrototypeIcon(name: .close, size: 11)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(PrototypeShell.muted)
                        .help(PrototypeShell.text("Remove directory access", "撤销目录权限"))
                        .accessibilityLabel(PrototypeShell.text("Remove access to \(root)", "撤销目录权限：\(root)"))
                    }
                    .padding(.vertical, 2)
                }
                if project.authorizedRoots.isEmpty {
                    Text(PrototypeShell.text("No directory access is currently granted.", "当前没有已授权目录。"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
            }
            HStack {
                Button(L("Cancel")) { directoryManagerPresented = false }
                Spacer()
                Button(PrototypeShell.text("Add Folder", "添加目录")) {
                    openWorkRootPanel()
                    directoryManagerPresented = false
                }
                .disabled(wsStore.activeProject == nil)
                Button(PrototypeShell.text("Open Project", "打开项目")) {
                    openWorkProjectPanel()
                    directoryManagerPresented = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .confirmationDialog(
            PrototypeShell.text("Remove this Work directory?", "移除此 Work 目录？"),
            isPresented: directoryRevocationPresented(inManager: true),
            titleVisibility: .visible,
            presenting: directoryRevocation) { revocation in
                directoryRevocationActions(revocation)
            } message: { revocation in
                Text(revocation.path)
            }
    }

}

/// Tool history is immutable while answer text streams. An Equatable boundary
/// prevents every 120 ms response delta from rebuilding all activity groups.
private struct WorkToolsActivityCard: Equatable, View {
    let taskID: String
    let records: [AssistantWorkToolRecord]
    let initiallyExpanded: Bool

    @State private var expanded: Bool
    @State private var openOutputs: Set<String> = []

    init(taskID: String, records: [AssistantWorkToolRecord], initiallyExpanded: Bool) {
        self.taskID = taskID
        self.records = records
        self.initiallyExpanded = initiallyExpanded
        _expanded = State(initialValue: initiallyExpanded)
    }

    /// 只比不可变输入：`@State` 不参与（展开/输出开关是视图内部状态，
    /// 不应让父视图的重建判定把一个已展开的卡片重置掉）。
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.taskID == rhs.taskID
            && lhs.records == rhs.records
            && lhs.initiallyExpanded == rhs.initiallyExpanded
    }

    var body: some View {
        AssistantActivityRow(
            group: AssistantActivityGroup.workTools(records, id: "work-tools-\(taskID)"),
            isExpanded: expanded,
            onToggle: { expanded.toggle() },
            openOutputs: $openOutputs)
    }
}

/// Markdown parsing is comparatively expensive. Do not reparse a stable result
/// merely because a tool disclosure elsewhere in the parent card was toggled.
private struct WorkResultMarkdown: Equatable, View {
    let text: String

    var body: some View {
        Markdown(text)
            .markdownTheme(.airiChat)
            .markdownTextStyle {
                FontSize(13)
                ForegroundColor(PrototypeShell.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

/// Work 任务状态徽标：折叠的执行过程行使用。
/// 排队显示时钟，运行显示转圈，完成、部分完成、失败用图标和颜色区分。
private struct WorkTaskStatusBadge: View {
    let status: AssistantWorkspaceStore.TaskStatus

    var body: some View {
        HStack(spacing: 4) {
            if status == .running {
                ProgressView()
                    .controlSize(.mini)
                    .tint(workStatusTint(status))
                    .scaleEffect(0.7)
                    .frame(width: 9, height: 9)
            } else {
                Image(systemName: workStatusSymbol(status))
                    .font(.system(size: 8, weight: .semibold))
            }
            Text(status.label)
                .font(Airi.caption2Font)
        }
        .foregroundStyle(workStatusTint(status))
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(workStatusFill(status), in: Capsule())
        .accessibilityLabel(Text(status.label))
    }
}

private func workStatusSymbol(_ status: AssistantWorkspaceStore.TaskStatus) -> String {
    switch status {
    case .pending: "clock"
    case .running: "arrow.triangle.2.circlepath"
    case .paused: "pause.circle.fill"
    case .success: "checkmark.circle.fill"
    case .partial: "exclamationmark.triangle.fill"
    case .cancelled: "stop.circle.fill"
    case .interrupted: "bolt.slash.fill"
    }
}

private func workStatusTint(_ status: AssistantWorkspaceStore.TaskStatus) -> Color {
    switch status {
    case .success: Airi.successStrong
    case .pending, .running, .paused, .partial: Airi.warningStrong
    case .cancelled, .interrupted: PrototypeShell.danger
    }
}

private func workStatusFill(_ status: AssistantWorkspaceStore.TaskStatus) -> Color {
    switch status {
    case .success: Airi.success.opacity(0.15)
    case .pending, .running, .paused, .partial: Airi.warning.opacity(0.18)
    case .cancelled, .interrupted: Airi.danger.opacity(0.15)
    }
}

/// Work 任务的 transcript 样式：正文段落 + 紧凑工具行 + 可展开 diff。
/// 对照参考图：信息按时间线平铺，工具只占一行，变更以内联 diff 呈现。
private struct WorkTranscriptTaskView<Footer: View>: View {
    let task: AssistantWorkspaceStore.WorkTask
    /// 调用方追加的尾部内容：Work 用它挂 `workProcessDisclosure` 执行过程折叠。
    let footer: Footer

    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 角色和状态都由内容本身区分：任务状态保留在「执行过程」行，
            // 不再重复显示「Moppet · 已完成」标题行。

            // 顺序：变更 → 执行过程（思考 + 步骤，收成一行）→ 工具轨迹 → 结果。
            // 思考只在执行过程里出现一次：卡顶再放一份同样的「分析」就是重复。
            ForEach(task.changedFiles, id: \.path) { diff in
                diffRow(diff)
            }

            // 大纲先于明细：执行过程（步骤）在上，具体命令在下，最后才是结果。
            footer

            // 工具轨迹：与 Chat 共用同一张活动卡（一行摘要 → 命令行 → 输出）。
            // 原先这里是把每条调用的原始输出整段铺在转录里，一次 MCP 探测就是
            // 满屏 JSON；现在和 Chat 长得一样，读者按同一套手势往下看。
            if !task.toolRecords.isEmpty {
                WorkToolsActivityCard(
                    taskID: task.id,
                    records: task.toolRecords,
                    initiallyExpanded: false)
            }

            if !task.response.isEmpty {
                // 模型给的是 markdown。按行塞进 Text 会原样吐出 `**…**`、
                // 反引号和列表符号——这里必须走 Markdown 渲染。
                Markdown(task.response)
                    .markdownTheme(.airiChat)
                    .markdownTextStyle {
                        FontSize(13)
                        ForegroundColor(PrototypeShell.ink)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }

            if task.status == .partial || task.status == .interrupted || task.status == .cancelled {
                Text(PrototypeShell.text(
                    "This run did not complete. Run again to start a new task with the same request.",
                    "此任务未完成。可用相同请求重新启动一个完整任务。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.warning)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func diffRow(_ diff: AssistantWorkspaceStore.WorkDiff) -> some View {
        let key = "diff-\(diff.path)"
        let changes = Self.diffLines(before: diff.before, after: diff.after)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                Text("Edit " + (diff.path as NSString).lastPathComponent)
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.ink)
                Text("+\(changes.added.count) −\(changes.removed.count)")
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                Spacer(minLength: 4)
                disclosureButton(key: key)
            }
            if isExpanded(key) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(changes.removed.prefix(6).enumerated()), id: \.offset) { _, line in
                        Text("- " + line)
                            .font(Airi.monoCaption2Font)
                            .foregroundStyle(Airi.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Airi.danger.opacity(0.10))
                    }
                    ForEach(Array(changes.added.prefix(6).enumerated()), id: \.offset) { _, line in
                        Text("+ " + line)
                            .font(Airi.monoCaption2Font)
                            .foregroundStyle(Airi.success)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Airi.success.opacity(0.10))
                    }
                }
                .padding(6)
                .background(PrototypeShell.canvas,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private func disclosureButton(key: String) -> some View {
        Button {
            if isExpanded(key) { expanded.remove(key) }
            else { expanded.insert(key) }
        } label: {
            PrototypeIcon(name: .chevron, size: 10)
                .rotationEffect(.degrees(isExpanded(key) ? 90 : 0))
                .foregroundStyle(PrototypeShell.muted)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(isExpanded(key)
                                 ? PrototypeShell.text("Collapse", "收起")
                                 : PrototypeShell.text("Expand", "展开")))
    }

    private func isExpanded(_ key: String) -> Bool { expanded.contains(key) }

    private static func diffLines(before: String, after: String) -> (added: [String], removed: [String]) {
        let old = before.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let new = after.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var prefix = 0
        while prefix < old.count && prefix < new.count && old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix && suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let removed = old[prefix..<(old.count - suffix)]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let added = new[prefix..<(new.count - suffix)]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return (added, removed)
    }
}


extension AssistantView {
    /// 探针专用：把一条已完成 + 一条部分完成的演示任务放进当前对话，
    /// 驱动计划胶囊/任务卡/检查器/任务记录的验收截图。仅探针进程调用。
    @MainActor
    static func seedWorkspaceDemoTasks(in store: AssistantWorkspaceStore) {
        guard let workspace = store.activeWorkspace,
              let project = store.activeProject,
              let conversation = store.activeConversation else { return }
        let model = "glm-4.6"
        func makeSteps(_ statuses: [AssistantWorkspaceStore.StepStatus]) -> [AssistantWorkspaceStore.Step] {
            zip(AssistantWorkspaceStore.stepTemplates, statuses).map {
                AssistantWorkspaceStore.Step(id: $0.0.0, label: $0.0.0, detail: $0.0.1, status: $0.1)
            }
        }
        var done = AssistantWorkspaceStore.WorkTask(
            id: "task-probe-success", title: "实现项目搜索", prompt: "实现项目搜索",
            steps: makeSteps([.success, .success, .success, .success]),
            stepIndex: 4,
            response: """
            **项目任务已完成。** 可检查此任务的变更、测试输出与授权快照。

            - `src/search.js`：新增去重分支
            - `src/search.test.js`：4 个用例通过

            > 所有文件与命令均为模拟结果。
            """,
            diff: AssistantWorkspaceStore.workspaceFile,
            terminal: AssistantWorkspaceStore.WorkTerminal(
                command: "npm test -- --runInBand", cwd: "/Users/demo/Developer/SearchKit",
                output: "PASS src/search.test.js\n4 tests passed\n模拟退出码：0"),
            config: .init(sessionID: conversation.id, projectID: project.id,
                          model: model, depth: "Auto",
                          workspaceName: workspace.name, projectName: project.name, rootCount: 1),
            snapshotRoots: ["/Users/demo/Developer/SearchKit"],
            capabilitySnapshot: CapabilitySnapshot(
                modeIsWorkspace: true,
                skill: SkillsStore.shared.skill("clear-writing"),
                tools: []),
            // 执行过程展示的是「怎么想的」：探针带两段思考，验收思考区与折叠预览。
            reasoning: [
                "先把「搜索」在代码里的落点找出来，再决定改哪个函数。",
                "断言是 3 条结果、实现只返回 2 条——差异在去重逻辑，改实现而不是改测试。",
            ])
        done.status = .success
        // 步骤详情写的是「这一步做了什么」，不是最终答案：答案是 result。
        // 正文 markdown 的渲染由 `response` 验收，步骤详情只验行内标记。
        done.steps[3].detail = "复核 `src/search.js` 与 `src/search.test.js`，4 个用例全绿，**退出码 0**。"
        done.toolRecords = [
            AssistantWorkToolRecord(
                id: "probe-tool-1", name: "shell",
                argumentsJSON: "{\"command\":\"rg -n search src\"}",
                command: "rg -n \"search\" src",
                output: "src/search.js:12:export function search(items, query) {\nsrc/search.test.js:4:  expect(search(items, \"post\")).toHaveLength(3)",
                isError: false, exitCode: 0, execSessionID: "probe-exec-1"),
            AssistantWorkToolRecord(
                id: "probe-tool-2", name: "shell",
                argumentsJSON: "{\"command\":\"npm test -- --runInBand\"}",
                command: "npm test -- --runInBand",
                output: "PASS src/search.test.js\n4 tests passed",
                isError: false, exitCode: 0, execSessionID: nil),
            // MCP 调用：没有 shell 命令，名字即工具名。探针用它验收「Work 的
            // MCP 结果也只挂一个『结果』开关」，而不是把整段 JSON 铺进转录。
            AssistantWorkToolRecord(
                id: "probe-tool-mcp", name: "mcp__clickhouse__run_select_query",
                argumentsJSON: "{\"query\":\"SELECT count() FROM system.tables\"}",
                command: nil,
                output: "{\"columns\":[\"count()\"],\"rows\":[[42]]}",
                isError: false, exitCode: nil, execSessionID: nil)
        ]
        var partial = AssistantWorkspaceStore.WorkTask(
            id: "task-probe-partial", title: "修复一个测试失败", prompt: "修复一个测试失败",
            steps: makeSteps([.success, .success, .failed, .pending]),
            stepIndex: 2,
            response: "运行测试未通过，已停在第 3 步。重试只执行失败步骤及后续步骤，已完成的步骤保持不变。",
            diff: AssistantWorkspaceStore.workspaceFile,
            terminal: AssistantWorkspaceStore.WorkTerminal(
                command: "npm test -- --runInBand", cwd: "/Users/demo/Developer/SearchKit",
                output: "FAIL src/search.test.js\nExpected 3 results, received 2\n模拟退出码：1"),
            config: .init(sessionID: conversation.id, projectID: project.id,
                          model: model, depth: "Auto",
                          workspaceName: workspace.name, projectName: project.name, rootCount: 1),
            snapshotRoots: ["/Users/demo/Developer/SearchKit"],
            capabilitySnapshot: nil)
        partial.status = .partial
        partial.toolRecords = [
            AssistantWorkToolRecord(
                id: "probe-tool-3", name: "shell",
                argumentsJSON: "{\"command\":\"npm test -- --runInBand\"}",
                command: "npm test -- --runInBand",
                output: "FAIL src/search.test.js\nExpected 3 results, received 2",
                isError: true, exitCode: 1, execSessionID: "probe-exec-2")
        ]
        store.tasks.append(contentsOf: [done, partial])
        store.mutateConversation(conversation.id, in: project.id) { c in
            c.messages.append(AssistantWorkspaceStore.Message(role: "user", text: "实现项目搜索"))
            c.messages.append(AssistantWorkspaceStore.Message(role: "assistant", taskID: done.id))
            c.messages.append(AssistantWorkspaceStore.Message(role: "user", text: "修复一个测试失败"))
            c.messages.append(AssistantWorkspaceStore.Message(role: "assistant", taskID: partial.id))
            c.selectedTaskID = AssistantView.debugSelectCompletedTask ? done.id : partial.id
            c.inspectorOpen = true
            c.planExpanded = !AssistantView.debugCollapsePlan
        }
        store.recordOutcomeForProbe(done)
        store.recordOutcomeForProbe(partial)
    }
}

/// 计划胶囊正文的自然高度。胶囊正文要「按内容铺开、超限内滚」，而
/// ScrollView 会贪婪吃掉剩余高度，所以先量再夹。
private struct PlanBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}