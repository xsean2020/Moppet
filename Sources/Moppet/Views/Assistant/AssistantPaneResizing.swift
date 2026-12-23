import AppKit
import SwiftUI

/// Shared geometry for the navigation rail and the Work inspector.
enum AssistantPaneMetrics {
    static let railDefault: CGFloat = 232
    static let railMin: CGFloat = 180
    static let railMax: CGFloat = 360
    static let railCollapseThreshold: CGFloat = 140
    static let railCollapsed: CGFloat = 56

    static let inspectorDefault: CGFloat = 300
    static let inspectorMin: CGFloat = 260
    static let inspectorMax: CGFloat = 480
    static let inspectorCollapseThreshold: CGFloat = 200

    static let centerMin: CGFloat = 420

    static let railWidthKey = "assistant.rail.width"
    static let railCollapsedKey = "assistant.rail.collapsed"
    static let inspectorWidthKey = "assistant.inspector.width"

    static func clampRailWidth(_ proposed: CGFloat,
                               windowWidth: CGFloat,
                               inspectorWidth: CGFloat,
                               inspectorVisible: Bool) -> CGFloat {
        let inspector = inspectorWidth.isFinite
            ? min(inspectorMax, max(inspectorMin, inspectorWidth)) : inspectorDefault
        let reserved = centerMin + (inspectorVisible ? inspector : 0)
        let availableMax = max(railMin, min(railMax, windowWidth - reserved))
        return min(availableMax, max(railMin, proposed.isFinite ? proposed : railDefault))
    }

    static func clampInspectorWidth(_ proposed: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let availableMax = max(inspectorMin, min(inspectorMax, availableWidth - centerMin - 1))
        return min(availableMax, max(inspectorMin, proposed.isFinite ? proposed : inspectorDefault))
    }
}

/// Draft widths update during the gesture; persistence happens on release.
struct AssistantResizeHandle: View {
    enum Edge { case leading, trailing }

    @Binding var width: CGFloat
    let edge: Edge
    let defaultWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    var collapseThreshold: CGFloat? = nil
    var onCollapse: (() -> Void)? = nil
    var onCommit: ((CGFloat) -> Void)? = nil

    @State private var dragStart: CGFloat?
    @State private var hovering = false

    private var active: Bool { hovering || dragStart != nil }

    var body: some View {
        Rectangle()
            .fill(active ? Airi.primary.opacity(0.35) : Color.clear)
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                guard hovering != inside else { return }
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear {
                if hovering { NSCursor.pop(); hovering = false }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStart == nil { dragStart = width }
                        let delta = edge == .trailing ? value.translation.width
                                                      : -value.translation.width
                        width = min(maxWidth, (dragStart ?? width) + delta)
                    }
                    .onEnded { _ in
                        defer { dragStart = nil }
                        if let collapseThreshold, width < collapseThreshold {
                            onCollapse?()
                            return
                        }
                        commit(width)
                    }
            )
            .onTapGesture(count: 2) { commit(defaultWidth) }
            .accessibilityLabel(Text(PrototypeShell.text("Resize pane", "调整面板宽度")))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: commit(width + 16)
                case .decrement: commit(width - 16)
                @unknown default: break
                }
            }
    }

    private func commit(_ proposed: CGFloat) {
        let committed = min(maxWidth, max(minWidth, proposed))
        width = committed
        onCommit?(committed)
    }
}

/// Keeps drag state local to the rail frame instead of the Assistant root.
struct AssistantRailWidthModifier<Compact: View>: ViewModifier {
    @AppStorage(AssistantPaneMetrics.railWidthKey)
    private var storedWidth = Double(AssistantPaneMetrics.railDefault)
    @AppStorage(AssistantPaneMetrics.inspectorWidthKey)
    private var inspectorStoredWidth = Double(AssistantPaneMetrics.inspectorDefault)
    @State private var draftWidth: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Environment(\.colorScheme) private var scheme

    /// Hoisted out of this modifier so the rail's own collapse chevron can reach
    /// it. When the flag lived here, the chevron had to hide the whole rail
    /// (`railVisible = false`) — a view removal, which cannot morph — while only
    /// dragging the splitter past the threshold reached the animated path.
    @Binding var collapsed: Bool

    let windowWidth: CGFloat
    let inspectorVisible: Bool
    let compactContent: (@escaping () -> Void) -> Compact

    private var maximumWidth: CGFloat {
        AssistantPaneMetrics.clampRailWidth(AssistantPaneMetrics.railMax,
                                            windowWidth: windowWidth,
                                            inspectorWidth: CGFloat(inspectorStoredWidth),
                                            inspectorVisible: inspectorVisible)
    }

    private var expandedWidth: CGFloat {
        AssistantPaneMetrics.clampRailWidth(CGFloat(storedWidth),
                                            windowWidth: windowWidth,
                                            inspectorWidth: CGFloat(inspectorStoredWidth),
                                            inspectorVisible: inspectorVisible)
    }

    private var displayedWidth: CGFloat {
        if let draftWidth {
            return max(AssistantPaneMetrics.railCollapsed, min(maximumWidth, draftWidth))
        }
        if collapsed { return AssistantPaneMetrics.railCollapsed }
        return expandedWidth
    }

