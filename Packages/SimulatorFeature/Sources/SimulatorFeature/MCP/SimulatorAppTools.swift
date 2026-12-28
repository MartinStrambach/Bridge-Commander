import Foundation

/// Running apps — with their output captured to a file Claude can read, which a `simctl launch` in
/// the terminal does not give — and what reaches them from outside: a URL, a permission, a push.
nonisolated enum SimulatorAppTools {
	static let names: Set<String> = ["launch_app", "stop_app", "open_url", "set_permission", "send_push"]

	static var definitions: [JSONValue] {
		let bundleId: JSONValue = ["type": "string", "description": "The app's bundle identifier."]
		return [
			SimulatorMCPTools.tool(
				"launch_app",
				"Launch an installed app, ending any copy already running, and capture what it prints (stdout, stderr: print, NSLog) and logs (os_log / Logger) into one file, which the reply names — read it with tail or grep while you use the app, to see its console as Xcode shows it. By default the log keeps the app's own subsystem (the bundle id, or one under it) plus every error and fault in its process; give log_predicate for other messages. The capture runs until the app exits. Install the app first with `xcrun simctl install <udid> <path to .app>`.",
				properties: [
					"bundle_id": bundleId,
					"arguments": ["type": "array", "items": ["type": "string"], "description": "Optional: launch arguments for the app (e.g. [\"-UITesting\", \"YES\"])."],
					"environment": [
						"type": "object",
						"additionalProperties": ["type": "string"],
						"description": "Optional: environment variables for the app.",
					],
					"capture_logs": ["type": "boolean", "description": "Capture output and log to a file. Default true."],
					"log_predicate": [
						"type": "string",
						"description": "Optional: a `log stream` predicate replacing the default, e.g. 'process == \"MyApp\"' for everything the process logs, or 'subsystem == \"com.example.network\"'.",
					],
					"udid": SimulatorMCPTools.optionalUdid,
				],
				required: ["bundle_id"]
			),
			SimulatorMCPTools.tool(
				"stop_app",
				"Terminate a running app, which also ends launch_app's capture of its output.",
				properties: ["bundle_id": bundleId, "udid": SimulatorMCPTools.optionalUdid],
				required: ["bundle_id"]
			),
			SimulatorMCPTools.tool(
				"open_url",
				"Open a URL in the simulator, as tapping a link does: a web page in Safari, a custom scheme (myapp://…) or universal link in the app that handles it — for testing deep links.",
				properties: [
					"url": ["type": "string", "description": "The URL, with its scheme."],
					"udid": SimulatorMCPTools.optionalUdid,
				],
				required: ["url"]
			),
			SimulatorMCPTools.tool(
				"set_permission",
				"Grant, revoke or reset an app's permissions, so no prompt has to be tapped through. grant allows without asking, revoke denies, reset makes the app ask again. iOS ends the app if it is running (except for location), so set permissions before launch_app, or launch it again after. Notifications are not among them: for those, answer the app's own prompt once. pasteboard is \"Paste from Other Apps\", which lets the app paste text put there from outside it.",
				properties: [
					"bundle_id": bundleId,
					"action": ["type": "string", "enum": .array(SimulatorPermissionAction.allCases.map { .string($0.rawValue) }), "description": "What to do."],
					"services": [
						"type": "array",
						"items": ["type": "string", "enum": .array(([allServices] + SimulatorPermissionService.allCases.map(\.rawValue)).map { .string($0) })],
						"minItems": 1,
						"description": "The permissions, e.g. [\"camera\", \"photos\"]; [\"all\"] for every one. location is while using the app, photos-add only adding to the library.",
					],
					"udid": SimulatorMCPTools.optionalUdid,
				],
				required: ["bundle_id", "action", "services"]
			),
			SimulatorMCPTools.tool(
				"send_push",
				"Deliver a push notification to an installed app, as if from APNs — for testing how the app shows and handles it. Give title and body (and badge, sound), or a whole payload, or both: the fields go into the payload's \"aps\". It is shown only if the app has been allowed notifications (its own prompt; set_permission cannot), and while the app is in front only if the app chooses to; press the home button first to see the banner.",
				properties: [
					"bundle_id": bundleId,
					"title": ["type": "string", "description": "Optional: the notification's title."],
					"subtitle": ["type": "string", "description": "Optional: a second line under the title."],
					"body": ["type": "string", "description": "Optional: the notification's text."],
					"badge": SimulatorMCPTools.number("Optional: the number on the app's icon; 0 removes it."),
					"sound": ["type": "string", "description": "Optional: \"default\", or a sound file in the app."],
					"payload": [
						"type": "object",
						"description": "Optional: a whole APNs payload, with the app's own keys beside \"aps\", e.g. {\"aps\": {\"alert\": \"Hi\", \"category\": \"MESSAGE\"}, \"chatId\": 42}. At most 4096 bytes.",
					],
					"udid": SimulatorMCPTools.optionalUdid,
				],
				required: ["bundle_id"]
			),
		]
	}

	/// The reply text for one call.
	static func call(
		name: String,
		arguments: JSONValue,
		actions: any SimulatorToolActions,
		device: () async throws -> SimulatorDevice
	) async throws -> String {
		switch name {
		case "launch_app":
			let request = try launchRequest(from: arguments)
			let device = try await device()
			let launch = try await actions.launchApp(device: device, request)
			let pid = launch.processId.map { " (pid \($0))" } ?? ""
			guard let url = launch.logURL else {
				return "Launched \(request.bundleId) on \(device.name)\(pid)."
			}
			return """
			Launched \(request.bundleId) on \(device.name)\(pid). Its output and log go to \(url.path(percentEncoded: false)) until it exits; read it with tail or grep.
			os_log messages kept: \(launch.logPredicate ?? "")
			"""

		case "stop_app":
			let bundleId = try string(arguments, "bundle_id")
			let device = try await device()
			let log = try await actions.terminateApp(device: device, bundleId: bundleId)
			let note = log.map { " Its captured output is in \($0.path(percentEncoded: false))." } ?? ""
			return "Terminated \(bundleId) on \(device.name).\(note)"

		case "set_permission":
			let change = try permissionChange(from: arguments)
			let device = try await device()
			try await actions.setPermissions(device: device, change)
			let done = switch change.action {
			case .grant:
				"Granted"
			case .revoke:
				"Revoked"
			case .reset:
				"Reset"
			}
			let services = change.services.isEmpty ? "all permissions" : change.services.map(\.rawValue).joined(separator: ", ")
			let note = change.endsApp ? " If it was running, iOS has ended it: launch it again." : ""
			return "\(done) \(services) for \(change.bundleId) on \(device.name).\(note)"

		case "send_push":
			let notification = try pushNotification(from: arguments)
			let device = try await device()
			try await actions.sendPush(device: device, notification)
			return "Sent the notification to \(notification.bundleId) on \(device.name). iOS does not say whether it was shown: take a screenshot to see."

		default:
			let url = try string(arguments, "url")
			let device = try await device()
			try await actions.openURL(device: device, url)
			return "Opened \(url) on \(device.name). Take a screenshot to see what handled it."
		}
	}

	static func launchRequest(from arguments: JSONValue) throws(SimulatorError) -> SimulatorAppLaunchRequest {
		var request = try SimulatorAppLaunchRequest(bundleId: string(arguments, "bundle_id"))
		if let value = arguments["arguments"] {
			guard case let .array(items) = value else {
				throw .invalidArgument("\"arguments\" must be an array of strings.")
			}
			request.arguments = try items.map { item throws(SimulatorError) in
				guard let text = item.stringValue else {
					throw .invalidArgument("\"arguments\" must be an array of strings.")
				}
				return text
			}
		}
		if let value = arguments["environment"] {
			guard case let .object(variables) = value else {
				throw .invalidArgument("\"environment\" must be an object of strings.")
			}
			for (name, item) in variables {
				// Models sometimes send a number unquoted.
				guard let text = item.stringValue ?? item.doubleValue.map({ String(format: "%g", $0) }) else {
					throw .invalidArgument("\"environment\" values must be strings.")
				}
				request.environment[name] = text
			}
		}
		request.captureLogs = SimulatorMCPTools.flag(arguments, "capture_logs", default: true)
		request.logPredicate = arguments["log_predicate"]?.stringValue.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
		return request
	}

	private static let allServices = "all"

	static func permissionChange(from arguments: JSONValue) throws(SimulatorError) -> SimulatorPermissionChange {
		let bundleId = try string(arguments, "bundle_id")
		let actionName = try string(arguments, "action")
		guard let action = SimulatorPermissionAction(rawValue: actionName) else {
			throw .invalidArgument("Unknown action \"\(actionName)\": use grant, revoke or reset.")
		}
		// Models sometimes send a single value outside its array.
		let items: [JSONValue] = switch arguments["services"] {
		case let .array(items)?:
			items
		case let .string(name)?:
			[.string(name)]
		default:
			[]
		}
		guard !items.isEmpty else {
			throw .invalidArgument("Missing \"services\": name the permissions, or \"all\".")
		}
		var services: [SimulatorPermissionService] = []
		for item in items {
			if item.stringValue == allServices {
				return SimulatorPermissionChange(action: action, services: [], bundleId: bundleId)
			}
			guard let service = item.stringValue.flatMap(SimulatorPermissionService.init(rawValue:)) else {
				let known = SimulatorPermissionService.allCases.map(\.rawValue).joined(separator: ", ")
				throw .invalidArgument("Unknown permission \"\(item.stringValue ?? "")\". There are: \(known), all.")
			}
			services.append(service)
		}
		return SimulatorPermissionChange(action: action, services: services, bundleId: bundleId)
	}

	static func pushNotification(from arguments: JSONValue) throws(SimulatorError) -> SimulatorPushNotification {
		try SimulatorPushNotification(
			bundleId: string(arguments, "bundle_id"),
			title: arguments["title"]?.stringValue,
			subtitle: arguments["subtitle"]?.stringValue,
			body: arguments["body"]?.stringValue,
			badge: arguments["badge"]?.doubleValue.flatMap { Int(exactly: $0.rounded()) },
			sound: arguments["sound"]?.stringValue,
			payload: arguments["payload"]
		)
	}

	private static func string(_ arguments: JSONValue, _ key: String) throws(SimulatorError) -> String {
		guard let value = arguments[key]?.stringValue, !value.isEmpty else {
			throw .invalidArgument("Missing \"\(key)\".")
		}
		return value
	}
}
