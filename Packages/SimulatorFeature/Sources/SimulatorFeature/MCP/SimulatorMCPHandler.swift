import CoreGraphics
import Foundation

/// What the MCP tools do to a simulator. `SimulatorHost` in the app; a fake in tests.
protocol SimulatorToolActions: Sendable {
	func devices() async throws -> [SimulatorDevice]
	var selectedDeviceId: String? { get }
	func resolveDevice(udid: String?) async throws -> SimulatorDevice
	func select(_ device: SimulatorDevice) async
	func screenshotJPEG(device: SimulatorDevice) async throws -> Data
	func tap(device: SimulatorDevice, x: Double, y: Double, holdFor: Duration) async throws
	/// A one-finger drag; with `holdFor` above zero the finger first rests where it starts (a long
	/// press before moving).
	func swipe(device: SimulatorDevice, from: CGPoint, to: CGPoint, duration: Duration, holdFor: Duration) async throws
	func type(device: SimulatorDevice, text: String) async throws -> SimulatorTypingOutcome
	/// Presses the keys one after another.
	func press(device: SimulatorDevice, keys: [SimulatorKeyStroke]) async throws
	func press(device: SimulatorDevice, button: SimulatorHardwareButton, holdFor: Duration) async throws
	func accessibilityTree(device: SimulatorDevice) async throws -> SimulatorAccessibilityNode
	func accessibilityElement(device: SimulatorDevice, at point: CGPoint) async throws -> SimulatorAccessibilityNode?
	func twoFingerGesture(device: SimulatorDevice, from: FingerPair, to: FingerPair, duration: Duration) async throws
	/// The screen before an action, for `waitForScreenToSettle` to compare against.
	func screenFingerprint(device: SimulatorDevice) async -> ScreenFingerprint?
	func waitForScreenToSettle(device: SimulatorDevice, baseline: ScreenFingerprint?) async -> ScreenSettleResult
	func elementAction(_ action: SimulatorElementAction, on query: SimulatorElementQuery, device: SimulatorDevice) async throws -> SimulatorElementOutcome
	var crashReports: any SimulatorCrashReportSource { get }
	/// Turns the device and returns it as it then is, its `rotation` the interface's.
	func rotate(device: SimulatorDevice, to orientation: SimulatorDeviceOrientation) async throws -> SimulatorDevice
	/// Opens, partially opens or closes a device that folds and returns it as it then is.
	func setFold(device: SimulatorDevice, to fold: SimulatorFold) async throws -> SimulatorDevice
	func simulateMemoryWarning(device: SimulatorDevice) async throws
	func setLocation(device: SimulatorDevice, _ command: SimulatorLocationCommand) async throws
	/// Starts recording the screen to `path` (a file or a folder; Simulator.app's folder when
	/// `nil`) and returns the file it is going to.
	func startRecording(device: SimulatorDevice, path: String?) async throws -> URL
	/// Stops the recording of `udid` — with none given, the only recording running, else the
	/// repository's device's.
	func stopRecording(udid: String?) async throws -> SimulatorRecording
	func setUISettings(device: SimulatorDevice, _ settings: SimulatorUISettings) async throws
	func setStatusBar(device: SimulatorDevice, _ command: SimulatorStatusBarCommand) async throws
	/// Erases the device, shutting it down first and booting it again after when it was booted;
	/// returns whether it was booted again.
	func erase(device: SimulatorDevice) async throws -> Bool
	func launchApp(device: SimulatorDevice, _ request: SimulatorAppLaunchRequest) async throws -> SimulatorAppLaunch
	/// Terminates the app and returns the file its output was being captured to, if it was.
	func terminateApp(device: SimulatorDevice, bundleId: String) async throws -> URL?
	func openURL(device: SimulatorDevice, _ url: String) async throws
	func setPermissions(device: SimulatorDevice, _ change: SimulatorPermissionChange) async throws
	func sendPush(device: SimulatorDevice, _ notification: SimulatorPushNotification) async throws
}

/// A tool call touched a device: the pane should show it, beside the terminal the call came from.
public struct SimulatorActivity: Equatable, Sendable {
	/// The terminal session whose Claude made the call.
	public let terminalSessionId: UUID
	public let deviceId: String
}

/// The terminal a call comes from, known by the token its shell was started with.
struct SimulatorMCPCaller: Equatable, Sendable {
	let sessionId: UUID
	let repositoryPath: String
}

/// The MCP endpoint: JSON-RPC over HTTP POST ("Streamable HTTP" without the optional SSE stream —
/// every response is a single JSON body, which the spec allows).
///
/// Serves both eras of the protocol: the versions that open with an `initialize` handshake (here),
/// and those whose requests each stand alone (`SimulatorMCPHandler+Modern`).
struct SimulatorMCPHandler: Sendable {
	static let path = "/mcp"
	static let serverName = "bridge-commander-simulator"
	/// The versions with a handshake, newest first. An `initialize` asking for one of these gets it
	/// back; anything else gets the first.
	static let legacyProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
	/// The header the registration fills from `BC_TERMINAL_SESSION_ID`: the terminal's token.
	static let sessionHeader = "x-bridge-commander-session"
	static let serverInfo: JSONValue = ["name": .string(serverName), "title": "Bridge Commander Simulator", "version": "1.0"]
	static let capabilities: JSONValue = ["tools": ["listChanged": false]]

	/// The terminal a token was given to, `nil` for one the app did not hand out.
	let caller: @Sendable (_ token: String) -> SimulatorMCPCaller?
	/// The actions for a call from a terminal, whose default device is its repository's.
	let actions: @Sendable (_ caller: SimulatorMCPCaller) -> any SimulatorToolActions
	let onActivity: @Sendable (SimulatorActivity) -> Void

