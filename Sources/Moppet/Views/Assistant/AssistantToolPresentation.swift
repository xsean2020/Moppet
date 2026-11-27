import Foundation
import SwiftUI

/// Presentation is derived from persisted call IDs, never from tool names.
enum AssistantToolStatus: String, CaseIterable, Equatable {
    case waiting, running, completed, failed, interrupted

    var label: String {
        switch self {
        case .waiting: PrototypeShell.text("No result", "尚无结果")
        case .running: PrototypeShell.text("Running", "运行中")
        case .completed: PrototypeShell.text("Completed", "已完成")
        case .failed: PrototypeShell.text("Failed", "失败")
        case .interrupted: PrototypeShell.text("Interrupted", "已中断")
        }
    }

    var symbol: String {
        switch self {
        case .waiting: "clock"
        case .running: "arrow.triangle.2.circlepath"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .interrupted: "stop.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .waiting, .interrupted: PrototypeShell.muted
        case .running: Airi.warning
        case .completed: Airi.success
        case .failed: Airi.danger
        }
    }
}

struct AssistantToolPresentation: Identifiable, Equatable {
    let callID: String
    let name: String
    let arguments: String
    let output: String?
    let status: AssistantToolStatus

    var id: String { callID }

    init(callID: String, name: String, arguments: String,
         output: String?, isWorking: Bool, lastError: String?) {
        self.callID = callID
        self.name = name
        self.arguments = arguments
        self.output = output
        if let output {
            if output.hasPrefix("error: task cancelled") {
                status = .interrupted
            } else {
                status = output.hasPrefix("error:") ? .failed : .completed
            }
        } else if lastError == "cancelled" {
            status = .interrupted
        } else if lastError != nil {
            status = .failed
        } else {
            status = isWorking ? .running : .waiting
        }
    }
}

enum AssistantToolProjection {
    static func make(items: [BrainResponseItem], isWorking: Bool,
                     lastError: String?) -> [AssistantToolPresentation] {
        var outputs: [String: String] = [:]
        var calls: [(index: Int, id: String, name: String, arguments: String)] = []
        var lastUserIndex = -1
        for (index, item) in items.enumerated() {
            switch item {
            case .message("user", _):
                lastUserIndex = index
            case .functionCall(let id, let name, let arguments):
                calls.append((index, id, name, arguments))
            case .functionCallOutput(let id, let output):
                outputs[id] = output
            default:
                break
            }
        }
        return calls.map { call in
            let currentTurn = call.index > lastUserIndex
            return AssistantToolPresentation(
                callID: call.id, name: call.name, arguments: call.arguments,
                output: outputs[call.id], isWorking: currentTurn && isWorking,
                lastError: currentTurn ? lastError : nil)
        }
    }

    static func presentation(callID: String, items: [BrainResponseItem],
                             isWorking: Bool, lastError: String?) -> AssistantToolPresentation? {
        make(items: items, isWorking: isWorking, lastError: lastError)
            .first { $0.callID == callID }
    }
}
