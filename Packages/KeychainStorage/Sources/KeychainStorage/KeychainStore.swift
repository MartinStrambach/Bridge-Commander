import ActivityLog
import Dependencies
import Foundation
import Security
import Synchronization

/// Loads and saves the values behind `KeychainKey`, moving each one out of the preferences file
/// older versions kept it in.
public final class KeychainStore: Sendable {
	struct Loaded: Equatable {
		var value: String?
		/// Why the value is still in the preferences file, when it could not be moved.
		var moveError: KeychainError?
	}

	private struct State {
		/// Names whose last read failed. A save would replace a value nobody has seen.
		var unread: Set<String> = []
		var moveErrors: [String: KeychainError] = [:]
		var saveErrors: [String: KeychainError] = [:]
	}

	private let items: KeychainItems
	/// Held across the Keychain calls and the preferences they go with: a load that moves a value is
	/// several of them, and a save in between would be undone by it.
	private let state = Mutex(State())

	init(items: KeychainItems) {
		self.items = items
	}

	/// `empty` is the value that means nothing is set, `isValid` whether a value can be used.
	func load(
		_ name: String,
		empty: String,
		isValid: (String) -> Bool,
		movingFrom preferences: UserDefaults
	) throws(KeychainError) -> Loaded {
		let result = state.withLock { state -> Result<Loaded, KeychainError> in
			var loaded = Loaded()
			if let oldValue = preferences.string(forKey: name) {
				// Only versions that did not know the Keychain write the preferences, so a value there
				// is the newer one. Not an empty one: those versions write it by themselves, on
				// finding none. Nor one that does not read: it was no value to those versions either.
				if oldValue != empty, !oldValue.isEmpty, isValid(oldValue) {
					loaded = Loaded(value: oldValue, moveError: move(oldValue, name: name))
				}
				if loaded.moveError == nil {
					preferences.removeObject(forKey: name)
				}
			}
			state.moveErrors[name] = loaded.moveError

			do throws(KeychainError) {
				if loaded.value == nil {
					loaded.value = try items.read(name)
				}
				if let value = loaded.value, !isValid(value) {
					throw .readFailed(errSecDecode)
				}
			}
			catch {
				state.unread.insert(name)
				return .failure(error)
			}
			state.unread.remove(name)
			return .success(loaded)
		}

		switch result {
		case let .success(loaded):
			if let moveError = loaded.moveError {
				ActivityLog.shared.record(moveError, context: "Keychain, \(name)")
			}
			return loaded

		case let .failure(error):
			ActivityLog.shared.record(error, context: "Keychain, \(name)")
			throw error
		}
	}

	func save(
		_ value: String,
		name: String,
		empty: String,
		removingFrom preferences: UserDefaults
	) throws(KeychainError) {
		let (error, isNew) = state.withLock { state -> (KeychainError?, Bool) in
			do throws(KeychainError) {
				guard !state.unread.contains(name) else {
					throw .wouldReplaceUnread
				}
				if value.isEmpty || value == empty {
					try items.delete(name)
				}
				else {
					try items.write(name, value)
				}
			}
			catch {
				let isNew = state.saveErrors[name] != error
				state.saveErrors[name] = error
				return (error, isNew)
			}
			state.saveErrors[name] = nil
			state.moveErrors[name] = nil
			// A copy that could not be moved would otherwise come back over this value at next launch.
			if preferences.object(forKey: name) != nil {
				preferences.removeObject(forKey: name)
			}
			return (nil, false)
		}
		guard let error else {
			return
		}
		// Once, not for every character typed into a token field.
		if isNew {
			ActivityLog.shared.record(error, context: "Keychain, \(name)")
		}
		throw error
	}

	func moveError(_ name: String) -> KeychainError? {
		state.withLock { $0.moveErrors[name] }
	}

	/// Copies the value and reads it back; the caller removes the original only when that worked.
	private func move(_ value: String, name: String) -> KeychainError? {
		do throws(KeychainError) {
			try items.write(name, value)
			return try items.read(name) == value ? nil : .moveNotConfirmed
		}
		catch {
			switch error {
			case let .readFailed(status), let .writeFailed(status): return .moveFailed(status)
			default: return error
			}
		}
	}
}

extension KeychainStore: DependencyKey {
	public static let liveValue = KeychainStore(items: .login(
		service: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName,
		appName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
			?? ProcessInfo.processInfo.processName
	))

	/// In memory and new for each test, like `defaultAppStorage`: a test never reaches the login
	/// Keychain, and needs no setup to use a key that is stored there.
	public static var testValue: KeychainStore {
		KeychainStore(items: .inMemory())
	}

	/// The default would be the live one.
	public static var previewValue: KeychainStore {
		testValue
	}
}
