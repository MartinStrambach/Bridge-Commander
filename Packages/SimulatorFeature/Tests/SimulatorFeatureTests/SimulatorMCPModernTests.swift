import Foundation
import os
import Testing
@testable import SimulatorFeature

/// MCP 2026-07-28: requests that carry their protocol version themselves, beside the legacy ones
/// `SimulatorMCPHandlerTests` covers.
struct SimulatorMCPModernTests {
	private typealias FakeActions = SimulatorMCPHandlerTests.FakeActions

	private static let version = "2026-07-28"
	private static let meta: [String: JSONValue] = [
		"io.modelcontextprotocol/protocolVersion": .string(version),
		"io.modelcontextprotocol/clientCapabilities": [:],
	]

	/// A well-formed modern request, its headers repeating the body, before `headers` (an empty
	/// value removes one) and `meta` change it.
	private func request(
		_ method: String,
		params: [String: JSONValue] = [:],
		meta: [String: JSONValue] = Self.meta,
		headers: [String: String] = [:]
	) throws -> HTTPRequest {
		var allHeaders = [
			"mcp-protocol-version": Self.version,
			"mcp-method": method,
			SimulatorMCPHandler.sessionHeader: SimulatorMCPHandlerTests.token,
		]
		allHeaders["mcp-name"] = params["name"]?.stringValue
		allHeaders.merge(headers) { _, new in new }
		var params = params
		params["_meta"] = .object(meta)
		let body: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": .object(params)]
		return HTTPRequest(
			method: "POST",
			path: "/mcp",
			headers: allHeaders.filter { !$0.value.isEmpty },
			body: try JSONEncoder().encode(body)
		)
	}

	private func send(_ request: HTTPRequest, actions: FakeActions = FakeActions()) async throws -> (status: Int, body: JSONValue) {
		let handler = SimulatorMCPHandler(
			caller: { $0 == SimulatorMCPHandlerTests.token ? SimulatorMCPHandlerTests.caller : nil },
			actions: { _ in actions },
			onActivity: { _ in }
		)
		let response = await handler.response(to: request)
		return (response.status, try JSONDecoder().decode(JSONValue.self, from: response.body))
	}

	@Test
	func discoverNamesBothErasAndTheServer() async throws {
		let (status, body) = try await send(request("server/discover"))
		let result = body["result"]
		#expect(status == 200)
		#expect(result?["resultType"] == "complete")
		#expect(result?["supportedVersions"] == ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"])
		#expect(result?["capabilities"]?["tools"] != nil)
		#expect(result?["instructions"] == .string(SimulatorMCPHandler.instructions))
		#expect(result?["ttlMs"] == 300_000)
		#expect(result?["cacheScope"] == "public")
		#expect(result?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "bridge-commander-simulator")
	}

	@Test
	func listsTheSameToolsWithCachingHints() async throws {
		let (_, body) = try await send(request("tools/list"))
		let result = body["result"]
		#expect(result?["tools"] == .array(SimulatorMCPTools.definitions))
		#expect(result?["resultType"] == "complete")
		#expect(result?["ttlMs"] == 300_000)
		#expect(result?["cacheScope"] == "public")
	}

	@Test
	func callsAToolWithoutAHandshake() async throws {
		let actions = FakeActions()
		let (status, body) = try await send(request("tools/call", params: ["name": "tap", "arguments": ["x": 100, "y": 200]]), actions: actions)
		#expect(status == 200)
		#expect(body["result"]?["resultType"] == "complete")
		#expect(body["result"]?["isError"] == false)
		#expect(body["result"]?["ttlMs"] == nil)
		#expect(body["result"]?["_meta"]?["io.modelcontextprotocol/serverInfo"] != nil)
		#expect(actions.calls.withLock { $0 }.contains("tap 100.0 200.0 0.06 seconds"))
	}

	@Test(arguments: [
		["mcp-protocol-version": ""],
		["mcp-protocol-version": "2025-11-25"],
		["mcp-method": ""],
		["mcp-method": "tools/list"],
		["mcp-name": ""],
		["mcp-name": "swipe"],
		["mcp-name": "=?base64?%%%?="],
	])
	func headersMustRepeatTheBody(headers: [String: String]) async throws {
		let actions = FakeActions()
		let (status, body) = try await send(
			request("tools/call", params: ["name": "tap", "arguments": ["x": 1, "y": 1]], headers: headers),
			actions: actions
		)
		#expect(status == 400)
		#expect(body["error"]?["code"] == -32020)
		#expect(body["id"] == 1)
		#expect(actions.calls.withLock { $0 }.isEmpty)
	}