    /// The width the *content* is laid out at.
    ///
    /// While the user drags the handle the content must reflow with the width —
    /// they are resizing it. While the rail collapses or expands it must not:
    /// the surface travels and the content crossfades, so laying it out at an
    /// in-flight width would rewrap every label mid-fade. `draftWidth` is the
    /// discriminator, and it is nil during the collapse/expand transition.
    private var contentLayoutWidth: CGFloat {
        draftWidth != nil ? displayedWidth : expandedWidth
    }

    func body(content: Content) -> some View {
        // ONE glass surface across both states. Swapping the compact rail in
        // with an `if` removes one glass view and inserts another; two surfaces
        // that never co-exist have no geometry to match, so the collapse reads
        // as a cut. The material therefore lives here, outside the conditional,
        // and only the content inside crossfades while the width interpolates.
        ZStack(alignment: .topLeading) {
            content
                .frame(width: contentLayoutWidth, alignment: .topLeading)
                .opacity(collapsed ? 0 : 1)
                .allowsHitTesting(!collapsed)
                .accessibilityHidden(collapsed)

            compactContent { collapsed = false }
                .frame(width: AssistantPaneMetrics.railCollapsed, alignment: .topLeading)
                .opacity(collapsed ? 1 : 0)
                .allowsHitTesting(collapsed)
                .accessibilityHidden(!collapsed)
        }
        // Clip the CONTENT, never the material: clipping a glass view cuts the
        // outer lensing that defines it.
        .frame(width: displayedWidth, alignment: .topLeading)
        .clipped()
        .frame(width: displayedWidth)
        // Material, not glass: a full-height column has no rounded edge to lens
        // at, so the material renders invisibly here either way. The collapse
        // morph below is what this surface exists to carry.
        .background {
            if reduceTransparency { PrototypeShell.chrome }
            else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay {
                        LinearGradient(colors: [MoppetGlass.pearl, MoppetGlass.silver],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
                            .opacity(scheme == .dark ? 0.72 : 0.52)
                            .allowsHitTesting(false)
                    }
                    // 标题栏那一行要一条料拉通：右半（内容上方）是系统工具栏
                    // 玻璃，左半（侧栏上方）只能是侧栏自己的材质。两者透光
                    // 差 6%（0.47 vs 0.41）、灰底差 16（64 vs 80），并排就是
                    // 一条竖缝。补 10% 浅灰把侧栏这半提到同一档。
                    .overlay(alignment: .top) {
                        LinearGradient(
                            colors: [Color(white: 0.92).opacity(0.10), .clear],
                            startPoint: .top, endPoint: .bottom)
                            .frame(height: 52)
                            .allowsHitTesting(false)
                    }
                    // 必须在 overlay 之后再忽略安全区：放在前面的话 overlay
                    // 仍以「侧栏顶部」为原点，52pt 全落到正文上去了。
                    .ignoresSafeArea(edges: .top)
            }
        }
        // Context lives outside the conditional and is gated once, here.
        .animation(Airi.panel(reduceMotion), value: collapsed)
        .overlay(alignment: .trailing) {
            AssistantResizeHandle(
                width: Binding(get: { displayedWidth }, set: { draftWidth = $0 }),
                edge: .trailing,
                defaultWidth: AssistantPaneMetrics.railDefault,
                minWidth: AssistantPaneMetrics.railMin,
                maxWidth: maximumWidth,
                collapseThreshold: AssistantPaneMetrics.railCollapseThreshold,
                onCollapse: {
                    draftWidth = nil
                    collapsed = true
                },
                onCommit: { value in
                    storedWidth = Double(value)
                    collapsed = false
                    draftWidth = nil
                })
                .zIndex(1)
        }
    }
}

struct AssistantInspectorWidthModifier: ViewModifier {
    @AppStorage(AssistantPaneMetrics.inspectorWidthKey)
    private var storedWidth = Double(AssistantPaneMetrics.inspectorDefault)
    @State private var draftWidth: CGFloat?

    let availableWidth: CGFloat
    var onCollapse: (() -> Void)? = nil

    private var displayedWidth: CGFloat {
        if let draftWidth { return max(60, min(maximumWidth, draftWidth)) }
        return AssistantPaneMetrics.clampInspectorWidth(CGFloat(storedWidth), availableWidth: availableWidth)
    }

    private var maximumWidth: CGFloat {
        AssistantPaneMetrics.clampInspectorWidth(AssistantPaneMetrics.inspectorMax,
                                                 availableWidth: availableWidth)
    }

    func body(content: Content) -> some View {
        content
            .frame(width: displayedWidth)
            .clipped()
            .overlay(alignment: .leading) {
                AssistantResizeHandle(
                    width: Binding(get: { displayedWidth }, set: { draftWidth = $0 }),
                    edge: .leading,
                    defaultWidth: AssistantPaneMetrics.inspectorDefault,
                    minWidth: AssistantPaneMetrics.inspectorMin,
                    maxWidth: maximumWidth,
                    collapseThreshold: AssistantPaneMetrics.inspectorCollapseThreshold,
                    onCollapse: {
                        draftWidth = nil
                        onCollapse?()
                    },
                    onCommit: { value in
                        storedWidth = Double(value)
                        draftWidth = nil
                    })
                    .zIndex(1)
            }
    }
}
