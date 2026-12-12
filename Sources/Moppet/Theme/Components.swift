import SwiftUI
import AppKit

// MARK: - Window vibrancy (NSVisualEffectView, behind-window)

/// The signature macOS frosted-glass window background. Put behind the whole
/// window content; content surfaces (cards) stay solid for readability.
struct WindowVibrancy: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground

    /// Raw NSVisualEffectView swallows clicks and blocks TextField focus —
    /// pass every hit through to the SwiftUI content above it.
    final class PassThroughVibrancy: NSVisualEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            makeWindowTransparent()
        }

        /// `blendingMode = .behindWindow` samples the desktop *behind* the
        /// window, and the window server only offers that backdrop to a window
        /// that is not opaque. SwiftUI hands us an opaque white window
        /// (`isOpaque=true`, `backgroundColor = white`), so the effect view had
        /// nothing to sample and composited as a flat fill — the window looked
        /// like a solid sheet with no glass at all.
        ///
        /// Verified with `--probe-window` (which prints the effect stack):
        /// before this, `isOpaque=true bg=1,1,1,1`; after, `isOpaque=false
        /// bg=0,0,0,0` and the sidebar/detail show the blurred desktop again.
        func makeWindowTransparent() {
            guard let window else { return }
            if window.isOpaque { window.isOpaque = false }
            if window.backgroundColor.alphaComponent != 0 {
                window.backgroundColor = .clear
            }
        }
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = PassThroughVibrancy()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        // Thinner glass: dial the vibrancy layer back so the desktop shows
        // through more (light-mode vibrancy is especially milky at 1.0;
        // 0.7 after the user pushed for even more transparency at 0.8).
        // EXCEPT on macOS 26 (Liquid Glass): the system already tunes material
        // opacity, and reducing alpha below 1 makes the glass composite as a
        // flat/opaque slab — so keep full opacity there.
        view.alphaValue = OSCompat.usesLiquidGlass ? 1.0 : 0.7
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        // SwiftUI re-runs this on every body update and some of those (window
        // resize, appearance change, split-view column toggle) can put the
        // window back to opaque — re-assert rather than trusting the one-shot
        // viewDidMoveToWindow.
        (view as? PassThroughVibrancy)?.makeWindowTransparent()
    }
}

// MARK: - Window drag area (custom title bar support)

/// Plain NSView refuses window-drag; overriding the property makes it draggable.
final class DraggableView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DraggableView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Custom title bar (AIRI style: floating icon+title pill, drag region)

struct AiriTitleBar: View {
    var body: some View {
        HStack(spacing: Airi.space2) {
            Color.clear.frame(width: 68) // room for traffic lights
            HStack(spacing: 6) {
                MoppetLogo(size: 14)
                    .foregroundStyle(Airi.neutral700)
                Text("Moppet")
                    .font(Airi.captionFont.weight(.medium))
                    .foregroundStyle(Airi.neutral700)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(Airi.neutral100.opacity(0.85))
            )
            .overlay(
                Capsule().strokeBorder(Airi.neutral200.opacity(0.6), lineWidth: 1)
            )
            Spacer()
        }
        .padding(.horizontal, Airi.space2)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(WindowDragArea())
    }
}

// MARK: - Page header (sticky, back arrow + 3xl title + small gray subtitle)

struct PageHeader: View {
    let title: String
    let subtitle: String
    var onBack: (() -> Void)?

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var appeared = false

    var body: some View {
        HStack(alignment: .top, spacing: Airi.space3) {
            if let onBack {
                CircleIconButton(icon: "arrow.left", label: L("Back"), action: onBack)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(subtitle)
                    .font(Airi.captionFont)
                    .foregroundStyle(colorSchemeContrast == .increased ? .primary : .secondary)
                Text(title)
                    .font(Airi.pageTitleFont)
                    .foregroundStyle(.primary)
            }
            Spacer()
        }
        .padding(.horizontal, Airi.space4)
        .padding(.top, Airi.space2)
        .opacity(appeared ? 1 : 0)
        .offset(x: appeared ? 0 : 10)
        .onAppear {
            withAnimation(Airi.entranceCurve) { appeared = true }
        }
    }
}

