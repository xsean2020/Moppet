import SwiftUI
import AppKit

// MARK: - Surface system
//
// 三类表面（卡片 / 分组卡 / 内嵌输入槽）此前每个视图各自拼 `fill + stroke +
// shadow`，结果同一页里的卡片深浅不一：`SettingsCard`、`GroupedCard`、
// `IconItemCard`、`EmptyStateCard` 各有一份几乎相同但数值不同的实现，还有大量
// 视图直接内联 `RoundedRectangle().fill(...)`。本文件把「一张表面长什么样」
// 收成一个修饰符，所有卡片共享同一组填充渐变、内高光、发丝描边和阴影梯度。
//
// 设计取向是克制：靠 1pt 内高光 + 极轻阴影建立层次，不引入彩色描边或重投影，
// 保证卡片叠在半透明窗口材质上仍然像系统原生面板，而不是「网页卡片」。

extension EnvironmentValues {
    /// Reserve live refraction for a small, bounded set of dashboard tiles.
    @Entry var airiRefractiveCards = false
}

enum AiriSurfaceTone {
    /// 普通内容卡：白底卡片 / 深色玻璃卡。
    case card
    /// 分组列表卡（System Settings 那种一整块 + 行间分隔）。
    case grouped
    /// 内嵌槽位：搜索框、代码块、输入区域 —— 比卡片更暗、更低。
    case inset
}

/// 卡片填充：上浅下深的极轻渐变。纯色填充在半透明窗口材质上会显得平，而
/// 真实玻璃面板总是顶部受光，这点差异就是「有厚度」和「一张色块」的区别。
private struct AiriSurfaceModifier: ViewModifier {
    var tone: AiriSurfaceTone = .card
    var cornerRadius: CGFloat = Airi.radiusCard
    /// 悬浮层级：仪表盘指标卡、弹层用 raised，普通列表卡保持 flat。
    var raised: Bool = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.airiRefractiveCards) private var refractive

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    private var night: Bool { colorScheme == .dark }

    private var frost: LinearGradient {
        let top = tone == .card ? Airi.surfaceCardTop : Airi.surfaceGroupedTop
        let base = tone == .card ? Airi.surfaceCardBottom : Airi.surfaceGroupedBottom
        return LinearGradient(colors: [top.opacity(night ? 0.74 : 0.92),
                                       base.opacity(night ? 0.68 : 0.78)],
                              startPoint: .top, endPoint: .bottom)
    }

    func body(content: Content) -> some View {
        content.background {
            if reduceTransparency || contrast == .increased {
                shape.fill(Airi.prototypeOpaqueCardBackground)
                    .overlay(shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.6 : 0.18)))
            } else if tone == .inset {
                shape.fill(Airi.surfaceInset)
                    .overlay(shape.strokeBorder(Airi.surfaceInsetBorder))
            } else if #available(macOS 26.0, *), refractive {
                shape.fill(frost.opacity(0.67))
                    .glassEffect(.clear, in: shape)
                    .overlay(AiriLensEdge(radius: cornerRadius, strength: raised ? 0.5 : 0.24))
                    .background {
                        // A thin perimeter casts the shadow without dimming the centre.
                        shape.inset(by: 1.5)
                            .stroke(Color(red: 0.05, green: 0.16, blue: 0.36).opacity(night ? 0.20 : 0.10),
                                    lineWidth: 3)
                            .blur(radius: raised ? 8 : 6)
                            .offset(y: raised ? 7 : 4)
                    }
            } else {
                // The backing is a single smooth canvas. Transmit it directly
                // instead of adding one live backdrop filter to every table row.
                shape.fill(frost)
                    .shadow(color: Color(red: 0.03, green: 0.12, blue: 0.28)
                        .opacity(night ? 0.20 : (raised ? 0.10 : 0.055)),
                            radius: raised ? 10 : 5, y: raised ? 4 : 2)
                    .overlay(AiriLensEdge(radius: cornerRadius, strength: tone == .grouped ? 0.26 : 0.38))
            }
        }
    }
}

