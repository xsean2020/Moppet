import CoreGraphics
import Foundation
import ImageIO

/// One opaque region of a pet shot, in top-left pixel coordinates.
struct PetShotBBox: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

/// Pixel facts for a `--probe-pet-shot` PNG.
///
/// The check is deliberately about alpha, not colour: the pet is rendered on a
/// transparent canvas, so "did the model get cut off" is an edge-alpha question
/// and "is the model actually in the frame" is an opaque-bbox question.
struct PetShotMetrics: Equatable {
    let width: Int
    let height: Int
    let opaquePixels: Int
    let bbox: PetShotBBox?
    let edgeOpaquePixels: Int
    /// Per-side counts. A corner pixel counts in both of its sides, so these
    /// can sum to more than `edgeOpaquePixels`.
    let edgeTop: Int
    let edgeBottom: Int
    let edgeLeft: Int
    let edgeRight: Int

    var opaqueFraction: Double {
        guard width > 0, height > 0 else { return 0 }
        return Double(opaquePixels) / Double(width * height)
    }

    /// Share of the canvas covered by the opaque bounding box. A blank shot is
    /// 0, a fit character is comfortably below 1, a full-bleed/failed capture
    /// approaches 1.
    var bboxFraction: Double {
        guard let bbox, width > 0, height > 0 else { return 0 }
        return Double(bbox.width * bbox.height) / Double(width * height)
    }

    var isBlank: Bool { opaquePixels == 0 }
}

enum PetShotAnalysis {

    /// Alpha at or below this is transparent. Strict 0: the matrix contract is
    /// "no non-transparent pixel in the edge band". (An independent decoder
    /// checked the 118 matrix shots: alpha>0 and alpha>8 produce identical
    /// counts, so this is not a loosened pass.)
    static let defaultAlphaThreshold: UInt8 = 0

    /// Analyse an image already in memory. Row 0 of the result is the top row.
    static func analyze(_ image: CGImage,
                        edge: Int = 4,
                        alphaThreshold: UInt8 = defaultAlphaThreshold) -> PetShotMetrics? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        // CGBitmapContext memory is written in image order (row 0 = top) when
        // drawing an image; do not flip it, or every side is mirrored.
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let edge = max(0, min(edge, min(width, height) / 2))

        var opaque = 0
        var edgeOpaque = 0
        var edgeTop = 0
        var edgeBottom = 0
        var edgeLeft = 0
        var edgeRight = 0
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1

        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width {
                let alpha = bytes[row + x * 4 + 3]
                guard alpha > alphaThreshold else { continue }
                opaque += 1
                var onEdge = false
                if x < edge { edgeLeft += 1; onEdge = true }
                if x >= width - edge { edgeRight += 1; onEdge = true }
                if y < edge { edgeTop += 1; onEdge = true }
                if y >= height - edge { edgeBottom += 1; onEdge = true }
                if onEdge { edgeOpaque += 1 }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }

        let bbox: PetShotBBox? = maxX >= minX
            ? PetShotBBox(x: minX, y: minY,
                          width: maxX - minX + 1, height: maxY - minY + 1)
            : nil
        return PetShotMetrics(width: width, height: height, opaquePixels: opaque,
                              bbox: bbox, edgeOpaquePixels: edgeOpaque,
                              edgeTop: edgeTop, edgeBottom: edgeBottom,
                              edgeLeft: edgeLeft, edgeRight: edgeRight)
    }

    static func analyze(pngURL: URL, edge: Int = 4,
                        alphaThreshold: UInt8 = defaultAlphaThreshold) -> PetShotMetrics? {
        guard let source = CGImageSourceCreateWithURL(pngURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return analyze(image, edge: edge, alphaThreshold: alphaThreshold)
    }

    static func analyze(pngData: Data, edge: Int = 4,
                        alphaThreshold: UInt8 = defaultAlphaThreshold) -> PetShotMetrics? {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return analyze(image, edge: edge, alphaThreshold: alphaThreshold)
    }
}

/// `--pet-shot-check <png> [edge=N] [min=0.02] [max=0.98]`: validates an
/// existing pet shot without a window or screen-recording grant.
enum PetShotCheckCLI {

    static func run(arguments: [String]) -> Never {
        guard let index = arguments.firstIndex(of: "--pet-shot-check"),
              arguments.count > index + 1 else {
            FileHandle.standardError.write(
                Data("usage: Moppet --pet-shot-check <png> [edge=N] [min=0.02] [max=0.98]\n".utf8))
            exit(2)
        }
        let path = arguments[index + 1]
        var edge = 4
        var minimum = 0.02
        var maximum = 0.98
        for argument in arguments.dropFirst(index + 1) {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, let value = Double(parts[1]) else { continue }
            switch parts[0] {
            case "edge": edge = max(0, Int(value))
            case "min": minimum = value
            case "max": maximum = value
            default: break
            }
        }

        let url = URL(fileURLWithPath: path)
        guard let metrics = PetShotAnalysis.analyze(pngURL: url, edge: edge) else {
            FileHandle.standardError.write(
                Data("pet-shot-check: cannot decode \(path)\n".utf8))
            exit(1)
        }
        let bbox = metrics.bbox.map { "(\($0.x),\($0.y) \($0.width)x\($0.height))" } ?? "none"
        print("pet-shot-check: \(metrics.width)x\(metrics.height)"
              + " opaque=\(metrics.opaquePixels)"
              + " bbox=\(bbox)"
              + String(format: " bboxFraction=%.3f", metrics.bboxFraction)
              + " edgeOpaque=\(metrics.edgeOpaquePixels)"
              + " sides=T\(metrics.edgeTop)/B\(metrics.edgeBottom)"
              + "/L\(metrics.edgeLeft)/R\(metrics.edgeRight)")

        var failure: String?
        if metrics.isBlank {
            failure = "canvas is blank (no opaque pixels)"
        } else if metrics.edgeOpaquePixels > 0 {
            failure = "opaque pixels inside the \(edge)px edge band"
                + " (top \(metrics.edgeTop), bottom \(metrics.edgeBottom),"
                + " left \(metrics.edgeLeft), right \(metrics.edgeRight))"
        } else if metrics.bboxFraction < minimum {
            failure = String(format: "opaque bbox %.3f < min %.3f", metrics.bboxFraction, minimum)
        } else if metrics.bboxFraction > maximum {
            failure = String(format: "opaque bbox %.3f > max %.3f", metrics.bboxFraction, maximum)
        }
        if let failure {
            print("pet-shot-check: FAIL — \(failure)")
            exit(1)
        }
        print("pet-shot-check: PASS")
        exit(0)
    }
}
