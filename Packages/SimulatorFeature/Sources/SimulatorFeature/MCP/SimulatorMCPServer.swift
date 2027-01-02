import CoreGraphics
import Foundation
import Network
import os

/// The local MCP server Claude Code connects to: HTTP on loopback, at
/// `http://127.0.0.1:<port>/mcp`.
///
/// HTTP rather than a stdio helper because the tools have to act on this process's state — the
/// pane on screen, the device selected in it — and an HTTP server is the one MCP transport an app
/// can host itself. Each terminal pane is started with `BC_SIMULATOR_MCP_URL` and
/// `BC_TERMINAL_SESSION_ID`, which the Claude Code registration expands into the server URL and a
/// header, so a call is known to come from a particular tab (`ClaudeCodeRegistration`).
///
/// Loopback keeps other computers out, not other programs on this Mac, and the tools act as the
/// user. So what a pane gets in `BC_TERMINAL_SESSION_ID` is a random token, and a request without
/// one is refused.
public final class SimulatorMCPServer: @unchecked Sendable {
	public static let shared = SimulatorMCPServer()

	/// Release and debug builds run side by side, so each has its own port.
	static let releasePort: UInt16 = 47615
	static let debugPort: UInt16 = 47616

	static var preferredPort: UInt16 {
		Bundle.main.bundleIdentifier?.hasSuffix(".debug") == true ? debugPort : releasePort
	}

	public static let urlEnvironmentVariable = "BC_SIMULATOR_MCP_URL"
	/// Holds the pane's token, not its session's id. The name is part of the registration users
	/// already have in their Claude Code configuration, so it stays.
	public static let sessionEnvironmentVariable = "BC_TERMINAL_SESSION_ID"
	/// Where nothing can listen, so connecting fails at once. Not a port of the app's: while the app
	/// is not using it, another user's program could.
	static let unavailableURL = "http://127.0.0.1:0\(SimulatorMCPHandler.path)"
	/// How long a new pane waits for the server to be listening. Binding takes milliseconds.
	private static let startTimeout = DispatchTimeInterval.seconds(2)

	private struct State {
		/// Set by the one caller of `startIfNeeded` that starts the server, under the lock, before
		/// the listener exists: `listener` is only stored once `start` has made it, so it cannot
		/// tell a concurrent caller that one is on its way.
		var isStarted = false
		var listener: NWListener?
		/// The port the server is listening on; `nil` while it is not.
		var port: UInt16?
		/// Whether the first start has come to an end, listening or not.
		var hasSettled = false
		/// Whether a pane has waited for that in vain; no other waits again.
		var hasTimedOut = false
		var subscribers: [UUID: AsyncStream<SimulatorActivity>.Continuation] = [:]
		/// The terminal each token was given to, from `terminalEnvironment`. Kept in memory only, so
		/// a token ends with the app, and dropped when the listener fails: the panes that have them go
		/// on calling its port, which another program can then take. A closed tab's stays: it is a few
		/// bytes, and what still runs from the tab was started by the user all the same.
		var callers: [String: SimulatorMCPCaller] = [:]
	}

