import AppKit
import CoreGraphics
import Darwin
import Metal
import Pet
import RealityKit
import ScreenCaptureKit
import SwiftUI

/// Native postcard capture for `--probe-pet-shot`.
///
/// RealityView has no `takeSnapshot`, so the probe renders the *same*
/// `MatePetNativeEngine.renderRoot` through `RealityRenderer` into an MTLTexture.
/// That is offscreen, permission-free, and keeps the engine's own camera, so the
/// frame matches the panel instead of being a generic model thumbnail.
///
/// The cache/window branches exist to record what the older candidates actually
/// do on this macOS; they are not the default:
/// - `capture=cache`  NSView.cacheDisplay over the RealityView host.
/// - `capture=window` CGWindowListCreateImage through the legacy symbol.
/// - `capture=sc`     SCScreenshotManager (requires Screen Recording).
@available(macOS 15.0, *)
@MainActor
enum PetNativeShotProbe {

    enum Capture: String {
        case reality
        case cache
        case window
        case sc
    }

    private enum ProbeError: Error, CustomStringConvertible {
        case noCamera
        case noMetalDevice
        case textureFailed
        case renderFailed(String)
        case renderTimedOut
        case imageFailed
        case encodeFailed
        case legacyWindowImageUnavailable
        case screenCapture(String)

        var description: String {
            switch self {
            case .noCamera: return "renderRoot has no PerspectiveCamera"
            case .noMetalDevice: return "no Metal device"
            case .textureFailed: return "could not make a render target"
            case .renderFailed(let message): return "RealityRenderer failed: \(message)"
            case .renderTimedOut: return "RealityRenderer did not finish within 20s"
            case .imageFailed: return "could not build a CGImage from the render target"
            case .encodeFailed: return "could not encode the image as PNG"
            case .legacyWindowImageUnavailable:
                return "CGWindowListCreateImage is unavailable or returned nil"
            case .screenCapture(let message):
                return "ScreenCaptureKit failed: \(message)"
            }
        }
    }

    static func run(outputPath: String,
                    width: CGFloat,
                    height: CGFloat,
                    state: String?,
                    chibi: Bool,
                    capture: Capture,
                    check: Bool) -> Never {
        let engine = MatePetNativeEngine()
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

        let (window, host) = makeWindow(engine: engine, width: width, height: height)
        engine.startIfNeeded()
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)

        let deadline = Date().addingTimeInterval(30)
        while !modelReady && failure == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if let failure {
            finish(1, engine: engine, window: window,
                   message: "probe-pet-shot: \(failure)")
        }
        guard modelReady else {
            finish(1, engine: engine, window: window,
                   message: "probe-pet-shot: native model did not finish loading")
        }

