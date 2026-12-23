import SwiftUI

/// 命令面板里的一条命令。
struct PaletteCommand: Identifiable {
    let id: String
    let title: String
    /// 右侧的快捷键提示（`⌘1` 这种），纯展示——真正的按键由菜单栏持有。
    var shortcut: String? = nil
    let icon: String
    /// 分组标题（Navigation / Actions / Pet）。
    let group: String
    /// 额外匹配词：中文名、别名，让「扫」也能命中 Quick Scan。
    var keywords: [String] = []
    let action: () -> Void
}

/// ⌘K 命令面板（macos-app-design §6）。
///
/// Raycast / Linear / Codex 的共同形态：一个搜索框 + 分组结果 + 全键盘操作。
/// 目标是「不碰触控板也能到达 App 的任何地方」，所以选中项永远存在、方向键
/// 在结果里循环、Return 立刻执行、Esc 关闭。
struct CommandPalette: View {
    let commands: [PaletteCommand]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var query = ""
    @State private var selectedID: String?
    @FocusState private var searchFocused: Bool

    /// 过滤后的结果，保持声明顺序（分组不被打散）。
    private var results: [PaletteCommand] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return commands }
        return commands.compactMap { command in
            Self.score(trimmed, command).map { (command, $0) }
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    private var groups: [(title: String, items: [PaletteCommand])] {
        var order: [String] = []
        var buckets: [String: [PaletteCommand]] = [:]
        for command in results {
            if buckets[command.group] == nil { order.append(command.group) }
            buckets[command.group, default: []].append(command)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider().overlay(Airi.prototypeSeparator)
            content
        }
        .frame(width: 640)
        .frame(maxHeight: 480)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Airi.prototypeSeparator, lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
        .onAppear {
            searchFocused = true
            selectedID = commands.first?.id
        }
        .onChange(of: query) { _, _ in
            // 结果集变了就回到第一条，避免选中项悬空。
            selectedID = results.first?.id
        }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    // MARK: - Pieces

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Airi.neutral500)
                .accessibilityHidden(true)
            TextField(L("Search pages and actions"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($searchFocused)
                .onSubmit(run)
                .accessibilityLabel(L("Search pages and actions"))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Airi.neutral400)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Clear"))
            }
            Text("esc")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Airi.neutral400)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Airi.neutral100.opacity(0.7)))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
    }

    @ViewBuilder
    private var content: some View {
        if results.isEmpty {
            VStack(spacing: 6) {
                Text(String(format: L("No commands match “%@”"), query))
                    .font(Airi.bodyFont.weight(.medium))
                    .foregroundStyle(.primary)
                Text(L("Try a page name — Clean, Analyze, Settings — or an action."))
                    .font(Airi.captionFont)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(groups, id: \.title) { group in
                            Text(group.title)
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(1.2)
                                .textCase(.uppercase)
                                .foregroundStyle(contrast == .increased ? .primary : .secondary)
                                .padding(.horizontal, 16)
                                .padding(.top, group.title == groups.first?.title ? 10 : 14)
                                .padding(.bottom, 4)
                            ForEach(group.items) { command in
                                row(command)
                                    .id(command.id)
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
                .frame(maxHeight: 400)
                .onChange(of: selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func row(_ command: PaletteCommand) -> some View {
        let selected = command.id == selectedID
        return Button {
            command.action()
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: command.icon)
                    .font(.system(size: 15, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 20)
                    .foregroundStyle(selected ? Color.white : Airi.neutral500)
                Text(command.title)
                    .font(Airi.bodyFont)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                Spacer(minLength: 8)
                if let shortcut = command.shortcut {
                    Text(shortcut)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Airi.neutral500)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    // 选中底色用 actionBlue：primary 在深色模式是浅蓝，
                    // 白字压在上面只有 2.3:1。
                    .fill(selected ? Airi.actionBlue : .clear)
                    .padding(.horizontal, 8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            // 鼠标也是光标：悬停即选中，键盘与鼠标不会各选各的。
            if hovering { selectedID = command.id }
        }
        .accessibilityLabel(command.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Behaviour

    private func move(_ delta: Int) {
        let items = results
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == selectedID } ?? 0
        // 循环：按住 ⌥ 不松手时可以绕回顶部。
        let next = (current + delta + items.count) % items.count
        selectedID = items[next].id
    }

    private func run() {
        guard let command = results.first(where: { $0.id == selectedID }) ?? results.first else { return }
        command.action()
        dismiss()
    }

    /// 子序列打分：字符按顺序出现即可命中，连续命中与词首命中加权。
    /// 空 query 由调用方短路，这里永远有内容。
    static func score(_ query: String, _ command: PaletteCommand) -> Int? {
        let needle = query.lowercased()
        let haystacks = ([command.title] + command.keywords).map { $0.lowercased() }
        var best: Int?
        for haystack in haystacks {
            if let range = haystack.range(of: needle) {
                // 整串命中：越靠前分越高（标题里搜「cle」比描述里搜到更准）。
                let prefixBonus = haystack.distance(from: haystack.startIndex, to: range.lowerBound) == 0 ? 40 : 20
                best = max(best ?? 0, 100 + prefixBonus)
                continue
            }
            guard let fuzzy = fuzzyScore(needle, haystack) else { continue }
            best = max(best ?? 0, fuzzy)
        }
        return best
    }

    private static func fuzzyScore(_ needle: String, _ haystack: String) -> Int? {
        var score = 0
        var streak = 0
        var index = haystack.startIndex
        for character in needle {
            guard let found = haystack[index...].firstIndex(of: character) else { return nil }
            if found == index { streak += 1; score += 4 + streak * 2 }
            else { streak = 0; score += 1 }
            index = haystack.index(after: found)
        }
        return score
    }
}

#if DEBUG
/// `--probe-render palette`：离屏检查命令面板的分组、选中态与快捷键提示。
/// 材质在离屏路径下画不出来，所以垫一层壁纸色做背景。
struct CommandPalettePreview: View {
    private let sample: [PaletteCommand] = [
        PaletteCommand(id: "1", title: L("Dashboard"), shortcut: "⌘1",
                       icon: "square.grid.2x2", group: L("Pages"), action: {}),
        PaletteCommand(id: "2", title: L("Cache Clean"), shortcut: "⌘2",
                       icon: "paintbrush", group: L("Pages"), action: {}),
        PaletteCommand(id: "3", title: L("Large Files"), shortcut: "⌘8",
                       icon: "doc.text", group: L("Pages"), action: {}),
        PaletteCommand(id: "4", title: L("Quick Scan & Clean"), shortcut: "⌘S",
                       icon: "sparkles", group: L("Actions"), action: {}),
        PaletteCommand(id: "5", title: L("Open AI Chat"), shortcut: "⌘⇧K",
                       icon: "bubble.left.and.bubble.right", group: L("Actions"), action: {}),
        PaletteCommand(id: "6", title: L("Show / Hide Pet"), shortcut: "⌘P",
                       icon: "pawprint", group: L("Pet"), action: {}),
    ]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(nsColor: NSColor(hex: "#E8EDF2")),
                                    Color(nsColor: NSColor(hex: "#F7F4EF"))],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            CommandPalette(commands: sample)
                .padding(.vertical, 40)
        }
    }
}
#endif
