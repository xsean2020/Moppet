import Foundation
import SwiftAISDK
import AISDKProvider

/// MCP **client** over Streamable HTTP — the HTTP counterpart of
/// `BrainMCPClient`（stdio）。能力页的 HTTP 服务器与 `Moppet --mcp-client`
/// 共用这一条通道：真实 `initialize` + `tools/list`，`Mcp-Session-Id`、
/// SSE 增流与重连都在传输层（vendored SwiftAISDK）里，这里只管会话生命周期。
///
/// `mcp-clickhouse` 这类服务仍停在 2025-06-18 修订，客户端会按服务端应答
/// 降级，所以不需要在配置里钉协议版本。
enum MCPHTTPClient {

    /// 管理页需要的最小工具信息（stdout 的 `--mcp-client` 也用它）。
    struct ToolInfo {
        let name: String
        let title: String?
        let description: String
        /// `inputSchema.properties` 的键，管理页只显示形状摘要。
        let properties: [String]
    }

    /// 一条活着的 HTTP MCP 会话。断开时 `close()` 会按协议发 DELETE，
    /// 不留服务端的半开 event stream。
    struct Session {
        fileprivate let client: any MCPClient

        var serverName: String { client.serverInfo.name }
        var serverVersion: String { client.serverInfo.version }
        var protocolVersion: String { client.initializeResult.protocolVersion }

        func listTools() async throws -> [ToolInfo] {
            let listed = try await client.listTools().tools
            return listed.map { tool in
                ToolInfo(
                    name: tool.name,
                    title: tool.title,
                    description: tool.description ?? "",
                    properties: Self.propertyNames(tool.inputSchema))
            }
        }

        func close() async {
            try? await client.close()
        }

        private static func propertyNames(_ schema: JSONValue) -> [String] {
            guard case .object(let root) = schema,
                  case .object(let properties)? = root["properties"]
            else { return [] }
            return properties.keys.sorted()
        }
    }

    /// 建连（含 initialize）。失败时不留半开会话。
    static func connect(url: String) async throws -> Session {
        Session(client: try await makeClient(url: url))
    }

    /// Brain 的 tool loop 与能力页共用同一条 HTTP 传输：这里返回的是可
    /// 直接列工具/调工具的连接，而不是只能被管理页持有的展示会话。
    static func connectTransport(url: String) async throws -> BrainMCPHTTPTransport {
        BrainMCPHTTPTransport(client: try await makeClient(url: url))
    }

    private static func makeClient(url: String) async throws -> any MCPClient {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parsed.host?.isEmpty == false
        else {
            throw MCPClientError(message: "服务地址无效：\(trimmed.isEmpty ? "（空）" : trimmed)")
        }
        return try await createMCPClient(config: MCPClientConfig(
            transport: .config(MCPTransportConfig(type: "http", url: trimmed)),
            name: "moppet-capabilities",
            version: "1.0.0"))
    }

    /// `~/.moppet/brain/mcp-http.json` → server key → endpoint. 与能力页
    /// 共用同一路径（含 smoke 重定向），所以 Brain 看到的就是用户配置的那份。
    private struct StoredEndpoint: Decodable {
        var url: String

        enum CodingKeys: String, CodingKey {
            case url
            case endpoint
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decodeIfPresent(String.self, forKey: .url)
                ?? c.decode(String.self, forKey: .endpoint)
        }
    }

    nonisolated static func loadConfig() -> [String: String] {
        let file = MCPCapabilityCenter.httpConfigFile
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode([String: StoredEndpoint].self, from: data)
        else { return [:] }
        return decoded.mapValues(\.url)
    }

    /// 一次性的「测试配置」：握手、列工具、结束会话（无论成败）。
    static func probeToolCount(url: String) async throws -> Int {
        let session = try await connect(url: url)
        do {
            let count = try await session.listTools().count
            await session.close()
            return count
        } catch {
            await session.close()
            throw error
        }
    }

    /// 错误文案：`MCPClientError.message` 比 `localizedDescription` 具体
    /// （超时、非 2xx、协议不支持都写在里面）。
    static func describe(_ error: any Error) -> String {
        if let mcp = error as? MCPClientError { return mcp.message }
        return error.localizedDescription
    }

