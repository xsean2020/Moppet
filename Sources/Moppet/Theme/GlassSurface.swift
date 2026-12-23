import SwiftUI

/// Floating controls use regular glass. The dashboard uses clear glass
/// beneath its tinted cards. Scrolling lists use a lightweight gradient.
enum AiriGlass {
    /// macOS 26 "Tahoe" and later render Liquid Glass. Same runtime check as
    /// `OSCompat.usesLiquidGlass`, kept separate so a glass decision never
    /// silently follows a sidebar-compositing decision.
    static let isAvailable: Bool = {
        if #available(macOS 26.0, *) { return true }
        return false
    }()
}

// MARK: - Floating panel (rounded, e.g. the composer)

/// A rounded floating control. `interactive` installs the pointer-driven
/// material response — only pass it for surfaces the user actually presses
/// or types into; on an inert view it is pure cost.
private struct GlassPanelModifier: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color?
    var interactive: Bool
    var showsGlass: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
                .overlay {
                    if showsGlass { AiriLensEdge(radius: cornerRadius, strength: 0.58) }
                }
        } else {
            content
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                }
        }
    }

    /// Built inside the availability branch: `Glass` itself does not exist
    /// below macOS 26, so it must never appear in a signature.
    @available(macOS 26.0, *)
    private var glass: Glass {
        var value: Glass = showsGlass ? .regular : .identity
        if let tint { value = value.tint(tint) }
        if interactive { value = value.interactive() }
        return value
    }
}

// MARK: - Container

/// Shares one sampling region between neighbouring glass surfaces. Without
/// it each surface opens its own region, cannot sample its neighbours, and
/// the group renders inconsistently where they meet.
struct AiriGlassGroup<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder let content: Content

    init(spacing: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

// MARK: - Legacy edge

/// A 1pt rule that exists only where glass is *not* drawing its own edge.
///
/// The chat toolbars drew a bottom hairline under their material to separate
/// the bar from the transcript. On macOS 26 the system owns the glass boundary
/// — an extra rule on top of it fights the adapted edge and does not respond to
/// Increase Contrast, so it is dropped there and kept below.
struct AiriLegacyHairline: View {
    var color: Color

    var body: some View {
        if !AiriGlass.isAvailable {
            Rectangle()
                .fill(color)
                .frame(height: 1)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Floating action bar

/// A *floating* bar: rounded, inset from the window edges, sitting over content.
///
/// This is the shape that makes glass legible. A full-bleed zero-radius strip
/// pinned to the window edge has no curvature to lens at, and if the page
/// canvas behind it is a flat colour there is nothing to refract either — the
/// material then renders correctly and is completely invisible. Inset + rounded
/// puts real content around and beneath the surface, which is what the material
/// needs.
private struct FloatingGlassBarModifier: ViewModifier {
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        Group {
            if #available(macOS 26.0, *) {
                content.airiGlassPanel(cornerRadius: cornerRadius)
            } else {
                content.background {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.ultraThinMaterial)
                }
            }
        }
        // Outer padding: the inset belongs outside the material, so the bar
        // floats over the content instead of filling the edge.
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

// MARK: - Window light

/// Colours sampled across the window and its floating controls.
enum MoppetGlass {
    static let ink = Airi.dynamicColor(light: "#305D90", dark: "#A1C6F5")
    static let silver = Airi.dynamicColor(light: "#DBE8F8", dark: "#1B273B")
    static let pearl = Airi.dynamicColor(light: "#F5F9FE", dark: "#131B29")
    static let sky = Airi.dynamicColor(light: "#CBE7F8", dark: "#1C354B")
    static let button = Airi.dynamicColor(light: "#2968B5", dark: "#396FB5")
}

struct AiriGlowBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let night = scheme == .dark
        if opaque || contrast == .increased {
            PrototypeShell.canvas
        } else {
            ZStack {
                LinearGradient(colors: [MoppetGlass.pearl,
                                        Airi.dynamicColor(light: "#EBF2FA", dark: "#182333")],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [MoppetGlass.sky.opacity(night ? 0.42 : 0.50), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 420)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Reflections are drawn on the material only, never on the text or hit region.
struct AiriLensEdge: View {
    var radius: CGFloat
    var strength: Double = 1
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let night = scheme == .dark
        if !opaque && contrast != .increased {
            ZStack {
                shape.strokeBorder(
                    LinearGradient(stops: [
                        .init(color: .white.opacity(night ? 0.30 : 0.82), location: 0),
                        .init(color: .white.opacity(night ? 0.13 : 0.57), location: 0.34),
                        .init(color: .white.opacity(0.06), location: 0.66),
                        .init(color: .white.opacity(night ? 0.19 : 0.60), location: 1)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.85)
                shape.inset(by: 1).strokeBorder(
                    LinearGradient(colors: [.white.opacity(night ? 0.09 : 0.38), .clear,
                                            .black.opacity(night ? 0.17 : 0.055)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 1.6)
            }
            .opacity(strength)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Entry points

extension View {
    /// Floating, rounded action bar — the shape that lets glass read as glass.
    ///
    /// There is deliberately no "full-bleed glass bar" primitive here. An
    /// edge-to-edge zero-radius strip pinned to a window edge has no curvature
    /// to lens at, and over a flat page canvas there is nothing to refract
    /// either: the material renders correctly and is completely invisible.
    /// Attached chrome stays on the material ladder; glass goes on controls
    /// that float over content.
    func airiFloatingGlassBar(cornerRadius: CGFloat = 14) -> some View {
        modifier(FloatingGlassBarModifier(cornerRadius: cornerRadius))
    }

    /// Rounded floating surface.
    ///
    /// Edge reflections adapt to Increase Contrast and Reduce Transparency.
    func airiGlassPanel(cornerRadius: CGFloat,
                        tint: Color? = nil,
                        interactive: Bool = false,
                        showsGlass: Bool = true) -> some View {
        modifier(GlassPanelModifier(cornerRadius: cornerRadius,
                                    tint: tint,
                                    interactive: interactive,
                                    showsGlass: showsGlass))
    }

    /// Soft scroll-edge treatment. There is no honest pre-26 substitute, so
    /// the else branch returns the view untouched rather than approximating.
    @ViewBuilder
    func airiSoftScrollEdge() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            self
        }
    }
}
