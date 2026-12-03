import SwiftUI

/// Registers precisely the closure supplied to Button, after it is mounted.
private struct CapabilityNavigationButton<Label: View>: View {
    let id: String
    let probe: AssistantNavigationProbe?
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action, label: label)
            .accessibilityIdentifier(id)
            .onAppear { probe?.actions[id] = action }
            .onDisappear { probe?.actions.removeValue(forKey: id) }
    }
}

/// Skills 与 MCP 管理页（原型 capabilities 段的 Swift 版）：
/// 双标签（Skills / MCP 服务器）+ 左列表右详情。Skills 真实持久化，
/// 启停即时生效；MCP 读写真实配置文件，stdio 与 HTTP 连接/测试均为真实握手。
/// `embedded` = 在助手窗口内展示（带「返回助手」）；主壳路由为普通页面。
struct CapabilitiesView: View {
    var embedded = false
    var onBack: (() -> Void)? = nil
    var navigationProbe: AssistantNavigationProbe? = nil

    /// 探针：强制 MCP 标签并播种演示配置（临时文件覆盖，真实配置不动）。
    static var debugForceMCPTab = false
    static var debugSeedServers = false

    @StateObject private var skills = SkillsStore.shared
    @StateObject private var mcp = MCPCapabilityCenter.shared
    @State private var workspaceStore = AssistantWorkspaceStore.shared

    @State private var tab = "skills"
    @State private var query = ""
    @State private var selectedSkillID = ""
    @State private var selectedServerID = ""
    @State private var feedback = ""
    // 编辑器：server（添加/编辑共用一份草稿）
    @State private var serverEditor: ServerDraft?
    @State private var skillEditor: SkillDraft?
    @State private var removeTarget: MCPServerEntry?

    struct ServerDraft {
        var id: String = ""
        var name = ""
        var transport = MCPServerEntry.Transport.stdio
        var command = ""
        var args = ""
        var endpoint = ""
    }

    struct SkillDraft {
        var id: String = ""
        var name = ""
        var command = ""
        var scope = "chat"
        var skillDescription = ""
        var instructions = ""
    }

    var body: some View {
        capabilitiesPage
            .sheet(item: $removeTarget) { server in removeConfirm(server) }
    }

    // MARK: - Page

