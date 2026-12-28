import Foundation

/// MCP 2026-07-28 and later: no `initialize` handshake. Every request names its protocol version
/// and its client in `params._meta`, repeats part of that in HTTP headers, and is answered on its
/// own. Requests without that metadata go the legacy way, on the same endpoint.
extension SimulatorMCPHandler {
	/// Newest first.
	static let modernProtocolVersions = ["2026-07-28"]

	private static let protocolVersionHeader = "mcp-protocol-version"

	private enum MetaKey {
		static let protocolVersion = "io.modelcontextprotocol/protocolVersion"
		static let clientCapabilities = "io.modelcontextprotocol/clientCapabilities"
		static let serverInfo = "io.modelcontextprotocol/serverInfo"
	}

	/// The error codes this server can need. The first two are the specification's own.
	private enum ErrorCode {
		static let headerMismatch = -32020
		static let unsupportedProtocolVersion = -32022
		static let methodNotFound = -32601
		static let invalidParams = -32602
	}

	/// How long a client may keep the tool list and the discovery result. Both change only when the
	/// app is updated, which a running client has no other way to learn: nothing is pushed to it.
	private static let cacheLifetime = Duration.seconds(300)

	/// Whether a request is a modern one. An `initialize` never is: it asks for the legacy protocol
	/// whatever else it carries.
	static func isModern(method: String, params: JSONValue?, request: HTTPRequest) -> Bool {
		method != "initialize"
			&& (params?["_meta"]?[MetaKey.protocolVersion] != nil || declaresModernVersion(request))
	}

	/// Whether the client going away cancels the request: so in the modern protocol, while the
	/// legacy one says a dropped connection is no cancellation. Told from the header alone, which
	/// a modern request must have.
	static func isCancelledByDisconnect(_ request: HTTPRequest) -> Bool {
		declaresModernVersion(request)
	}

	private static func declaresModernVersion(_ request: HTTPRequest) -> Bool {
		request.header(protocolVersionHeader).map(modernProtocolVersions.contains) ?? false
	}

	func modernResponse(method: String, params: JSONValue?, id: JSONValue, request: HTTPRequest, caller: SimulatorMCPCaller) async -> HTTPResponse {
		if let error = Self.validationError(method: method, params: params, id: id, request: request) {
			return .json(Self.encode(error), status: 400)
		}
		switch method {
		case "server/discover":
			return Self.modernResult(id: id, Self.cacheable([
				"supportedVersions": .array((Self.modernProtocolVersions + Self.legacyProtocolVersions).map { .string($0) }),
				"capabilities": Self.capabilities,
				"instructions": .string(Self.instructions),
			]))
		case "tools/list":
			return Self.modernResult(id: id, Self.cacheable(["tools": .array(SimulatorMCPTools.definitions)]))
		case "tools/call":
			let name = params?["name"]?.stringValue ?? ""
			// An unknown tool is a protocol error here, not a failed call. The status stays 200: a
			// client may read a 4xx without one of the specification's own codes as a legacy server.
			guard SimulatorMCPTools.definitions.contains(where: { $0["name"] == .string(name) }) else {
				return .json(Self.encode(Self.error(id: id, code: ErrorCode.invalidParams, message: "Unknown tool: \(name)")))
			}
			guard case let .object(result) = await callTool(params: params, caller: caller) else {
				return Self.modernResult(id: id, [:])
			}
			return Self.modernResult(id: id, result)
		default:
			let error = Self.error(id: id, code: ErrorCode.methodNotFound, message: "Method not found: \(method)")
			return .json(Self.encode(error), status: 404)
		}
	}

	/// Why a modern request is malformed, if it is: its headers must repeat what its body says.
	private static func validationError(method: String, params: JSONValue?, id: JSONValue, request: HTTPRequest) -> JSONValue? {
		let meta = params?["_meta"]
		guard let version = meta?[MetaKey.protocolVersion]?.stringValue else {
			return error(id: id, code: ErrorCode.invalidParams, message: "Missing _meta field \(MetaKey.protocolVersion)")
		}
		if let mismatch = mismatch(header: "MCP-Protocol-Version", value: request.header(protocolVersionHeader), body: version) {
			return error(id: id, code: ErrorCode.headerMismatch, message: mismatch)
		}
		guard modernProtocolVersions.contains(version) else {
			return error(
				id: id,
				code: ErrorCode.unsupportedProtocolVersion,
				message: legacyProtocolVersions.contains(version)
					? "Protocol version \(version) starts with an initialize request"
					: "Unsupported protocol version",
				data: [
					"supported": .array((modernProtocolVersions + legacyProtocolVersions).map { .string($0) }),
					"requested": .string(version),
				]
			)
		}
		guard case .object? = meta?[MetaKey.clientCapabilities] else {
			return error(id: id, code: ErrorCode.invalidParams, message: "Missing _meta field \(MetaKey.clientCapabilities)")
		}
		if let mismatch = mismatch(header: "Mcp-Method", value: request.header("mcp-method"), body: method) {
			return error(id: id, code: ErrorCode.headerMismatch, message: mismatch)
		}
		if method == "tools/call", let name = params?["name"]?.stringValue,
		   let mismatch = mismatch(header: "Mcp-Name", value: request.header("mcp-name").flatMap(decodedHeaderValue), body: name)
		{
			return error(id: id, code: ErrorCode.headerMismatch, message: mismatch)
		}
		return nil
	}

	private static func mismatch(header: String, value: String?, body: String) -> String? {
		guard let value else {
			return "Header mismatch: \(header) header is missing or malformed"
		}
		return value == body ? nil : "Header mismatch: \(header) header value '\(value)' does not match body value '\(body)'"
	}

	/// A header value as the client meant it: one that is not plain ASCII travels as
	/// `=?base64?…?=`. `nil` when that does not decode.
	static func decodedHeaderValue(_ value: String) -> String? {
		let prefix = "=?base64?"
		let suffix = "?="
		guard value.hasPrefix(prefix), value.hasSuffix(suffix), value.count >= prefix.count + suffix.count else {
			return value
		}
		return Data(base64Encoded: String(value.dropFirst(prefix.count).dropLast(suffix.count)))
			.flatMap { String(data: $0, encoding: .utf8) }
	}

	private static func cacheable(_ result: [String: JSONValue]) -> [String: JSONValue] {
		result.merging([
			"ttlMs": .number((cacheLifetime / .milliseconds(1)).rounded()),
			// The same for every caller.
			"cacheScope": "public",
		]) { _, hint in hint }
	}

	private static func modernResult(id: JSONValue, _ result: [String: JSONValue]) -> HTTPResponse {
		let marked = result.merging([
			"resultType": "complete",
			"_meta": .object([MetaKey.serverInfo: serverInfo]),
		]) { _, field in field }
		return .json(encode(Self.result(id: id, .object(marked))))
	}
}
