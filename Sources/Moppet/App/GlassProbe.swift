import AppKit
import SwiftUI

/// `--probe-glass <dir>`: the isolation experiment for Liquid Glass.
///
/// The page probes cannot answer "is glass rendering at all", because every
/// sample sits over a flat canvas where glass legitimately reads as a tint.
/// This probe puts four surfaces over a saturated gradient *inside the same
/// window* — in-window content is what glass refracts most reliably — so the
/// difference between "glass" and "tinted rectangle" is unambiguous:
///
///   1. the skill's canonical sample: `.frame().glassEffect(.regular, in: .circle)`
///   2. this app's floating panel: `.glassEffect(.regular, in: .rect(cornerRadius: 16))`
///   3. this app's chrome bar: `.glassEffect(.regular, in: .rect(cornerRadius: 0))`
///   4. a plain `.ultraThinMaterial` control, as the "not glass" reference
///
/// It writes `<dir>/glass-window.png` (window-server composite) and
/// `<dir>/glass-view.png` (the view's own layer tree), so a flat result can be
/// attributed to the material or to the capture path.
@MainActor
enum GlassProbe {

    static func run(directory: String, opaque: Bool = false) {
        let app = NSApplication.shared
        // `.regular` + finishLaunching(): a bare executable that only spins a
        // run loop never reaches "launched", and in that state the window
        // server gives the window no backdrop — glass then composites as a flat
        // tint while Material still blurs. That is a rendering artifact, not a
        // design result, and it is exactly what the first version of this probe
        // measured.
        app.setActivationPolicy(.regular)
        app.finishLaunching()

        print("probe-glass: macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print("probe-glass: AiriGlass.isAvailable = \(AiriGlass.isAvailable) opaque=\(opaque)")

        let size = NSSize(width: 760, height: 420)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // The app forces every window to `isOpaque = false` so its vibrancy view
        // can sample the desktop. This switch exists to test whether that is
        // what denies the glass material its backdrop.
        window.isOpaque = opaque
        window.backgroundColor = opaque ? .black : .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.setFrameOrigin(NSPoint(x: 120, y: 120))

        let host = NSHostingView(rootView: AnyView(Samples()))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.setContentSize(size)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)

        // `app.run()` — not a hand-spun RunLoop — is the actual requirement.
        // SwiftUI resolves the glass backdrop through the app's own render
        // loop; a bare `RunLoop.main.run(until:)` keeps the window on screen
        // but never gives the material a composited backdrop, so glass draws
        // as a flat tint while Material still blurs.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            MainActor.assumeIsolated { finishCapture(window: window, host: host,
                                                     directory: directory, opaque: opaque) }
        }
        app.run()
        exit(0)
    }

    private static func finishCapture(window: NSWindow, host: NSView,
                                      directory: String, opaque: Bool) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        let base = URL(fileURLWithPath: directory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let suffix = opaque ? "-opaque" : "-transparent"

        if let cg = CGWindowListCreateImage(.null, .optionIncludingWindow,
                                            CGWindowID(window.windowNumber),
                                            [.boundsIgnoreFraming, .bestResolution]) {
            write(cg, to: base.appendingPathComponent("glass-window\(suffix).png"))
        } else {
            print("probe-glass: window capture unavailable")
        }

        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: base.appendingPathComponent("glass-view\(suffix).png"))
                print("probe-glass: view \(rep.pixelsWide)x\(rep.pixelsHigh)")
            }
        }
        exit(0)
    }

    private static func write(_ image: CGImage, to url: URL) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
        print("probe-glass: window \(rep.pixelsWide)x\(rep.pixelsHigh) → \(url.path)")
    }
}

private struct Samples: View {
    var body: some View {
        // The deployment target is macOS 14, so the glass samples need a gate
        // at the view-builder level (never a conditional modifier).
        if #available(macOS 26.0, *) {
            GlassSamples()
        } else {
            Text("macOS 26 required")
                .frame(width: 760, height: 420)
        }
    }
}

@available(macOS 26.0, *)
private struct GlassSamples: View {
    var body: some View {
        ZStack {
            // Saturated, high-contrast content: glass has something to bend,
            // and a flat tint is impossible to mistake for refraction.
            LinearGradient(colors: [.orange, .pink, .purple, .blue, .teal],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                for row in stride(from: 0, to: size.height, by: 28) {
                    for column in stride(from: 0, to: size.width, by: 28) {
                        let rect = CGRect(x: column, y: row, width: 14, height: 14)
                        context.fill(Path(ellipseIn: rect),
                                     with: .color(.white.opacity(0.55)))
                    }
                }
            }

            VStack(spacing: 18) {
                HStack(spacing: 18) {
                    // 1 — the skill's canonical sample.
                    Text("1")
                        .font(.system(size: 22, weight: .bold))
                        .frame(width: 76, height: 76)
                        .glassEffect(.regular, in: .circle)

                    // 2 — this app's floating panel shape.
                    Text("2 panel r16")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .glassEffect(.regular, in: .rect(cornerRadius: 16))

                    // 4 — not glass, for comparison.
                    Text("4 material")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial,
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                HStack(spacing: 18) {
                    // 5 — AppKit's own glass primitive. If this refracts while
                    // the SwiftUI samples above do not, the defect is in the
                    // SwiftUI path, not in the environment or the capture.
                    AppKitGlass()
                        .frame(width: 200, height: 56)

                    Text("6 clear variant")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .glassEffect(.clear, in: .rect(cornerRadius: 16))
                }

                // 3 — this app's chrome bar shape (zero radius, clear fill).
                Color.clear
                    .frame(width: 560, height: 64)
                    .glassEffect(.regular, in: .rect(cornerRadius: 0))
                    .overlay {
                        Text("3 bar r0")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: 760, height: 420)
    }
}

/// AppKit's glass primitive, wrapped so it can sit next to the SwiftUI samples.
@available(macOS 26.0, *)
private struct AppKitGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.cornerRadius = 16
        let host = NSView()
        view.contentView = host
        let label = NSTextField(labelWithString: "5 AppKit")
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: host.centerYAnchor),
        ])
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {}
}
