import SwiftUI

/// Liquid Glass for Moppet's *functional* layer — the bars and floating
/// controls that sit above content. Cards, rows and transcript text stay
/// material-free on purpose: glass belongs to chrome, and glassing content
/// removes the depth the material is supposed to express.
///
/// Every call site goes through one of the modifiers below, so the version
/// split lives here exactly once instead of being scattered through view
/// bodies. Below macOS 26 the fallback is the Material ladder this app
/// already shipped (`.ultraThinMaterial` + its hairline), not a decorated
/// imitation of glass.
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
                content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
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

// MARK: - Page backdrop

/// A very low-contrast two-source wash behind page content.
///
/// This is not decoration, and it is not "glassmorphism". Glass refracts what is
/// behind it: over a single flat colour the material renders correctly and reads
/// as a plain tint, so a window whose whole content area is one system colour
/// gets nothing out of it. Two off-axis glows at ~5–8% give the material a
/// gradient to bend and give the page depth, while staying far below the level
/// where they would compete with content.
///
/// Transparent by default so it can sit in front of window vibrancy instead of
/// replacing it.
struct AiriGlowBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        // Reduced transparency / increased contrast: no wash. These users asked
        // for fewer translucent layers, and a glow they cannot see through is
        // just a tint.
        if reduceTransparency || contrast == .increased {
            Color.clear
        } else {
            ZStack {
                RadialGradient(
                    colors: [Airi.primary.opacity(isDark ? 0.10 : 0.07), .clear],
                    center: UnitPoint(x: 0.12, y: -0.05),
                    startRadius: 0, endRadius: 620)
                RadialGradient(
                    colors: [Airi.chartPurple.opacity(isDark ? 0.07 : 0.045), .clear],
                    center: UnitPoint(x: 1.02, y: 1.05),
                    startRadius: 0, endRadius: 720)
            }
            .allowsHitTesting(false)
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
    /// Do not add a stroke or shadow on top of this: the system owns the
    /// glass edge, and hand-added chrome does not adapt to Increase Contrast.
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
