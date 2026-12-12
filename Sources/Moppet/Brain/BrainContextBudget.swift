import Foundation
import ImageIO

/// Request-wide conservative accounting. Mixed text estimates include message
/// and schema overhead plus an explicit safety reserve; this is not a billing tokenizer.
struct BrainContextBudget: Equatable {
    let windowTokens: Int
    let outputTokens: Int
    let safetyTokens: Int
    let inputLimit: Int
    let highWatermark: Int
    let target: Int

    init(windowTokens: Int) {
        let window = max(0, windowTokens)
        self.windowTokens = window
        outputTokens = min(4_096, window / 4)
        safetyTokens = min(window - outputTokens, max(128, min(2_048, window / 20)))
        inputLimit = max(0, window - outputTokens - safetyTokens)
        highWatermark = inputLimit / 5 * 4
        target = inputLimit / 100 * 65
    }

    static func adding(_ lhs: Int, _ rhs: Int) -> Int {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : value
    }

    /// ASCII runs use three bytes/token (more conservative than ordinary
    /// prose's four); CJK uses two tokens/scalar and other Unicode four.
    static func textTokens(_ text: String) -> Int {
        var total = 0
        var ascii = 0
        func asciiTokens(_ count: Int) -> Int { count / 3 + (count % 3 == 0 ? 0 : 1) }
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                ascii += 1
            } else {
                total = adding(total, asciiTokens(ascii))
                ascii = 0
                total = adding(total, (0x3400...0x9FFF).contains(scalar.value) ? 2 : 4)
            }
        }
        return adding(total, asciiTokens(ascii))
    }

    static func estimate(_ item: BrainResponseItem) -> Int {
        let payload: Int
        switch item {
        case .message(let role, let content):
            payload = adding(textTokens(role), textTokens(content))
        case .reasoning(let summary): payload = textTokens(summary)
        case .functionCall(let id, let name, let arguments):
            payload = adding(adding(textTokens(id), textTokens(name)), textTokens(arguments))
        case .functionCallOutput(let id, let output):
            payload = adding(textTokens(id), textTokens(output))
        case .imageItem(let id, let dataURL):
            payload = adding(textTokens(id), imageTokens(dataURL: dataURL))
        case .plan(let steps):
            payload = steps.reduce(0) { adding($0, adding(48, adding(textTokens($1.step), textTokens($1.status)))) }
        case .taskResult(let id, let title, let status, let summary, _):
            payload = [id, title, status, summary].reduce(32) { adding($0, textTokens($1)) }
        }
        return adding(48, payload)
    }

    /// Vision providers tokenize resized pixels, not base64 characters. Use
    /// the larger of a capped 32px patch estimate (3x multiplier) and a padded
    /// 512px tile estimate. This is deliberately above common vision pricing,
    /// with an 8192-token reserve when metadata cannot be decoded.
    static func imageTokens(dataURL: String) -> Int {
        guard let comma = dataURL.firstIndex(of: ","),
              dataURL[..<comma].lowercased().contains(";base64"),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight as String] as? NSNumber else { return 8_192 }
        return imageTokens(width: width.doubleValue, height: height.doubleValue)
    }

    static func imageTokens(width: Double, height: Double) -> Int {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 8_192 }
        let patches = min(1_536, ceil(width / 32) * ceil(height / 32))
        let patchTokens = Int(max(1, patches)) * 3
        let fit = min(1, 2_048 / max(width, height))
        let shortFit = min(1, 768 / (min(width, height) * fit))
        let columns = Int(ceil(width * fit * shortFit / 512))
        let rows = Int(ceil(height * fit * shortFit / 512))
        let tileTokens = 256 + max(1, columns) * max(1, rows) * 256
        return max(512, max(patchTokens, tileTokens))
    }

    static func estimate(system: String, developer: String, history: [BrainResponseItem],
                         specs: [BrainTools.Spec]) -> Int {
        var total = adding(96, adding(textTokens(system), textTokens(developer)))
        for spec in specs {
            guard JSONSerialization.isValidJSONObject(spec.parametersJSONSchema),
                  let schema = try? JSONSerialization.data(withJSONObject: spec.parametersJSONSchema,
                                                           options: [.sortedKeys]) else { return Int.max }
            total = adding(total, adding(96, adding(adding(textTokens(spec.name), textTokens(spec.description)),
                                                    textTokens(String(decoding: schema, as: UTF8.self)))))
        }
        for item in history { total = adding(total, estimate(item)) }
        return total
    }
}

/// Fail before sending; callers retain their original transcript for recovery.
enum BrainContextError: LocalizedError {
    case invalidCurrentStart(Int)
    case invalidToolHistory(String)
    case requiredContextTooLarge(estimated: Int, limit: Int)
    case summaryRequestTooLarge(estimated: Int, limit: Int)
    case summaryCallLimit
    case summaryOutputTooLarge
    case emptySummary
    case unexpectedSummaryToolCall

    var errorDescription: String? {
        switch self {
        case .invalidCurrentStart(let index): return "Invalid current submission start: \(index)"
        case .invalidToolHistory(let id): return "Tool output or image has no preceding call in request history: \(id)"
        case .requiredContextTooLarge(let size, let limit):
            return "Required context exceeds the input budget (\(size) > \(limit)); shorten the submission or use a larger context window."
        case .summaryRequestTooLarge(let size, let limit):
            return "Summary request exceeds the input budget (\(size) > \(limit))."
        case .summaryCallLimit: return "Summary request limit reached; the original history is retained."
        case .summaryOutputTooLarge: return "Summary output exceeded its bounded size."
        case .emptySummary: return "The model returned an empty summary."
        case .unexpectedSummaryToolCall: return "The summary model requested a tool despite having no tools."
        }
    }
}