private struct AiriPressFeedbackStyle: ButtonStyle {
    var pressedOpacity: Double = 0.82
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed && isEnabled ? pressedOpacity : 1)
            .animation(Airi.motion(Airi.hoverAnimation, reduceMotion: reduceMotion),
                       value: configuration.isPressed)
    }
}

struct CircleIconButton: View {
    let icon: String
    /// VoiceOver name. Icon-only controls must state what they do.
    let label: String
    var action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var foreground: Color {
        guard isEnabled else { return Airi.neutral400 }
        return hovering ? Airi.primary : Airi.neutral700
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(Airi.bodyFont.weight(.medium))
                .foregroundStyle(foreground)
                .frame(width: 32, height: 32)
                .background(
                    Circle().fill(isEnabled && hovering ? Airi.neutral100 : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(AiriPressFeedbackStyle(pressedOpacity: 0.72))
        .onHover { hovering = $0 }
        .animation(Airi.motion(Airi.controlAnimation, reduceMotion: reduceMotion), value: hovering)
        .help(label)
        .accessibilityLabel(Text(label))
    }
}

// MARK: - Buttons (borderless, soft surface, native press feedback)

enum AiriButtonVariant { case primary, secondary, destructive }

struct AiriButton: View {
    let title: String
    var icon: String? = nil
    var variant: AiriButtonVariant = .primary
    var disabled: Bool = false
    var busy: Bool = false
    let action: () -> Void

    @Environment(\.isEnabled) private var inheritedIsEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var isEffectivelyEnabled: Bool {
        inheritedIsEnabled && !disabled && !busy
    }

    private var showsBusyState: Bool {
        busy && inheritedIsEnabled
    }

    private var surface: Color {
        guard inheritedIsEnabled && (!disabled || showsBusyState) else {
            return Airi.neutral200.opacity(0.55)
        }
        switch variant {
        case .primary: return Airi.actionBlue
        case .secondary: return Airi.secondaryControlFill
        case .destructive: return Airi.actionRed
        }
    }

    private var foreground: Color {
        guard inheritedIsEnabled && (!disabled || showsBusyState) else { return Airi.neutral400 }
        return variant == .secondary ? Airi.neutral900 : Color.white
    }

    var body: some View {
        Button {
            guard isEffectivelyEnabled else { return }
            action()
        } label: {
            HStack(spacing: Airi.space2) {
                if showsBusyState {
                    ProgressView()
                        .controlSize(.small)
                        .tint(foreground)
                } else if let icon {
                    Image(systemName: icon)
                        .font(Airi.captionFont.weight(.semibold))
                }
                Text(title).font(Airi.bodyFont.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .foregroundStyle(foreground)
            .background(
                RoundedRectangle(cornerRadius: Airi.radiusControl, style: .continuous)
                    .fill(surface)
                    .brightness(hovering && isEffectivelyEnabled ? 0.04 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(AiriPressFeedbackStyle(pressedOpacity: 0.86))
        .disabled(!isEffectivelyEnabled)
        .onHover { hovering = $0 && isEffectivelyEnabled }
        .animation(Airi.motion(Airi.hoverAnimation, reduceMotion: reduceMotion), value: hovering)
        .onChange(of: isEffectivelyEnabled) { _, enabled in
            if !enabled { hovering = false }
        }
    }
}

// MARK: - Settings card (rounded-xl, neutral surface)

struct SettingsCard<Content: View>: View {
    var padding: CGFloat = Airi.space3
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var cardFill: Color {
        reduceTransparency || colorSchemeContrast == .increased
            ? Airi.prototypeOpaqueCardBackground
            : Airi.prototypeCardBackground
    }

    private var cardBorder: Color {
        colorSchemeContrast == .increased ? Color.primary.opacity(0.55) : Airi.prototypeSeparator
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Airi.space3) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .fill(cardFill)
                .shadow(color: .black.opacity(0.03), radius: 4, y: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 1)
                // Decorative border must not swallow clicks meant for the
                // controls inside the card — on macOS 26 the stroke shape is
                // hit-tested across its whole bounds, so buttons under it went
                // dead / "insensitive" (Intel/older macOS was fine).
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Grouped list card (System Settings style)

/// One surface holding hairline-separated rows. Rows own their padding; the
/// card owns surface, radius, border and sheen — so a grouped list can never
/// drift away from the single-card look (SettingsCard) it sits next to.
///
/// Why it exists: pages that listed every entry as its own `SettingsCard`
/// read as a stack of unrelated slabs — content pinned left, controls pinned
/// right, a wide empty middle, and a page that scrolled forever.
struct GroupedCard<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var cardFill: Color {
        reduceTransparency || colorSchemeContrast == .increased
            ? Airi.prototypeOpaqueCardBackground
            : Airi.prototypeGroupedBackground
    }

    private var cardBorder: Color {
        colorSchemeContrast == .increased ? Color.primary.opacity(0.55) : Airi.prototypeSeparator
    }

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Clip to the card's own shape. A row that appears/disappears (a
            // section expanding) is laid out at its FINAL height on the first
            // frame while the card's height is still springing towards it — so
            // without this the inserted panel painted outside the card's bottom
            // edge for a beat ("the inner box pops out before the card grows").
            // Clipping makes the reveal follow the card's animated bounds.
            .clipShape(RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                    .fill(cardFill)
                    .shadow(color: .black.opacity(0.03), radius: 4, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                    .strokeBorder(cardBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            )
    }
}

/// Centered, width-capped content column used by every full page.
struct PageColumn: ViewModifier {
    var maxWidth: CGFloat = 720

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Airi.space4)
            .padding(.top, Airi.space3)
            .padding(.bottom, Airi.space4)
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    func pageColumn(maxWidth: CGFloat = 720) -> some View {
        modifier(PageColumn(maxWidth: maxWidth))
    }

    /// The one card/row hairline: a 1pt separator stroke inset by the shape's
    /// corner radius. Pure visual identity with the hand-written overlays it
    /// replaces; call sites keep their own radius because the capability page
    /// uses the 7/8/9/10pt ladder rather than one card radius.
    func airiHairline(cornerRadius: CGFloat = Airi.radiusCard,
                      isActive: Bool = true) -> some View {
        overlay {
            if isActive {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(PrototypeShell.separator(increasedContrast: false),
                                  lineWidth: 1)
            }
        }
    }
}

/// Hairline between rows of a `GroupedCard`. Inset so it starts under the
/// row's text column instead of running to the card edge — that inset is what
/// makes the seam read as "same list, next item" rather than "two cards".
struct GroupedDivider: View {
    var inset: CGFloat = 52

    var body: some View {
        Rectangle()
            .fill(Airi.hairline)
            .frame(height: 1)
            .padding(.leading, inset)
            .allowsHitTesting(false)
    }
}

// MARK: - Ticking number (numericText transition)

/// Animated counter — wraps changes in withAnimation and the digits roll.
struct TickingNumber: View {
    let value: Int
    var body: some View {
        Text("\(value)")
            .contentTransition(.numericText(value: Double(value)))
            .monospacedDigit()
    }
}

// MARK: - Circular progress ring (animated trim)

struct ProgressRing: View {
    var progress: Double        // 0…1
    var lineWidth: CGFloat = 8
    var tint: Color = Airi.primary
    var track: Color = Airi.neutral200
    var showValue: Bool = false
    var valueText: String = ""
    /// Scale the label with the ring: 12pt reads fine in an 84pt ring but
    /// drowns in a 132pt one.
    var valueFontSize: CGFloat = 12

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(tint,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if showValue {
                Text(valueText)
                    .font(.system(size: valueFontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(Airi.neutral700)
                    .monospacedDigit()
            }
        }
        .airiAnimation(.spring(response: 0.2, dampingFraction: 0.9), value: progress)
    }
}

// MARK: - Dot pattern texture (AIRI hover texture: 10px grid of 1px dots)

struct DotPattern: View {
    var spacing: CGFloat = 10
    var radius: CGFloat = 1
    var color: Color = Airi.neutral400
    var opacity: Double

    var body: some View {
        Canvas { context, size in
            let dotColor = color.opacity(0.35)
            var y: CGFloat = spacing
            while y < size.height {
                var x: CGFloat = spacing
                while x < size.width {
                    let rect = CGRect(x: x, y: y, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(dotColor))
                    x += spacing
                }
                y += spacing
            }
        }
        .opacity(opacity)
        .allowsHitTesting(false)
    }
}

// MARK: - IconItemCard (AIRI's signature settings entry card)

struct IconItemCard: View {
    let icon: String
    /// Optional prototype artwork (runtime.js `icon()` names) drawn instead
    /// of the SF Symbol — the dashboard's entry cards use the reference's
    /// own glyphs so the native page reads like the approved HTML.
    var prototypeIcon: PrototypeIconName? = nil
    let title: String
    let subtitle: String
    var metadata: String? = nil
    var tint: Color = Airi.primary
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var cardFill: Color {
        reduceTransparency || colorSchemeContrast == .increased
            ? Airi.prototypeOpaqueCardBackground
            : Airi.prototypeCardBackground
    }

    private var cardBorder: Color {
        colorSchemeContrast == .increased ? Color.primary.opacity(0.55) : Airi.prototypeSeparator
    }

    @State private var hovering = false
    @State private var appeared = false
    private let entranceIndex: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    private var borderColor: Color {
        if colorSchemeContrast == .increased { return Color.primary.opacity(0.65) }
        return hovering && isEnabled ? tint.opacity(0.32) : Airi.prototypeSeparator
    }

    init(icon: String, prototypeIcon: PrototypeIconName? = nil, title: String,
         subtitle: String, metadata: String? = nil,
         tint: Color = Airi.primary, entranceIndex: Double = 0,
         action: @escaping () -> Void) {
        self.icon = icon
        self.prototypeIcon = prototypeIcon
        self.title = title
        self.subtitle = subtitle
        self.metadata = metadata
        self.tint = tint
        self.entranceIndex = entranceIndex
        self.action = action
    }

    var body: some View {
        Button(action: action) { cardContent }
            .buttonStyle(AiriPressFeedbackStyle(pressedOpacity: 0.9))
            .opacity(appeared || reduceMotion ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 8)
            .onAppear {
                if reduceMotion {
                    appeared = true
                } else {
                    withAnimation(Airi.entranceCurve.delay(entranceIndex * 0.05)) {
                        appeared = true
                    }
                }
            }
            .onHover { hovering = $0 && isEnabled }
            .animation(reduceMotion ? nil : Airi.cardAnimation, value: hovering)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(title). \(subtitle)"))
            .accessibilityAddTraits(.isButton)
    }

    /// Leading colour chip + title/subtitle stack. The old version pinned the
    /// card to 132pt and parked a 64pt watermark glyph top-right, which left
    /// ~90pt of dead space under the copy and let long subtitles run into the
    /// illustration. Height is content-driven now; no watermark at all.
    /// The tinted 26pt leading chip: prototype artwork when provided, the SF
    /// Symbol otherwise.
    private var chipGlyph: some View {
        Group {
            if let prototypeIcon {
                PrototypeIcon(name: prototypeIcon, size: 16)
                    .foregroundStyle(tint)
            } else {
                Image(systemName: icon)
                    .font(Airi.cardTitleFont)
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(tint)
            }
        }
        .frame(width: 26, height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint.opacity(0.12))
        )
    }

    private var cardContent: some View {
        HStack(alignment: .top, spacing: Airi.space3) {
            chipGlyph

            VStack(alignment: .leading, spacing: 2) {
                if let metadata {
                    Text(metadata)
                        .font(Airi.footnoteFont)
                        .foregroundStyle(Airi.neutral500)
                }
                Text(title)
                    .font(Airi.emphasisFont)
                    .foregroundStyle(hovering && isEnabled ? tint : Airi.neutral950)
                    .lineLimit(1)
                Text(subtitle)
                    .font(Airi.captionFont)
                    .foregroundStyle(Airi.neutral500)
                    // Reserve the second line so one- and two-line cards in
                    // the same grid row keep identical heights.
                    .lineLimit(2, reservesSpace: true)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(Airi.caption2Font.weight(.semibold))
                .foregroundStyle(Airi.neutral400)
                .padding(.top, 5)
        }
        .padding(Airi.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                    .fill(cardFill)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .strokeBorder(borderColor, lineWidth: colorSchemeContrast == .increased ? 1.5 : 1)
                .allowsHitTesting(false)
        )
        .overlay {
            if hovering && isEnabled && !reduceMotion && colorSchemeContrast != .increased {
                RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                    .fill(tint.opacity(0.025))
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Toggle row (settings-style labeled switch)

struct ToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: Airi.space3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Airi.cardTitleFont).foregroundStyle(Airi.neutral950)
                if let subtitle {
                    Text(subtitle).font(Airi.captionFont).foregroundStyle(Airi.neutral500)
                }
            }
            Spacer()
            if ProbeRendering.enabled {
                // macOS 26 NSSwitch paints no ON fill into an offscreen layer
                // tree — draw the stand-in so probe renders read truthfully.
                ProbeSwitch(isOn: isOn, tint: Airi.primary)
            } else {
                Toggle("", isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusControl, style: .continuous)
                .fill(hovering ? Airi.neutral100.opacity(0.55) : Color.clear)
        )
        .onHover { hovering = $0 }
        .airiAnimation(Airi.hoverAnimation, value: hovering)
    }
}

// MARK: - Reveal item row for scan results

struct FindingRow: View {
    let name: String
    let detail: String
    var body: some View {
        HStack(spacing: Airi.space2) {
            Image(systemName: "doc")
                .font(Airi.caption2Font)
                .foregroundStyle(Airi.neutral400)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(Airi.captionFont).lineLimit(1).truncationMode(.middle)
                Text(detail).font(Airi.caption2Font).foregroundStyle(Airi.neutral500)
            }
            Spacer()
        }
    }
}

// MARK: - Empty state (nothing found / no search results / no history)

/// Friendly empty-state card: watermark icon + title + hint + optional
/// action. Replaces the previous "blank list / one gray caption" pattern.
struct EmptyStateCard: View {
    let icon: String
    let title: String
    var hint: String = ""
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var cardFill: Color {
        reduceTransparency || colorSchemeContrast == .increased
            ? Airi.prototypeOpaqueCardBackground
            : Airi.prototypeCardBackground
    }

    private var cardBorder: Color {
        colorSchemeContrast == .increased ? Color.primary.opacity(0.65) : Airi.prototypeSeparator
    }

    var body: some View {
        VStack(spacing: Airi.space2) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(colorSchemeContrast == .increased ? Color.primary : Airi.neutral500)
                .padding(.bottom, 2)
            Text(title)
                .font(Airi.emphasisFont)
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.center)
            if !hint.isEmpty {
                Text(hint)
                    .font(Airi.captionFont)
                    .foregroundStyle(colorSchemeContrast == .increased ? Color.primary : Color.secondary)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                AiriButton(title: actionTitle, variant: .secondary, action: action)
                    .padding(.top, Airi.space1)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Airi.space4)
        .padding(.horizontal, Airi.space3)
        .background(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .fill(cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Airi.radiusCard, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: colorSchemeContrast == .increased ? 1.5 : 1)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - Completion feedback (haptics)

/// Auditory/haptic completion cues. The app had zero haptic feedback; the
/// pet celebrates visually, but a native macOS app should also tick the
/// trackpad on "big thing finished".
enum UXFeedback {
    /// Smoke seam (--smoke): a success() call counter. NSHapticFeedbackManager
    /// is not observable, so the harness counts ticks around a view drive
    /// instead (bug largefiles-trash-success-haptic-on-all-failed /
    /// purgeview-purge-celebrates-zero-freed-on-total-failure). Production
    /// code never reads or resets it.
    static var smokeSuccessTicks = 0
    /// Light alignment tick — scan finished / clean done / uninstall done.
    static func success() {
        smokeSuccessTicks += 1
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

// MARK: - Reduce Motion gate

/// Applies an animation only when the user has not asked the system to reduce
/// motion. Every view-level `.animation(_:value:)` in the app routes through
/// this so Reduce Motion is honoured once, not per call site.
private struct AiriAnimationModifier<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    func airiAnimation<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
        modifier(AiriAnimationModifier(animation: animation, value: value))
    }
}
