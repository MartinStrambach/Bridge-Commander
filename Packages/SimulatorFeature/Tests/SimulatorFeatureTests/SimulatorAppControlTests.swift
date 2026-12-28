import Foundation
import Testing
@testable import SimulatorFeature

struct SimulatorPermissionTests {
	@Test
	func eachServiceIsACallOfItsOwn() {
		let change = SimulatorPermissionChange(action: .grant, services: [.camera, .userTracking], bundleId: "com.example.App")
		#expect(change.simctlCommands(udid: "UDID") == [
			["privacy", "UDID", "grant", "camera", "com.example.App"],
			["privacy", "UDID", "grant", "kTCCServiceUserTracking", "com.example.App"],
		])
	}

	@Test
	func allIsSpelledOutExceptToReset() {
		let reset = SimulatorPermissionChange(action: .reset, services: [], bundleId: "com.example.App")
		#expect(reset.simctlCommands(udid: "UDID") == [["privacy", "UDID", "reset", "all", "com.example.App"]])

		let names = SimulatorPermissionChange(action: .grant, services: [], bundleId: "com.example.App")
			.simctlCommands(udid: "UDID").map { $0[3] }
		#expect(names.count == SimulatorPermissionService.allCases.count - 1)
		#expect(names.contains("location-always"))
		#expect(!names.contains("location"))
		#expect(!names.contains("all"))
	}

	@Test
	func alwaysIsNotTakenBackByLocationWhileUsing() {
		let change = SimulatorPermissionChange(action: .grant, services: [.locationAlways, .location, .camera], bundleId: "a")
		#expect(change.simctlCommands(udid: "U").map { $0[3] } == ["location-always", "camera"])
	}

	@Test
	func resettingBothLocationsResetsEach() {
		let change = SimulatorPermissionChange(action: .reset, services: [.locationAlways, .location], bundleId: "a")
		#expect(change.simctlCommands(udid: "U").map { $0[3] } == ["location-always", "location"])
	}

	@Test
	func onlyLocationLeavesTheAppRunning() {
		#expect(!SimulatorPermissionChange(action: .grant, services: [.location, .locationAlways], bundleId: "a").endsApp)
		#expect(SimulatorPermissionChange(action: .grant, services: [.location, .camera], bundleId: "a").endsApp)
		#expect(SimulatorPermissionChange(action: .reset, services: [], bundleId: "a").endsApp)
	}
}

struct SimulatorPushNotificationTests {
	private func json(_ notification: SimulatorPushNotification) throws -> String {
		try String(decoding: notification.payloadData(), as: UTF8.self)
	}

	@Test
	func fieldsGoIntoTheGivenPayload() throws {
		let notification = try SimulatorPushNotification(
			bundleId: "com.example.App",
			title: "New",
			sound: "default",
			payload: ["aps": ["alert": ["title": "Old", "body": "Kept"], "category": "MESSAGE"], "chatId": 42]
		)
		#expect(try json(notification) == #"{"aps":{"alert":{"body":"Kept","title":"New"},"category":"MESSAGE","sound":"default"},"chatId":42}"#)
	}

	@Test
	func aShortAlertKeepsItsTextAsTheBody() throws {
		let notification = try SimulatorPushNotification(bundleId: "a", title: "T", payload: ["aps": ["alert": "Text"]])
		#expect(try json(notification) == #"{"aps":{"alert":{"body":"Text","title":"T"}}}"#)
	}

	@Test
	func aSilentPushNeedsNoAlert() throws {
		let notification = try SimulatorPushNotification(bundleId: "a", payload: ["aps": ["content-available": 1]])
		#expect(try json(notification) == #"{"aps":{"content-available":1}}"#)
	}

	@Test
	func whatApnsWouldRefuseIsRefused() throws {
		#expect(throws: SimulatorError.self) { try SimulatorPushNotification(bundleId: "a") }
		#expect(throws: SimulatorError.self) { try SimulatorPushNotification(bundleId: "a", payload: ["chatId": 1]) }
		#expect(throws: SimulatorError.self) { try SimulatorPushNotification(bundleId: "a", payload: "text") }
		#expect(throws: SimulatorError.self) { try SimulatorPushNotification(bundleId: "a", payload: ["aps": "text"]) }
		let long = try SimulatorPushNotification(bundleId: "a", body: String(repeating: "x", count: 5000))
		#expect(throws: SimulatorError.self) { try long.payloadData() }
	}
}