	func response(to request: HTTPRequest) async -> HTTPResponse {
		let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
		guard path == Self.path else {
			return .text(404, "Not found")
		}
		guard let caller = request.header(Self.sessionHeader).flatMap(caller) else {
			return Self.unknownCaller
		}
		guard request.method == "POST" else {
			// No server-initiated stream (GET) and no session to end (DELETE).
			return HTTPResponse(status: 405, headers: [("Allow", "POST")])
		}

		guard let message = try? JSONDecoder().decode(JSONValue.self, from: request.body), case .object = message else {
			return .json(Self.encode(Self.error(id: .null, code: -32700, message: "Parse error")), status: 400)
		}
		// A notification (no id) — `notifications/initialized`, a cancellation — needs no answer.
		guard let id = message["id"], id != .null else {
			return HTTPResponse(status: 202)
		}

		let method = message["method"]?.stringValue ?? ""
		let params = message["params"]
		if Self.isModern(method: method, params: params, request: request) {
			return await modernResponse(method: method, params: params, id: id, request: request, caller: caller)
		}
		let reply = await handle(method: method, params: params, id: id, caller: caller)
		return .json(Self.encode(reply))
	}

	/// The answer to a request without a terminal's token. A 400, because Claude Code (2.1.358) takes
	/// a 401 or a 403 for a server to sign in to: it lists it as needing authentication, or tries to
	/// register with it. This way it says the server failed, and carries on without it.
	private static let unknownCaller = HTTPResponse.json(
		encode(error(id: .null, code: -32000, message: "Only terminals inside Bridge Commander can use this server")),
		status: 400
	)

	private func handle(method: String, params: JSONValue?, id: JSONValue, caller: SimulatorMCPCaller) async -> JSONValue {
		switch method {
		case "initialize":
			let requested = params?["protocolVersion"]?.stringValue
			let version = requested.flatMap { Self.legacyProtocolVersions.contains($0) ? $0 : nil }
				?? Self.legacyProtocolVersions[0]
			return Self.result(id: id, [
				"protocolVersion": .string(version),
				"capabilities": Self.capabilities,
				"serverInfo": Self.serverInfo,
				"instructions": .string(Self.instructions),
			])
		case "ping":
			return Self.result(id: id, [:])
		case "tools/list":
			return Self.result(id: id, ["tools": .array(SimulatorMCPTools.definitions)])
		case "tools/call":
			return await Self.result(id: id, callTool(params: params, caller: caller))
		default:
			return Self.error(id: id, code: -32601, message: "Method not found: \(method)")
		}
	}

	func callTool(params: JSONValue?, caller: SimulatorMCPCaller) async -> JSONValue {
		let name = params?["name"]?.stringValue ?? ""
		let arguments = params?["arguments"] ?? [:]
		return await SimulatorMCPTools.call(name: name, arguments: arguments, actions: actions(caller)) { deviceId in
			onActivity(SimulatorActivity(terminalSessionId: caller.sessionId, deviceId: deviceId))
		}
	}

	static let instructions = """
	Drives the iOS Simulator shown in Bridge Commander, beside the terminal you run in. Build and \
	install with xcodebuild and `xcrun simctl install` as usual; use these tools to look at the \
	running app and interact with it. Launch it with launch_app rather than `simctl launch`: it \
	captures the app's print/NSLog output and os_log messages to a file you can tail or grep. \
	Coordinates are in points with the origin at the top \
	left — the same size as the screenshot image, and as displayed when rotate has turned the \
	interface to landscape. describe_ui lists the screen's elements with \
	their frames: prefer it for finding what to tap, and screenshots for how things look. To act \
	on an element describe_ui lists, press_element, set_value, set_slider and scroll_to_element \
	find it by identifier, label or value, with no coordinates; wait_for_element waits for one to \
	appear (or go) while a screen loads. gesture does common scrolls and edge swipes with no \
	coordinates; swipe with hold_ms drags and drops. batch runs several steps in one call — prefer \
	it for a flow whose steps do not depend on looking at the screen in between. The actions (tap, \
	swipe, gesture, pinch, two_finger_drag, type_text, press_key, press_button and the element \
	tools) return once \
	the screen has stopped changing, up to 3 s, and say whether it settled, did not change or is \
	still changing — so look at the result right away instead of waiting or taking extra \
	screenshots to catch up. Only when it is still changing (loading, a long animation) may a \
	later look differ. When the app crashes or vanishes, list_crashes and crash_report give the \
	crash's reason and backtrace. set_location and simulate_memory_warning exercise location and \
	low-memory handling; set_permission grants or revokes an app's permissions so its prompts do \
	not have to be tapped through, and send_push delivers a test push notification. start_recording and stop_recording capture a video of the screen, to \
	show a flow or a bug to the user. set_fold opens, half-opens and closes an iPhone Duo. \
	set_appearance switches dark mode and the text size, set_status_bar gives screenshots a clean \
	status bar, open_url tests deep links, and erase_device resets a simulator to new.
	"""

	static func result(id: JSONValue, _ result: JSONValue) -> JSONValue {
		["jsonrpc": "2.0", "id": id, "result": result]
	}

	static func error(id: JSONValue, code: Int, message: String, data: JSONValue? = nil) -> JSONValue {
		var error: [String: JSONValue] = ["code": .number(Double(code)), "message": .string(message)]
		error["data"] = data
		return ["jsonrpc": "2.0", "id": id, "error": .object(error)]
	}

	static func encode(_ value: JSONValue) -> Data {
		(try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
	}
}