	private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())
	private let queue = DispatchQueue(label: "com.bridgecommander.simulator.mcp", qos: .userInitiated)
	private let logger = Logger(subsystem: "com.bridgecommander", category: "SimulatorMCP")
	private let preferredPort: UInt16
	/// Left once the first start has settled (`State.hasSettled`).
	private let settling = DispatchGroup()

	init(preferredPort: UInt16 = SimulatorMCPServer.preferredPort) {
		self.preferredPort = preferredPort
		settling.enter()
	}

	deinit {
		let (listener, hasSettled) = state.withLock { ($0.listener, $0.hasSettled) }
		listener?.cancel()
		// Dispatch traps on a group released while entered.
		if !hasSettled {
			settling.leave()
		}
	}

	/// The variables a terminal pane is started with, `NAME=value`: where the server listens and a
	/// token of the pane's own. Every shell, restored tabs' included, is started through here.
	///
	/// Waits for the server to be listening, which only the first pane after launch can notice.
	/// Until then the preferred port may be someone else's, and a pane told that address would send
	/// its token there.
	public func terminalEnvironment(sessionId: UUID, repositoryPath: String) -> [String] {
		startIfNeeded()
		if !state.withLock({ $0.hasTimedOut }), settling.wait(timeout: .now() + Self.startTimeout) == .timedOut {
			state.withLock { $0.hasTimedOut = true }
		}
		return environment(for: SimulatorMCPCaller(sessionId: sessionId, repositoryPath: repositoryPath))
	}

	/// The variables for `caller`'s shell as things stand: without a token, and with an address
	/// nothing answers at, while the server is not listening.
	func environment(for caller: SimulatorMCPCaller) -> [String] {
		let token = Self.makeToken()
		// One step, so that a listener failing in between does not leave the token behind.
		let port = state.withLock { state in
			if state.port != nil {
				state.callers[token] = caller
			}
			return state.port
		}
		guard let port else {
			logger.error("Simulator MCP server is not listening; a terminal starts without it")
			return ["\(Self.urlEnvironmentVariable)=\(Self.unavailableURL)"]
		}
		return [
			"\(Self.urlEnvironmentVariable)=http://127.0.0.1:\(port)\(SimulatorMCPHandler.path)",
			"\(Self.sessionEnvironmentVariable)=\(token)",
		]
	}

	/// 256 random bits, in hexadecimal. The system generator is a cryptographic one.
	static func makeToken() -> String {
		var generator = SystemRandomNumberGenerator()
		return (0..<4)
			.map { _ in
				let digits = String(generator.next(), radix: 16)
				return String(repeating: "0", count: 16 - digits.count) + digits
			}
			.joined()
	}

	/// Calls that touched a device, for the pane to come up showing it.
	public func activity() -> AsyncStream<SimulatorActivity> {
		startIfNeeded()
		let (stream, continuation) = AsyncStream<SimulatorActivity>.makeStream(bufferingPolicy: .bufferingNewest(8))
		let id = UUID()
		state.withLock { $0.subscribers[id] = continuation }
		continuation.onTermination = { [weak self] _ in
			self?.state.withLock { $0.subscribers[id] = nil }
		}
		return stream
	}

	public func startIfNeeded() {
		let needsStart = state.withLock { state in
			guard !state.isStarted else {
				return false
			}
			// Claimed before the listener exists so concurrent callers start only one.
			state.isStarted = true
			return true
		}
		if needsStart {
			start(port: preferredPort)
		}
	}

	/// Notes where the server listens now, `nil` for nowhere, and lets waiting panes go on.
	private func settle(port: UInt16?) {
		let isFirst = state.withLock { state in
			state.port = port
			defer { state.hasSettled = true }
			return !state.hasSettled
		}
		if isFirst {
			settling.leave()
		}
	}

	private func start(port: UInt16) {
		do {
			let parameters = NWParameters.tcp
			parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
			parameters.allowLocalEndpointReuse = true
			let listener = try NWListener(using: parameters)
			listener.newConnectionHandler = { [weak self] connection in
				self?.accept(connection)
			}
			listener.stateUpdateHandler = { [weak self, weak listener] newState in
				guard let self, let listener else {
					return
				}
				switch newState {
				case .ready:
					let bound = listener.port?.rawValue ?? port
					self.settle(port: bound)
					self.logger.info("Simulator MCP server listening on 127.0.0.1:\(bound)")
				case let .failed(error):
					listener.cancel()
					self.logger.error("Simulator MCP listener on \(port) failed: \(error.localizedDescription)")
					// The preferred port is taken (another copy of the app, say): any free port
					// still serves the panes, which are told the actual URL.
					self.state.withLock { state in
						state.port = nil
						state.callers = [:]
					}
					if port != 0 {
						self.start(port: 0)
					}
					else {
						self.settle(port: nil)
					}
				case let .waiting(error):
					self.logger.error("Simulator MCP listener on \(port) is waiting: \(error.localizedDescription)")
				default:
					break
				}
			}
			state.withLock { $0.listener = listener }
			listener.start(queue: queue)
		}
		catch {
			logger.error("Simulator MCP listener could not be created: \(error.localizedDescription)")
			if port != 0 {
				start(port: 0)
			}
			else {
				settle(port: nil)
			}
		}
	}

	private func publish(_ activity: SimulatorActivity) {
		for continuation in state.withLock({ Array($0.subscribers.values) }) {
			continuation.yield(activity)
		}
	}

	// MARK: - Connections

	private func accept(_ connection: NWConnection) {
		let handler = SimulatorMCPHandler(
			caller: { [weak self] token in
				self?.state.withLock { $0.callers[token] }
			},
			actions: { caller in
				LiveSimulatorToolActions(repositoryPath: caller.repositoryPath)
			},
			onActivity: { [weak self] activity in
				self?.publish(activity)
			}
		)
		let session = HTTPConnectionSession(connection: connection, handler: handler, port: { [weak self] in
			self?.state.withLock { $0.port } ?? 0
		})
		session.start(queue: queue)
	}
}