    /// 探针（不触网）：确认 HTTP Streamable 传输已接入，且 schema 摘要口径。
    /// Smoke 用它守住「HTTP 只能保存、不能连接」的回归。
    static func debugTransportProbe() -> (transport: Bool, schema: String) {
        let url = "http://127.0.0.1:1/mcp"
        let transport = (try? createMcpTransport(config: MCPTransportConfig(type: "http", url: url))) != nil
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object(["database": .object(["type": .string("string")])]),
        ])
        let properties: [String]
        if case .object(let root) = schema, case .object(let props)? = root["properties"] {
            properties = props.keys.sorted()
        } else {
            properties = []
        }
        return (transport, properties.isEmpty ? "{}" : "{ " + properties.joined(separator: ", ") + " }")
    }

    /// `Moppet --mcp-client <url>`：走与能力页完全相同的握手，打印清单后
    /// 退出。不写配置、不改任何连接状态。
    nonisolated static func runCLI(url: String) async -> Int32 {
        setvbuf(stdout, nil, _IONBF, 0)
        do {
            let session = try await connect(url: url)
            let tools = try await session.listTools()
            print("server: \(session.serverName) \(session.serverVersion) · protocol \(session.protocolVersion)")
            print("tools: \(tools.count)")
            for tool in tools {
                let summary = tool.description
                    .split(whereSeparator: { $0.isNewline || $0.isWhitespace })
                    .joined(separator: " ")
                print("  - \(tool.name)\(summary.isEmpty ? "" : ": \(summary)")")
            }
            await session.close()
            return tools.isEmpty ? 1 : 0
        } catch {
            FileHandle.standardError.write(Data("error: \(describe(error))\n".utf8))
            return 1
        }
    }
}

/// Streamable-HTTP MCP server as seen by the Brain tool loop. The SDK owns
/// sessions/SSE/reconnects; this wrapper only maps its result types onto the
/// same shapes `BrainMCPClient` (stdio) already returns, so a `mcp__` call
/// dispatches identically whichever transport the user configured.
final class BrainMCPHTTPTransport: BrainMCPTransport, @unchecked Sendable {
    let serverName: String
    private let client: any MCPClient

    init(client: any MCPClient) {
        self.serverName = client.serverInfo.name
        self.client = client
    }

    func listToolInfos() async throws -> [BrainMCPClient.ToolInfo] {
        try await client.listTools().tools.map { tool in
            BrainMCPClient.ToolInfo(
                name: tool.name,
                description: tool.description ?? "",
                schema: Self.schemaDictionary(tool.inputSchema))
        }
    }

    func callTool(name: String, arguments: [String: Any]) async throws -> String {
        let payload: JSONValue? = arguments.isEmpty ? nil : JSONBridge.toJSONValue(arguments)
        let result = try await client.callTool(name: name, arguments: payload)
        return Self.render(result)
    }

    func listResources() async throws -> [BrainMCPClient.ResourceInfo] {
        try await client.listResources().resources.map { resource in
            BrainMCPClient.ResourceInfo(uri: resource.uri, name: resource.name,
                                        mimeType: resource.mimeType, description: resource.description)
        }
    }

    func listResourceTemplates() async throws -> [BrainMCPClient.ResourceInfo] {
        try await client.listResourceTemplates().resourceTemplates.map { template in
            BrainMCPClient.ResourceInfo(uri: template.uriTemplate, name: template.name,
                                        mimeType: template.mimeType, description: template.description)
        }
    }

    func readResource(uri: String) async throws -> String {
        let result = try await client.readResource(args: MCPReadResourceArgs(uri: uri, options: nil))
        let parts = result.contents.compactMap { content -> String? in
            switch content {
            case .text(_, _, _, _, let text, _, _): return text
            case .blob(_, _, _, let mime, let blob, _, _):
                return "(binary blob, ~\(blob.utf8.count * 3 / 4) bytes, mime \(mime ?? "unknown"))"
            }
        }
        return parts.isEmpty ? "(empty resource)" : parts.joined(separator: "\n---\n")
    }

    private static func schemaDictionary(_ schema: JSONValue) -> [String: Any] {
        guard case .object = schema,
              let object = JSONBridge.toAny(schema) as? [String: Any] else {
            return ["type": "object"]
        }
        return object
    }

    private static func render(_ result: CallToolResult) -> String {
        switch result {
        case .content(let content, let structured, let isError, _):
            var parts = content.compactMap { item -> String? in
                switch item {
                case .text(let text): return text.text
                case .image(let image): return "(image: \(image.mimeType))"
                case .resource(let embedded):
                    switch embedded.resource {
                    case .text(_, _, _, _, let text, _, _): return text
                    case .blob(_, _, _, let mime, let blob, _, _):
                        return "(binary resource, ~\(blob.utf8.count * 3 / 4) bytes, \(mime ?? "unknown"))"
                    }
                case .unknown(let value): return String(describing: value)
                }
            }
            if parts.isEmpty, let structured { parts.append(jsonText(structured)) }
            let text = parts.joined(separator: "\n")
            return isError ? "error: \(text)" : (text.isEmpty ? "(empty result)" : text)
        case .toolResult(let value, _), .raw(let value):
            return jsonText(value)
        }
    }

    private static func jsonText(_ value: JSONValue) -> String {
        let any = JSONBridge.toAny(value)
        guard let data = try? JSONSerialization.data(
            withJSONObject: any, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return String(describing: value)
        }
        return text
    }
}
