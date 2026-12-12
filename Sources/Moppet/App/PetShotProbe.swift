import AppKit
import Pet

/// `--probe-pet-shot <png> [width height] [state] [chibi]`: renders the MatePet
/// avatar into a transparent PNG offscreen.
///
/// - Native (macOS 15+, arm64 by default): delegated to
///   `PetNativeShotProbe`, which draws the engine's own scene through
///   `RealityRenderer`. No screen-recording permission.
/// - WebView fallback: the page self-captures with `canvas.toDataURL`; a real
///   (but transparent, mouse-ignoring) window is required because WebKit only
///   paints views attached to a window.
@MainActor
enum PetShotProbe {

    static func run(outputPath: String,
                    width: CGFloat = 460,
                    height: CGFloat = 540,
                    state: String? = nil,
                    chibi: Bool = false,
                    procedural: Bool = false,
                    walkCycle: Bool = false,
                    chibiToggle: Bool = false,
                    noCollide: Bool = false,
                    allGrav: Bool = false,
                    noArmCollide: Bool = false,
                    capr: Double? = nil,
                    dedupe: Bool = false,
                    reseed: Bool = false,
                    yaw: Double? = nil,
                    capture: String = "reality",
                    check: Bool = false) {
        let environment = ProcessInfo.processInfo.environment
        let forceWeb = environment["MOPPET_PET_WEBVIEW"] == "1"
        let forceNative = environment["MOPPET_PET_NATIVE"] == "1"
        #if arch(arm64)
        let nativeByDefault = true
        #else
        let nativeByDefault = false
        #endif
        if #available(macOS 15.0, *), !forceWeb, forceNative || nativeByDefault {
            let mode = PetNativeShotProbe.Capture(rawValue: capture) ?? .reality
            if capture != mode.rawValue {
                FileHandle.standardError.write(
                    Data("probe-pet-shot: unknown capture mode '\(capture)'; using reality\n".utf8))
            }
            PetNativeShotProbe.run(outputPath: outputPath, width: width, height: height,
                                   state: state, chibi: chibi, capture: mode, check: check)
        }

        let engine = MatePetEngine()
        var pngData: Data?
        var finished = false
        var extraShots: [Data] = []
        engine.onSnapshot = { data in
            if let data {
                if pngData == nil {
                    pngData = data
                } else {
                    extraShots.append(data)
                }
            }
            finished = true
        }
        var modelReady = false
        var failure: String?
        engine.onEvent = { event in
            switch event {
            case .modelReady:
                modelReady = true
                print("probe-pet-shot: model ready")
            case .loadError(let message):
                failure = message
            case .ready:
                print("probe-pet-shot: page ready")
            case .log(let message):
                print("probe-pet-shot: log: \(message)")
            default:
                break
            }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        engine.webView.frame = container.bounds
        engine.webView.autoresizingMask = [.width, .height]
        container.addSubview(engine.webView)
        window.contentView = container

        // Park it on-screen while the compositor warms up; it is fully
        // transparent and ignores clicks, so it cannot disturb the user.
        if let screen = NSScreen.main {
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 24,
                                          y: screen.visibleFrame.minY + 24))
        }
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        engine.startIfNeeded(probeMode: true, probeState: state, probeChibi: chibi,
                             probeProcedural: procedural, probeWalkCycle: walkCycle,
                             probeChibiToggle: chibiToggle, probeNoCollide: noCollide,
                             probeAllGrav: allGrav, probeNoArmCollide: noArmCollide,
                             probeCapr: capr, probeDedupe: dedupe, probeReseed: reseed,
                             probeYaw: yaw)

        let deadline = Date().addingTimeInterval(30)
        while !modelReady && failure == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if let failure {
            FileHandle.standardError.write(Data("probe-pet-shot: \(failure)\n".utf8))
            engine.stop()
            window.close()
            exit(1)
        }
        guard modelReady else {
            FileHandle.standardError.write(Data("probe-pet-shot: VRM did not finish loading\n".utf8))
            engine.stop()
            window.close()
            exit(1)
        }

        // Let the first animation frame and the camera easing settle.
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))

        // The page self-captures when loaded with ?probe=1; no native → JS
        // command is involved (see mate-pet.html captureCanvas()).
        let snapshotDeadline = Date().addingTimeInterval(25)
        while !finished && Date() < snapshotDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        // 页面在 900ms 后补拍第二帧（wave/dance 的中点姿势）——首帧后就退
        // 会错过它，这里多留 1.5s 收集 extraShots。
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))

        defer {
            engine.stop()
            window.close()
        }

        guard let pngData, !pngData.isEmpty else {
            FileHandle.standardError.write(Data("probe-pet-shot: snapshot failed\n".utf8))
            exit(1)
        }
        do {
            try pngData.write(to: URL(fileURLWithPath: outputPath))
        } catch {
            FileHandle.standardError.write(
                Data("probe-pet-shot: write failed — \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        for (index, extra) in extraShots.enumerated() {
            let path = outputPath + ".\(index + 2).png"
            try? extra.write(to: URL(fileURLWithPath: path))
            print("probe-pet-shot: extra → \(path)")
        }
        print("probe-pet-shot: \(Int(width))x\(Int(height)) → \(outputPath)")
        exit(0)
    }
}