/// One client connection: answers requests one after another (HTTP/1.1 keep-alive). What arrives
/// while one is being answered waits in the buffer.
private final class HTTPConnectionSession: @unchecked Sendable {
	private let connection: NWConnection
	private let handler: SimulatorMCPHandler
	private let port: @Sendable () -> UInt16

	// Touched on the connection's queue only.
	private var buffer = Data()
	private var isReceiving = false
	private var isResponding = false
	/// The request being answered, when the client going away cancels it.
	private var cancellableWork: Task<Void, Never>?

	init(connection: NWConnection, handler: SimulatorMCPHandler, port: @escaping @Sendable () -> UInt16) {
		self.connection = connection
		self.handler = handler
		self.port = port
	}

	func start(queue: DispatchQueue) {
		connection.stateUpdateHandler = { [connection] state in
			if case .failed = state {
				connection.cancel()
			}
		}
		connection.start(queue: queue)
		receive()
	}

	private func receive() {
		// The receive that watched over a request may still be waiting when it has been answered.
		guard !isReceiving else {
			return
		}
		isReceiving = true
		connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
			isReceiving = false
			if let data {
				buffer.append(data)
			}
			let isClosed = isComplete || error != nil
			if isResponding {
				watch(isClosed: isClosed)
				return
			}
			switch HTTPParser.parse(buffer) {
			case .incomplete:
				if isClosed {
					connection.cancel()
				}
				else {
					receive()
				}
			case let .invalid(response):
				send(response, keepAlive: false)
			case let .request(request, consumed):
				buffer.removeFirst(consumed)
				respond(to: request)
			}
		}
	}

	/// Something arrived while a request is being answered: the client's next request, which waits
	/// in the buffer, or the client going away.
	private func watch(isClosed: Bool) {
		if !isClosed {
			// A client that keeps sending is read again once it has its answer.
			if buffer.count < HTTPParser.maximumHeaderLength + HTTPParser.maximumBodyLength {
				receive()
			}
		}
		else if let cancellableWork {
			cancellableWork.cancel()
			connection.cancel()
		}
	}

	private func respond(to request: HTTPRequest) {
		isResponding = true
		if let rejection = HTTPParser.rejection(for: request, port: port()) {
			send(rejection, keepAlive: false)
			return
		}
		let keepAlive = request.header("connection")?.lowercased() != "close"
		let work = Task { [self] in
			let response = await handler.response(to: request)
			if !Task.isCancelled {
				send(response, keepAlive: keepAlive)
			}
		}
		// Only a pending receive notices the client closing the connection.
		if SimulatorMCPHandler.isCancelledByDisconnect(request) {
			cancellableWork = work
			receive()
		}
	}

	private func send(_ response: HTTPResponse, keepAlive: Bool) {
		connection.send(content: response.serialized(keepAlive: keepAlive), completion: .contentProcessed { [self] error in
			isResponding = false
			cancellableWork = nil
			if keepAlive, error == nil {
				// A request already buffered behind this one is answered before reading more.
				if case .request = HTTPParser.parse(buffer) {
					receiveBuffered()
				}
				else {
					receive()
				}
			}
			else {
				connection.cancel()
			}
		})
	}

	private func receiveBuffered() {
		guard case let .request(request, consumed) = HTTPParser.parse(buffer) else {
			receive()
			return
		}
		buffer.removeFirst(consumed)
		respond(to: request)
	}
}

