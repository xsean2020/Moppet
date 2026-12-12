import Foundation

struct A2UICardSelection: Codable, Equatable {
    let action: String
    let label: String
}

/// Selection metadata travels with its original card through rollout replay and compaction.
enum A2UICardState {
    private static let indexPrefix = "# moppet-card-index: "
    private static let selectionPrefix = "# moppet-selected-v1: "

    private struct Block {
        let index: Int
        let range: NSRange
    }

    static func renderingMarkdown(_ markdown: String) -> String {
        let result = NSMutableString(string: markdown)
        for block in blocks(in: markdown).reversed() {
            result.insert("\(indexPrefix)\(block.index)\n", at: block.range.location)
        }
        return result as String
    }

    /// Preserve every real card in its original order, withholding surrounding process prose.
    static func cardsOnlyMarkdown(_ markdown: String) -> String {
        let text = markdown as NSString
        return blocks(in: markdown).map { block in
            let source = text.substring(with: block.range)
            let longestFence = source.components(separatedBy: .newlines).map {
                $0.trimmingCharacters(in: .whitespaces).prefix(while: { $0 == "`" }).count
            }.max() ?? 0
            let fence = String(repeating: "`", count: max(3, longestFence + 1))
            let newline = source.hasSuffix("\n") ? "" : "\n"
            return "\(fence)a2ui\n\(source)\(newline)\(fence)"
        }.joined(separator: "\n\n")
    }

    static func hasUnresolvedActionableCards(in markdown: String) -> Bool {
        blocks(in: markdown).contains { block in
            let source = (markdown as NSString).substring(with: block.range)
            guard selection(in: source) == nil,
                  let messages = try? A2UIDSL.compile(source, surfaceID: "context-card") else { return false }
            return messages.contains { message in
                guard let data = message.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let update = json["updateComponents"] as? [String: Any],
                      let components = update["components"] as? [[String: Any]] else { return false }
                return components.contains { component in
                    guard let action = component["action"] as? [String: Any],
                          let event = action["event"] as? [String: Any] else { return false }
                    return event["name"] as? String != nil
                }
            }
        }
    }

    static func blockIndex(in source: String) -> Int? {
        guard let first = source.components(separatedBy: .newlines).first,
              first.hasPrefix(indexPrefix) else { return nil }
        return Int(first.dropFirst(indexPrefix.count))
    }

    static func selection(in source: String) -> A2UICardSelection? {
        for line in source.components(separatedBy: .newlines) where line.hasPrefix(selectionPrefix) {
            guard let data = Data(base64Encoded: String(line.dropFirst(selectionPrefix.count))),
                  let value = try? JSONDecoder().decode(A2UICardSelection.self, from: data) else { continue }
            return value
        }
        return nil
    }

    static func selecting(in markdown: String, blockIndex: Int, expectedSource: String,
                          selection: A2UICardSelection) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let block = blocks(in: markdown).first(where: { $0.index == blockIndex }),
              let encoded = try? encoder.encode(selection) else { return nil }
        let original = (markdown as NSString).substring(with: block.range)
        guard canonicalSource(original) == canonicalSource(expectedSource),
              self.selection(in: original) == nil else { return nil }
        let newline = original.hasSuffix("\n") ? "" : "\n"
        let replacement = original + newline + selectionPrefix + encoded.base64EncodedString() + "\n"
        return (markdown as NSString).replacingCharacters(in: block.range, with: replacement)
    }

    /// Older builds saved only the generated user reply. Recover only an unambiguous
    /// matching button in the nearest preceding assistant message.
    static func restoringLegacySelections(in items: [BrainResponseItem]) -> [BrainResponseItem] {
        var restored = items
        for index in restored.indices {
            guard case .message("user", let text) = restored[index],
                  let choice = legacySelection(in: text),
                  let previous = restored[..<index].lastIndex(where: {
                      if case .message("assistant", _) = $0 { return true }
                      return false
                  }),
                  case .message(let role, let markdown) = restored[previous] else { continue }
            let messageBlocks = blocks(in: markdown)
            guard !messageBlocks.contains(where: { block in
                let source = (markdown as NSString).substring(with: block.range)
                return selection(in: source) == choice
            }) else { continue }
            let candidates = messageBlocks.filter { block in
                let source = (markdown as NSString).substring(with: block.range)
                return selection(in: source) == nil && contains(choice, in: source)
            }
            guard candidates.count == 1, let block = candidates.first else { continue }
            let source = (markdown as NSString).substring(with: block.range)
            if let replacement = selecting(in: markdown, blockIndex: block.index,
                                            expectedSource: source, selection: choice) {
                restored[previous] = .message(role: role, content: replacement)
            }
        }
        return restored
    }

    private static func legacySelection(in text: String) -> A2UICardSelection? {
        let patterns = [
            #"^你在卡片里点击了：(.+?)[（(]动作\s+([^）)]+)[）)]"#,
            #"^I tapped “(.+?)” on the card \(action ([^)]+)\)"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            let value = text as NSString
            return A2UICardSelection(action: value.substring(with: match.range(at: 2)),
                                     label: value.substring(with: match.range(at: 1))
                                        .trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    private static func contains(_ selection: A2UICardSelection, in source: String) -> Bool {
        guard let messages = try? A2UIDSL.compile(source, surfaceID: "legacy-card") else { return false }
        for message in messages {
            guard let data = message.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let update = json["updateComponents"] as? [String: Any],
                  let components = update["components"] as? [[String: Any]] else { continue }
            for component in components {
                guard let action = component["action"] as? [String: Any],
                      let event = action["event"] as? [String: Any],
                      let context = event["context"] as? [String: Any] else { continue }
                if event["name"] as? String == selection.action,
                   context["label"] as? String == selection.label { return true }
            }
        }
        return false
    }

    private static func canonicalSource(_ source: String) -> String {
        var lines = source.components(separatedBy: .newlines)
        if lines.first?.hasPrefix(indexPrefix) == true { lines.removeFirst() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Track all fences so an a2ui example inside another code block stays an example.
    private static func blocks(in markdown: String) -> [Block] {
        let text = markdown as NSString
        var result: [Block] = []
        var offset = 0
        var fence: (character: Character, length: Int, contentStart: Int, isCard: Bool)?
        while offset < text.length {
            let lineRange = text.lineRange(for: NSRange(location: offset, length: 0))
            let line = text.substring(with: lineRange).trimmingCharacters(in: .newlines)
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.dropFirst(indent)
            if indent <= 3, let character = trimmed.first, character == "`" || character == "~" {
                let count = trimmed.prefix(while: { $0 == character }).count
                let suffix = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
                if let open = fence {
                    if character == open.character, count >= open.length, suffix.isEmpty {
                        if open.isCard {
                            result.append(Block(index: result.count,
                                                range: NSRange(location: open.contentStart,
                                                               length: offset - open.contentStart)))
                        }
                        fence = nil
                    }
                } else if count >= 3 {
                    fence = (character, count, NSMaxRange(lineRange), suffix.lowercased() == "a2ui")
                }
            }
            offset = NSMaxRange(lineRange)
        }
        return result
    }
}