    private var capabilitiesPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !embedded { header }
            VStack(alignment: .leading, spacing: 13) {
                if let onBack {
                    CapabilityNavigationButton(id: "capabilities.back", probe: navigationProbe,
                                               action: onBack) {
                        HStack(spacing: 5) {
                            PrototypeIcon(name: .arrow, size: 13)
                                .rotationEffect(.degrees(180))
                            Text(PrototypeShell.text("Back to assistant", "返回助手"))
                        }
                        .font(Airi.captionFont.weight(.medium))
                        .foregroundStyle(Airi.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(PrototypeShell.text("Back to assistant", "返回助手")))
                }
                topline
                Text(tab == "skills"
                     ? PrototypeShell.text("Skills are reusable instructions; they never widen permissions. Every enabled chat skill is advertised to the assistant and loadable by name; project skills only work in an authorized Workspace.",
                                           "Skills 是可复用指令，不会扩大权限。已启用的聊天技能会出现在助手的技能清单里、可按名字加载；项目技能仅限已授权 Workspace。")
                     : PrototypeShell.text("MCP is a tool connection. stdio and HTTP connect/test perform real handshakes; connected tools are callable in normal chat and in Work tasks under the approval policy.",
                                           "MCP 是工具连接。stdio 与 HTTP 连接/测试均为真实握手；已连接工具在普通聊天与 Work 任务中都可按审批策略真实调用。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PrototypeShell.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                    }
                layout
                if !feedback.isEmpty {
                    Text(feedback)
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.primary)
                        .accessibilityLabel(Text(feedback))
                }
            }
            .padding(.horizontal, embedded ? 12 : 20)
            .padding(.top, embedded ? 10 : 4)
            .padding(.bottom, 20)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PrototypeShell.canvas)
        .onAppear {
            if Self.debugForceMCPTab { tab = "mcp" }
            if Self.debugSeedServers { Self.seedDemoServers() }
            ensureSelection()
            navigationProbe?.tab = tab
            navigationProbe?.actions["capabilities.tab.skills"] = { tab = "skills" }
            navigationProbe?.actions["capabilities.tab.mcp"] = { tab = "mcp" }
        }
        .onChange(of: tab) { _, value in navigationProbe?.tab = value }
        .onDisappear {
            navigationProbe?.actions.removeValue(forKey: "capabilities.tab.skills")
            navigationProbe?.actions.removeValue(forKey: "capabilities.tab.mcp")
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 7) {
                Text(PrototypeShell.text("Assistant capabilities · local demo", "助手能力 · 本地演示"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)
                Text(PrototypeShell.text("Skills & MCP", "Skills 与 MCP"))
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(PrototypeShell.ink)
                Text(PrototypeShell.text("Manage reusable skills and external tool connections.", "管理可复用的技能与外部工具连接。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
            }
            Spacer(minLength: 16)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var topline: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                tabButton("skills", "Skills")
                tabButton("mcp", PrototypeShell.text("MCP Servers", "MCP 服务器"))
            }
            .padding(3)
            .background(PrototypeShell.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Spacer(minLength: 12)
            Text(PrototypeShell.text("Changes apply to the current tab only", "仅当前标签页内容"))
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
        }
    }

    private func tabButton(_ id: String, _ label: String) -> some View {
        Button {
            tab = id
            query = ""
            ensureSelection()
        } label: {
            Text(label)
                .font(Airi.footnoteFont.weight(tab == id ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(tab == id ? PrototypeShell.surface : .clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .foregroundStyle(tab == id ? PrototypeShell.ink : PrototypeShell.muted)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("capabilities.tab.\(id)")
    }

    // MARK: - Two panes

    @ViewBuilder
    private var layout: some View {
        HStack(alignment: .top, spacing: 0) {
            listPane
                .frame(width: 236)
            Divider().overlay(PrototypeShell.separator(increasedContrast: false))
            detailPane
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxHeight: .infinity)
        .background(PrototypeShell.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var filteredSkills: [AssistantSkill] {
        skills.skills.filter { matches($0.name + " " + $0.skillDescription + " " + $0.command) }
    }

    private var filteredServers: [MCPServerEntry] {
        mcp.servers.filter { matches($0.name + " " + $0.endpointDisplay) }
    }

    private func matches(_ text: String) -> Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty
            || text.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespaces))
    }

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PrototypeIcon(name: .search, size: 15)
                    .foregroundStyle(PrototypeShell.muted)
                TextField(tab == "skills"
                          ? PrototypeShell.text("Search Skills", "搜索 Skills")
                          : PrototypeShell.text("Search servers", "搜索服务器"),
                          text: $query)
                    .textFieldStyle(.plain)
                    .font(Airi.captionFont)
                    .accessibilityLabel(Text(tab == "skills"
                                             ? PrototypeShell.text("Search Skills", "搜索 Skills")
                                             : PrototypeShell.text("Search MCP servers", "搜索 MCP 服务器")))
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .background(PrototypeShell.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
            }
            .padding(12)

            ScrollView {
                VStack(spacing: 2) {
                    if tab == "skills" {
                        ForEach(filteredSkills) { skill in
                            listRow(icon: .code, title: skill.name,
                                    subtitle: "\(skill.isWorkspaceOnly ? "Workspace" : "聊天与 Workspace") · \(skill.enabled ? "已启用" : "已停用")",
                                    selected: selectedSkillID == skill.id) {
                                selectedSkillID = skill.id
                            }
                        }
                        if filteredSkills.isEmpty { emptyList }
                    } else {
                        ForEach(filteredServers) { server in
                            listRow(icon: .box, title: server.name,
                                    subtitle: server.state.label,
                                    selected: selectedServerID == server.id) {
                                selectedServerID = server.id
                            }
                        }
                        if filteredServers.isEmpty { emptyList }
                    }
                }
                .padding(.horizontal, 8)
            }

            // 底部：Skills 说明 + 添加自定义；MCP 添加服务器（原型同位）。
            VStack(alignment: .leading, spacing: 10) {
                if tab == "skills" {
                    Button {
                        skillEditor = SkillDraft()
                    } label: {
                        HStack(spacing: 6) {
                            PrototypeIcon(name: .plus, size: 13)
                            Text(PrototypeShell.text("Add Skill", "添加 Skill"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 7)
                    .background(PrototypeShell.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                    }
                    Text(PrototypeShell.text("Built-in skills need no install; add custom ones for your own workflows.", "内置技能无需安装；可添加自定义技能。"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                } else {
                    Button {
                        serverEditor = ServerDraft()
                    } label: {
                        HStack(spacing: 6) {
                            PrototypeIcon(name: .plus, size: 13)
                            Text(PrototypeShell.text("Add server", "添加服务器"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 7)
                    .background(PrototypeShell.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                    }
                }
            }
            .padding(12)
        }
    }

    private var emptyList: some View {
        Text(PrototypeShell.text("No matches", "没有匹配结果"))
            .font(Airi.captionFont)
            .foregroundStyle(PrototypeShell.muted)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
    }

    private func listRow(icon: PrototypeIconName, title: String,
                         subtitle: String, selected: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PrototypeIcon(name: icon, size: 17)
                    .foregroundStyle(selected ? Airi.primary : PrototypeShell.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Airi.footnoteFont.weight(.medium))
                        .foregroundStyle(PrototypeShell.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                PrototypeIcon(name: .chevron, size: 12)
                    .foregroundStyle(PrototypeShell.muted)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 11)
            .background(
                selected ? Color.accentColor.opacity(0.11) : .clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.17), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail pane

    @ViewBuilder
    private var detailPane: some View {
        ScrollView {
            Group {
                if tab == "skills" {
                    if let skill = skills.skill(selectedSkillID), skillEditor == nil {
                        skillDetail(skill)
                    } else if let draft = skillEditor {
                        skillEditorForm(draft)
                    } else {
                        Text(PrototypeShell.text("Select a Skill to view its reusable instructions.", "选择一个 Skill 查看可复用指令。"))
                            .font(Airi.captionFont)
                            .foregroundStyle(PrototypeShell.muted)
                            .padding(20)
                    }
                } else {
                    if let editor = serverEditor {
                        serverEditorForm(editor)
                    } else if let server = mcp.servers.first(where: { $0.id == selectedServerID }) {
                        serverDetail(server)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(PrototypeShell.text("No MCP servers yet", "还没有 MCP 服务器"))
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(PrototypeShell.ink)
                            Text(PrototypeShell.text("Add a server to try a real stdio or HTTP handshake.", "添加一个服务器以使用真实的 stdio 或 HTTP 握手。"))
                                .font(Airi.captionFont)
                                .foregroundStyle(PrototypeShell.muted)
                        }
                        .padding(20)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Skill detail

    private func skillDetail(_ skill: AssistantSkill) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                glyph(.code)
                VStack(alignment: .leading, spacing: 4) {
                    Text(skill.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(PrototypeShell.ink)
                    Text("/skill \(skill.command)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(PrototypeShell.muted)
                }
            }
            Text(skill.skillDescription)
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.ink)
                .padding(.top, 12)
            HStack(spacing: 8) {
                factChip(skill.isWorkspaceOnly
                         ? PrototypeShell.text("Workspace · within authorized project", "Workspace · 项目授权范围内")
                         : PrototypeShell.text("Normal chat & Workspace", "普通聊天与 Workspace"))
                factChip(skill.enabled ? "已启用" : "已停用")
            }
            .padding(.top, 10)

            sectionTitle(PrototypeShell.text("Reusable instructions", "可复用指令"))
            Text(skill.instructions)
                .font(Airi.bodyFont)
                .foregroundStyle(PrototypeShell.ink)
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PrototypeShell.canvas.opacity(0.7))
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Airi.primary)
                        .frame(width: 3)
                }
                .padding(.leading, 0)

            sectionTitle(PrototypeShell.text("Source", "来源"))
            Text(skill.source)
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)

            Text(PrototypeShell.text("Enabling only lists the skill in the picker. Every task must select it explicitly; it never grants file or command permissions.",
                                     "启用只让技能出现在选择器中。每次任务需明确选择；不会授予文件或命令权限。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .padding(.top, 14)

            HStack(spacing: 8) {
                Button {
                    if let updated = skills.setEnabled(skill.id, !skill.enabled) {
                        setFeedback("\(updated.name)\(updated.enabled ? "已启用，可在助手中明确选择" : "已停用，之后的新任务不再使用")。现有任务快照保持不变。")
                    }
                } label: {
                    Text(skill.enabled ? "停用 Skill" : "启用 Skill")
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, -12)  // bump hover ring like prototype buttons
                .background(PrototypeShell.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                CapabilityNavigationButton(id: "capabilities.use", probe: navigationProbe, action: {
                    skills.queuePendingSkill(skill.id)
                    setFeedback(PrototypeShell.text("Returned to the assistant; the skill is selected when the session scope matches.",
                                                    "已返回助手；符合当前会话范围时会选中此 Skill。"))
                    onBack?()
                }) {
                    Text(PrototypeShell.text("Use in assistant", "在助手中选择使用"))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .background(Airi.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .disabled(!skill.enabled)

                if !skills.isBuiltin(skill.id) {
                    Button {
                        skillEditor = SkillDraft(
                            id: skill.id, name: skill.name, command: skill.command,
                            scope: skill.scope, skillDescription: skill.skillDescription,
                            instructions: skill.instructions)
                    } label: {
                        Text(PrototypeShell.text("Edit", "编辑"))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    Button {
                        skills.remove(skill.id)
                        selectedSkillID = SkillsStore.shared.skills.first?.id ?? ""
                        setFeedback(PrototypeShell.text("Custom skill removed.", "已移除自定义技能。"))
                    } label: {
                        Text(PrototypeShell.text("Remove", "移除"))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(PrototypeShell.danger)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 14)
        }
    }

    // MARK: - Server detail

    private func serverDetail(_ server: MCPServerEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                glyph(.box)
                VStack(alignment: .leading, spacing: 5) {
                    Text(server.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(PrototypeShell.ink)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor(server.state))
                            .frame(width: 7, height: 7)
                        Text(server.state.label)
                            .font(Airi.captionFont)
                            .foregroundStyle(PrototypeShell.muted)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                factRow(PrototypeShell.text("Transport", "传输方式"),
                        server.transport == .stdio
                            ? PrototypeShell.text("Stdio · command", "Stdio · 命令")
                            : PrototypeShell.text("HTTP · address", "HTTP · 地址"))
                factRow(PrototypeShell.text("Address / command", "地址 / 命令"),
                        server.endpointDisplay, mono: true)
                factRow(PrototypeShell.text("Scope", "适用范围"),
                        PrototypeShell.text("Workspace · within the current project authorization", "Workspace · 当前项目授权范围内"))
            }
            .padding(.top, 12)

            Toggle(isOn: Binding(
                get: { mcp.isTrusted(server.id) },
                set: { mcp.setTrusted(server.id, $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PrototypeShell.text("Auto-approve this server's tools",
                                             "自动批准此服务器的工具"))
                        .font(Airi.captionFont.weight(.medium))
                    Text(PrototypeShell.text("Skip the per-call dialog for this server. Turn off to ask again.",
                                             "此服务器的工具调用不再逐一询问；关闭即恢复询问。"))
                        .font(Airi.caption2Font)
                        .foregroundStyle(PrototypeShell.muted)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(.top, 10)

            HStack(spacing: 8) {
                prototypeButton(server.state == .connected || server.state == .connecting
                                ? PrototypeShell.text("Disconnect", "断开")
                                : PrototypeShell.text("Connect", "连接"),
                                kind: server.state == .connected ? .neutral : .primary) {
                    server.state == .connected || server.state == .connecting
                        ? mcp.disconnect(server.id)
                        : mcp.connect(server.id)
                    setFeedback(mcp.servers.first(where: { $0.id == server.id })?.result ?? "")
                }
                prototypeButton(server.testing ? "测试中…" : PrototypeShell.text("Test config", "测试配置"),
                                kind: .neutral, disabled: server.testing || server.state == .connecting) {
                    mcp.test(server.id)
                    setFeedback(mcp.servers.first(where: { $0.id == server.id })?.result ?? "")
                }
                prototypeButton(PrototypeShell.text("Edit", "编辑"), kind: .neutral) {
                    serverEditor = ServerDraft(
                        id: server.id, name: server.name, transport: server.transport,
                        command: server.command, args: server.args.joined(separator: " "),
                        endpoint: server.endpoint)
                }
                prototypeButton(PrototypeShell.text("Remove", "移除"), kind: .subtle) {
                    removeTarget = server
                }
            }
            .padding(.top, 12)

            Text(server.result.isEmpty
                 ? PrototypeShell.text("Saving a config does not connect. Connect first to pick tools for new Workspace tasks.",
                                       "保存配置不会自动连接。连接后才可为 Workspace 新任务选择工具。")
                 : server.result)
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .padding(.top, 12)

            sectionTitle(PrototypeShell.text("Tools · \(server.tools.count)", "工具 · \(server.tools.count)"))
            if server.tools.isEmpty {
                Text(server.state == .connected
                     ? PrototypeShell.text("This server listed no tools.", "该服务器没有列出工具。")
                     : PrototypeShell.text("Connect to discover tools (stdio spawns a process, HTTP opens a real session).",
                                           "连接后发现工具（stdio 启动子进程，HTTP 建立真实会话）。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)
            } else {
                VStack(spacing: 8) {
                    ForEach(server.tools) { tool in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(tool.skillDescription)
                                    .font(Airi.captionFont)
                                    .foregroundStyle(PrototypeShell.ink)
                                Text(tool.schema)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(PrototypeShell.muted)
                                Text("\(PrototypeShell.text("Source", "来源"))：\(server.name) · \(PrototypeShell.text("verified via tools/list", "tools/list 实测结果"))")
                                    .font(Airi.caption2Font)
                                    .foregroundStyle(PrototypeShell.muted)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(tool.id)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Airi.primary)
                                Text(tool.name)
                                    .font(Airi.captionFont)
                                    .foregroundStyle(PrototypeShell.ink)
                            }
                        }
                        .font(Airi.captionFont)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(PrototypeShell.canvas.opacity(0.6),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            Text(PrototypeShell.text("MCP provides external tools, managed separately from Skill instructions. Connections and tool discovery are real handshakes; Work tasks call connected tools for real, subject to approval.",
                                     "MCP 提供外部工具，与 Skill 指令分开管理。连接与工具发现均为真实握手；Work 任务会真实调用已连接工具，并遵循审批策略。"))
                .font(Airi.caption2Font)
                .foregroundStyle(PrototypeShell.muted)
                .padding(.top, 16)
        }
    }

    // MARK: - Server editor

    private func serverEditorForm(_ draft: ServerDraft) -> some View {
        ServerEditorForm(draft: draft,
                         onCancel: { serverEditor = nil },
                         onSave: { updated in
                             let args = updated.args
                                 .split(whereSeparator: { $0 == " " || $0 == "\n" })
                                 .map(String.init)
                             let key = MCPCapabilityCenter.shared.save(
                                 id: updated.id.isEmpty ? nil : updated.id,
                                 name: updated.name,
                                 transport: updated.transport,
                                 command: updated.command,
                                 args: args,
                                 endpoint: updated.endpoint)
                             selectedServerID = key
                             serverEditor = nil
                             setFeedback(PrototypeShell.text("Config saved; connect explicitly before picking tools.",
                                                             "配置已保存；请明确连接后再选择工具。"))
                         })
    }

    private struct ServerEditorForm: View {
        @State var draft: ServerDraft
        let onCancel: () -> Void
        let onSave: (ServerDraft) -> Void
        @State private var error = ""

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(draft.id.isEmpty ? PrototypeShell.text("Add MCP server", "添加 MCP 服务器")
                                       : PrototypeShell.text("Edit server", "编辑服务器"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(PrototypeShell.ink)
                Text(PrototypeShell.text("Stdio entries are saved to ~/.moppet/brain/mcp.json, HTTP entries to ~/.moppet/brain/mcp-http.json; both connect for real.",
                                         "Stdio 配置写入 ~/.moppet/brain/mcp.json，HTTP 写入 ~/.moppet/brain/mcp-http.json；两者都支持真实连接。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)

                fieldLabel(PrototypeShell.text("Name", "名称"))
                field("moppet-search", text: Binding(
                    get: { draft.name }, set: { draft.name = $0 }))

                fieldLabel(PrototypeShell.text("Transport", "传输方式"))
                Picker(selection: Binding(
                    get: { draft.transport }, set: { draft.transport = $0 })) {
                    Text("Stdio · 命令").tag(MCPServerEntry.Transport.stdio)
                    Text("HTTP · 地址").tag(MCPServerEntry.Transport.http)
                } label: {}
                .pickerStyle(.segmented)
                .labelsHidden()

                if draft.transport == .stdio {
                    fieldLabel(PrototypeShell.text("Command", "命令"))
                    field("npx -y @modelcontextprotocol/server-filesystem /path", text: Binding(
                        get: { draft.command }, set: { draft.command = $0 }))
                    fieldLabel(PrototypeShell.text("Arguments (space separated)", "参数（空格分隔）"))
                    field(PrototypeShell.text("optional", "可选"), text: Binding(
                        get: { draft.args }, set: { draft.args = $0 }))
                } else {
                    fieldLabel(PrototypeShell.text("Service address", "服务地址"))
                    field("https://example.test/mcp", text: Binding(
                        get: { draft.endpoint }, set: { draft.endpoint = $0 }))
                }

                Text(PrototypeShell.text("Workspace-only · project authorization still required. Normal chat has no per-tool picker — connected tools are offered to the assistant automatically. Do not enter real credentials — this page stores the address/command text only.",
                                         "Workspace 专用 · 仍须项目目录授权。普通聊天没有逐工具选择器——已连接工具会自动提供给助手。请勿输入真实凭据——本页只保存地址 / 命令文本。"))
                    .font(Airi.caption2Font)
                    .foregroundStyle(PrototypeShell.muted)

                if !error.isEmpty {
                    Text(error)
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.danger)
                }

                HStack(spacing: 8) {
                    Button {
                        error = validate()
                        if error.isEmpty { onSave(draft) }
                    } label: {
                        Text(PrototypeShell.text("Save config", "保存配置"))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .background(Airi.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button(PrototypeShell.text("Cancel", "取消"), action: onCancel)
                        .buttonStyle(.plain)
                        .font(Airi.footnoteFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .padding(.top, 4)
            }
        }

        private func validate() -> String {
            if draft.name.trimmingCharacters(in: .whitespaces).isEmpty {
                return PrototypeShell.text("Please fill in a name.", "请填写名称。")
            }
            if draft.transport == .stdio {
                if draft.command.trimmingCharacters(in: .whitespaces).isEmpty {
                    return PrototypeShell.text("Please fill in the command.", "请填写命令。")
                }
            } else if draft.endpoint.trimmingCharacters(in: .whitespaces).isEmpty {
                return PrototypeShell.text("Please fill in the address.", "请填写地址。")
            }
            if draft.transport == .http {
                let text = draft.endpoint.trimmingCharacters(in: .whitespaces)
                guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                    return PrototypeShell.text("Enter an http(s) address without credentials, query parameters or fragments.",
                                               "请输入 http(s) 地址，不包含账号、密钥、查询参数或片段。")
                }
            }
            if draft.transport == .stdio,
               draft.command.range(of: #"\b(?:sk-|Bearer\s|api[_-]?key\s*=|token\s*=)"#, options: [.regularExpression, .caseInsensitive]) != nil
                || draft.args.range(of: #"\b(?:sk-|Bearer\s|api[_-]?key\s*=|token\s*=)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return PrototypeShell.text("Remove credentials; this page stores address/command text only.",
                                           "请移除凭据；本页只保存地址 / 命令文本。")
            }
            return ""
        }

        private func fieldLabel(_ text: String) -> some View {
            Text(text)
                .font(Airi.captionFont.weight(.medium))
                .foregroundStyle(PrototypeShell.muted)
        }

        private func field(_ placeholder: String, text: Binding<String>) -> some View {
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(Airi.footnoteFont)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(PrototypeShell.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                }
        }
    }

    // MARK: - Skill editor (custom skills)

    private func skillEditorForm(_ draft: SkillDraft) -> some View {
        SkillEditorForm(draft: draft,
                        onCancel: { skillEditor = nil },
                        onSave: { updated in
                            let command = updated.command.trimmingCharacters(in: .whitespaces)
                                .lowercased()
                                .replacingOccurrences(of: " ", with: "-")
                            let skill = AssistantSkill(
                                id: updated.id.isEmpty ? "custom-\(updated.command.isEmpty ? UUID().uuidString.prefix(6).lowercased() : command)" : updated.id,
                                name: updated.name.trimmingCharacters(in: .whitespaces),
                                command: command.isEmpty ? UUID().uuidString.prefix(6).lowercased() : command,
                                skillDescription: updated.skillDescription.trimmingCharacters(in: .whitespaces),
                                scope: updated.scope,
                                enabled: true,
                                instructions: updated.instructions.trimmingCharacters(in: .whitespaces),
                                source: updated.id.isEmpty
                                    ? "自定义 · \(Date.now.formatted(date: .abbreviated, time: .shortened))"
                                    : SkillsStore.shared.skill(updated.id)?.source ?? "自定义")
                            if updated.id.isEmpty { SkillsStore.shared.add(skill) } else { SkillsStore.shared.update(skill) }
                            selectedSkillID = skill.id
                            skillEditor = nil
                            setFeedback(PrototypeShell.text("Skill saved; enable it to surface in the picker.", "技能已保存；启用后出现在选择器中。"))
                        })
    }

    private struct SkillEditorForm: View {
        @State var draft: SkillDraft
        let onCancel: () -> Void
        let onSave: (SkillDraft) -> Void
        @State private var error = ""

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(draft.id.isEmpty ? PrototypeShell.text("Add Skill", "添加 Skill")
                                       : PrototypeShell.text("Edit Skill", "编辑 Skill"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(PrototypeShell.ink)
                Text(PrototypeShell.text("Chat applies instructions when this skill is explicitly selected. Work saves the selection but does not currently apply skill instructions. A skill never grants file or command permissions.",
                                         "Chat 会在明确选择此技能时应用指令。Work 会保存选择，但目前不会应用技能指令。技能不授予任何文件或命令权限。"))
                    .font(Airi.captionFont)
                    .foregroundStyle(PrototypeShell.muted)

                fieldLabel(PrototypeShell.text("Name", "名称"))
                field("清晰表达", text: Binding(get: { draft.name }, set: { draft.name = $0 }))
                fieldLabel(PrototypeShell.text("Slash command", "指令名（/skill 后缀）"))
                field("clear-writing", text: Binding(get: { draft.command }, set: { draft.command = $0 }))
                fieldLabel(PrototypeShell.text("Scope", "适用范围"))
                Picker(selection: Binding(get: { draft.scope }, set: { draft.scope = $0 })) {
                    Text(PrototypeShell.text("Normal chat & Workspace", "普通聊天与 Workspace")).tag("chat")
                    Text(PrototypeShell.text("Workspace only", "仅 Workspace")).tag("workspace")
                } label: {}
                .pickerStyle(.segmented)
                .labelsHidden()
                fieldLabel(PrototypeShell.text("Description", "说明"))
                field(PrototypeShell.text("What this skill does", "这个技能做什么"), text: Binding(
                    get: { draft.skillDescription }, set: { draft.skillDescription = $0 }))
                fieldLabel(PrototypeShell.text("Reusable instructions", "可复用指令"))
                TextField(PrototypeShell.text("How the assistant should respond", "助手应如何组织回复"),
                          text: Binding(get: { draft.instructions }, set: { draft.instructions = $0 }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Airi.footnoteFont)
                    .lineLimit(3...6)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(PrototypeShell.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                    }

                if !error.isEmpty {
                    Text(error)
                        .font(Airi.captionFont)
                        .foregroundStyle(PrototypeShell.danger)
                }

                HStack(spacing: 8) {
                    Button {
                        if draft.name.trimmingCharacters(in: .whitespaces).isEmpty
                            || draft.instructions.trimmingCharacters(in: .whitespaces).isEmpty {
                            error = PrototypeShell.text("Please fill in the name and instructions.", "请填写名称与可复用指令。")
                            return
                        }
                        error = ""
                        onSave(draft)
                    } label: {
                        Text(PrototypeShell.text("Save skill", "保存技能"))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .background(Airi.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button(PrototypeShell.text("Cancel", "取消"), action: onCancel)
                        .buttonStyle(.plain)
                        .font(Airi.footnoteFont)
                        .foregroundStyle(PrototypeShell.muted)
                }
                .padding(.top, 4)
            }
        }

        private func fieldLabel(_ text: String) -> some View {
            Text(text)
                .font(Airi.captionFont.weight(.medium))
                .foregroundStyle(PrototypeShell.muted)
        }

        private func field(_ placeholder: String, text: Binding<String>) -> some View {
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(Airi.footnoteFont)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(PrototypeShell.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                }
        }
    }

    // MARK: - Remove confirm

    private func removeConfirm(_ server: MCPServerEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(PrototypeShell.text("Remove MCP server", "移除 MCP 服务器"))
                .font(.system(size: 17, weight: .semibold))
            Text(PrototypeShell.text("Removes the saved config; task capability snapshots are unchanged.",
                                     "仅移除已保存的配置，现有任务快照不变。"))
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
            Text(server.name)
                .font(Airi.bodyFont.weight(.medium))
            Text(server.endpointDisplay)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(PrototypeShell.muted)
            HStack {
                Spacer()
                Button(L("Cancel")) { removeTarget = nil }
                    .keyboardShortcut(.cancelAction)
                Button(PrototypeShell.text("Remove server", "移除服务器")) {
                    MCPCapabilityCenter.shared.remove(id: server.id)
                    selectedServerID = MCPCapabilityCenter.shared.servers.first?.id ?? ""
                    removeTarget = nil
                    setFeedback(PrototypeShell.text("Server removed.", "已移除服务器。"))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    // MARK: - Small pieces

    /// 探针专用：临时文件里播种两条演示服务器（HTTP 展示项 + stdio），
    /// 真实 ~/.moppet/brain 配置不被触碰。
    static func seedDemoServers() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("moppet-probe-mcp-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let stdioFile = tempDir.appendingPathComponent("mcp.json")
        let httpFile = tempDir.appendingPathComponent("mcp-http.json")
        let stdio = ["demo-project": BrainMCPClient.ServerConfig(command: "demo-project-server", args: ["--local"])]
        if let data = try? JSONEncoder().encode(stdio) {
            try? data.write(to: stdioFile, options: .atomic)
        }
        let http = ["demo-docs": MCPCapabilityCenter.HTTPEndpoint(url: "https://docs.example.test/mcp")]
        if let data = try? JSONEncoder().encode(http) {
            try? data.write(to: httpFile, options: .atomic)
        }
        BrainMCPClient.configFileOverride = stdioFile
        MCPCapabilityCenter.httpConfigFileOverride = httpFile
        MCPCapabilityCenter.shared.reload()
        MCPCapabilityCenter.shared.seedConnectedState("demo-project")
    }

    private func ensureSelection() {
        if tab == "skills", skills.skill(selectedSkillID) == nil, skillEditor == nil {
            selectedSkillID = SkillsStore.shared.skills.first?.id ?? ""
        }
        if tab == "mcp", serverEditor == nil,
           !mcp.servers.contains(where: { $0.id == selectedServerID }) {
            selectedServerID = mcp.servers.first?.id ?? ""
        }
    }

    private func setFeedback(_ text: String) {
        feedback = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if feedback == text { feedback = "" }
        }
    }

    private func glyph(_ icon: PrototypeIconName) -> some View {
        PrototypeIcon(name: icon, size: 22)
            .foregroundStyle(Airi.primary)
            .frame(width: 42, height: 42)
            .background(Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func factChip(_ text: String) -> some View {
        Text(text)
            .font(Airi.caption2Font)
            .foregroundStyle(PrototypeShell.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PrototypeShell.canvas.opacity(0.8),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(Airi.footnoteFont.weight(.semibold))
            .foregroundStyle(PrototypeShell.ink)
            .padding(.top, 24)
            .padding(.bottom, 8)
    }

    private func factRow(_ label: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(label)
                .font(Airi.captionFont)
                .foregroundStyle(PrototypeShell.muted)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(mono ? .system(size: 12, design: .monospaced) : Airi.captionFont)
                .foregroundStyle(PrototypeShell.ink)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func statusColor(_ state: MCPServerEntry.ConnState) -> Color {
        switch state {
        case .connected: Airi.success
        case .connecting, .failed: Airi.warning
        case .disconnected: PrototypeShell.muted
        }
    }

    private enum ButtonKind { case primary, neutral, subtle }

    private func prototypeButton(_ label: String, kind: ButtonKind,
                                 disabled: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(Airi.footnoteFont)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(kind == .primary ? .white
                                 : kind == .subtle ? PrototypeShell.danger : PrototypeShell.ink)
                .background(
                    kind == .primary ? AnyShapeStyle(Airi.primary)
                    : AnyShapeStyle(PrototypeShell.canvas),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if kind != .primary {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(PrototypeShell.separator(increasedContrast: false), lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}