/// The tool actions against the real simulators, for a call from `repositoryPath`'s terminal: the
/// device it uses by default is that repository's.
///
/// A call can be cancelled (`SimulatorMCPHandler.isCancelledByDisconnect`). Reading and waiting stop
/// there and then, but whatever changes the device goes through `uninterrupted`, except typing, which
/// `SimulatorHost.inTypingOrder` keeps whole.
private struct LiveSimulatorToolActions: SimulatorToolActions {
	let repositoryPath: String

	private var host: SimulatorHost {
		.shared
	}

	func devices() async throws -> [SimulatorDevice] {
		try await host.devicesWithFolds()
	}

	var selectedDeviceId: String? {
		host.selectedDeviceId(repositoryPath: repositoryPath)
	}

	func resolveDevice(udid: String?) async throws -> SimulatorDevice {
		let device = try host.resolveDevice(udid: udid, repositoryPath: repositoryPath)
		guard device.fold != nil else {
			return device
		}
		// The panel shown decides the coordinates, so a device that folds is read once it has said.
		return try await host.devicesWithFolds().first { $0.id == device.id } ?? device
	}

	var crashReports: any SimulatorCrashReportSource {
		DiagnosticReportsDirectory()
	}

	func select(_ device: SimulatorDevice) async {
		host.select(deviceId: device.id, repositoryPath: repositoryPath)
	}

	func screenshotJPEG(device: SimulatorDevice) async throws -> Data {
		try host.screenshotJPEG(device: device)
	}

	func tap(device: SimulatorDevice, x: Double, y: Double, holdFor: Duration) async throws {
		try await uninterrupted {
			try await host.tap(device: device, x: x, y: y, holdFor: holdFor)
		}
	}

	func swipe(device: SimulatorDevice, from: CGPoint, to: CGPoint, duration: Duration, holdFor: Duration) async throws {
		try await uninterrupted {
			try await host.swipe(device: device, from: from, to: to, duration: duration, holdFor: holdFor)
		}
	}

	// Typing sees to being uninterrupted itself (`SimulatorHost.inTypingOrder`), so that a call
	// cancelled while it waits for another's typing does not type after all.
	func type(device: SimulatorDevice, text: String) async throws -> SimulatorTypingOutcome {
		try await host.type(device: device, text: text)
	}

	func press(device: SimulatorDevice, keys: [SimulatorKeyStroke]) async throws {
		try await host.press(device: device, keys: keys)
	}

	func press(device: SimulatorDevice, button: SimulatorHardwareButton, holdFor duration: Duration) async throws {
		try await uninterrupted {
			try await host.press(device: device, button: button, holdFor: duration)
		}
	}

	func accessibilityTree(device: SimulatorDevice) async throws -> SimulatorAccessibilityNode {
		try await host.accessibilityTree(device: device)
	}

	func accessibilityElement(device: SimulatorDevice, at point: CGPoint) async throws -> SimulatorAccessibilityNode? {
		try await host.accessibilityElement(device: device, at: point)
	}

	func twoFingerGesture(device: SimulatorDevice, from: FingerPair, to: FingerPair, duration: Duration) async throws {
		try await uninterrupted {
			try await host.twoFingerGesture(device: device, from: from, to: to, duration: duration)
		}
	}

	func screenFingerprint(device: SimulatorDevice) async -> ScreenFingerprint? {
		host.screenFingerprint(device: device)
	}

	func waitForScreenToSettle(device: SimulatorDevice, baseline: ScreenFingerprint?) async -> ScreenSettleResult {
		await host.waitForScreenToSettle(device: device, baseline: baseline)
	}

