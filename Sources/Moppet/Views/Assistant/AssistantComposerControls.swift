import SwiftUI

/// Shared chrome for the assistant composer. The composer is the most-used
/// control in the window, so its icon buttons, hover feedback and send affordance
/// live here instead of being re-drawn slightly differently in Chat and
/// Workspace.
struct AssistantComposerIconButton: View {
    let systemName: String
    var help: String = ""
    var accessibilityLabel: String? = nil
    var tint: Color = PrototypeShell.muted
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(Airi.captionFont.weight(.medium))
                .foregroundStyle(isEnabled ? tint : PrototypeShell.muted.opacity(0.45))
                .frame(width: 28, height: 28)
                .background(hovering && isEnabled
                                ? PrototypeShell.ink.opacity(0.06) : .clear,
                            in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            guard isEnabled else { return }
            hovering = inside
        }
        .help(help)
        .accessibilityLabel(Text(accessibilityLabel ?? help))
    }
}

/// The circular send affordance. Kept as a label (not a Button) so callers can
/// wrap it in `assistantAction` and keep the mounted smoke-test action.
struct AssistantComposerSendGlyph: View {
    let enabled: Bool

    @State private var hovering = false

    var body: some View {
        PrototypeIcon(name: .send, size: 15)
            .foregroundStyle(enabled ? Color.white : PrototypeShell.muted.opacity(0.5))
            .frame(width: 30, height: 30)
            .background(enabled
                            ? (hovering ? Airi.actionBlue.opacity(0.88) : Airi.actionBlue)
                            : PrototypeShell.ink.opacity(0.07),
                        in: Circle())
            .overlay {
                if !enabled {
                    Circle()
                        .strokeBorder(Airi.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Circle())
            .onHover { inside in
                hovering = inside
            }
    }
}