        let selectedState = MatePetState(rawValue: state ?? "idle") ?? .idle
        engine.setMutedForProbe(true)
        engine.setState(selectedState)
        engine.setChibiForProbe(chibi)
        let settleDeadline = Date().addingTimeInterval(5)
        while !engine.isChibiSettled && Date() < settleDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        // One beat for the camera easing (0.15/frame) and any clip pose.
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))

        let result: Result<CGImage, Error>
        switch capture {
        case .reality:
            // RealityView owns renderRoot while it is on screen. The renderer
            // wants a standalone entity, so detach it first (the window is torn
            // down at exit anyway); the engine keeps ticking the same nodes.
            if engine.renderRoot.parent != nil {
                engine.renderRoot.removeFromParent()
            }
            result = awaitValue { try await renderWithRealityKit(
                renderRoot: engine.renderRoot,
                width: Int(width.rounded()),
                height: Int(height.rounded())) }
        case .cache:
            result = captureCache(host: host)
        case .window:
            result = captureWindow(window: window)
        case .sc:
            result = awaitValue { try await captureScreenCaptureKit(
                window: window, width: Int(width.rounded()), height: Int(height.rounded())) }
        }

        switch result {
        case .failure(let error):
            finish(1, engine: engine, window: window,
                   message: "probe-pet-shot: \(error)")
        case .success(let image):
            guard let png = pngData(image) else {
                finish(1, engine: engine, window: window,
                       message: "probe-pet-shot: PNG encode failed")
            }
            do {
                try png.write(to: URL(fileURLWithPath: outputPath))
            } catch {
                finish(1, engine: engine, window: window,
                       message: "probe-pet-shot: write failed — \(error.localizedDescription)")
            }

            let metrics = PetShotAnalysis.analyze(image)
            if let metrics {
                let bbox = metrics.bbox.map {
                    "(\($0.x),\($0.y) \($0.width)x\($0.height))"
                } ?? "none"
                print("probe-pet-shot: native capture=\(capture.rawValue)"
                      + " state=\(selectedState.rawValue) chibi=\(chibi ? "on" : "off")"
                      + " \(metrics.width)x\(metrics.height) -> \(outputPath)")
                print("probe-pet-shot: pixels opaque=\(metrics.opaquePixels)"
                      + " bbox=\(bbox)"
                      + String(format: " bboxFraction=%.3f", metrics.bboxFraction)
                      + " edgeOpaque=\(metrics.edgeOpaquePixels)"
                      + " sides=T\(metrics.edgeTop)/B\(metrics.edgeBottom)"
                      + "/L\(metrics.edgeLeft)/R\(metrics.edgeRight)")
            } else {
                print("probe-pet-shot: native capture=\(capture.rawValue)"
                      + " \(Int(width))x\(Int(height)) -> \(outputPath) (pixel analysis unavailable)")
            }

            let cropped = metrics?.edgeOpaquePixels ?? 0 > 0
            let blank = metrics?.isBlank ?? true
            if check && (cropped || blank) {
                finish(3, engine: engine, window: window,
                       message: cropped
                           ? "probe-pet-shot: CHECK FAILED — model touches the canvas edge"
                           : "probe-pet-shot: CHECK FAILED — canvas is blank")
            }
            finish(0, engine: engine, window: window, message: nil)
        }
    }

    // MARK: - Window

    private struct NativePetHost: View {
        let engine: MatePetNativeEngine

        var body: some View {
            RealityView { content in
                content.add(engine.renderRoot)
            }
            .background(Color.clear)
        }
    }

    private static func makeWindow(engine: MatePetNativeEngine,
                                   width: CGFloat,
                                   height: CGFloat) -> (NSWindow, NSHostingView<NativePetHost>) {
        let size = NSSize(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.alphaValue = 1
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary]

        let host = NSHostingView(rootView: NativePetHost(engine: engine))
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = host
        window.setContentSize(size)
        if let screen = NSScreen.main {
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 24,
                                          y: screen.visibleFrame.minY + 24))
        }
        return (window, host)
    }

    // MARK: - Captures

    private static func captureCache(host: NSHostingView<NativePetHost>) -> Result<CGImage, Error> {
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            return .failure(ProbeError.imageFailed)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let image = rep.cgImage else { return .failure(ProbeError.imageFailed) }
        return .success(image)
    }

    private static func captureWindow(window: NSWindow) -> Result<CGImage, Error> {
        typealias Fn = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
            .flatMap({ dlsym($0, "CGWindowListCreateImage") }) else {
            return .failure(ProbeError.legacyWindowImageUnavailable)
        }
        let fn = unsafeBitCast(symbol, to: Fn.self)
        let imageOptions = CGWindowImageOption.boundsIgnoreFraming.rawValue
            | CGWindowImageOption.bestResolution.rawValue
        guard let image = fn(.null, CGWindowListOption.optionIncludingWindow.rawValue,
                             CGWindowID(window.windowNumber), imageOptions)?
            .takeRetainedValue() else {
            return .failure(ProbeError.legacyWindowImageUnavailable)
        }
        return .success(image)
    }

    private static func captureScreenCaptureKit(window: NSWindow,
                                                width: Int,
                                                height: Int) async throws -> CGImage {
        // Preflight checks the grant without showing the TCC dialog. Running
        // SCShareableContent while denied would prompt (or fail opaquely).
        guard CGPreflightScreenCaptureAccess() else {
            throw ProbeError.screenCapture(
                "Screen Recording permission is not granted; enable it in System Settings "
                + "> Privacy & Security > Screen Recording, then relaunch the probe")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
        guard let scWindow = content.windows.first(where: {
            $0.windowID == CGWindowID(window.windowNumber)
        }) else {
            throw ProbeError.screenCapture("the probe window is not in SCShareableContent")
        }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = false
        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let error {
                    continuation.resume(throwing: ProbeError.screenCapture(error.localizedDescription))
                } else if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: ProbeError.screenCapture("no image"))
                }
            }
        }
    }

    // MARK: - RealityRenderer

    /// Draws the engine's scene through RealityRenderer. The camera is the one
    /// `refitCamera()` positioned, so the frame is the panel's frame rather than
    /// a generic front thumbnail.
    private static func renderWithRealityKit(renderRoot: Entity,
                                             width: Int,
                                             height: Int) async throws -> CGImage {
        guard let camera = firstCamera(in: renderRoot) else { throw ProbeError.noCamera }
        guard let device = MTLCreateSystemDefaultDevice() else { throw ProbeError.noMetalDevice }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw ProbeError.textureFailed
        }

        let renderer = try RealityRenderer()
        renderer.entities.append(renderRoot)
        renderer.activeCamera = camera
        renderer.cameraSettings.isToneMappingEnabled = false
        renderer.cameraSettings.colorBackground = .color(CGColor(gray: 0, alpha: 0))

        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            let lock = NSLock()
            func resume(_ result: Result<Void, Error>) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                guard shouldResume else { return }
                continuation.resume(with: result)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                resume(.failure(ProbeError.renderTimedOut))
            }
            do {
                try renderer.updateAndRender(deltaTime: 1.0 / 60.0,
                                             cameraOutput: output,
                                             onComplete: { _ in resume(.success(())) })
            } catch {
                resume(.failure(ProbeError.renderFailed(error.localizedDescription)))
            }
        }

        return try makeImage(texture: texture, device: device)
    }

    private static func firstCamera(in entity: Entity) -> PerspectiveCamera? {
        if let camera = entity as? PerspectiveCamera { return camera }
        for child in entity.children {
            if let camera = firstCamera(in: child) { return camera }
        }
        return nil
    }

    private static func makeImage(texture: any MTLTexture,
                                  device: any MTLDevice) throws -> CGImage {
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4
        let length = bytesPerRow * height
        guard let queue = device.makeCommandQueue(),
              let buffer = device.makeBuffer(length: length, options: .storageModeShared),
              let commands = queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder() else {
            throw ProbeError.imageFailed
        }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: bytesPerRow,
                  destinationBytesPerImage: length)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.error == nil,
              let provider = CGDataProvider(data: Data(bytes: buffer.contents(), count: length) as CFData),
              let image = CGImage(width: width, height: height,
                                  bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: bytesPerRow,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)
                                      ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else {
            throw ProbeError.imageFailed
        }
        return image
    }

    // MARK: - Helpers

    private static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    /// Pump the run loop while an async render finishes. The probe is entered
    /// from AppKit's synchronous launch callback, and RealityRenderer's
    /// completion is delivered on the main queue.
    private static func awaitValue<T>(_ work: @escaping () async throws -> T) -> Result<T, Error> {
        var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await work()) }
            catch { result = .failure(error) }
        }
        let deadline = Date().addingTimeInterval(25)
        while result == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return result ?? .failure(ProbeError.renderTimedOut)
    }

    // MARK: - Matrix probe

    private struct MatrixRow {
        let scenario: String
        let chibi: Bool
        let nominal: Double
        let actual: Double
        let clip: String
        let mode: String
        let state: String
        let walk: Int
        let metrics: PetShotMetrics
        let verdict: String
        let png: String
    }

    private enum MatrixKind {
        case state(MatePetState)
        case action(MatePetAction)
        case dance(Int)
    }

    private struct MatrixScenario {
        let name: String
        let kind: MatrixKind
        let full: [Double]
        let quick: [Double]
    }

    private static func stateClip(_ state: MatePetState) -> String {
        switch state {
        case .idle: return "idle_01"
        case .thinking: return "pose_01"
        case .talking: return "idle_01"
        case .scanning: return "pose_01"
        case .cleaning: return "idle_01"
        case .celebrating: return "happy"
        case .sleeping: return "sleep"
        case .sad: return "shy"
        }
    }

    private static func matrixScenarios(quick: Bool) -> [MatrixScenario] {
        var scenarios: [MatrixScenario] = MatePetState.allCases.map { state in
            let full: [Double]
            let fast: [Double]
            switch state {
            case .cleaning:
                full = [0.2, 0.6]
                fast = [0.3]
            case .sleeping:
                // The sleep clip rolls the body over; sample enough of the
                // roll to catch the widest hair pose.
                full = [0.3, 0.5, 0.7, 0.9, 1.2, 1.5, 2.0]
                fast = [0.6, 1.2]
            case .sad:
                full = [0.5, 1.0, 1.5, 2.0]
                fast = [0.6]
            default:
                full = [0.5, 1.5]
                fast = [0.6]
            }
            return MatrixScenario(name: state.rawValue, kind: .state(state),
                                  full: full, quick: fast)
        }
        let actions: [(MatePetAction, [Double], [Double])] = [
            (.wave, [0.4, 0.9, 1.4], [0.4, 1.4]),
            (.stretch, [0.4, 0.8, 1.2], [0.4, 1.2]),
            (.hide, [0.15, 0.35, 0.5], [0.35, 0.5]),
            (.appear, [0.05, 0.3, 0.5], [0.05, 0.5]),
            (.wake, [0.2, 0.45, 0.75], [0.45]),
            (.poke, [0.15, 0.35, 0.55], [0.35]),
            (.pet, [0.3, 0.7, 1.0], [0.7]),
            (.walkLeft, [0.3, 0.8, 1.5], [0.8]),
            (.walkRight, [0.3, 0.8, 1.5], [0.8]),
        ]
        for (action, full, fast) in actions {
            scenarios.append(MatrixScenario(name: action.rawValue, kind: .action(action),
                                            full: full, quick: fast))
        }
        for clip in 1...4 {
            scenarios.append(MatrixScenario(name: "dance_0\(clip)", kind: .dance(clip),
                                            full: [0.5, 2.0, 4.5, 7.0],
                                            quick: [2.0, 7.0]))
        }
        return scenarios
    }

    /// `--probe-pet-matrix <outdir> [--quick|--full]`: every state and one-shot
    /// action, chibi on/off, sampled over time. Prints per-sample TSV, writes
    /// every PNG, and ends with a worst-frame table. Exits 1 on a real crop;
    /// hide/appear bottom-edge pixels are `EXPECTED` (the model is leaving or
    /// entering the frame).
    static func runMatrix(outputDir: String, quick: Bool) -> Never {
        let started = Date()
        // A long synchronous probe with mostly-transparent windows can be
        // reclaimed by AppKit's automatic termination; hold the process.
        ProcessInfo.processInfo.disableAutomaticTermination("pet matrix probe")
        ProcessInfo.processInfo.disableSuddenTermination()
        let root = URL(fileURLWithPath: outputDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(
                Data("probe-pet-matrix: cannot create \(outputDir): \(error.localizedDescription)\n".utf8))
            exit(1)
        }

        // Keep one window alive for the whole run. The probe windows are
        // ordered out after each scenario, and AppKit may terminate a
        // windowless app in the middle of a long synchronous probe.
        let keeper = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1, height: 1),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        keeper.isOpaque = false
        keeper.alphaValue = 0
        keeper.ignoresMouseEvents = true
        keeper.orderFrontRegardless()

        let scenarios = matrixScenarios(quick: quick)
        var rows: [MatrixRow] = []
        var loadFailure = false
        for scenario in scenarios {
            for chibi in [false, true] {
                FileHandle.standardError.write(Data(
                    "[matrix] \(scenario.name) chibi=\(chibi ? "on" : "off")\n".utf8))
                let part = runMatrixScenario(
                    scenario, chibi: chibi, quick: quick, root: root)
                if part.isEmpty { loadFailure = true }
                rows.append(contentsOf: part)
            }
        }

        let elapsed = Date().timeIntervalSince(started)
        let failures = rows.filter { $0.verdict == "FAIL" }
        let expected = rows.filter { $0.verdict == "EXPECTED" }
        let passes = rows.filter { $0.verdict == "PASS" }

        var summary = ["scenario\tchibi\tt\tactual\tclip\tmode\tstate\twalk"
                       + "\topaque\tbboxFraction\tedgeOpaque\tT\tB\tL\tR\tverdict\tpng\tbbox"]
        for row in rows {
            let bbox = row.metrics.bbox.map { "\($0.x),\($0.y),\($0.width),\($0.height)" } ?? "-"
            summary.append([row.scenario, row.chibi ? "on" : "off",
                            String(format: "%.2f", row.nominal),
                            String(format: "%.2f", row.actual),
                            row.clip, row.mode, row.state, "\(row.walk)",
                            "\(row.metrics.opaquePixels)",
                            String(format: "%.3f", row.metrics.bboxFraction),
                            "\(row.metrics.edgeOpaquePixels)",
                            "\(row.metrics.edgeTop)", "\(row.metrics.edgeBottom)",
                            "\(row.metrics.edgeLeft)", "\(row.metrics.edgeRight)",
                            row.verdict, row.png, bbox].joined(separator: "\t"))
        }
        try? summary.joined(separator: "\n").write(
            to: root.appendingPathComponent("summary.tsv"), atomically: true, encoding: .utf8)

        // Worst edge frame per scenario × chibi, the table a human reads.
        var worst = "| scenario | chibi | t | clip / mode | opaque | bboxFrac | edge T/B/L/R | verdict | png |\n"
        worst += "| --- | --- | ---: | --- | ---: | ---: | --- | --- | --- |\n"
        var seen: [String: MatrixRow] = [:]
        for row in rows {
            let key = "\(row.scenario)|\(row.chibi)"
            if let current = seen[key] {
                if row.metrics.edgeOpaquePixels > current.metrics.edgeOpaquePixels {
                    seen[key] = row
                }
            } else {
                seen[key] = row
            }
        }
        for key in seen.keys.sorted() {
            guard let row = seen[key] else { continue }
            let label: String
            if row.clip != "-" {
                label = row.clip
            } else if row.mode != "-" {
                label = row.mode
            } else if row.walk != 0 {
                label = "walk\(row.walk > 0 ? "+" : "-")"
            } else {
                label = "-"
            }
            let columns = "| \(row.scenario) | \(row.chibi ? "on" : "off") |"
                + String(format: " %.2f |", row.nominal)
                + " \(label) | \(row.metrics.opaquePixels) |"
                + String(format: " %.3f |", row.metrics.bboxFraction)
                + " \(row.metrics.edgeTop)/\(row.metrics.edgeBottom)"
                + "/\(row.metrics.edgeLeft)/\(row.metrics.edgeRight) |"
                + " \(row.verdict) | \(row.png) |"
            worst += columns + "\n"
        }
        try? worst.write(to: root.appendingPathComponent("worst.md"),
                         atomically: true, encoding: .utf8)

        print(worst)
        print(String(format: "probe-pet-matrix: %d samples — PASS %d, EXPECTED %d, FAIL %d, "
                     + "%.1fs; full table: %@",
                     rows.count, passes.count, expected.count, failures.count,
                     elapsed, root.appendingPathComponent("summary.tsv").path))
        if loadFailure {
            print("probe-pet-matrix: FAIL — one or more scenarios could not load the model")
        }
        for row in failures {
            print("probe-pet-matrix: FAIL \(row.scenario) chibi=\(row.chibi ? "on" : "off")"
                  + String(format: " t=%.2f", row.nominal)
                  + " clip=\(row.clip) mode=\(row.mode)"
                  + " edge=\(row.metrics.edgeOpaquePixels)"
                  + " T\(row.metrics.edgeTop)/B\(row.metrics.edgeBottom)"
                  + "/L\(row.metrics.edgeLeft)/R\(row.metrics.edgeRight)"
                  + " -> \(row.png)")
        }
        keeper.orderOut(nil)
        ProcessInfo.processInfo.enableAutomaticTermination("pet matrix probe")
        ProcessInfo.processInfo.enableSuddenTermination()
        exit(failures.isEmpty && !loadFailure ? 0 : 1)
    }

    private static func runMatrixScenario(_ scenario: MatrixScenario, chibi: Bool,
                                          quick: Bool,
                                          root: URL) -> [MatrixRow] {
        let engine = MatePetNativeEngine()
        var modelReady = false
        var failure: String?
        engine.onEvent = { event in
            switch event {
            case .modelReady: modelReady = true
            case .loadError(let message): failure = message
            default: break
            }
        }
        let (window, _) = makeWindow(engine: engine, width: 460, height: 540)
        engine.startIfNeeded()
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)

        let modelDeadline = Date().addingTimeInterval(30)
        while !modelReady && failure == nil && Date() < modelDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if let failure {
            FileHandle.standardError.write(Data(
                "[matrix] \(scenario.name) load failed: \(failure)\n".utf8))
            window.orderOut(nil)
            engine.setPaused(true)
            return []
        }
        guard modelReady else {
            FileHandle.standardError.write(Data(
                "[matrix] \(scenario.name) model did not load\n".utf8))
            window.orderOut(nil)
            engine.setPaused(true)
            return []
        }

        engine.setMutedForProbe(true)
        engine.setChibiForProbe(chibi)
        let settleDeadline = Date().addingTimeInterval(5)
        while !engine.isChibiSettled && Date() < settleDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        // Camera easing and at least one pose tick.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        // Detach from the RealityView now that setup is done; RealityRenderer
        // takes a standalone entity, while the engine keeps ticking it.
        if engine.renderRoot.parent != nil {
            engine.renderRoot.removeFromParent()
        }

        let actionStart = Date()
        var expectedMode: String?
        var expectedClip: String?
        var expectedWalk: Int?
        switch scenario.kind {
        case .state(let state):
            engine.setState(state)
            expectedClip = stateClip(state)
        case .dance(let clip):
            engine.playDanceForProbe(clipIndex: clip)
            expectedClip = "dance_0\(clip)"
        case .action(let action):
            engine.play(action)
            switch action {
            case .hide, .appear, .wave, .stretch, .wake:
                expectedMode = action.rawValue
            case .poke:
                expectedClip = "happy"
            case .pet:
                expectedClip = "laugh"
            case .walkLeft:
                expectedWalk = -1
            case .walkRight:
                expectedWalk = 1
            default:
                break
            }
        }

        var confirmed = false
        let effectDeadline = Date().addingTimeInterval(1.2)
        while Date() < effectDeadline {
            if let expectedMode, engine.modeForProbe == expectedMode { confirmed = true; break }
            if let expectedClip, engine.currentClipForProbe == expectedClip { confirmed = true; break }
            if let expectedWalk, engine.walkDirectionForProbe == expectedWalk { confirmed = true; break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        if !confirmed {
            FileHandle.standardError.write(Data((
                "[matrix] \(scenario.name) chibi=\(chibi ? "on" : "off"): effect not confirmed; "
                + "actual clip=\(engine.currentClipForProbe ?? "-")"
                + " mode=\(engine.modeForProbe ?? "-")\n").utf8))
        }

        let times = quick ? scenario.quick : scenario.full
        var rows: [MatrixRow] = []
        for nominal in times {
            let target = actionStart.addingTimeInterval(nominal)
            while Date() < target {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            // Clip-driven scenarios are seeked to the exact phase so a dance
            // clip (and the sleeping roll) is reproducible; procedural modes
            // (wave/hide/…) stay on their own wall-clock timeline.
            switch scenario.kind {
            case .state:
                engine.seekClipForProbe(to: nominal, loops: true)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            case .dance:
                engine.seekClipForProbe(to: nominal, loops: true)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            case .action(.poke), .action(.pet):
                engine.seekClipForProbe(to: nominal, loops: false)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            default:
                break
            }
            if engine.renderRoot.parent != nil {
                engine.renderRoot.removeFromParent()
            }
            let capture = awaitValue {
                try await renderWithRealityKit(renderRoot: engine.renderRoot,
                                               width: 460, height: 540)
            }
            let actual = Date().timeIntervalSince(actionStart)
            let clip = engine.currentClipForProbe ?? "-"
            let mode = engine.modeForProbe ?? "-"
            let modeAge = engine.modeElapsedForProbe
            let actualElapsed: Double
            switch scenario.kind {
            case .action(.poke):
                actualElapsed = engine.pokeAgeForProbe
            case .action(.pet):
                actualElapsed = engine.petAgeForProbe
            default:
                actualElapsed = modeAge ?? actual
            }

            let name = "\(scenario.name)-chibi\(chibi ? "on" : "off")"
                + String(format: "-t%.2f.png", nominal)
            let png = root.appendingPathComponent(name).path
            let metrics: PetShotMetrics?
            switch capture {
            case .success(let image):
                if let pngData = pngData(image) {
                    try? pngData.write(to: URL(fileURLWithPath: png))
                }
                metrics = PetShotAnalysis.analyze(image)
            case .failure(let error):
                FileHandle.standardError.write(Data(
                    "[matrix] \(name) capture failed: \(error)\n".utf8))
                metrics = nil
            }

            let transition = (mode == MatePetAction.hide.rawValue
                              || mode == MatePetAction.appear.rawValue)
            let verdict: String
            if let metrics {
                if metrics.isBlank {
                    verdict = transition ? "EXPECTED" : "FAIL"
                } else if metrics.edgeOpaquePixels == 0 {
                    verdict = "PASS"
                } else if transition && metrics.edgeTop == 0
                            && metrics.edgeLeft == 0 && metrics.edgeRight == 0 {
                    verdict = "EXPECTED"
                } else {
                    verdict = "FAIL"
                }
                rows.append(MatrixRow(scenario: scenario.name, chibi: chibi,
                                      nominal: nominal, actual: actualElapsed,
                                      clip: clip, mode: mode, state: engine.stateForProbe,
                                      walk: engine.walkDirectionForProbe,
                                      metrics: metrics, verdict: verdict, png: png))
            } else {
                rows.append(MatrixRow(scenario: scenario.name, chibi: chibi,
                                      nominal: nominal, actual: actualElapsed,
                                      clip: clip, mode: mode, state: engine.stateForProbe,
                                      walk: engine.walkDirectionForProbe,
                                      metrics: PetShotMetrics(
                                        width: 460, height: 540, opaquePixels: 0,
                                        bbox: nil, edgeOpaquePixels: 0,
                                        edgeTop: 0, edgeBottom: 0,
                                        edgeLeft: 0, edgeRight: 0),
                                      verdict: "FAIL", png: png))
            }
        }

        window.orderOut(nil)
        engine.setPaused(true)
        return rows
    }

    private static func finish(_ status: Int32, engine: MatePetNativeEngine,
                               window: NSWindow, message: String?) -> Never {
        if let message {
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
        window.orderOut(nil)
        engine.setPaused(true)
        exit(status)
    }
}
