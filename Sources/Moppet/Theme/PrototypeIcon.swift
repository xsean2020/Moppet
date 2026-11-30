import SwiftUI

/// The HTML prototype's stroke-icon set (runtime.js `icon()`), ported
/// natively. Same 24×24 viewBox artwork, 1.8 stroke width, round caps and
/// joins, fill none — so a native page reads identical to the approved HTML
/// reference instead of substituting SF Symbols.
enum PrototypeIconName: String, CaseIterable {
    case grid, brush, trash, box, scissors, drive, file, wand, power
    case chart, cpu, clock, settings, chat, search, chevron, arrow, wifi
    case plus, minus, check, close, warning, info, shield, folder
    case download, copy, refresh, play, pause, moon, sun, menu, eye
    case send, stop, lock, bell, external, more, chevrondown
    case checkcircle, help, bolt, leaf, code
}

/// One icon rendered from the prototype's vector data.
struct PrototypeIcon: View {
    let name: PrototypeIconName
    var size: CGFloat = 18

    var body: some View {
        PrototypeIconShape(name: name)
            // The prototype draws 1.8px inside a 24-unit box scaled to
            // `size`, so the stroke must scale with it to keep the weight.
            .stroke(style: StrokeStyle(lineWidth: 1.8 * size / 24,
                                       lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct PrototypeIconShape: Shape {
    let name: PrototypeIconName

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        return PrototypeIconArt.path(name)
            .applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}

// MARK: - Brand mark (dialogue-M)

/// The prototype's brand artwork (core.js `logoHTML` — the same path the
/// menu-bar template ships): an 18×18 rounded chat bubble with the M cut
/// out through even-odd fill. Filled artwork, not a stroke icon, so it
/// renders as one silhouette with transparent holes per the design spec.
enum MoppetLogoArt {
    static let pathData = "M5 1.5H13C15.209 1.5 17 3.291 17 5.5V10C17 12.209 15.209 14 13 14H8L4.3 16.5C3.74 16.88 3 16.48 3 15.8V13.46C1.8 12.77 1 11.48 1 10V5.5C1 3.291 2.791 1.5 5 1.5ZM4.4 10.5V5.4C4.4 4.8 5.1 4.45 5.57 4.83L9 7.55L12.43 4.83C12.9 4.45 13.6 4.8 13.6 5.4V10.5C13.6 11.5 12.1 11.5 12.1 10.5V6.99L9.47 9.08C9.2 9.29 8.8 9.29 8.53 9.08L5.9 6.99V10.5C5.9 11.5 4.4 11.5 4.4 10.5Z"

    /// The mark as a CGPath in 18-unit space (y-down SVG orientation).
    static var cgPath: CGPath {
        PrototypeIconArt.parse(pathData).cgPath
    }
}

struct MoppetLogoShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 18
        return PrototypeIconArt.parse(MoppetLogoArt.pathData)
            .applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}

/// Vector brand mark for in-app chrome (sidebar, title bar). Tint follows
/// the surrounding `foregroundStyle` — the prototype's `currentColor`.
struct MoppetLogo: View {
    var size: CGFloat = 20

    var body: some View {
        MoppetLogoShape()
            .fill(style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// SVG path-data → SwiftUI Path. The prototype icons use M/m L/l H/h V/v
/// C/c S/s A/a Z/z with implicit repetition; arcs are converted to cubics
/// (endpoint parameterization per the SVG spec) so the stroke direction is
/// unambiguous.
enum PrototypeIconArt {

    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var cache: [PrototypeIconName: Path] = [:]

    static func path(_ name: PrototypeIconName) -> Path {
        cacheLock.lock()
        if let cached = cache[name] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let built = build(name)
        cacheLock.lock()
        cache[name] = built
        cacheLock.unlock()
        return built
    }

    // MARK: - Icon data (verbatim path data from the prototype)

    private static let paths: [PrototypeIconName: [String]] = [
        .brush: ["m14 4 6 6-9 9H5v-6z", "M3 21c2.5-1 4-2.5 5-5"],
        .trash: ["M4 7h16", "M10 11v6M14 11v6", "m6 7 1 14h10l1-14M9 7V4h6v3"],
        .box: ["m12 2 9 5-9 5-9-5z", "M3 7v10l9 5 9-5V7M12 12v10"],
        .scissors: ["m8.5 8.5 11 8M8.5 15.5l11-8"],
        .drive: ["M7 16h.01M11 16h.01M15 16h.01"],
        .file: ["M6 2h8l4 4v16H6zM14 2v5h5", "M9 13h6M9 17h6"],
        .wand: ["m15 4 5 5M4 20l12-12",
                "m6 4 .6 1.7L8 6.3l-1.4.6L6 8.3l-.6-1.4L4 6.3l1.4-.6z",
                "m18 15 .5 1.3 1.3.5-1.3.5-.5 1.3-.5-1.3-1.3-.5 1.3-.5z"],
        .power: ["M12 2v10", "M6.2 5.7a8 8 0 1 0 11.6 0"],
        .chart: ["M4 19V5M4 19h17", "m7 15 3-4 3 2 5-7"],
        .cpu: ["M9 9h6v6H9zM9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4"],
        .clock: ["M12 7v5l3 2"],
        // Same linear wifi glyph the prototype uses: three arcs plus a dot.
        .wifi: ["M2 8.8a15 15 0 0 1 20 0", "M5 12.9a10 10 0 0 1 14 0",
                "M8.5 16.4a5 5 0 0 1 7 0", "M12 20h.01"],
        .settings: ["m12 2 1.2 2.4 2.7.5 2.1-1.7 1.8 1.8-1.7 2.1.5 2.7L21 11v2l-2.4 1.2-.5 2.7 1.7 2.1-1.8 1.8-2.1-1.7-2.7.5L12 22l-1.2-2.4-2.7-.5L6 20.8l-1.8-1.8 1.7-2.1-.5-2.7L3 13v-2l2.4-1.2.5-2.7-1.7-2.1L6 3.2l2.1 1.7 2.7-.5z"],
        .chat: ["M4 5h16v11H8l-4 4z", "M8 9h8M8 12h5"],
        .search: ["m16 16 5 5"],
        .chevron: ["m9 6 6 6-6 6"],
        .arrow: ["M5 12h14M13 6l6 6-6 6"],
        .plus: ["M12 5v14M5 12h14"],
        .minus: ["M5 12h14"],
        .check: ["m5 12 4 4L19 6"],
        .close: ["m6 6 12 12M18 6 6 18"],
        .warning: ["m12 3 10 18H2z", "M12 9v5M12 17v.01"],
        .info: ["M12 11v5M12 7v.01"],
        .shield: ["M12 3 20 6v6c0 5-3.4 8-8 9-4.6-1-8-4-8-9V6z", "m8 12 3 3 5-6"],
        .folder: ["M3 6h7l2 2h9v10H3z"],
        .download: ["M12 3v12M7 10l5 5 5-5M4 20h16"],
        .copy: ["M5 16H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v1"],
        .refresh: ["M20 11a8 8 0 0 0-14-4L3 10M3 5v5h5M4 13a8 8 0 0 0 14 4l3-3M21 19v-5h-5"],
        .play: ["m8 5 11 7-11 7z"],
        .pause: ["M8 5v14M16 5v14"],
        .moon: ["M20 15.5A8.5 8.5 0 0 1 8.5 4 8.5 8.5 0 1 0 20 15.5z"],
        .sun: ["M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"],
        .menu: ["M4 6h16M4 12h16M4 18h16"],
        .eye: ["M2 12s3.5-6 10-6 10 6 10 6-3.5 6-10 6S2 12 2 12Z"],
        .send: ["m3 3 18 9-18 9 3-9zM6 12h15"],
        .stop: [],
        .lock: ["M8 10V7a4 4 0 0 1 8 0v3"],
        .bell: ["M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4"],
        .external: ["M14 4h6v6M20 4l-9 9", "M18 13v5H4V6h5"],
        .more: [],
        .chevrondown: ["m6 9 6 6 6-6"],
        .checkcircle: ["m8 12 3 3 5-6"],
        .help: ["M9.7 9a2.4 2.4 0 1 1 4 1.8c-1.2.9-1.7 1.3-1.7 2.7M12 17v.01"],
        .bolt: ["m13 2-9 12h7l-1 8 9-12h-7z"],
        .leaf: ["M20 4C9 4 4 9 4 20c7 0 14-4 16-16Z", "M4 20c3-5 6-7 11-9"],
        .code: ["m8 9-4 3 4 3M16 9l4 3-4 3M14 5l-4 14"],
    ]

    private static let circles: [PrototypeIconName: [(x: Double, y: Double, r: Double)]] = [
        .scissors: [(6, 7, 3), (6, 17, 3)],
        .clock: [(12, 12, 9)],
        .search: [(10.5, 10.5, 6.5)],
        .info: [(12, 12, 9)],
        .checkcircle: [(12, 12, 9)],
        .help: [(12, 12, 9)],
        .sun: [(12, 12, 4)],
        .more: [(5, 12, 1), (12, 12, 1), (19, 12, 1)],
    ]

    private static let rects: [PrototypeIconName: [(x: Double, y: Double, w: Double, h: Double, rx: Double)]] = [
        .grid: [(3, 3, 6, 6, 1), (15, 3, 6, 6, 1), (3, 15, 6, 6, 1), (15, 15, 6, 6, 1)],
        .drive: [(3, 5, 18, 14, 2)],
        .cpu: [(6, 6, 12, 12, 2)],
        .stop: [(6, 6, 12, 12, 2)],
    ]

    private static func build(_ name: PrototypeIconName) -> Path {
        var path = Path()
        for circle in circles[name] ?? [] {
            path.addEllipse(in: CGRect(x: circle.x - circle.r, y: circle.y - circle.r,
                                       width: circle.r * 2, height: circle.r * 2))
        }
        for rect in rects[name] ?? [] {
            path.addPath(Path(roundedRect: CGRect(x: rect.x, y: rect.y,
                                                  width: rect.w, height: rect.h),
                              cornerRadius: rect.rx, style: .continuous))
        }
        for d in paths[name] ?? [] {
            path.addPath(parse(d))
        }
        return path
    }

    // MARK: - SVG path parser

    private enum Token {
        case cmd(Character)
        case num(Double)
    }

    static func parse(_ d: String) -> Path {
        var tokens: [Token] = []
        var number = ""
        func flush() {
            if !number.isEmpty, let value = Double(number) { tokens.append(.num(value)) }
            number = ""
        }
        // SVG packs numbers tight ("6-9", "2.5-1", ".01") — a sign or a
        // second decimal point starts the next number mid-run.
        for ch in d {
            if ch.isLetter {
                flush()
                tokens.append(.cmd(ch))
            } else if ch == "," || ch.isWhitespace {
                flush()
            } else if ch == "-" || ch == "+" {
                if number.last.map({ $0.isNumber || $0 == "." }) == true { flush() }
                number.append(ch)
            } else if ch == "." {
                if number.contains(".") { flush() }
                number.append(ch)
            } else {
                number.append(ch)
            }
        }
        flush()

        var path = Path()
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCurveControl = CGPoint.zero
        var lastCommand: Character = " "
        var index = 0

        func nextNumber() -> Double {
            guard index < tokens.count, case .num(let value) = tokens[index] else { return 0 }
            index += 1
            return value
        }
        func peekCommand() -> Character? {
            guard index < tokens.count, case .cmd(let c) = tokens[index] else { return nil }
            return c
        }

        while index < tokens.count {
            if let c = peekCommand() { index += 1; lastCommand = c } else {
                // Implicit repetition: after M/m the rest are L/l, otherwise
                // the previous command repeats (SVG spec).
                lastCommand = lastCommand == "M" ? "L" : lastCommand == "m" ? "l" : lastCommand
            }
            switch lastCommand {
            case "M", "m":
                let x = nextNumber(), y = nextNumber()
                current = lastCommand == "m" ? current.applyingOffset(x, y) : CGPoint(x: x, y: y)
                subpathStart = current
                path.move(to: current)
            case "L", "l":
                let x = nextNumber(), y = nextNumber()
                current = lastCommand == "l" ? current.applyingOffset(x, y) : CGPoint(x: x, y: y)
                path.addLine(to: current)
            case "H", "h":
                let x = nextNumber()
                current.x = lastCommand == "h" ? current.x + x : x
                path.addLine(to: current)
            case "V", "v":
                let y = nextNumber()
                current.y = lastCommand == "v" ? current.y + y : y
                path.addLine(to: current)
            case "C", "c":
                let x1 = nextNumber(), y1 = nextNumber()
                let x2 = nextNumber(), y2 = nextNumber()
                let x = nextNumber(), y = nextNumber()
                let c1: CGPoint, c2: CGPoint, end: CGPoint
                if lastCommand == "c" {
                    c1 = current.applyingOffset(x1, y1)
                    c2 = current.applyingOffset(x2, y2)
                    end = current.applyingOffset(x, y)
                } else {
                    c1 = CGPoint(x: x1, y: y1); c2 = CGPoint(x: x2, y: y2)
                    end = CGPoint(x: x, y: y)
                }
                path.addCurve(to: end, control1: c1, control2: c2)
                lastCurveControl = c2
                current = end
            case "S", "s":
                let x2 = nextNumber(), y2 = nextNumber()
                let x = nextNumber(), y = nextNumber()
                let reflection = CGPoint(x: 2 * current.x - lastCurveControl.x,
                                         y: 2 * current.y - lastCurveControl.y)
                let c2: CGPoint, end: CGPoint
                if lastCommand == "s" {
                    c2 = current.applyingOffset(x2, y2)
                    end = current.applyingOffset(x, y)
                } else {
                    c2 = CGPoint(x: x2, y: y2); end = CGPoint(x: x, y: y)
                }
                path.addCurve(to: end, control1: reflection, control2: c2)
                lastCurveControl = c2
                current = end
            case "A", "a":
                let rx = nextNumber(), ry = nextNumber()
                _ = nextNumber()   // arc rotation is unused by appendArc
                let largeArc = nextNumber() != 0
                let sweep = nextNumber() != 0
                let x = nextNumber(), y = nextNumber()
                let end = lastCommand == "a" ? current.applyingOffset(x, y) : CGPoint(x: x, y: y)
                appendArc(to: &path, from: current, to: end,
                          radius: max(rx, ry), largeArc: largeArc, sweep: sweep)
                current = end
            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
            default:
                // Unknown command: skip its next number to stay in sync.
                _ = nextNumber()
            }
        }
        return path
    }

    /// SVG arc endpoint→center conversion (rx == ry, rotation 0 — every icon
    /// in the set), emitted as ≤90° cubic segments. Math per SVG spec F.6.5
    /// in the y-down plane, matching SwiftUI Path coordinates directly.
    private static func appendArc(to path: inout Path, from start: CGPoint, to end: CGPoint,
                                  radius: Double, largeArc: Bool, sweep: Bool) {
        let r = radius
        let x1 = Double(start.x), y1 = Double(start.y)
        let x2 = Double(end.x), y2 = Double(end.y)
        let hx = (x1 - x2) / 2, hy = (y1 - y2) / 2
        let d2 = hx * hx + hy * hy
        guard d2 > 1e-12, r > 0 else {
            path.addLine(to: end)
            return
        }
        // Clamp so a slightly-oversized chord still renders (radius grows).
        let rEff = max(r, d2.squareRoot())
        let divisor = d2.squareRoot()
        let factor = (largeArc != sweep ? 1 : -1) * (rEff * rEff - d2).squareRoot() / divisor
        let cx = (x1 + x2) / 2 + factor * hy
        let cy = (y1 + y2) / 2 - factor * hx

        let theta1 = atan2(y1 - cy, x1 - cx)
        var delta = atan2(y2 - cy, x2 - cx) - theta1
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / Double(segments)
        let k = 4 / 3 * tan(step / 4)
        for i in 0..<segments {
            let t1 = theta1 + step * Double(i)
            let t2 = t1 + step
            let p1 = i == 0 ? start
                : CGPoint(x: cx + rEff * cos(t1), y: cy + rEff * sin(t1))
            let p4 = CGPoint(x: cx + rEff * cos(t2), y: cy + rEff * sin(t2))
            let p2 = CGPoint(x: p1.x + k * rEff * (-sin(t1)), y: p1.y + k * rEff * cos(t1))
            let p3 = CGPoint(x: p4.x - k * rEff * (-sin(t2)), y: p4.y - k * rEff * cos(t2))
            if i == 0 { path.move(to: p1) }
            path.addCurve(to: p4, control1: p2, control2: p3)
        }
    }
}

private extension CGPoint {
    func applyingOffset(_ dx: Double, _ dy: Double) -> CGPoint {
        CGPoint(x: x + dx, y: y + dy)
    }
}
