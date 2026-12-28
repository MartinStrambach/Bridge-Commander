import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import IOSurface
import os
import UniformTypeIdentifiers

/// The app's one connection to CoreSimulator: the device list, each device's screen, and input.
///
/// CoreSimulator is loaded into this process — the way Simulator.app uses it — rather than into a
/// helper, so the pane can hand the simulator's own framebuffer `IOSurface` to a layer with no
/// copy or encode. Its objects are XPC proxies that are safe to message from any thread; the
/// little mutable state here sits behind a lock.
public final class SimulatorHost: @unchecked Sendable {
	public static let shared = SimulatorHost()

	/// The device chosen last, anywhere: what a repository with no choice of its own starts on,
	/// and what a `claude` outside the app acts on when not told otherwise.
	private static let selectedDeviceKey = "simulatorSelectedDeviceUDID"
	/// Each repository's (worktree's) own device, so one terminal can work on an iPhone while
	/// another works on an iPad.
	private static let repositorySelectionsKey = "simulatorSelectedDeviceUDIDByRepository"

	private struct State {
		var deviceSet: ObjectBox?
		var hidConnections: [String: SimulatorHIDConnection] = [:]
		var pendingConnections: [String: Task<SimulatorHIDConnection, Error>] = [:]
		/// Each device's vendor-defined connection, kept for its reports (`sendDeviceState`).
		var vendorDefinedConnections: [String: SimulatorHIDConnection] = [:]
		/// The last report sent to each device, which the next one waits for.
		var deviceStateSends: [String: Task<Void, Error>] = [:]
		/// The last typing on each device, which the next waits for (`inTypingOrder`).
		var typing: [String: Task<Void, Never>] = [:]
		/// The app last typed into on each device, and the layout it reads keys with.
		var appKeyboards: [String: (app: FrontmostApp, layout: SimulatorHardwareLayout)] = [:]
		/// The keyboard layouts of each runtime typed on, by its root folder.
		var layoutTables: [String: SimulatorLayoutTable] = [:]
	}

	private let state = OSAllocatedUnfairLock<State>(uncheckedState: State())

	func layoutTable(runtimeRoot: String) -> SimulatorLayoutTable {
		state.withLock { state in
			if let known = state.layoutTables[runtimeRoot] {
				return known
			}
			let table = SimulatorLayoutTable(runtimeRoot: URL(filePath: runtimeRoot, directoryHint: .isDirectory))
			state.layoutTables[runtimeRoot] = table
			return table
		}
	}

	/// The layout `app` was found to read keys with, if it was certain.
	func keyboard(ofApp app: FrontmostApp, udid: String) -> SimulatorHardwareLayout? {
		state.withLock { $0.appKeyboards[udid].flatMap { $0.app == app ? $0.layout : nil } }
	}

	func remember(keyboard layout: SimulatorHardwareLayout, ofApp app: FrontmostApp, udid: String) {
		state.withLock { $0.appKeyboards[udid] = (app, layout) }
	}

	/// Runs `work` once the typing begun before it on the device is done. Two at a time would mix
	/// their keys, and with the pasteboard paste each other's text.
	///
	/// A caller cancelled while it waits its turn types nothing. Once `work` has begun it runs to
	/// its end, as with `uninterrupted`.
	func inTypingOrder<T: Sendable>(udid: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
		let isCancelled = OSAllocatedUnfairLock(initialState: Task.isCancelled)
		let task: Task<T, Error> = state.withLock { state in
			let previous = state.typing[udid]
			let task = Task {
				await previous?.value
				if isCancelled.withLock(\.self) {
					throw CancellationError()
				}
				return try await work()
			}
			state.typing[udid] = Task { _ = await task.result }
			return task
		}
		return try await withTaskCancellationHandler {
			try await task.value
		} onCancel: {
			isCancelled.withLock { $0 = true }
		}
	}

	private static let diskQueue = DispatchQueue(label: "com.bridgecommander.simulator.disk", qos: .userInitiated)

