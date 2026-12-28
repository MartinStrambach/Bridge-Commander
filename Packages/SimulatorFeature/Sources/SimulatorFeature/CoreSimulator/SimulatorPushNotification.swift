import Foundation

/// A push notification to deliver to an app with `simctl push`, as an APNs payload.
public struct SimulatorPushNotification: Equatable, Sendable {
	/// APNs' limit, which simctl keeps to as well.
	static let maximumPayloadLength = 4096

	public var bundleId: String
	public var payload: JSONValue

	/// `payload`, when given, is the whole payload to start from, and the other fields go into its
	/// `aps` over what is there. Without it they are all there is.
	init(
		bundleId: String,
		title: String? = nil,
		subtitle: String? = nil,
		body: String? = nil,
		badge: Int? = nil,
		sound: String? = nil,
		payload: JSONValue? = nil
	) throws(SimulatorError) {
		var root: [String: JSONValue] = [:]
		switch payload {
		case nil:
			break
		case let .object(object)?:
			root = object
		default:
			throw .invalidArgument("\"payload\" must be a JSON object.")
		}

		var aps: [String: JSONValue] = [:]
		switch root["aps"] {
		case nil:
			break
		case let .object(object)?:
			aps = object
		default:
			throw .invalidArgument("\"payload\" must have an object under \"aps\".")
		}

		let texts = ["title": title, "subtitle": subtitle, "body": body].compactMapValues { $0.map(JSONValue.string) }
		if !texts.isEmpty {
			var alert: [String: JSONValue] = [:]
			switch aps["alert"] {
			case let .object(object)?:
				alert = object
			case let .string(text)?:
				// APNs' short form is the body alone.
				alert["body"] = .string(text)
			default:
				break
			}
			aps["alert"] = .object(alert.merging(texts) { $1 })
		}
		if let badge {
			aps["badge"] = .number(Double(badge))
		}
		if let sound {
			aps["sound"] = .string(sound)
		}
		guard !aps.isEmpty else {
			throw .invalidArgument("Nothing to send: give a title or body, a badge, or a payload with \"aps\".")
		}
		root["aps"] = .object(aps)
		self.bundleId = bundleId
		self.payload = .object(root)
	}

	func payloadData() throws -> Data {
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
		let data = try encoder.encode(payload)
		guard data.count <= Self.maximumPayloadLength else {
			throw SimulatorError.invalidArgument("The payload is \(data.count) bytes; a push notification takes at most \(Self.maximumPayloadLength).")
		}
		return data
	}
}
