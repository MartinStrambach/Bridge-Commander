import ComposableArchitecture
import Foundation
import Testing
@testable import Settings

@Suite("Pull request prompts")
struct PullRequestPromptsTests {
	private func filled(_ prompts: PullRequestPrompts, _ kinds: [PullRequestPrompts.Kind]) -> String {
		prompts.prompt(for: kinds) { "<\($0.rawValue)>" }
	}

	@Test("only what differs from the default is stored, and it reads back")
	func storage() {
		var prompts = PullRequestPrompts()
		#expect(prompts.rawValue == "{}")
		prompts.setText("/fix {url}", for: .failedPipeline)
		prompts.setText(PullRequestPrompts.Kind.conflicts.defaultText, for: .conflicts)
		#expect(prompts.texts == ["failedPipeline": "/fix {url}"])
		#expect(PullRequestPrompts(rawValue: prompts.rawValue) == prompts)

		prompts.reset(.failedPipeline)
		#expect(prompts == PullRequestPrompts())
	}

	@Test("an entry this version does not know is dropped")
	func unknownEntry() {
		let prompts = PullRequestPrompts(rawValue: #"{"someFutureEntry": "x", "conflicts": "/merge"}"#)
		#expect(prompts?.texts == ["conflicts": "/merge"])
		#expect(PullRequestPrompts(rawValue: "not json") == nil)
	}

	@Test("a blank text stays blank in its field and asks for the default")
	func blank() {
		var prompts = PullRequestPrompts()
		prompts.setText(" \n", for: .conflicts)
		#expect(prompts.text(for: .conflicts) == " \n")
		#expect(prompts.isEdited(.conflicts))
		#expect(prompts.customText(for: .conflicts) == nil)
		#expect(filled(prompts, [.conflicts]) == filled(PullRequestPrompts(), [.conflicts]))
	}

	@Test("every default names the PR and leaves no placeholder behind", arguments: PullRequestPrompts.Kind.allCases)
	func defaults(kind: PullRequestPrompts.Kind) {
		let prompt = filled(PullRequestPrompts(), [kind])
		#expect(prompt.contains("<url>"))
		#expect(!prompt.contains("{"))
		#expect(!PullRequestPrompts().canBeTooLong(for: [kind]))
	}

	@Test("braces that are no placeholder are left alone")
	func otherBraces() {
		var prompts = PullRequestPrompts()
		prompts.setText("keep {this} of {url}", for: .conflicts)
		#expect(filled(prompts, [.conflicts]) == "keep {this} of <url>")
	}

	@Test("asked for together, own prompts stand whole and the defaults are one")
	func together() {
		#expect(!PullRequestPrompts().canBeTooLong(for: PullRequestPrompts.Kind.manual))

		var prompts = PullRequestPrompts()
		prompts.setText("/fix-ci {pipeline}", for: .failedPipeline)
		let rest = filled(PullRequestPrompts(), [.conflicts, .unresolvedDiscussions])
		#expect(filled(prompts, PullRequestPrompts.Kind.manual) == rest + " After that: /fix-ci <pipeline>")

		prompts.setText("/merge", for: .conflicts)
		prompts.setText("/answer", for: .unresolvedDiscussions)
		#expect(
			filled(prompts, PullRequestPrompts.Kind.manual)
				== "/merge After that: /fix-ci <pipeline> After that: /answer"
		)
	}

	@Test("a long prompt is known to be one")
	func tooLong() {
		var prompts = PullRequestPrompts()
		prompts.setText(String(repeating: "word ", count: 250), for: .conflicts)
		#expect(prompts.canBeTooLong(for: [.conflicts]))
		#expect(!prompts.canBeTooLong(for: [.failedPipeline]))
	}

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