	func elementAction(_ action: SimulatorElementAction, on query: SimulatorElementQuery, device: SimulatorDevice) async throws -> SimulatorElementOutcome {
		try await uninterrupted {
			try await host.performElementAction(action, on: query, device: device)
		}
	}

	func rotate(device: SimulatorDevice, to orientation: SimulatorDeviceOrientation) async throws -> SimulatorDevice {
		try await uninterrupted {
			try await host.rotate(device: device, to: orientation)
		}
	}

	func setFold(device: SimulatorDevice, to fold: SimulatorFold) async throws -> SimulatorDevice {
		try await uninterrupted {
			try await host.setFold(device: device, to: fold)
		}
	}

	func simulateMemoryWarning(device: SimulatorDevice) async throws {
		try host.simulateMemoryWarning(udid: device.id)
	}

	func setLocation(device: SimulatorDevice, _ command: SimulatorLocationCommand) async throws {
		try await uninterrupted {
			try await host.setLocation(udid: device.id, command)
		}
	}

	func setUISettings(device: SimulatorDevice, _ settings: SimulatorUISettings) async throws {
		try await uninterrupted {
			try await host.setUISettings(udid: device.id, settings)
		}
	}

	func setStatusBar(device: SimulatorDevice, _ command: SimulatorStatusBarCommand) async throws {
		try await uninterrupted {
			try await host.setStatusBar(udid: device.id, command)
		}
	}

	func erase(device: SimulatorDevice) async throws -> Bool {
		try await uninterrupted {
			try await host.erase(udid: device.id)
		}
	}

	func launchApp(device: SimulatorDevice, _ request: SimulatorAppLaunchRequest) async throws -> SimulatorAppLaunch {
		try await uninterrupted {
			try await SimulatorAppLauncher.shared.launch(udid: device.id, deviceName: device.name, request)
		}
	}

	func terminateApp(device: SimulatorDevice, bundleId: String) async throws -> URL? {
		try await uninterrupted {
			try await SimulatorAppLauncher.shared.terminate(udid: device.id, bundleId: bundleId)
		}
	}

	func openURL(device: SimulatorDevice, _ url: String) async throws {
		try await uninterrupted {
			try await host.openURL(udid: device.id, url)
		}
	}

	func setPermissions(device: SimulatorDevice, _ change: SimulatorPermissionChange) async throws {
		try await uninterrupted {
			try await host.setPermissions(device: device, change)
		}
	}

	func sendPush(device: SimulatorDevice, _ notification: SimulatorPushNotification) async throws {
		try await uninterrupted {
			try await host.sendPush(device: device, notification)
		}
	}

	func startRecording(device: SimulatorDevice, path: String?) async throws -> URL {
		let url = try SimulatorScreenRecorder.destination(
			requested: path,
			deviceName: device.name,
			date: .now,
			defaultFolder: SimulatorScreenshotFile.defaultFolder(),
			isDirectory: SimulatorScreenshotFile.isDirectory,
			exists: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
		)
		return try await uninterrupted {
			try await SimulatorScreenRecorder.shared.start(udid: device.id, deviceName: device.name, screenID: device.screenID, to: url)
		}
	}

	func stopRecording(udid: String?) async throws -> SimulatorRecording {
		let recorder = SimulatorScreenRecorder.shared
		let recording = recorder.recordingDeviceIds
		// The recorder keys by `uuidString`, which is upper case; a model may pass it lower case.
		let given = udid.map { udid in recording.first { $0.caseInsensitiveCompare(udid) == .orderedSame } ?? udid.uppercased() }
		guard let target = given ?? (recording.count == 1 ? recording.first : nil) ?? selectedDeviceId else {
			throw SimulatorError.notRecording("No simulator")
		}
		let name = (try? host.devices().first { $0.id.caseInsensitiveCompare(target) == .orderedSame })?.name ?? target
		return try await uninterrupted {
			try await recorder.stop(udid: target, deviceName: name)
		}
	}
}
