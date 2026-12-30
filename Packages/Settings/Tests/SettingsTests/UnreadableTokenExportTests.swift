import ComposableArchitecture
import Foundation
import GitHosting
import Security
import Testing
import ToolsIntegration
@testable import KeychainStorage
@testable import Settings

/// An export while the Keychain does not give a token out. The token is empty in memory then, and
/// an empty one in a settings file clears the token it is imported over.
@MainActor
@Suite("Settings export with unreadable tokens")
struct UnreadableTokenExportTests {
	/// The settings as loaded from a Keychain holding `stored`, of which `unreadable` cannot be read.
	private static func state(stored: [String: String] = [:], unreadable: Set<String>) -> SettingsReducer.State {
		withDependencies {
			$0[KeychainStore.self] = KeychainStore(items: KeychainItems(
				read: { name throws(KeychainError) in
					guard !unreadable.contains(name) else {
						throw .readFailed(errSecAuthFailed)
					}
					return stored[name]
				},
				write: { _, _ throws(KeychainError) in },
				delete: { _ throws(KeychainError) in }
			))
		} operation: {
			SettingsReducer.State()
		}
	}

	private static func backup(of state: SettingsReducer.State) throws -> SettingsBackup {
		let written = SettingsBackup(state: state, includesTokens: true, exportedAt: Date(timeIntervalSince1970: 0))
		return try SettingsBackup.decoded(from: written.encoded())
	}

	private static func message(_ state: SettingsReducer.State) -> String {
		SettingsReducer.exportTokensAlert(for: state).message.map { String(state: $0) } ?? ""
	}

	@Test(
		"a main token that could not be read is left out, and importing the file keeps the one there",
		arguments: ["youtrackAuthToken", "githubToken", "gitlabToken"]
	)
	func leavesOutUnreadable(name: String) throws {
		let stored = ["youtrackAuthToken": "perm:a", "githubToken": "ghp_a", "gitlabToken": "glpat-a"]
		let backup = try Self.backup(of: Self.state(stored: stored, unreadable: [name]))
		#expect(backup.youtrackAuthToken == (name == "youtrackAuthToken" ? nil : "perm:a"))
		#expect(backup.githubToken == (name == "githubToken" ? nil : "ghp_a"))
		#expect(backup.gitlabToken == (name == "gitlabToken" ? nil : "glpat-a"))

		var target = Self.state(
			stored: ["youtrackAuthToken": "mine", "githubToken": "mine", "gitlabToken": "mine"],
			unreadable: []
		)
		backup.apply(to: &target)
		#expect(target.youtrackAuthToken == (name == "youtrackAuthToken" ? "mine" : "perm:a"))
		#expect(target.githubToken == (name == "githubToken" ? "mine" : "ghp_a"))
		#expect(target.gitlabToken == (name == "gitlabToken" ? "mine" : "glpat-a"))
	}

	@Test("a token that is not set is still written as empty")
	func keepsUnsetTokens() throws {
		let backup = try Self.backup(of: Self.state(stored: ["githubToken": "ghp_a"], unreadable: []))
		#expect(backup.gitlabToken == "")
		#expect(backup.youtrackAuthToken == "")
	}

	@Test("a token typed after the failed read is exported and not named as left out")
	func exportsTyped() throws {
		let state = Self.state(stored: ["githubToken": "ghp_a"], unreadable: ["githubToken"])
		state.$githubToken.withLock { $0 = "ghp_typed" }
		#expect(state.$githubToken.isUnread)
		#expect(state.unreadableTokenNames.isEmpty)
		#expect(try Self.backup(of: state).githubToken == "ghp_typed")
	}

	@Test("the owners' tokens are named even when one was added since, which is exported")
	func ownerTokens() throws {
		let state = Self.state(
			stored: ["githubOwnerTokens": #"{"acme":"github_pat_a"}"#],
			unreadable: ["githubOwnerTokens"]
		)
		#expect(try Self.backup(of: state).githubOwnerTokens == nil)
		state.$githubOwnerTokens.withLock { $0.setToken("github_pat_b", forOwner: "other") }
		#expect(state.unreadableTokenNames == ["GitHub for other owners"])
		#expect(try Self.backup(of: state).githubOwnerTokens == ["other": "github_pat_b"])
	}

	@Test("the confirmation names what is left out, and the file has the rest")
	func asksAndNames() async throws {
		let state = Self.state(
			stored: ["githubToken": "ghp_a", "gitlabToken": "glpat-a"],
			unreadable: ["githubToken", "youtrackAuthToken"]
		)
		let message = Self.message(state)
		#expect(message.contains("could not be read: YouTrack, GitHub."))
		#expect(message.contains("plain text"))

		let store = TestStore(initialState: state) {
			SettingsReducer()
		} withDependencies: {
			$0.date.now = Date(timeIntervalSince1970: 0)
		}
		store.exhaustivity = .off
		await store.send(.exportSettingsButtonTapped) {
			$0.alert = SettingsReducer.exportTokensAlert(for: $0)
		}
		await store.send(.alert(.presented(.exportSettings(includingTokens: true))))
		let exported = try SettingsBackup.decoded(from: #require(store.state.exportedSettings).data)
		#expect(exported.gitlabToken == "glpat-a")
		#expect(exported.githubToken == nil)
		#expect(exported.youtrackAuthToken == nil)
	}

	@Test("with no token that can be read, the export says so and offers only to go without")
	func nothingReadable() async throws {
		let store = TestStore(initialState: Self.state(unreadable: ["githubToken"])) {
			SettingsReducer()
		}
		await store.send(.exportSettingsButtonTapped) {
			$0.alert = SettingsReducer.exportTokensAlert(for: $0)
		}
		let alert = try #require(store.state.alert)
		#expect(alert.buttons.compactMap(\.action.action) == [.exportSettings(includingTokens: false)])
		#expect(Self.message(store.state).contains("could not be read: GitHub."))
		#expect(!Self.message(store.state).contains("plain text"))
	}

	@Test("nothing is said about left out tokens when all could be read")
	func allReadable() {
		#expect(!Self.message(Self.state(stored: ["githubToken": "ghp_a"], unreadable: [])).contains("Left out"))
	}
}