	/// Runs `work`, which reads or writes files, off the cooperative pool.
	static func onDisk<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
		try await withCheckedThrowingContinuation { continuation in
			diskQueue.async {
				continuation.resume(with: Result { try work() })
			}
		}
	}

	private let ciContext = CIContext(options: [.cacheIntermediates: false])

	private init() {}

	// MARK: - Loading

	/// The selected Xcode's developer directory, the one `xcrun` would use.
	private static let developerDirectory: String = {
		if let configured = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !configured.isEmpty {
			return configured
		}
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
		process.arguments = ["-p"]
		let pipe = Pipe()
		process.standardOutput = pipe
		process.standardError = FileHandle.nullDevice
		do {
			try process.run()
			let data = pipe.fileHandleForReading.readDataToEndOfFile()
			process.waitUntilExit()
			let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
			if process.terminationStatus == 0, !path.isEmpty {
				return path
			}
		}
		catch {}
		return "/Applications/Xcode.app/Contents/Developer"
	}()

	private static let frameworkDirectory = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework"

	/// The result is the loaded version, which gates the input transport: it changed in 1155.4
	/// (see `SimulatorHIDConnection`).
	private static let frameworkLoad: Result<String?, SimulatorError> = {
		let path = "\(frameworkDirectory)/CoreSimulator"
		guard dlopen(path, RTLD_NOW | RTLD_GLOBAL) != nil else {
			let detail = dlerror().map { String(cString: $0) } ?? path
			return .failure(.frameworkUnavailable(detail))
		}
		return .success(installedCoreSimulatorVersion())
	}()

	/// The version of the CoreSimulator on disk now, read afresh (`Bundle` would cache it).
	private static func installedCoreSimulatorVersion() -> String? {
		let plist = NSDictionary(contentsOfFile: "\(frameworkDirectory)/Resources/Info.plist")
		return plist?["CFBundleVersion"] as? String
	}

	/// Loads CoreSimulator and returns its version, e.g. "1171.7" — or fails if the one loaded has
	/// since been replaced on disk.
	///
	/// Every Xcode shares the one CoreSimulator.framework in `/Library/Developer`, and selecting or
	/// updating Xcode can install another version over it. The copy loaded here can then no longer
	/// reach CoreSimulatorService ("CoreSimulator.framework was changed while the process was
	/// running"), and some of its calls raise instead of failing — `-[SimDeviceIOClient ioPorts]`
	/// asserts — so nothing more is sent to it. A loaded framework cannot be unloaded: only a
	/// restart of the app recovers.
	private static func loadedFramework() throws -> String? {
		let loaded = try frameworkLoad.get()
		if let loaded, let installed = installedCoreSimulatorVersion(), installed != loaded {
			throw SimulatorError.coreSimulatorChanged(loaded: loaded, installed: installed)
		}
		return loaded
	}

	private func deviceSet() throws -> AnyObject {
		_ = try Self.loadedFramework()
		if let existing = state.withLock({ $0.deviceSet }) {
			return existing.object
		}

		guard let contextClass = NSClassFromString("SimServiceContext") else {
			throw SimulatorError.frameworkUnavailable("SimServiceContext is missing")
		}
		var error: NSError?
		guard
			let context = ObjCRuntime.object(
				contextClass,
				"sharedServiceContextForDeveloperDir:error:",
				Self.developerDirectory as NSString,
				error: &error
			)
		else {
			throw SimulatorError.frameworkUnavailable(error?.localizedDescription ?? "no service context")
		}
		guard let set = ObjCRuntime.object(context, "defaultDeviceSetWithError:", error: &error) else {
			throw SimulatorError.frameworkUnavailable(error?.localizedDescription ?? "no device set")
		}
		let box = ObjectBox(object: set)
		state.withLock { $0.deviceSet = box }
		return set
	}

	// MARK: - Devices

	/// The iOS and iPadOS simulators whose runtime is installed, booted ones first.
	public func devices() throws -> [SimulatorDevice] {
		let set = try deviceSet()
		let simDevices = ObjCRuntime.object(set, "devices") as? [AnyObject] ?? []
		return simDevices
			.compactMap(Self.describe)
			.sorted { lhs, rhs in
				if lhs.isBooted != rhs.isBooted {
					return lhs.isBooted
				}
				if lhs.runtimeName != rhs.runtimeName {
					return lhs.runtimeName.compare(rhs.runtimeName, options: .numeric) == .orderedDescending
				}
				return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
			}
	}

	private static func describe(_ device: AnyObject) -> SimulatorDevice? {
		guard
			let udid = ObjCRuntime.object(device, "UDID") as? NSUUID,
			let name = ObjCRuntime.object(device, "name") as? String,
			let runtime = ObjCRuntime.object(device, "runtime"),
			let runtimeName = ObjCRuntime.object(runtime, "name") as? String,
			runtimeName.hasPrefix("iOS"),
			let deviceType = ObjCRuntime.object(device, "deviceType")
		else {
			return nil
		}

		let state = SimulatorDevice.State(rawValue: ObjCRuntime.unsignedInteger(device, "state"))
		var fold: SimulatorFold?
		var hingeAngle: Double?
		var panel: SimulatorFoldDisplays.Panel?
		if let displays = foldDisplays(of: device) {
			let current = Self.fold(of: device, udid: udid.uuidString, displays: displays, isBooted: state == .booted)
			fold = current.fold
			hingeAngle = current.hingeAngle?.rounded()
			panel = current.fold.showsInnerPanel ? displays.inner : nil
		}
		return SimulatorDevice(
			id: udid.uuidString,
			name: name,
			runtimeName: runtimeName,
			state: state,
			screenPixelSize: panel?.pixelSize ?? ObjCRuntime.size(deviceType, "mainScreenSize"),
			screenScale: panel?.scale ?? CGFloat(ObjCRuntime.float(deviceType, "mainScreenScale")),
			rotation: state == .booted
				? (try? screen(of: device, pixelSize: panel?.pixelSize)).map(screenRotation(of:)) ?? .upright
				: .upright,
			fold: fold,
			hingeAngle: hingeAngle,
			screenID: panel?.screenID,
			portraitRotation: panel?.portraitRotation ?? .upright
		)
	}

	func simDevice(udid: String) throws -> AnyObject {
		let set = try deviceSet()
		let simDevices = ObjCRuntime.object(set, "devices") as? [AnyObject] ?? []
		guard
			let device = simDevices.first(where: {
				(ObjCRuntime.object($0, "UDID") as? NSUUID)?.uuidString.caseInsensitiveCompare(udid) == .orderedSame
			})
		else {
			throw SimulatorError.deviceNotFound(udid)
		}
		return device
	}

	private var lastSelectedDeviceId: String? {
		UserDefaults.standard.string(forKey: Self.selectedDeviceKey)
	}

	private var repositorySelections: [String: String] {
		UserDefaults.standard.dictionary(forKey: Self.repositorySelectionsKey) as? [String: String] ?? [:]
	}

	/// The device `repositoryPath`'s pane shows and its terminal's tools act on: its own choice,
	/// else the last one made anywhere. `nil` (a `claude` outside the app) gets the last one.
	public func selectedDeviceId(repositoryPath: String?) -> String? {
		state.withLock { _ in
			repositoryPath.flatMap { repositorySelections[$0] } ?? lastSelectedDeviceId
		}
	}

	/// Makes `deviceId` `repositoryPath`'s device, and the last one chosen.
	public func select(deviceId: String, repositoryPath: String?) {
		// Under the lock so the pane and a tool call choosing at once do not drop each other's
		// entry from the dictionary.
		state.withLock { _ in
			if let repositoryPath {
				var selections = repositorySelections
				selections[repositoryPath] = deviceId
				UserDefaults.standard.set(selections, forKey: Self.repositorySelectionsKey)
			}
			UserDefaults.standard.set(deviceId, forKey: Self.selectedDeviceKey)
		}
	}

	/// The device a command from `repositoryPath`'s terminal addresses: `udid` when given,
	/// otherwise the repository's device if it is booted, otherwise a booted one — preferably one
	/// no other repository has chosen, so a worktree whose iPad is shut down does not take over
	/// another worktree's iPhone. That one then becomes the repository's device, so the pane
	/// follows the simulator Claude booted.
	public func resolveDevice(udid: String?, repositoryPath: String?) throws -> SimulatorDevice {
		let all = try devices()
		if let udid {
			guard let device = all.first(where: { $0.id.caseInsensitiveCompare(udid) == .orderedSame }) else {
				throw SimulatorError.deviceNotFound(udid)
			}
			guard device.isBooted else {
				throw SimulatorError.deviceNotBooted(device.name)
			}
			return device
		}

		if
			let selected = selectedDeviceId(repositoryPath: repositoryPath),
			let device = all.first(where: { $0.id == selected }),
			device.isBooted
		{
			return device
		}
		let takenByOthers = Set(repositorySelections.filter { $0.key != repositoryPath }.values)
		guard
			let booted = all.first(where: { $0.isBooted && !takenByOthers.contains($0.id) })
				?? all.first(where: \.isBooted)
		else {
			throw SimulatorError.noBootedDevice
		}
		select(deviceId: booted.id, repositoryPath: repositoryPath)
		return booted
	}

	// MARK: - Screen

	/// The port descriptor of the screen the device shows: an open iPhone Duo's inner panel, else
	/// the main display.
	func displayedScreen(udid: String) throws -> AnyObject {
		try Self.screen(of: simDevice(udid: udid), pixelSize: Self.openPanel(udid: udid)?.pixelSize)
	}

	/// The port descriptor of the screen `device` showed when it was read.
	func displayedScreen(device: SimulatorDevice) throws -> AnyObject {
		try Self.screen(of: simDevice(udid: device.id), pixelSize: device.screenID == nil ? nil : device.screenPixelSize)
	}

	/// The `SimScreen` of `pixelSize`, or of the device type's main screen size when nil. A device
	/// also lists screens for external displays and CarPlay, and an iPhone Duo two panels.
	static func screen(of device: AnyObject, pixelSize: CGSize?) throws -> AnyObject {
		guard
			let deviceType = ObjCRuntime.object(device, "deviceType"),
			let io = ObjCRuntime.object(device, "io"),
			// Asserts when the IO client cannot enumerate the device's ports (CoreSimulatorService
			// unreachable) rather than returning nil.
			let ports = try ObjCRuntime.catchingException({ ObjCRuntime.object(io, "ioPorts") }) as? [AnyObject]
		else {
			throw SimulatorError.noFramebuffer
		}

		let mainSize = pixelSize ?? ObjCRuntime.size(deviceType, "mainScreenSize")
		var largest: (screen: AnyObject, area: CGFloat)?
		for port in ports {
			guard
				let descriptor = ObjCRuntime.object(port, "descriptor"),
				ObjCRuntime.responds(descriptor, to: "framebufferSurface"),
				ObjCRuntime.responds(descriptor, to: "displaySize")
			else {
				continue
			}

			let size = ObjCRuntime.size(descriptor, "displaySize")
			if size == mainSize {
				return descriptor
			}
			let area = size.width * size.height
			if area > (largest?.area ?? 0) {
				largest = (descriptor, area)
			}
		}
		guard let largest else {
			throw SimulatorError.noFramebuffer
		}
		return largest.screen
	}

	/// The screen as it is now, at its native pixel size, portrait (the framebuffer is, whatever
	/// the rotation).
	public func screenImage(udid: String) throws -> CGImage {
		try framebufferImage(screen: displayedScreen(udid: udid), orientation: .up)
	}

	private func framebufferImage(screen: AnyObject, orientation: CGImagePropertyOrientation) throws -> CGImage {
		guard let surface = ObjCRuntime.object(screen, "framebufferSurface") else {
			throw SimulatorError.noFramebuffer
		}

		let image = CIImage(ioSurface: unsafeDowncast(surface, to: IOSurfaceRef.self)).oriented(orientation)
		guard let cgImage = ciContext.createCGImage(image, from: image.extent) else {
			throw SimulatorError.noFramebuffer
		}
		return cgImage
	}

	/// A JPEG of the screen scaled to points and turned the way the interface is, so a pixel in it
	/// is a point the tools take. The rotation is read with the frame rather than taken from
	/// `device`, so the image is the right way up even if the device turned since it was read.
	public func screenshotJPEG(device: SimulatorDevice, quality: Double = 0.8) throws -> Data {
		let screen = try displayedScreen(device: device)
		let rotation = Self.screenRotation(of: screen)
		let image = try framebufferImage(screen: screen, orientation: rotation.framebufferImageOrientation)
		let target = rotation.displayedSize(native: device.nativePointSize)
		let scaled = Self.scaled(image, to: target) ?? image

		let data = NSMutableData()
		guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
			throw SimulatorError.noFramebuffer
		}
		CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
		guard CGImageDestinationFinalize(destination) else {
			throw SimulatorError.noFramebuffer
		}
		return data as Data
	}

	/// A PNG of the screen at its native pixel size, turned the way the interface is — what
	/// Simulator.app's File ▸ Save Screen saves.
	public func screenshotPNG(device: SimulatorDevice) throws -> Data {
		let screen = try displayedScreen(device: device)
		let image = try framebufferImage(screen: screen, orientation: Self.screenRotation(of: screen).framebufferImageOrientation)

		let data = NSMutableData()
		guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
			throw SimulatorError.noFramebuffer
		}
		CGImageDestinationAddImage(destination, image, nil)
		guard CGImageDestinationFinalize(destination) else {
			throw SimulatorError.noFramebuffer
		}
		return data as Data
	}

	private static func scaled(_ image: CGImage, to size: CGSize) -> CGImage? {
		let width = Int(size.width.rounded())
		let height = Int(size.height.rounded())
		guard
			width > 0,
			height > 0,
			let context = CGContext(
				data: nil,
				width: width,
				height: height,
				bitsPerComponent: 8,
				bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
				bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
			)
		else {
			return nil
		}
		context.interpolationQuality = .high
		context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
		return context.makeImage()
	}

	// MARK: - Input

	func hidConnection(udid: String) async throws -> SimulatorHIDConnection {
		guard let version = try Self.loadedFramework() else {
			throw SimulatorError.frameworkUnavailable("unknown CoreSimulator version")
		}
		guard version.compare("1155.4", options: .numeric) != .orderedAscending else {
			throw SimulatorError.unsupportedCoreSimulator(version: version)
		}

		// The usual case, on every touch event of a drag: the connection is up, so the device
		// lookup (a message to every simulator's proxy) is skipped. The version check above stays,
		// so a swapped CoreSimulator still stops everything.
		if let existing = state.withLock({ $0.hidConnections[udid] }), existing.isUsable {
			return existing
		}

		let device = try ObjectBox(object: simDevice(udid: udid))
		let task: Task<SimulatorHIDConnection, Error> = state.withLock { state in
			if let existing = state.hidConnections[udid], existing.isUsable {
				return Task { existing }
			}
			if let pending = state.pendingConnections[udid] {
				return pending
			}
			let task = Task { try await SimulatorHIDConnection.connect(to: device.object) }
			state.pendingConnections[udid] = task
			return task
		}

		// Only the waiters of the connect still pending settle it: one resuming late, after its
		// connection went unusable and a newer connect started, must not clear that one (a second
		// connect would race it to `dtuhidd`) or put its dead connection back.
		do {
			let connection = try await task.value
			state.withLock {
				if $0.pendingConnections[udid] == task {
					$0.hidConnections[udid] = connection
					$0.pendingConnections[udid] = nil
				}
			}
			return connection
		}
		catch {
			state.withLock {
				if $0.pendingConnections[udid] == task {
					$0.pendingConnections[udid] = nil
				}
			}
			throw error
		}
	}

	/// Sends a device-state report (`SimulatorDeviceStateReport`: the hinge, the orientation) to
	/// the device and returns once `dtuhidd` has handled it. Reports to one device go one at a
	/// time, in the order sent, on one connection kept for them: a rotation and a fold in quick
	/// succession neither overtake nor queue behind each other's connection set-up.
	func sendDeviceState(_ data: Data, udid: String) async throws {
		let device = try ObjectBox(object: simDevice(udid: udid))
		let send: Task<Void, Error> = state.withLock { state in
			let previous = state.deviceStateSends[udid]
			let send = Task {
				_ = await previous?.result
				try await self.deliverDeviceState(data, udid: udid, device: device)
			}
			state.deviceStateSends[udid] = send
			return send
		}
		try await send.value
	}

	private func deliverDeviceState(_ data: Data, udid: String, device: ObjectBox) async throws {
		for attempt in 1...4 {
			let kept = state.withLock { $0.vendorDefinedConnections[udid] }.flatMap { $0.isUsable ? $0 : nil }
			let connection = try kept ?? SimulatorHIDConnection.vendorDefined(device: device.object)
			state.withLock { $0.vendorDefinedConnections[udid] = connection }
			let result = try await connection.sendVendorDefinedReport(
				usagePage: SimulatorDeviceStateReport.usagePage,
				usage: SimulatorDeviceStateReport.usage,
				data: data,
				isNewConnection: kept == nil
			)
			switch result {
			case .delivered:
				return
			case .timedOut:
				// A new connection would queue behind this one in the daemon; give up instead.
				state.withLock { $0.vendorDefinedConnections[udid] = nil }
				throw SimulatorError.inputUnavailable("dtuhidd did not answer")
			case .failed:
				// No daemon yet (early in a boot), or it restarted: try again on a new connection.
				state.withLock { $0.vendorDefinedConnections[udid] = nil }
				if attempt < 4 {
					try await Task.sleep(for: .seconds(2))
				}
			}
		}
		throw SimulatorError.inputUnavailable("dtuhidd did not answer")
	}

	/// Opens the input connection ahead of the first touch, so a click in a freshly shown pane
	/// does not wait out the daemon's start.
	public func prepareInput(udid: String) async {
		_ = try? await hidConnection(udid: udid)
	}

	/// One contact phase at a normalized point, for the pane's live mouse tracking, on the screen
	/// the pane shows (`SimulatorDevice.screenID`).
	public func touch(udid: String, screenID: UInt32?, at point: CGPoint, phase: Int) async throws {
		guard let phase = SimulatorTouchPhase(rawValue: UInt64(phase)) else {
			return
		}
		try await hidConnection(udid: udid).touch(point, phase: phase, target: screenID ?? 0)
	}

	public func tap(device: SimulatorDevice, x: Double, y: Double, holdFor duration: Duration = .milliseconds(60)) async throws {
		let point = try normalized(device: device, x: x, y: y)
		let connection = try await hidConnection(udid: device.id)
		let target = device.screenID ?? 0
		connection.touch(point, phase: .began, target: target)
		try await Task.sleep(for: duration)
		connection.touch(point, phase: .ended, target: target)
		try await drain()
	}

	/// One finger from `start` to `end` (points) over `duration`. With `hold`, the finger first stays
	/// down where it started for that long — a long press that picks up what it is on, for drag and
	/// drop or reordering — and rests as long on the end before lifting, so a drop target that reacts
	/// to hovering (a folder closing as an icon leaves it, a spring-loaded tab) has time to. How the
	/// finger's speed runs is `SimulatorSwipeMotion`'s.
	public func swipe(
		device: SimulatorDevice,
		from start: CGPoint,
		to end: CGPoint,
		duration: Duration = .milliseconds(300),
		holdFor hold: Duration = .zero
	) async throws {
		let from = try normalized(device: device, x: start.x, y: start.y)
		let to = try normalized(device: device, x: end.x, y: end.y)
		let connection = try await hidConnection(udid: device.id)
		let target = device.screenID ?? 0

		let interval = Duration.milliseconds(16)
		let steps = max(2, Int(duration / interval))
		let motion = SimulatorSwipeMotion(from: start, to: end, screenHeight: device.screenPointSize.height, duration: duration)
		connection.touch(from, phase: .began, target: target)
		if hold > .zero {
			try await Task.sleep(for: hold)
		}
		for step in 1...steps {
			try await Task.sleep(for: interval)
			let progress = motion.travel(at: Double(step) / Double(steps))
			connection.touch(
				CGPoint(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress),
				phase: .moved,
				target: target
			)
		}
		if hold > .zero {
			try await Task.sleep(for: hold)
		}
		connection.touch(to, phase: .ended, target: target)
		try await drain()
	}

	/// Presses `keys` one after another, each released before the next, and drains once at the end.
	func pressKeys(_ keys: [SimulatorKeyStroke], udid: String) async throws {
		let connection = try await hidConnection(udid: udid)
		for key in keys {
			try await press(key, on: connection)
		}
		try await drain()
	}

	/// A key from the pane's own keyboard handling: down and up, with modifiers, no drain wait.
	public func press(udid: String, key: SimulatorKeyStroke) async throws {
		try await press(key, on: hidConnection(udid: udid))
	}

	public func press(device: SimulatorDevice, button: SimulatorHardwareButton, holdFor duration: Duration = .milliseconds(100)) async throws {
		try await press(udid: device.id, button: button, holdFor: duration)
		try await drain()
	}

	public func press(udid: String, button: SimulatorHardwareButton, holdFor duration: Duration = .milliseconds(100)) async throws {
		let connection = try await hidConnection(udid: udid)
		connection.button(button, isDown: true)
		try await Task.sleep(for: duration)
		connection.button(button, isDown: false)
	}

	private func press(_ stroke: SimulatorKeyStroke, on connection: SimulatorHIDConnection) async throws {
		for modifier in stroke.modifiers {
			connection.key(usage: modifier, isDown: true)
		}
		connection.key(usage: stroke.usage, isDown: true)
		try await Task.sleep(for: .milliseconds(15))
		connection.key(usage: stroke.usage, isDown: false)
		for modifier in stroke.modifiers.reversed() {
			connection.key(usage: modifier, isDown: false)
		}
		try await Task.sleep(for: .milliseconds(15))
	}

	/// Sends are fire-and-forget; give the daemon time to deliver them before reporting done, so a
	/// screenshot taken right after a tap sees its effect begin.
	func drain() async throws {
		try await Task.sleep(for: .milliseconds(100))
	}

	func normalized(device: SimulatorDevice, x: Double, y: Double) throws -> CGPoint {
		guard let point = device.normalizedPoint(x: x, y: y) else {
			let size = device.screenPointSize
			throw SimulatorError.pointOutsideScreen(x: x, y: y, width: size.width, height: size.height)
		}
		return point
	}
}
