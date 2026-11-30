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
        [(L("Insights"), [.status, .analyze, .network, .history])]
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

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    assistantRow
                        .padding(.bottom, Airi.sidebarRowGap)
                    section(RouteGroup.top, bandGap: 0)
                    section(RouteGroup.cleaning, bandGap: Airi.sidebarBandGap)
                    section(RouteGroup.system, bandGap: Airi.sidebarBandGap)
                    section(RouteGroup.insights, bandGap: Airi.sidebarBandGap)
                    // Keep the final routes in the scrollable flow at 980 × 640.
                    section(RouteGroup.bottom, bandGap: Airi.sidebarBandGap)
                }
                .padding(.horizontal, Airi.sidebarListInset)
                .padding(.bottom, Airi.space2)
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The split view supplies its own sidebar material on macOS 26.
        .background {
            if reduceTransparency {
                PrototypeShell.chrome
            } else if !OSCompat.usesLiquidGlass {
                PrototypeShell.chrome.opacity(0.56)
            }
        }
        .navigationSplitViewColumnWidth(min: 208, ideal: 218, max: 270)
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
        .padding(.bottom, 12)
        .background(WindowDragArea())
    }

    @ViewBuilder
    private func section(_ rows: [(label: String, routes: [Route])],
                         bandGap: CGFloat) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            VStack(alignment: .leading, spacing: 0) {
                if !row.label.isEmpty {
                    Text(row.label)
                        .font(Airi.footnoteFont.weight(.semibold))
                        .foregroundStyle(contrast == .increased ? PrototypeShell.ink : PrototypeShell.muted)
                        .padding(.leading, Airi.sidebarRowPadding)
                        .padding(.bottom, Airi.space1)
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(spacing: Airi.sidebarRowGap) {
                    ForEach(row.routes) { item in
                        rowView(item)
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
            isActive: false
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
                                isActive: route == item, shortcutHint: shortcut) {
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
        case .skillsMcp: .box
        case .settings: .settings
        }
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
    let action: () -> Void

    @State private var hovering = false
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

        Button(action: action) {
            HStack(spacing: Airi.space2) {
                Group {
                    if let prototypeIcon {
                        PrototypeIcon(name: prototypeIcon, size: 15)
                            .foregroundStyle(isActive ? Color.accentColor : PrototypeShell.muted)
                    } else {
                        Image(systemName: icon)
                            .font(Airi.bodyFont.weight(.medium))
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(isActive ? Color.accentColor : PrototypeShell.muted)
                    }
                }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
                Text(title)
                    .font(isActive ? Airi.sidebarRowActiveFont : Airi.sidebarRowFont)
                    .foregroundStyle(isActive || hovering || contrast == .increased
                                     ? PrototypeShell.ink : PrototypeShell.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, Airi.sidebarRowPadding)
            .frame(maxWidth: .infinity, minHeight: Airi.sidebarRowHeight, alignment: .leading)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(isActive
                                   ? Color.accentColor.opacity(contrast == .increased ? 0.65 : 0.22)
                                   : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(title + shortcut)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
