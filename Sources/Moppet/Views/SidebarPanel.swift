import SwiftUI
import AppKit

/// Main navigation, in the same visual order as Tools & Space.
enum RouteGroup {
    static var top: [(label: String, routes: [Route])] {
        [("", [.dashboard])]
    }
    static var cleaning: [(label: String, routes: [Route])] {
        [(L("Space Cleanup"), [.clean, .uninstall, .orphans, .purge, .largeFiles, .slim])]
    }
    static var system: [(label: String, routes: [Route])] {
        [(L("Maintenance"), [.hogs, .optimize, .startup])]
    }
    static var insights: [(label: String, routes: [Route])] {
        // Network is a read-only diagnostic, not a cleanup action.
        [(L("Insights"), [.status, .analyze, .network, .history, .tasks])]
    }
    static var bottom: [(label: String, routes: [Route])] {
        // 原型主壳侧栏顺序：操作历史 → Skills 与 MCP → 设置。
        [("", [.skillsMcp, .settings])]
    }
}

struct SidebarPanel: View {
    @Binding var route: Route
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// 用户是否正在用键盘操作这个窗口。窗口刚打开时系统会自动把 key focus
    /// 交给侧栏第一行（`AppleKeyboardUIMode=2` 的全键盘控制下尤其明显），那一次
    /// 并不是“用户在键盘导航”，不该画出焦点位置——否则没被选中的「智能助手」
    /// 看起来就像选中了。鼠标点选行同样让行拿到焦点，但那是点击，所以行的
    /// 点击动作会把标记清掉。
    @State private var keyboardNavigating = false
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        assistantRow
                            .padding(.bottom, Airi.sidebarRowGap)
                        section(RouteGroup.top, bandGap: 0)
                        section(RouteGroup.cleaning, bandGap: Airi.sidebarBandGap)
                        section(RouteGroup.system, bandGap: Airi.sidebarBandGap)
                        section(RouteGroup.insights, bandGap: Airi.sidebarBandGap)
                    }
                    .padding(.horizontal, Airi.sidebarListInset)
                    .padding(.bottom, Airi.space2)
                }
                .scrollIndicators(.never, axes: .vertical)
                .onChange(of: route, initial: true) { _, selection in
                    guard selection != .settings && selection != .skillsMcp else { return }
                    proxy.scrollTo(selection)
                }
            }
            Divider().padding(.horizontal, Airi.sidebarEdgeInset)
            section(RouteGroup.bottom, bandGap: 5)
                .padding(.horizontal, Airi.sidebarListInset)
                .padding(.bottom, 5)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The split view supplies its own sidebar material on macOS 26.
        .background {
            if reduceTransparency {
                PrototypeShell.chrome
            } else {
                LinearGradient(colors: [MoppetGlass.pearl.opacity(0.42), MoppetGlass.silver.opacity(0.34)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(PrototypeShell.chrome.opacity(OSCompat.usesLiquidGlass ? 0 : 0.56))
            }
        }
        .environment(\.sidebarKeyboardNavigating, keyboardNavigating)
        .onAppear { installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
        .navigationSplitViewColumnWidth(min: 208, ideal: 218, max: 270)
    }

    /// A real key press means the user is driving the app from the keyboard, so
    /// from then on the focused row may show where the cursor is. The initial
    /// focus the system parks on the first row never goes through here.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard event.window != nil else { return event }
            DispatchQueue.main.async { keyboardNavigating = true }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private var brandHeader: some View {
        HStack(spacing: 8) {
            // The prototype's dialogue-M mark, tinted like the title text
            // (currentColor in the HTML reference).
            MoppetLogo(size: 20)
                .foregroundStyle(PrototypeShell.ink)
            Text("Moppet")
                .font(Airi.bodyFont.weight(.semibold))
                .foregroundStyle(PrototypeShell.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Airi.sidebarEdgeInset)
        // Leave the system traffic lights and sidebar toggle in the title bar.
        .padding(.top, Airi.sidebarBrandTopInset)
        .padding(.bottom, 9)
        .background(WindowDragArea())
    }

    @ViewBuilder
    private func section(_ rows: [(label: String, routes: [Route])],
                         bandGap: CGFloat) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            VStack(alignment: .leading, spacing: 0) {
                if !row.label.isEmpty {
                    Text(row.label)
                        .font(Airi.sidebarSectionFont.weight(.medium))
                        .foregroundStyle(contrast == .increased ? PrototypeShell.ink : PrototypeShell.muted)
                        .padding(.leading, Airi.sidebarRowPadding)
                        .padding(.bottom, Airi.space1)
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(spacing: Airi.sidebarRowGap) {
                    ForEach(row.routes) { item in
                        rowView(item).id(item)
                    }
                }
            }
            .padding(.top, bandGap)
        }
    }

    private var assistantRow: some View {
        let isProbe = MoppetApp.isOffscreenRenderProbe || ProbeRendering.enabled
        return SidebarRowButton(
            icon: "bubble.left.and.bubble.right",
            prototypeIcon: .chat,
            title: PrototypeShell.text("AI Assistant", "智能助手"),
            isActive: false,
            keyboardNavigating: $keyboardNavigating
        ) {
            guard !isProbe else { return }
            WindowRouter.shared.showChat()
        }
        .disabled(isProbe)
    }

    private func rowView(_ item: Route) -> some View {
        let shortcut = RootView.routeShortcut(item).map { " · ⌘\($0.key.character)" } ?? ""
        return SidebarRowButton(icon: item.icon, prototypeIcon: item.prototypeIcon,
                                title: item.shellTitle,
                                isActive: route == item, shortcutHint: shortcut,
                                keyboardNavigating: $keyboardNavigating) {
            route = item
        }
    }

    private var footer: some View {
        let isPetVisible = PetPanelVisibilityFlag.shared.visible
        let toggleTitle = isPetVisible
            ? PrototypeShell.text("Hide desktop pet", "隐藏桌宠")
            : PrototypeShell.text("Show desktop pet", "显示桌宠")

        return HStack(spacing: 7) {
            Image(systemName: "pawprint")
                .accessibilityHidden(true)
            Text(String(format: L("%@ · desktop pet"), PetIdentity.name))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                PetPanelController.shared.isVisible
                    ? PetPanelController.shared.hide()
                    : PetPanelController.shared.show()
            } label: {
                Image(systemName: isPetVisible ? "eye" : "eye.slash")
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(toggleTitle))
            .help(toggleTitle)
        }
        .font(Airi.footnoteFont)
        .foregroundStyle(contrast == .increased ? PrototypeShell.ink : PrototypeShell.muted)
        .padding(.horizontal, Airi.sidebarEdgeInset)
        .padding(.vertical, 5)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PrototypeShell.separator(increasedContrast: contrast == .increased))
                .frame(height: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Prototype (runtime.js) icon per route — the same glyphs the HTML
/// reference's sidebar draws, so native navigation reads identical to it.
extension Route {
    var prototypeIcon: PrototypeIconName {
        switch self {
        case .dashboard: .grid
        case .clean: .brush
        case .uninstall: .trash
        case .orphans: .box
        case .purge: .code
        case .largeFiles: .file
        case .slim: .scissors
        case .hogs: .drive
        case .optimize: .wand
        case .startup: .power
        case .status: .cpu
        case .analyze: .chart
        case .network: .wifi
        case .history: .clock
        case .tasks: .checkcircle
        case .skillsMcp: .box
        case .settings: .settings
        }
    }
}

private struct SidebarKeyboardNavigationKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True once the user has pressed a key while the sidebar's window was up,
    /// i.e. the focused row is a real keyboard cursor rather than the focus the
    /// system parks on the first key view when the window opens.
    var sidebarKeyboardNavigating: Bool {
        get { self[SidebarKeyboardNavigationKey.self] }
        set { self[SidebarKeyboardNavigationKey.self] = newValue }
    }
}

private struct SidebarRowButton: View {
    let icon: String
    /// Prototype artwork override; SF Symbol when nil.
    var prototypeIcon: PrototypeIconName? = nil
    let title: String
    let isActive: Bool
    /// Trailing hint shown in the tooltip (e.g. " · ⌘3"); routes derive it
    /// in `rowView`, non-route rows (assistant) pass their own or none.
    var shortcutHint: String = ""
    /// 面板级的“键盘正在导航”标记；点击行时清零（点击是选中，不是键盘位置）。
    @Binding var keyboardNavigating: Bool
    let action: () -> Void

    @State private var hovering = false
    /// 键盘焦点单独跟踪：系统焦点环（focusEffect）是一个和选中态几乎一样的
    /// 圆角描边框，而侧栏第一行在窗口打开时就会自动拿到 key focus（全键盘控制
    /// 开启时 AppleKeyboardUIMode=2），结果没被选中的「智能助手」看起来像选中。
    /// 所以关掉系统环，改用左侧一条细竖线表示“键盘当前位置”——不会被误读成选中。
    @FocusState private var keyboardFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var fill: Color {
        if isActive {
            return contrast == .increased ? Color.accentColor.opacity(0.27) : PrototypeShell.selection
        }
        return hovering ? PrototypeShell.hover : .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Airi.sidebarRowRadius, style: .continuous)
        let shortcut = shortcutHint

        Button {
            // 点击行 = 选中/跳转，不是键盘位置：清掉标记，避免点完「智能助手」
            // 之后它因为留住焦点又画出一条焦点提示。
            keyboardNavigating = false
            action()
        } label: {
            HStack(spacing: Airi.space2) {
                Group {
                    if let prototypeIcon {
                        PrototypeIcon(name: prototypeIcon, size: 16)
                            .foregroundStyle(isActive ? MoppetGlass.ink : PrototypeShell.muted)
                    } else {
                        Image(systemName: icon)
                            .font(Airi.bodyFont.weight(.medium))
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(isActive ? MoppetGlass.ink : PrototypeShell.muted)
                    }
                }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
                Text(title)
                    .font(isActive ? Airi.sidebarRowActiveFont : Airi.sidebarRowFont)
                    .foregroundStyle(contrast == .increased || hovering ? PrototypeShell.ink
                                     : (isActive ? MoppetGlass.ink : PrototypeShell.muted))
                    .lineLimit(1)
            }
            .padding(.horizontal, Airi.sidebarRowPadding)
            .frame(maxWidth: .infinity, minHeight: Airi.sidebarRowHeight, alignment: .leading)
            .background {
                if isActive {
                    shape.fill(contrast == .increased ? fill : Airi.primary.opacity(0.115))
                } else {
                    shape.fill(fill)
                }
            }
            .overlay {
                shape.strokeBorder(isActive && contrast == .increased
                                   ? Color.primary.opacity(0.65)
                                   : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .leading) {
                // 键盘焦点提示：只有真的在用键盘、且这一行没被选中时才画。
                // 选中行本身已经有底色说明位置，不必两个指示器叠在一起。
                if keyboardFocused && keyboardNavigating && !isActive {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 2.5, height: 12)
                        .padding(.leading, 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focused($keyboardFocused)
        .focusEffectDisabled()
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(title + shortcut)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
