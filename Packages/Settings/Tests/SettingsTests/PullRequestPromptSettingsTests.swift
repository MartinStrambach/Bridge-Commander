import AppSettings
import ComposableArchitecture
import Foundation
import Testing
@testable import Settings

@Suite("Pull request prompts in Settings")
struct PullRequestPromptSettingsTests {
	@Test("a backup carries them, and its confirmation shows the ones it changes")
	@MainActor
	func backup() throws {
		var state = SettingsReducer.State()
		state.$pullRequestPrompts.withLock {
			$0.setText("/same", for: .conflicts)
			$0.setText("/mine", for: .failedPipeline)
		}
		var backup = SettingsBackup(state: state, includesTokens: false, exportedAt: Date(timeIntervalSince1970: 0))
		#expect(backup.pullRequestPrompts == ["conflicts": "/same", "failedPipeline": "/mine"])
		#expect(backup.commandsChanged(from: state).isEmpty)

		backup.pullRequestPrompts = ["conflicts": "/same", "automaticConflicts": "/theirs"]
		backup = try SettingsBackup.decoded(from: backup.encoded())
		#expect(backup.commandsChanged(from: state) == [
			"Prompt for “Fix Failed Pipeline”: the default, in place of yours",
			"Prompt for “Resolve Conflicts Automatically”: /theirs",
		])

		backup.apply(to: &state)
		#expect(state.pullRequestPrompts.texts == ["conflicts": "/same", "automaticConflicts": "/theirs"])
	}

	@Test("edited and reset in Settings")
	@MainActor
	func reducer() async {
		let store = TestStore(initialState: SettingsReducer.State()) {
			SettingsReducer()
		}
		await store.send(.setPullRequestPrompt(.conflicts, "/merge")) {
			$0.$pullRequestPrompts.withLock { $0.setText("/merge", for: .conflicts) }
		}
		await store.send(.resetPullRequestPromptButtonTapped(.conflicts)) {
			$0.$pullRequestPrompts.withLock { $0 = PullRequestPrompts() }
		}
	}
}