extension View {
    /// 统一的卡片/槽位表面。所有卡片都应当走这里，避免同页出现两套阴影。
    func airiSurface(_ tone: AiriSurfaceTone = .card,
                     cornerRadius: CGFloat = Airi.radiusCard,
                     raised: Bool = false) -> some View {
        modifier(AiriSurfaceModifier(tone: tone, cornerRadius: cornerRadius, raised: raised))
    }

    /// 悬停时轻微抬起的卡片表面（可点卡片用）。
    func airiLiftedSurface(_ isLifted: Bool,
                           cornerRadius: CGFloat = Airi.radiusCard) -> some View {
        airiSurface(.card, cornerRadius: cornerRadius, raised: isLifted)
    }
}

// MARK: - Menu chip
//
// 原生 `Picker` 在 macOS 上渲染成 NSPopUpButton：灰色圆角条 + 系统箭头，放在
// 一个自绘度很高的界面里像上一代控件，而且和同一行的搜索框、胶囊按钮完全不是
// 一套语言。这里换成胶囊筛选 chip：图标 + 当前值 + 细箭头，点击弹原生菜单。

struct AiriMenuOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

struct AiriMenuChip<Value: Hashable>: View {
    var icon: String? = nil
    var options: [AiriMenuOption<Value>]
    @Binding var selection: Value
    /// VoiceOver 名称。胶囊上显示的是当前值，读屏需要说明「这是哪个筛选器」。
    var accessibilityTitle: String? = nil

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var currentLabel: String {
        options.first(where: { $0.value == selection })?.label
            ?? options.first?.label ?? ""
    }

    private var foreground: Color {
        guard isEnabled else { return Airi.neutral400 }
        return hovering ? Airi.primary : Airi.neutral800
    }

    var body: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(Airi.caption2Font.weight(.semibold))
                }
                Text(currentLabel)
                    .font(Airi.captionFont.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(hovering ? 0.9 : 0.55)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(hovering && isEnabled
                               ? Airi.neutral100.opacity(0.9)
                               : Color.clear)
            )
            .overlay(
                Capsule().strokeBorder(
                    contrast == .increased ? Color.primary.opacity(0.5) : Airi.surfaceBorder,
                    lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 && isEnabled }
        .airiAnimation(Airi.hoverAnimation, value: hovering)
        .accessibilityLabel(Text(accessibilityTitle ?? currentLabel))
    }
}

// MARK: - Search field

/// 统一搜索框：放大镜 + 明文输入 + 清除按钮 + 聚焦描边。视觉上是一个凹陷
/// 槽位（inset tone），与卡片区分开——此前的搜索框是 `neutral100` 实心块，
/// 叠在白卡上几乎看不出边界。
struct AiriSearchField: View {
    let placeholder: String
    @Binding var text: String
    var accessibilityLabel: String? = nil

    @FocusState private var focused: Bool
    @State private var hovering = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: Airi.space2) {
            Image(systemName: "magnifyingglass")
                .font(Airi.captionFont.weight(.medium))
                .foregroundStyle(focused ? Airi.primary : Airi.neutral500)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(Airi.bodyFont)
                .focused($focused)
                .accessibilityLabel(Text(accessibilityLabel ?? placeholder))
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Airi.captionFont)
                        .foregroundStyle(Airi.neutral400)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(L("Clear")))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .airiSurface(.inset, cornerRadius: Airi.radiusControl)
        .overlay {
            RoundedRectangle(cornerRadius: Airi.radiusControl, style: .continuous)
                .strokeBorder(Airi.primary.opacity(focused ? 0.55 : 0),
                              lineWidth: contrast == .increased ? 2 : 1.5)
                .allowsHitTesting(false)
        }
        .onHover { hovering = $0 }
        .airiAnimation(Airi.hoverAnimation, value: focused)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        // ⌘F（菜单栏「查找」）把焦点交给当前页面上的搜索框。
        .onReceive(NotificationCenter.default.publisher(for: .moppetFocusSearch)) { _ in
            focused = true
        }
    }
}
