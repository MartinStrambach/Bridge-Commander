import Foundation
import Sharing

public extension Shared {
	/// Why the value is not safely stored, nil when it is. A failed save comes first: it is about
	/// what the user just typed.
	var storageProblem: String? {
		(saveError ?? loadError)?.localizedDescription
	}

	/// Whether the Keychain could not be read, so the value here is not the stored one: the default,
	/// or what was typed since. A value that only could not be moved is the stored one.
	var isUnread: Bool {
		if case .readFailed? = loadError as? KeychainError {
			return true
		}
		return false
	}

	/// Repeats what failed; what fails again is in `storageProblem` again.
	func retryStorage() async {
		// The value here is the one to keep. Loading would put the stored, older one in its place.
		if case .writeFailed? = saveError as? KeychainError {
			try? await save()
			return
		}
		if loadError != nil || saveError != nil {
			try? await load()
		}
		// Refused because the stored value had not been read. It has been now, and is the value here,
		// unless there was none: then what was typed is still to be saved.
		if saveError != nil, loadError == nil {
			try? await save()
		}
	}
}
