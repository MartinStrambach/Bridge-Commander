import Foundation
import os
import XPC

/// The CoreDevice stream messages the guest's monitoring services speak: one request naming a side
/// channel, then an event on the same connection for every change, the first being the state as it
/// is. Format after idb's `SimulatorHingeProtocol` and `SimulatorDisplayUpdatesProtocol` (MIT).
enum SimulatorCoreDeviceStream {
	/// The hinge angle, sampled as it moves.
	static let hingeService = "com.apple.coredevice.feature.monitormotion"
	static let hingeAction = "com.apple.coredevice.action.streamhingeangle"
	/// Which displays are in use, reported whenever that changes.
	static let displayService = "com.apple.coredevice.feature.displayinfoupdates"
	static let displayAction = "com.apple.coredevice.action.displayinfoupdates"

	/// The version requests are sent as: that of the CoreDevice on this Mac, as Xcode does.
	private static let coreDeviceVersion: String = {
		let plist = NSDictionary(contentsOfFile: "/Library/Developer/PrivateFrameworks/CoreDevice.framework/Resources/Info.plist")
		return plist?["CFBundleVersion"] as? String ?? "699.4"
	}()

	// MARK: - Requests

	/// `input` for the hinge stream: every change of 0.1° or more, at most every 0.1 s.
	static var hingeInput: xpc_object_t {
		let interval = xpc_array_create(nil, 0)
		// A Swift `Duration` as it encodes itself: seconds, then attoseconds.
		xpc_array_append_value(interval, xpc_int64_create(0))
		xpc_array_append_value(interval, xpc_uint64_create(100_000_000_000_000_000))
		return dictionary([
			"changeThreshold": dictionary([
				"value": xpc_double_create(0.1),
				"unit": dictionary([
					"symbol": xpc_string_create("°"),
					"converter": dictionary(["coefficient": xpc_double_create(1), "constant": xpc_double_create(0)]),
				]),
			]),
			"updateInterval": interval,
		])
	}

	static func request(action: String, udid: String, input: xpc_object_t) -> xpc_object_t {
		let components = xpc_array_create(nil, 0)
		let numbers = coreDeviceVersion.split(separator: ".").map { UInt64($0) ?? 0 }
		for number in numbers {
			xpc_array_append_value(components, xpc_uint64_create(number))
		}
		var channel = UUID().uuid
		let sideChannel = withUnsafeBytes(of: &channel) { bytes in
			xpc_uuid_create(bytes.baseAddress!.assumingMemoryBound(to: UInt8.self))
		}
		return dictionary([
			"CoreDevice.actionIdentifier": xpc_string_create(action),
			"CoreDevice.deviceIdentifier": xpc_string_create(udid),
			"CoreDevice.invocationIdentifier": xpc_string_create(UUID().uuidString),
			"CoreDevice.CoreDeviceDDIProtocolVersion": xpc_int64_create(1),
			"CoreDevice.coreDeviceVersion": dictionary([
				"components": components,
				"originalComponentsCount": xpc_int64_create(Int64(numbers.count)),
				"stringValue": xpc_string_create(coreDeviceVersion),
			]),
			"CoreDevice.input": dictionary([
				"actualInput": input,
				"streamProxy": dictionary(["sideChannel": sideChannel]),
			]),
		])
	}

	static func dictionary(_ values: [String: xpc_object_t]) -> xpc_object_t {
		let dictionary = xpc_dictionary_create(nil, nil, 0)
		for (key, value) in values {
			xpc_dictionary_set_value(dictionary, key, value)
		}
		return dictionary
	}

	// MARK: - Events

	/// What `event` carries, oldest first; empty for a message that is not one of the stream's.
	private static func elements(of event: xpc_object_t) -> [xpc_object_t] {
		guard
			let status = value(event, "CoreDevice.XPCMessageKey.sideChannelStatus", XPC_TYPE_DICTIONARY),
			let pushing = value(status, "pushing", XPC_TYPE_DICTIONARY),
			let elements = value(pushing, "elements", XPC_TYPE_ARRAY)
		else {
			return []
		}
		return (0..<xpc_array_get_count(elements)).map { xpc_array_get_value(elements, $0) }
	}

	/// The latest angle, in degrees, in an event of the hinge stream.
	static func hingeAngle(in event: xpc_object_t) -> Double? {
		elements(of: event).compactMap { sample -> Double? in
			guard
				xpc_get_type(sample) == XPC_TYPE_DICTIONARY,
				value(sample, "isAngleValid", XPC_TYPE_BOOL).map(xpc_bool_get_value) ?? true,
				let angle = value(sample, "angle", XPC_TYPE_DICTIONARY),
				let degrees = value(angle, "value", XPC_TYPE_DOUBLE).map(xpc_double_get_value),
				degrees.isFinite
			else {
				return nil
			}
			return degrees
		}
		.last
	}

	/// Whether an event of the display stream has the interface on the inner panel (the built-in
	/// display that is not the primary one) rather than the cover. Nil when it names neither or
	/// both, as while the interface moves between them, or says nothing of what is in use, as
	/// older runtimes do.
	static func showsInnerPanel(in event: xpc_object_t) -> Bool? {
		guard
			let report = elements(of: event).last,
			xpc_get_type(report) == XPC_TYPE_DICTIONARY,
			let displays = value(report, "displays", XPC_TYPE_ARRAY)
		else {
			return nil
		}
		let active = (0..<xpc_array_get_count(displays))
			.map { xpc_array_get_value(displays, $0) }
			.filter { display in
				xpc_get_type(display) == XPC_TYPE_DICTIONARY
					&& value(display, "active", XPC_TYPE_BOOL).map(xpc_bool_get_value) == true
					&& value(display, "type", XPC_TYPE_DICTIONARY).flatMap { xpc_dictionary_get_value($0, "integrated") } != nil
			}
		guard active.count == 1, let primary = value(active[0], "primary", XPC_TYPE_BOOL) else {
			return nil
		}
		return !xpc_bool_get_value(primary)
	}

	private static func value(_ dictionary: xpc_object_t, _ key: String, _ type: xpc_type_t) -> xpc_object_t? {
		guard let value = xpc_dictionary_get_value(dictionary, key), xpc_get_type(value) == type else {
			return nil
		}
		return value
	}

	/// Answers `event`: the guest sends the next only once this one is acknowledged.
	static func acknowledge(_ event: xpc_object_t) {
		guard let reply = xpc_dictionary_create_reply(event), let connection = xpc_dictionary_get_remote_connection(event) else {
			return
		}
		xpc_dictionary_set_bool(reply, "CoreDevice.XPCMessageKey.cancellationRequested", false)
		xpc_connection_send_message(connection, reply)
	}
}
