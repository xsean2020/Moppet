import AppKit
import SwiftUI

/// `--probe-live <page> <png> [light|dark] [h=N] [w=N]`: renders a page in a
/// REAL onscreen window and captures that window's composited surface.
///
/// Why this exists next to `--probe-render`: Liquid Glass is composited by the
/// window server against the actual backdrop, so the offscreen `cacheDisplay`
/// path draws the material as nothing. A glass change therefore cannot be
/// judged from `--probe-render` — this probe keeps a live window on screen long
/// enough for the material to settle, then reads the window's own surface with
/// `CGWindowListCreateImage`, which needs no Screen Recording grant because the
/// window belongs to this process.
///
/// It is a verification tool, not a UI: it exits immediately after writing.
@MainActor
enum LiveWindowProbe {

    static func run(page: String, outputPath: String, appearance: String = "dark",
                    width: CGFloat = 1240, height: CGFloat = 760) {
        let app = NSApplication.shared
        // .accessory keeps the Dock/Menu Bar untouched for a probe window.
        app.setActivationPolicy(.accessory)

        let isLight = appearance == "light"
        let size = NSSize(width: max(600, width), height: max(400, height))

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView, .closable],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        // Non-opaque + clear background is what lets the window server hand a
        // real desktop backdrop to the glass material. An opaque window makes
        // every glass surface composite as a flat tint.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        window.setFrameOrigin(NSPoint(x: 80, y: 80))

        // Backdrop: the app's own window vibrancy, so the probe shows the same
        // material stack the shipping window has instead of a synthetic fill.
        //
        // Page routes also get the detail column's wash here — `makeRoot` builds
        // the page alone, without `RootView`'s background layers, so without
        // this the probe would judge the glass against a backdrop the real
        // window never has.
        let pageView = PageRenderProbe.makeRoot(page: page, expandFirst: false)
        let root: AnyView
        if PageRenderProbe.isAssistantPage(page) {
            root = AnyView(ZStack { WindowVibrancy(); pageView })
        } else {
            root = AnyView(
                pageView
                    .background { AiriGlowBackdrop() }
                    .background(PrototypeShell.canvas.opacity(0.42))
                    .background { WindowVibrancy() }
            )
        }
        let host = NSHostingView(rootView: root)
        host.appearance = window.appearance
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.setContentSize(size)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)

        // Glass needs a few frames to derive its lensing from the backdrop, and
        // SwiftUI needs a beat to build the tree. Settle, then capture.
        RunLoop.main.run(until: Date().addingTimeInterval(2.0))
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        // An attached sheet is a separate surface. Its parent only contains the dimming layer.
        let target = window.attachedSheet ?? window
        if let image = capture(window: target, scale: target.backingScaleFactor) {
            write(image, to: outputPath, width: target.frame.width, height: target.frame.height)
        } else {
            // Last resort: the view's own layer tree. Layout is still honest,
            // the material is not — say so rather than pretending.
            FileHandle.standardError.write(
                Data("probe-live: window capture unavailable, falling back to cacheDisplay\n".utf8))
            fallbackCapture(host: host, outputPath: outputPath)
        }
        exit(0)
    }

    /// Reads the window's own composited surface. Owned by this process, so no
    /// Screen Recording permission is involved.
    private static func capture(window: NSWindow, scale: CGFloat) -> CGImage? {
        let windowID = CGWindowID(window.windowNumber)
        guard windowID != 0 else { return nil }
        return CGWindowListCreateImage(.null,
                                       .optionIncludingWindow,
                                       windowID,
                                       [.boundsIgnoreFraming, .bestResolution])
    }

    private static func write(_ image: CGImage, to path: String, width: CGFloat, height: CGFloat) {
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("probe-live: PNG encode failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            FileHandle.standardError.write(
                Data("probe-live: write failed — \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        print("probe-live: \(rep.pixelsWide)x\(rep.pixelsHigh) → \(path)")
    }

    private static func fallbackCapture(host: NSView, outputPath: String) {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            FileHandle.standardError.write(Data("probe-live: no bitmap rep\n".utf8))
            exit(1)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
        try? png.write(to: URL(fileURLWithPath: outputPath))
        print("probe-live: \(rep.pixelsWide)x\(rep.pixelsHigh) → \(outputPath) (cacheDisplay)")
    }
}
