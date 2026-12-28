import Foundation

/// A permission of an app that `simctl privacy` changes, by the name the tools take.
///
/// The names are simctl's own, but `simctl help privacy` leaves some out: `camera` and
/// `pasteboard` are accepted all the same, and so is any `kTCCService…` name, which is what speech
/// recognition and tracking go by. `contacts-limited` is not offered, since it grants full access.
/// Checked against the statuses an app reads (iOS 27.3, 2026-12-28).
public enum SimulatorPermissionService: String, CaseIterable, Equatable, Sendable {
	case calendar
	case camera
	case contacts
	/// While using the app.
	case location
	case locationAlways = "location-always"
	case mediaLibrary = "media-library"
	case microphone
	case motion
	/// Reading what another app copied, without which ⌘V pastes nothing (`SimulatorHost+Typing`).
	case pasteboard
	case photos
	case photosAdd = "photos-add"
	case reminders
	case siri
	case speechRecognition = "speech-recognition"
	case userTracking = "user-tracking"

	var simctlName: String {
		switch self {
		case .speechRecognition:
			"kTCCServiceSpeechRecognition"
		case .userTracking:
			"kTCCServiceUserTracking"
		default:
			rawValue
		}
	}
}

public enum SimulatorPermissionAction: String, CaseIterable, Equatable, Sendable {
	/// Allow without asking the user.
	case grant
	/// Deny without asking.
	case revoke
	/// Back to undecided: the app asks again.
	case reset
}

/// A change to an app's permissions, as the `simctl privacy` calls that make it.
public struct SimulatorPermissionChange: Equatable, Sendable {
	public var action: SimulatorPermissionAction
	/// Empty for all of them.
	public var services: [SimulatorPermissionService]
	public var bundleId: String

	public init(action: SimulatorPermissionAction, services: [SimulatorPermissionService], bundleId: String) {
		self.action = action
		self.services = services
		self.bundleId = bundleId
	}

	/// One call per service. simctl's own `all` resets everything, but granting or revoking it
	/// changes only the location and leaves the rest undecided (iOS 27.3, 2026-12-28), so those
	/// name every service.
	func simctlCommands(udid: String) -> [[String]] {
		if services.isEmpty, action == .reset {
			return [["privacy", udid, action.rawValue, "all", bundleId]]
		}
		// `location-always` includes `location`: granting `location` after it would take "always" back,
		// and revoking either one denies both (checked live, 2026-12-28).
		let all = services.isEmpty ? SimulatorPermissionService.allCases : services
		let named = action != .reset && all.contains(.locationAlways) ? all.filter { $0 != .location } : all
		return named.map { ["privacy", udid, action.rawValue, $0.simctlName, bundleId] }
	}

	/// Whether iOS ends the app, if it is running, when the change is made: it does for every
	/// permission but location, even one that already was what it is set to (2026-12-28).
	var endsApp: Bool {
		services.isEmpty || services.contains { $0 != .location && $0 != .locationAlways }
	}
}
