import Foundation
import CryptoKit

/// Raw Responses boundary. Compact output deliberately never passes through an
/// SDK message enum: encrypted compaction/reasoning and future item fields must
/// survive intact. Contract: openai/codex rust-v0.114.0 codex-api/{common,endpoint/compact}.rs.
struct BrainNativeContextAdapter {
    let endpoint: URL
    let model: String
    let credential: String
    var accountID: String? = nil
    var subscription = false
    var maxOutputTokens: Int? = nil
    var session: URLSession = .shared

    var identity: String {
        // Subscription refresh tokens can rotate without changing the account.
        // Bind that cache to the stable account when known, and to the
        // credential digest otherwise. Generic profiles stay credential-scoped.
        // Hash the complete scope so endpoint query secrets never persist.
        if subscription, let accountID, !accountID.isEmpty {
            return Self.scopedIdentity([endpoint.absoluteString, model, "subscription-account", accountID])
        }
        return Self.scopedIdentity([endpoint.absoluteString, model,
            subscription ? "subscription-credential" : "generic-credential", credential, accountID ?? ""])
    }

    static func scopedIdentity(_ scope: [String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: scope)) ?? Data()
        return "responses-sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    var compactEndpoint: URL {
        get throws {
            guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
                throw BrainError("Invalid Responses endpoint")
            }
            components.percentEncodedPath += components.percentEncodedPath.hasSuffix("/") ? "compact" : "/compact"
            guard let url = components.url else { throw BrainError("Invalid compact endpoint") }
            return url
        }
    }

    func request(url: URL, body: [String: Any], stream: Bool) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if !credential.isEmpty { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
        if let accountID, !accountID.isEmpty { request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-ID") }
        if subscription {
            request.setValue("responses=experimental", forHTTPHeaderField: "OpenAI-Beta")
            request.setValue(CodexSubscription.userAgent, forHTTPHeaderField: "User-Agent")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func compactBody(system: String, developer: String, history: [BrainResponseItem],
                     previousContext: BrainNativeContext?) throws -> [String: Any] {
        var input = try rawItems(previousContext)
        // Instructions are not historical evidence. Keep them outside the
        // compacted array so a multi-chunk reduction cannot duplicate them.
        input.append(contentsOf: history.flatMap(Self.encodeItem))
        return ["model": model, "instructions": developer.isEmpty ? system : system + "\n\n" + developer,
                "input": input]
    }

    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget, previousContext: BrainNativeContext? = nil) async throws -> BrainNativeContext {
        try Task.checkCancellation()
        let body = try compactBody(system: system, developer: developer, history: history,
                                   previousContext: previousContext)
        // The caller chunks retained evidence. Count an existing opaque prefix
        // too; it must never silently overflow the next reduction request.
        var size = BrainContextBudget.estimate(system: system, developer: developer, history: history, specs: [])
        if let previousContext {
            size = BrainContextBudget.adding(size, BrainContextBudget.textTokens(String(decoding: previousContext.itemsJSON, as: UTF8.self)))
        }
        guard size <= budget.inputLimit else {
            throw BrainContextError.summaryRequestTooLarge(estimated: size, limit: budget.inputLimit)
        }
        let request = try request(url: compactEndpoint, body: body, stream: false)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw BrainError("Compact request has no HTTP response") }
        try Self.checkStatus(http.statusCode, body: data, compact: true)
        return try decodeCompactOutput(data)
    }

    func decodeCompactOutput(_ data: Data) throws -> BrainNativeContext {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = response["output"] as? [[String: Any]], !output.isEmpty else {
            throw BrainError("Compact response is missing a nonempty output array")
        }
        return BrainNativeContext(itemsJSON: try JSONSerialization.data(withJSONObject: output), identity: identity)
    }

    func rawItems(_ context: BrainNativeContext?) throws -> [[String: Any]] {
        guard let context else { return [] }
        guard context.identity == identity else { throw BrainError("Native context belongs to a different endpoint, model, or credential") }
        guard let items = try JSONSerialization.jsonObject(with: context.itemsJSON) as? [[String: Any]] else {
            throw BrainError("Native context is not a Responses item array")
        }
        return items
    }

    func streamBody(system: String, developer: String, history: [BrainResponseItem],
                    specs: [BrainTools.Spec], nativeContext: BrainNativeContext?, webSearch: Bool) throws -> [String: Any] {
        var input = try rawItems(nativeContext)
        if !developer.isEmpty { input += Self.encodeItem(.message(role: "developer", content: developer)) }
        input += history.flatMap(Self.encodeItem)
        var tools: [[String: Any]] = specs.map {
            ["type": "function", "name": $0.name, "description": $0.description,
             "parameters": $0.parametersJSONSchema, "strict": false]
        }
        if webSearch { tools.append(["type": "web_search"]) }
        var body: [String: Any] = ["model": model, "instructions": system, "input": input,
                                   "tools": tools, "tool_choice": "auto", "stream": true]
        // Codex core/client.rs (rust-v0.114.0) stores only for Azure.
        // ChatGPT subscription requests must explicitly disable server storage.
        if subscription { body["store"] = false }
        // The Codex subscription request schema has no max_output_tokens;
        // gateways using the generic Responses contract do support this cap.
        if !subscription, let maxOutputTokens { body["max_output_tokens"] = maxOutputTokens }
        return body
    }

    func streamTurn(system: String, developer: String, history: [BrainResponseItem],
                    specs: [BrainTools.Spec], nativeContext: BrainNativeContext?, webSearch: Bool = false) async throws
        -> AsyncThrowingStream<BrainStreamEvent, Error> {
        let body = try streamBody(system: system, developer: developer, history: history,
                                  specs: specs, nativeContext: nativeContext, webSearch: webSearch)
        let request = try request(url: endpoint, body: body, stream: true)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw BrainError("Responses request has no HTTP response") }
        if !(200..<300).contains(http.statusCode) {
            var text = ""
            for try await line in bytes.lines {
                text += line
                if text.utf8.count > 4096 { break }
            }
            try Self.checkStatus(http.statusCode, body: Data(text.utf8), compact: false)
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = SSEParser()
                do {
                    var payload: [String] = []
                    func emitPayload() throws {
                        guard !payload.isEmpty else { return }
                        let data = payload.joined(separator: "\n")
                        payload.removeAll(keepingCapacity: true)
                        for event in try parser.consume(data) { continuation.yield(event) }
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if line.isEmpty { try emitPayload() }
                        else if line.hasPrefix("data:") {
                            var value = String(line.dropFirst(5))
                            if value.hasPrefix(" ") { value.removeFirst() }
                            // URLSession's line sequence can omit empty lines.
                            // Dispatch complete JSON immediately; retain fragments
                            // only for multiline SSE data, without waiting for EOF.
                            payload.append(value)
                            let joined = payload.joined(separator: "\n")
                            if joined == "[DONE]" || (try? JSONSerialization.jsonObject(with: Data(joined.utf8))) != nil {
                                try emitPayload()
                            }
                        }
                        if parser.completed { break }
                    }
                    try emitPayload()
                    guard parser.completed else { throw BrainError("Responses stream ended before response.completed") }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func checkStatus(_ status: Int, body: Data, compact: Bool) throws {
        guard !(200..<300).contains(status) else { return }
        // Auth, rate limiting, malformed payloads and network failures never
        // disable native support. Only endpoint/feature absence does that.
        if compact, status != 401, status != 403 {
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let error = object?["error"] as? [String: Any]
            let code = (error?["code"] as? String) ?? (object?["code"] as? String)
            let featureCodes: Set<String> = ["compaction_not_supported", "compact_not_supported", "unsupported_compaction", "unsupported_endpoint"]
            if [404, 405, 501].contains(status) || code.map(featureCodes.contains) == true {
                throw BrainNativeCompactionError.unsupported
            }
        }
        // Avoid copying response bodies into persisted logs: gateways may echo
        // credentials, request input, or opaque compaction payloads in errors.
        throw BrainError("Responses \(compact ? "compact" : "stream") HTTP \(status)")
    }

    /// Conversion extracted from the existing Codex Responses transport.
    static func encodeItem(_ item: BrainResponseItem) -> [[String: Any]] {
        switch item {
        case .message(let role, let content):
            return [["type": "message", "role": role,
                     "content": [["type": role == "assistant" ? "output_text" : "input_text", "text": content]]]]
        case .reasoning(let summary):
            return [["type": "reasoning", "summary": [["type": "summary_text", "text": summary]]]]
        case .functionCall(let callID, let name, let arguments):
            return [["type": "function_call", "call_id": callID, "name": name, "arguments": arguments]]
        case .functionCallOutput(let callID, let output):
            return [["type": "function_call_output", "call_id": callID, "output": output]]
        case .plan:
            return [["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "(plan updated)"]]]]
        case .imageItem(let callID, let dataURL):
            let note = callID == "user" ? "user-attached image" : "image for tool call \(callID)"
            return [["type": "message", "role": "user", "content": [
                ["type": "input_text", "text": note], ["type": "input_image", "image_url": dataURL]]]]
        case .taskResult(_, let title, let status, let summary, _):
            return [["type": "message", "role": "user", "content": [["type": "input_text", "text": "[task \(status): \(title)]\n\(summary)"]]]]
        }
    }

    /// Existing Codex event conversion, with explicit failure/EOF handling and
    /// per-item argument accumulation so parallel tool calls cannot mix args.
    struct SSEParser {
        var completed = false
        private var arguments: [String: String] = [:]

        mutating func consume(_ payload: String) throws -> [BrainStreamEvent] {
            if payload == "[DONE]" { return [] }
            guard let data = payload.data(using: .utf8),
                  let event = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { throw BrainError("Malformed Responses stream event") }
            switch type {
            case "response.output_text.delta":
                return (event["delta"] as? String).map { [.textDelta($0)] } ?? []
            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                return (event["delta"] as? String).map { [.reasoningDelta($0)] } ?? []
            case "response.function_call_arguments.delta":
                let key = (event["item_id"] as? String) ?? String(event["output_index"] as? Int ?? 0)
                arguments[key, default: ""] += (event["delta"] as? String) ?? ""
                return []
            case "response.output_item.done":
                guard let item = event["item"] as? [String: Any], item["type"] as? String == "function_call",
                      let id = item["call_id"] as? String, let name = item["name"] as? String else { return [] }
                let key = (item["id"] as? String) ?? String(event["output_index"] as? Int ?? 0)
                let args = (item["arguments"] as? String) ?? arguments[key] ?? "{}"
                arguments.removeValue(forKey: key)
                return [.toolCall(BrainToolCall(callID: id, name: name, argumentsJSON: args.isEmpty ? "{}" : args))]
            case "response.completed":
                completed = true
                let response = event["response"] as? [String: Any]
                let usage = (response?["usage"] as? [String: Any]).map {
                    BrainUsage(inputTokens: $0["input_tokens"] as? Int ?? 0, outputTokens: $0["output_tokens"] as? Int ?? 0)
                }
                return [.completed(finalMessage: nil, usage: usage)]
            case "response.failed", "response.incomplete", "error":
                throw BrainError("Responses stream reported \(type)")
            default: return []
            }
        }
    }

    static func accountID(from token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let auth = claims["https://api.openai.com/auth"] as? [String: Any] else { return nil }
        return auth["chatgpt_account_id"] as? String
    }
}

extension SDKChatModel: BrainNativeContextModel {
    var supportsNativeCompaction: Bool { settings.activeProfile?.effectiveFormat == .responses }

    var contextModelIdentity: String {
        // Summary caches still need provider/credential isolation when native
        // compaction is unavailable on this SDK profile.
        if let adapter = try? nativeResponsesAdapter() { return adapter.identity }
        return BrainNativeContextAdapter.scopedIdentity([
            settings.vendor.rawValue, settings.activeProfileID ?? "", settings.baseURL,
            settings.model, settings.apiKey,
        ])
    }

    private func nativeResponsesAdapter() throws -> BrainNativeContextAdapter {
        guard let profile = settings.activeProfile, profile.effectiveFormat == .responses else {
            throw BrainNativeCompactionError.unsupported
        }
        guard let endpoint = URL(string: profile.baseURL.trimmingCharacters(in: .whitespaces)),
              ["https", "http"].contains(endpoint.scheme?.lowercased() ?? ""), endpoint.host != nil else {
            throw BrainError("Invalid Responses profile endpoint")
        }
        return BrainNativeContextAdapter(endpoint: endpoint, model: settings.model, credential: settings.apiKey,
            maxOutputTokens: BrainContextBudget(windowTokens: settings.contextWindowTokens).outputTokens)
    }

    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget) async throws -> BrainNativeContext {
        try await compactContext(system: system, developer: developer, history: history, budget: budget, previousContext: nil)
    }

    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget, previousContext: BrainNativeContext?) async throws -> BrainNativeContext {
        try await nativeResponsesAdapter().compactContext(system: system, developer: developer,
            history: history, budget: budget, previousContext: previousContext)
    }

    func streamTurn(system: String, developer: String, history: [BrainResponseItem], specs: [BrainTools.Spec],
                    nativeContext: BrainNativeContext) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
        try await nativeResponsesAdapter().streamTurn(system: system, developer: developer, history: history,
                                                     specs: specs, nativeContext: nativeContext)
    }
}

extension BrainNativeContextAdapter {
    /// Pure contract fixtures. No settings, credentials, filesystem, or network
    /// access. The parent smoke runner can invoke this without a model backend.
    static func runContractSmoke() async throws {
        func require(_ value: Bool, _ message: String) throws {
            guard value else { throw BrainError("Native context contract: " + message) }
        }
        let adapter = BrainNativeContextAdapter(
            endpoint: URL(string: "https://fixture.invalid/custom/responses?api-version=fixture%2B1")!,
            model: "fixture-model", credential: "fixture-secret", accountID: "fixture-account", maxOutputTokens: 512)
        try require(try adapter.compactEndpoint.absoluteString == "https://fixture.invalid/custom/responses/compact?api-version=fixture%2B1", "compact URL/query")
        let older: [BrainResponseItem] = [
            .message(role: "user", content: "older evidence"),
            .functionCall(callID: "call-1", name: "read", arguments: "{\"path\":\"fixture\"}"),
            .functionCallOutput(callID: "call-1", output: "evidence"),
        ]
        let compact = try adapter.compactBody(system: "system", developer: "developer", history: older, previousContext: nil)
        try require(Set(compact.keys) == ["model", "instructions", "input"], "exact compact request fields")
        try require((compact["input"] as? [[String: Any]])?.count == older.count, "compact evidence once")
        let compactRequest = try adapter.request(url: adapter.compactEndpoint, body: compact, stream: false)
        try require(compactRequest.httpMethod == "POST", "compact method")
        try require(compactRequest.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-secret", "bearer header")
        try require(compactRequest.value(forHTTPHeaderField: "ChatGPT-Account-ID") == "fixture-account", "account header")
        let output: [[String: Any]] = [
            ["type": "message", "role": "user", "content": [["type": "input_text", "text": "retained user"]], "unknown_message_field": ["v": 17]],
            ["type": "reasoning", "encrypted_content": "opaque-reasoning", "summary": []],
            ["type": "compaction", "encrypted_content": "opaque-compaction", "future_field": ["nested": [true, false]]],
        ]
        let native = try adapter.decodeCompactOutput(JSONSerialization.data(withJSONObject: ["output": output]))
        try require(NSArray(array: try adapter.rawItems(native)).isEqual(to: output), "entire output with unknown fields")
        let next: [BrainResponseItem] = [.message(role: "user", content: "next chunk only")]
        let reduction = try adapter.compactBody(system: "system", developer: "developer", history: next, previousContext: native)
        let reducedInput = reduction["input"] as? [[String: Any]] ?? []
        try require(reducedInput.count == output.count + 1, "chunk reduction must not reappend previous source")
        try require(NSArray(array: Array(reducedInput.prefix(output.count))).isEqual(to: output), "previous output prefix")
        let stream = try adapter.streamBody(system: "system", developer: "developer", history: next,
                                             specs: [], nativeContext: native, webSearch: false)
        let replay = stream["input"] as? [[String: Any]] ?? []
        try require(NSArray(array: Array(replay.prefix(output.count))).isEqual(to: output), "raw replay prefix")
        try require(replay.count == output.count + 2, "fresh developer and tail exactly once")
        try require(stream["max_output_tokens"] as? Int == 512, "generic output cap")
        var subscriptionAdapter = adapter
        subscriptionAdapter.subscription = true
        let subscriptionBody = try subscriptionAdapter.streamBody(system: "", developer: "", history: next,
            specs: [], nativeContext: nil, webSearch: true)
        try require(subscriptionBody["max_output_tokens"] == nil, "subscription must omit unsupported output cap")
        try require(subscriptionBody["store"] as? Bool == false, "subscription explicitly disables server storage")
        let rotatedSubscription = BrainNativeContextAdapter(endpoint: adapter.endpoint, model: adapter.model,
            credential: "rotated-fixture-token", accountID: adapter.accountID, subscription: true)
        try require(rotatedSubscription.identity == subscriptionAdapter.identity, "subscription token rotation keeps account cache")
        let otherAccount = BrainNativeContextAdapter(endpoint: adapter.endpoint, model: adapter.model,
            credential: adapter.credential, accountID: "other-account", subscription: true)
        try require(otherAccount.identity != subscriptionAdapter.identity, "subscription account isolation")
        let noAccount = BrainNativeContextAdapter(endpoint: adapter.endpoint, model: adapter.model,
            credential: adapter.credential, subscription: true)
        let rotatedNoAccount = BrainNativeContextAdapter(endpoint: adapter.endpoint, model: adapter.model,
            credential: "rotated-fixture-token", subscription: true)
        try require(noAccount.identity != rotatedNoAccount.identity, "subscription credential fallback isolation")
        let emptyAccount = BrainNativeContextAdapter(endpoint: adapter.endpoint, model: adapter.model,
            credential: adapter.credential, accountID: "", subscription: true)
        try require(noAccount.identity == emptyAccount.identity, "empty subscription account uses credential fallback")
        let subscriptionNative = try subscriptionAdapter.decodeCompactOutput(JSONSerialization.data(withJSONObject: ["output": output]))
        try require(NSArray(array: try rotatedSubscription.rawItems(subscriptionNative)).isEqual(to: output), "raw replay survives account token rotation")
        let streamRequest = try adapter.request(url: adapter.endpoint, body: stream, stream: true)
        try require(streamRequest.url == adapter.endpoint, "normal endpoint must remain verbatim")
        try require(!native.identity.contains("fixture-secret") && !native.identity.contains("api-version"), "secret-free identity")
        let changedCredential = BrainNativeContextAdapter(endpoint: adapter.endpoint, model: adapter.model,
            credential: "other-secret", accountID: adapter.accountID)
        try require(changedCredential.identity != adapter.identity, "credential isolation")
        let changedModel = BrainNativeContextAdapter(endpoint: adapter.endpoint, model: "other-model",
            credential: adapter.credential, accountID: adapter.accountID)
        try require(changedModel.identity != adapter.identity, "model isolation")
        let changedEndpoint = BrainNativeContextAdapter(endpoint: URL(string: "https://other.invalid/responses")!,
            model: adapter.model, credential: adapter.credential, accountID: adapter.accountID)
        try require(changedEndpoint.identity != adapter.identity, "endpoint isolation")
        do {
            _ = try changedEndpoint.rawItems(native)
            throw BrainError("Native context contract: accepted foreign context")
        } catch let error as BrainError {
            try require(!error.localizedDescription.contains("accepted foreign"), "reject foreign context")
        }
        for status in [404, 405, 501] {
            do {
                try checkStatus(status, body: Data(), compact: true)
                throw BrainError("Native context contract: missing unsupported classification")
            } catch BrainNativeCompactionError.unsupported {}
        }
        for status in [400, 401, 403, 408, 429, 500] {
            do {
                try checkStatus(status, body: Data(), compact: true)
                throw BrainError("Native context contract: missing HTTP error")
            } catch BrainNativeCompactionError.unsupported {
                throw BrainError("Native context contract: misclassified HTTP \(status)")
            } catch let error as BrainError {
                try require(!error.localizedDescription.contains("missing HTTP"), "HTTP failures remain errors")
            }
        }
        let featureError = Data(#"{"error":{"code":"compaction_not_supported"}}"#.utf8)
        do {
            try checkStatus(400, body: featureError, compact: true)
            throw BrainError("Native context contract: explicit feature code")
        } catch BrainNativeCompactionError.unsupported {}
        do {
            _ = try adapter.decodeCompactOutput(Data(#"{"output":[]}"#.utf8))
            throw BrainError("Native context contract: accepted empty output")
        } catch let error as BrainError {
            try require(!error.localizedDescription.contains("accepted empty"), "reject empty compact output")
        }
        var parser = SSEParser()
        let text = try parser.consume(#"{"type":"response.output_text.delta","delta":"hello"}"#)
        if case .textDelta("hello")? = text.first {} else { throw BrainError("Native context contract: text delta") }
        _ = try parser.consume(#"{"type":"response.function_call_arguments.delta","item_id":"a","delta":"{\"a\":1}"}"#)
        _ = try parser.consume(#"{"type":"response.function_call_arguments.delta","item_id":"b","delta":"{\"b\":2}"}"#)
        let calls = try parser.consume(#"{"type":"response.output_item.done","item":{"type":"function_call","id":"a","call_id":"call-a","name":"tool-a"}}"#)
        if case .toolCall(let call)? = calls.first {
            try require(call.callID == "call-a" && call.argumentsJSON == #"{"a":1}"#, "parallel tool argument isolation")
        } else { throw BrainError("Native context contract: tool event") }
        let finished = try parser.consume(#"{"type":"response.completed","response":{"usage":{"input_tokens":10,"output_tokens":3}}}"#)
        if case .completed(_, let usage)? = finished.first {
            try require(parser.completed && usage?.inputTokens == 10 && usage?.outputTokens == 3, "completion usage")
        } else { throw BrainError("Native context contract: completion event") }
        for type in ["response.failed", "response.incomplete", "error"] {
            do {
                var failed = SSEParser()
                _ = try failed.consume("{\"type\":\"\(type)\"}")
                throw BrainError("Native context contract: accepted failed stream")
            } catch let error as BrainError {
                try require(!error.localizedDescription.contains("accepted failed"), "failed stream must throw")
            }
        }
    }
}

extension CodexSubscription.ResponsesModel: BrainNativeContextModel {
    var supportsNativeCompaction: Bool { true }
    var contextModelIdentity: String { nativeContextAdapter().identity }

    func nativeContextAdapter() -> BrainNativeContextAdapter {
        // Match the existing transport's live-token behavior after rotation.
        let token = APIKeyStore.read(for: .codex) ?? accessToken
        return BrainNativeContextAdapter(endpoint: URL(string: CodexSubscription.backendURL + "/responses")!,
            model: model, credential: token, accountID: BrainNativeContextAdapter.accountID(from: token),
            subscription: true, session: CodexSubscription.session)
    }

    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget) async throws -> BrainNativeContext {
        try await compactContext(system: system, developer: developer, history: history, budget: budget, previousContext: nil)
    }

    func compactContext(system: String, developer: String, history: [BrainResponseItem],
                        budget: BrainContextBudget, previousContext: BrainNativeContext?) async throws -> BrainNativeContext {
        try await nativeContextAdapter().compactContext(system: system, developer: developer,
            history: history, budget: budget, previousContext: previousContext)
    }

    func streamTurn(system: String, developer: String, history: [BrainResponseItem], specs: [BrainTools.Spec],
                    nativeContext: BrainNativeContext) async throws -> AsyncThrowingStream<BrainStreamEvent, Error> {
        try await nativeContextAdapter().streamTurn(system: system, developer: developer, history: history,
            specs: specs, nativeContext: nativeContext, webSearch: webSearch)
    }
}
