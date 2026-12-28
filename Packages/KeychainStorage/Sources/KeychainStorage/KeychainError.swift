import Foundation
import Security

/// Why a value is not where it should be. Shown in Settings and written to the activity log, so
/// it never carries the value.
public enum KeychainError: LocalizedError, Equatable {
	case readFailed(OSStatus)
	case writeFailed(OSStatus)
	/// The value still sits in the preferences file an older version kept it in.
	case moveFailed(OSStatus)
	/// The Keychain gave back something else than was just written to it.
	case moveNotConfirmed
	/// A save was refused because it would replace a value that could not be read.
	case wouldReplaceUnread

	public var errorDescription: String? {
		switch self {
		case let .readFailed(status):
			"Could not be read from the Keychain: \(Self.message(for: status))"

		case let .writeFailed(status):
			"Not saved to the Keychain, so it is lost when the app quits: \(Self.message(for: status))"

		case let .moveFailed(status):
			"Still stored as plain text, because it could not be moved to the Keychain: \(Self.message(for: status))"

		case .moveNotConfirmed:
			"Still stored as plain text, because the Keychain did not return what was moved to it."

		case .wouldReplaceUnread:
			"Not saved: the Keychain holds an earlier value that could not be read and would be lost. Try again, or delete the item in Keychain Access."
		}
	}

	private static func message(for status: OSStatus) -> String {
		(SecCopyErrorMessageString(status, nil) as String?).map { "\($0) (\(status))" } ?? "error \(status)"
	}
}