	@Test
	func anEncodedNameIsDecodedBeforeComparing() async throws {
		let encoded = "=?base64?\(Data("tap".utf8).base64EncodedString())?="
		let (status, body) = try await send(
			request("tools/call", params: ["name": "tap", "arguments": ["x": 1, "y": 1]], headers: ["mcp-name": encoded])
		)
		#expect(status == 200)
		#expect(body["result"]?["isError"] == false)
		// The specification's own example, and a value too short to hold both markers.
		#expect(SimulatorMCPHandler.decodedHeaderValue("=?base64?SGVsbG8sIOS4lueVjA==?=") == "Hello, 世界")
		#expect(SimulatorMCPHandler.decodedHeaderValue("=?base64?=") == "=?base64?=")
	}

	/// A dual-era client tells a modern server from a legacy one by this error.
	@Test(arguments: ["2027-01-01", "2025-11-25"])
	func otherVersionsAreToldWhatIsSupported(version: String) async throws {
		var meta = Self.meta
		meta["io.modelcontextprotocol/protocolVersion"] = .string(version)
		let (status, body) = try await send(request("tools/list", meta: meta, headers: ["mcp-protocol-version": version]))
		#expect(status == 400)
		#expect(body["error"]?["code"] == -32022)
		#expect(body["error"]?["data"]?["requested"] == .string(version))
		#expect(body["error"]?["data"]?["supported"] == ["2026-07-28", "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"])
	}

	@Test(arguments: ["io.modelcontextprotocol/protocolVersion", "io.modelcontextprotocol/clientCapabilities"])
	func requiredMetadataMustBeThere(key: String) async throws {
		var meta = Self.meta
		meta[key] = nil
		let (status, body) = try await send(request("tools/list", meta: meta))
		#expect(status == 400)
		#expect(body["error"]?["code"] == -32602)
	}

	@Test
	func aModernRequestNeedsATerminalsTokenToo() async throws {
		let (status, body) = try await send(request("tools/list", headers: [SimulatorMCPHandler.sessionHeader: "none"]))
		#expect(status == 400)
		#expect(body["error"]?["code"] == -32000)
	}

	/// `ping` went away with the handshake.
	@Test(arguments: ["ping", "resources/list"])
	func unknownMethodsAreNotFound(method: String) async throws {
		let (status, body) = try await send(request(method))
		#expect(status == 404)
		#expect(body["error"]?["code"] == -32601)
	}

	@Test
	func anUnknownToolIsAProtocolError() async throws {
		let (status, body) = try await send(request("tools/call", params: ["name": "warp"]))
		#expect(status == 200)
		#expect(body["error"]?["code"] == -32602)
	}

	@Test
	func initializeIsLegacyWhateverItCarries() async throws {
		let (status, body) = try await send(request("initialize", params: ["protocolVersion": .string(Self.version)]))
		#expect(status == 200)
		#expect(body["result"]?["protocolVersion"] == "2025-11-25")
		#expect(body["result"]?["resultType"] == nil)
	}

	@Test
	func legacyRequestsKeepTheirShape() async throws {
		let (status, body) = try await send(request("tools/list", meta: [:], headers: ["mcp-protocol-version": "2025-11-25", "mcp-method": ""]))
		#expect(status == 200)
		#expect(body["result"] == ["tools": .array(SimulatorMCPTools.definitions)])
	}

	// MARK: - Cancellation

	@Test
	func onlyModernRequestsAreCancelledByADisconnect() throws {
		#expect(SimulatorMCPHandler.isCancelledByDisconnect(try request("tools/list")))
		#expect(!SimulatorMCPHandler.isCancelledByDisconnect(try request("tools/list", headers: ["mcp-protocol-version": "2025-11-25"])))
		#expect(!SimulatorMCPHandler.isCancelledByDisconnect(try request("tools/list", headers: ["mcp-protocol-version": ""])))
	}

	@Test
	func aCancelledBatchStartsNoMoreSteps() async throws {
		let actions = FakeActions()
		let step: JSONValue = ["tool": "tap", "x": 1, "y": 1]
		let batch = try request("tools/call", params: ["name": "batch", "arguments": ["steps": [step, step], "continue_on_error": true]])
		await Task {
			withUnsafeCurrentTask { $0?.cancel() }
			_ = try? await send(batch, actions: actions)
		}.value
		#expect(actions.calls.withLock { $0 }.isEmpty)
	}

	@Test
	func aStartedActionOutlivesItsCancelledCaller() async throws {
		let (started, start) = AsyncStream<Void>.makeStream()
		let (cancelled, cancel) = AsyncStream<Void>.makeStream()
		let caller = Task {
			try await uninterrupted {
				start.finish()
				for await _ in cancelled {}
				return Task.isCancelled
			}
		}
		for await _ in started {}
		caller.cancel()
		cancel.finish()
		#expect(try await caller.value == false)
	}

	@Test
	func aCancelledCallerStartsNoAction() async {
		let ran = OSAllocatedUnfairLock(initialState: false)
		await Task {
			withUnsafeCurrentTask { $0?.cancel() }
			await #expect(throws: CancellationError.self) {
				try await uninterrupted { ran.withLock { $0 = true } }
			}
		}.value
		#expect(!ran.withLock { $0 })
	}
}
