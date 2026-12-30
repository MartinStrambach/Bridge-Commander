import Dependencies
import Foundation
import Security
import Sharing
import Synchronization
import Testing
@testable import KeychainStorage

private struct Tokens: RawRepresentable, Equatable {
	var rawValue: String

	init?(rawValue: String) {
		guard rawValue.hasPrefix("tokens:") else {
			return nil
		}
		self.rawValue = rawValue
	}
}

/// Keychain items whose reads and writes can be made to fail.
private final class FlakyItems: Sendable {
	struct State {
		var values: [String: String] = [:]
		var failsReads = false
		var failsWrites = false
		/// Accepts a write but keeps something else.
		var corruptsWrites = false
	}

	let state: Mutex<State>

	init(_ state: State = State()) {
		self.state = Mutex(state)
	}

	func update(_ change: (inout State) -> Void) {
		state.withLock { change(&$0) }
	}

	func value(_ name: String) -> String? {
		state.withLock { $0.values[name] }
	}

	var items: KeychainItems {
		KeychainItems(
			read: { [self] name throws(KeychainError) in
				let (fails, value) = state.withLock { ($0.failsReads, $0.values[name]) }
				guard !fails else {
					throw .readFailed(errSecAuthFailed)
				}
				return value
			},
			write: { [self] name, value throws(KeychainError) in
				let fails = state.withLock { state in
					if !state.failsWrites {
						state.values[name] = state.corruptsWrites ? "?" : value
					}
					return state.failsWrites
				}
				if fails {
					throw .writeFailed(errSecInteractionNotAllowed)
				}
			},
			delete: { [self] name throws(KeychainError) in
				let fails = state.withLock { state in
					if !state.failsWrites {
						state.values[name] = nil
					}
					return state.failsWrites
				}
				if fails {
					throw .writeFailed(errSecInteractionNotAllowed)
				}
			}
		)
	}
}

@Suite("KeychainKey")
struct KeychainKeyTests {
	/// Runs `test` as one launch of the app: a new store over the same items and preferences.
	private func launch(_ items: FlakyItems, _ preferences: UserDefaults, _ test: () async throws -> Void) async rethrows {
		nonisolated(unsafe) let preferences = preferences
		try await withDependencies {
			$0[KeychainStore.self] = KeychainStore(items: items.items)
			$0.defaultAppStorage = preferences
		} operation: {
			try await test()
		}
	}

	private func emptyPreferences() throws -> UserDefaults {
		try #require(UserDefaults(suiteName: "KeychainKeyTests.\(UUID().uuidString)"))
	}

