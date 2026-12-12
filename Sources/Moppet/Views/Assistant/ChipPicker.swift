import SwiftUI

/// 原型 composer 的下拉选择芯片（对应 HTML 的原生 select）：按钮 + 弹出
/// 菜单。不用 `Menu`——它的 label 在离屏渲染与部分系统样式下只可靠绘制
/// 纯文本，图标与多段文本会丢失；Button+popover 全平台确定性。
struct ChipPicker: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        var selected = false
        var disabled = false
        var divider = false
    }

    var fixed = true
    let label: () -> AnyView
    let items: [Item]
    let onSelect: (String) -> Void

    @State private var open = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            open = true
        } label: {
            label()
                .background(hovering && isEnabled
                                ? PrototypeShell.ink.opacity(0.05) : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .onHover { inside in
                    guard isEnabled else { return }
                    hovering = inside
                }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: fixed, vertical: false)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(items) { item in
                    if item.divider {
                        Divider().padding(.vertical, 3)
                    } else {
                        Button {
                            if !item.disabled {
                                onSelect(item.id)
                                open = false
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.selected ? "checkmark" : "circle")
                                    .font(Airi.caption2Font.weight(.semibold))
                                    .foregroundStyle(item.selected ? Airi.primary : .clear)
                                    .frame(width: 12)
                                Text(item.title)
                                    .font(Airi.captionFont)
                                    .foregroundStyle(item.disabled
                                                     ? PrototypeShell.muted.opacity(0.6)
                                                     : PrototypeShell.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                            .background(item.selected
                                        ? Color.accentColor.opacity(0.10) : .clear,
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(item.disabled)
                    }
                }
            }
            .padding(6)
            .frame(width: 240, alignment: .leading)
            // No material here on purpose: a `.popover` already carries the
            // system's own background on macOS, and a second layer inside it
            // only has the first layer's output to sample — the popover reads
            // as mud instead of as a floating menu.
        }
    }
}