	@Test("a value is saved to the Keychain only, and read back at the next launch")
	func savesAndLoads() async throws {
		let items = FlakyItems()
		let preferences = try emptyPreferences()
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			#expect(token == "")
			$token.withLock { $0 = "abc" }
			#expect(items.value("token") == "abc")
			#expect(preferences.object(forKey: "token") == nil)
		}
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			#expect(token == "abc")
			#expect($token.loadError == nil)
			$token.withLock { $0 = "" }
			#expect(items.value("token") == nil)
		}
	}

	@Test("a value in the preferences moves to the Keychain, over an older one there")
	func movesFromPreferences() async throws {
		let items = FlakyItems(.init(values: ["token": "older"]))
		let preferences = try emptyPreferences()
		preferences.set("abc", forKey: "token")
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			#expect(token == "abc")
			#expect($token.loadError == nil)
		}
		#expect(items.value("token") == "abc")
		#expect(preferences.object(forKey: "token") == nil)
	}

	@Test("a type stored as its raw string moves too, and its empty value is no item")
	func rawRepresentable() async throws {
		let items = FlakyItems()
		let preferences = try emptyPreferences()
		preferences.set("tokens:1", forKey: "tokens")
		let empty = try #require(Tokens(rawValue: "tokens:"))
		await launch(items, preferences) {
			@Shared(.keychain("tokens", empty: empty)) var tokens = empty
			#expect(tokens.rawValue == "tokens:1")
			#expect(items.value("tokens") == "tokens:1")
			$tokens.withLock { $0 = empty }
			#expect(items.value("tokens") == nil)
		}
	}

	@Test("the empty value an older version writes on finding none does not replace the Keychain's")
	func ignoresEmptyPreferences() async throws {
		let items = FlakyItems(.init(values: ["token": "abc", "tokens": "tokens:1"]))
		let preferences = try emptyPreferences()
		let empty = try #require(Tokens(rawValue: "tokens:"))
		// What that version does at launch: the keys it had, read once.
		do {
			nonisolated(unsafe) let preferences = preferences
			@Shared(.appStorage("token", store: preferences)) var token = ""
			@Shared(.appStorage("tokens", store: preferences)) var tokens = empty
		}
		#expect(preferences.string(forKey: "token") == "")
		#expect(preferences.string(forKey: "tokens") == "tokens:")
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			@Shared(.keychain("tokens", empty: empty)) var tokens = empty
			#expect(token == "abc")
			#expect(tokens.rawValue == "tokens:1")
		}
		#expect(items.value("token") == "abc")
		#expect(items.value("tokens") == "tokens:1")
		#expect(preferences.object(forKey: "token") == nil)
	}

	@Test("a stored string the type does not read is reported and not replaced")
	func invalidValue() async throws {
		let items = FlakyItems(.init(values: ["tokens": "nonsense"]))
		let empty = try #require(Tokens(rawValue: "tokens:"))
		let other = try #require(Tokens(rawValue: "tokens:2"))
		await launch(items, try emptyPreferences()) {
			@Shared(.keychain("tokens", empty: empty)) var tokens = empty
			#expect(tokens == empty)
			#expect($tokens.loadError as? KeychainError == .readFailed(errSecDecode))
			$tokens.withLock { $0 = other }
			#expect($tokens.saveError as? KeychainError == .wouldReplaceUnread)
			#expect(items.value("tokens") == "nonsense")
		}
	}

	@Test("a preferences value the type does not read does not replace the Keychain's")
	func invalidPreferences() async throws {
		let items = FlakyItems(.init(values: ["tokens": "tokens:1"]))
		let preferences = try emptyPreferences()
		preferences.set("nonsense", forKey: "tokens")
		let empty = try #require(Tokens(rawValue: "tokens:"))
		await launch(items, preferences) {
			@Shared(.keychain("tokens", empty: empty)) var tokens = empty
			#expect(tokens.rawValue == "tokens:1")
			#expect($tokens.loadError == nil)
		}
		#expect(items.value("tokens") == "tokens:1")
		#expect(preferences.object(forKey: "tokens") == nil)
	}

	@Test("a value that cannot be moved is used, kept where it was and reported", arguments: [true, false])
	func moveFails(writeFails: Bool) async throws {
		let items = FlakyItems(.init(failsWrites: writeFails, corruptsWrites: !writeFails))
		let preferences = try emptyPreferences()
		preferences.set("abc", forKey: "token")
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			#expect(token == "abc")
			#expect(
				$token.loadError as? KeychainError
					== (writeFails ? .moveFailed(errSecInteractionNotAllowed) : .moveNotConfirmed)
			)
			#expect(!$token.isUnread)
			#expect(preferences.string(forKey: "token") == "abc")

			await #expect(throws: KeychainError.self) { try await $token.load() }
			#expect(token == "abc")

			items.update { $0 = .init() }
			try? await $token.load()
			#expect($token.loadError == nil)
			#expect(items.value("token") == "abc")
			#expect(preferences.object(forKey: "token") == nil)
		}
	}

	@Test("a new value replaces one that could not be moved")
	func saveAfterFailedMove() async throws {
		let items = FlakyItems(.init(failsWrites: true))
		let preferences = try emptyPreferences()
		preferences.set("old", forKey: "token")
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			items.update { $0.failsWrites = false }
			$token.withLock { $0 = "new" }
			#expect($token.loadError == nil)
		}
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			#expect(token == "new")
		}
	}

	@Test("a value that could not be read is reported and never replaced")
	func readFails() async throws {
		let items = FlakyItems(.init(values: ["token": "abc"], failsReads: true))
		let preferences = try emptyPreferences()
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			#expect(token == "")
			#expect($token.loadError as? KeychainError == .readFailed(errSecAuthFailed))
			#expect($token.isUnread)

			$token.withLock { $0 = "typed" }
			#expect($token.saveError as? KeychainError == .wouldReplaceUnread)
			#expect($token.isUnread)
			#expect(items.value("token") == "abc")

			items.update { $0.failsReads = false }
			try? await $token.load()
			#expect(token == "abc")
			#expect($token.loadError == nil)
			#expect(!$token.isUnread)
			$token.withLock { $0 = "new" }
			#expect(items.value("token") == "new")
			#expect($token.saveError == nil)
		}
	}

	@Test("a failed save is reported and can be repeated")
	func saveFails() async throws {
		let items = FlakyItems(.init(failsWrites: true))
		let preferences = try emptyPreferences()
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			$token.withLock { $0 = "secret-value" }
			let error = $token.saveError as? KeychainError
			#expect(error == .writeFailed(errSecInteractionNotAllowed))
			#expect(error?.localizedDescription.contains("secret-value") == false)

			items.update { $0.failsWrites = false }
			try? await $token.save()
			#expect($token.saveError == nil)
			#expect(items.value("token") == "secret-value")
		}
	}

	@Test("a retry saves what was typed after a failed move, not the old value")
	func retryKeepsTyped() async throws {
		let items = FlakyItems(.init(failsWrites: true))
		let preferences = try emptyPreferences()
		preferences.set("old", forKey: "token")
		await launch(items, preferences) {
			@Shared(.keychain("token")) var token = ""
			$token.withLock { $0 = "typed" }
			#expect($token.storageProblem != nil)

			await $token.retryStorage()
			#expect($token.storageProblem != nil)
			#expect(token == "typed")

			items.update { $0.failsWrites = false }
			await $token.retryStorage()
			#expect($token.storageProblem == nil)
			#expect(token == "typed")
			#expect(items.value("token") == "typed")
			#expect(preferences.object(forKey: "token") == nil)
		}
	}

	@Test("a retry brings back a value that could not be read, or saves what was typed if there was none")
	func retryAfterFailedRead() async throws {
		let items = FlakyItems(.init(values: ["token": "abc"], failsReads: true))
		await launch(items, try emptyPreferences()) {
			@Shared(.keychain("token")) var token = ""
			@Shared(.keychain("missing")) var missing = ""
			$token.withLock { $0 = "typed" }
			$missing.withLock { $0 = "typed" }
			items.update { $0.failsReads = false }
			await $token.retryStorage()
			await $missing.retryStorage()
			#expect(token == "abc")
			#expect(items.value("token") == "abc")
			#expect($token.storageProblem == nil)
			#expect(missing == "typed")
			#expect(items.value("missing") == "typed")
			#expect($missing.storageProblem == nil)
		}
	}
}
