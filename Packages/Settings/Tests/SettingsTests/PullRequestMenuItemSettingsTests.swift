import AppSettings
import ComposableArchitecture
import Foundation
import Testing
@testable import Settings

@Suite("Pull request menu items in Settings")
struct PullRequestMenuItemSettingsTests {
	private let review = PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review {url}")

	@Test("a backup replaces what is hidden, adds its commands and names the ones it brings")
	@MainActor
	func backup() throws {
		let mine = PullRequestCommand(id: UUID(1), title: "Mine", prompt: "/mine")
		var state = SettingsReducer.State()
		state.$pullRequestMenuItems.withLock {
			$0.hiddenEntries = [.fixAll]
			$0.commands = [review, mine]
		}
		var backup = SettingsBackup(state: state, includesTokens: false, exportedAt: Date(timeIntervalSince1970: 0))
		#expect(backup.commandsChanged(from: state).isEmpty)

		let changed = PullRequestCommand(id: review.id, title: "Review", prompt: "/other {url}")
		let added = PullRequestCommand(id: UUID(2), title: "Added", prompt: "/added")
		backup.pullRequestHiddenEntries = ["mergeWhenReady", "someFutureEntry"]
		backup.pullRequestCommands = [changed, added]
		backup = try SettingsBackup.decoded(from: backup.encoded())
		#expect(backup.commandsChanged(from: state) == [
			"Pull request command “Review”: /other {url}",
			"Pull request command “Added”: /added",
		])

		backup.apply(to: &state)
		#expect(state.pullRequestMenuItems.hiddenEntries == [.mergeWhenReady])
		#expect(state.pullRequestMenuItems.commands == [changed, mine, added])

		SettingsBackup().apply(to: &state)
		#expect(state.pullRequestMenuItems.hiddenEntries == [.mergeWhenReady])
		#expect(state.pullRequestMenuItems.commands == [changed, mine, added])
	}

	@Test("an unfinished command in a backup replaces nothing; one without a name is still named in the question")
	@MainActor
	func unfinishedBackup() throws {
		var state = SettingsReducer.State()
		state.$pullRequestMenuItems.withLock { $0.commands = [review] }
		let unnamed = PullRequestCommand(id: UUID(3), prompt: "/unnamed")
		var backup = SettingsBackup()
		backup.pullRequestCommands = [PullRequestCommand(id: review.id), unnamed, PullRequestCommand(id: UUID(4))]
		#expect(backup.commandsChanged(from: state) == ["Pull request command without a name: /unnamed"])

		backup.apply(to: &state)
		#expect(state.pullRequestMenuItems.commands == [review, unnamed, PullRequestCommand(id: UUID(4))])
	}

	@Test("the question before an import names the triggers a command comes with")
	@MainActor
	func triggerInBackup() {
		var state = SettingsReducer.State()
		state.$pullRequestMenuItems.withLock { $0.commands = [review] }
		var triggered = review
		triggered.triggers = PullRequestTriggers([.ready, .approved, .passedPipeline], [.conflicts])
		var backup = SettingsBackup()
		backup.pullRequestCommands = [triggered]
		#expect(backup.commandsChanged(from: state) == [
			"Pull request command “Review”, by itself when its pipeline passed, it is approved and it is ready for review, or it has conflicts: /review {url}",
		])
		backup.apply(to: &state)
		#expect(state.pullRequestMenuItems.commands == [triggered])
	}

	@Test("a command moved with the buttons changes places, and the order is stored")
	@MainActor
	func order() async {
		let second = PullRequestCommand(id: UUID(1), title: "Second", prompt: "/second")
		let third = PullRequestCommand(id: UUID(2), title: "Third", prompt: "/third")
		var items = PullRequestMenuItems()
		items.commands = [review, second, third]

		let initialState = SettingsReducer.State()
		initialState.$pullRequestMenuItems.withLock { $0 = items }
		let store = TestStore(initialState: initialState) {
			SettingsReducer()
		}
		await store.send(.movePullRequestCommandButtonTapped(third.id, .up)) {
			$0.$pullRequestMenuItems.withLock { $0.commands = [review, third, second] }
		}
		await store.send(.movePullRequestCommandButtonTapped(review.id, .down)) {
			$0.$pullRequestMenuItems.withLock { $0.commands = [third, review, second] }
		}
		let stored = store.state.pullRequestMenuItems
		#expect(PullRequestMenuItems(rawValue: stored.rawValue)?.completeCommands == [third, review, second])
	}

	@Test("edited in Settings; removing a command asks first when it has a prompt")
	@MainActor
	func reducer() async {
		let store = TestStore(initialState: SettingsReducer.State()) {
			SettingsReducer()
		} withDependencies: {
			$0.uuid = .incrementing
		}
		await store.send(.setPullRequestMenuEntryShown(.conflicts, false)) {
			$0.$pullRequestMenuItems.withLock { $0.hiddenEntries = [.conflicts] }
		}
		await store.send(.setPullRequestMenuEntryShown(.conflicts, true)) {
			$0.$pullRequestMenuItems.withLock { $0.hiddenEntries = [] }
		}

		await store.send(.addPullRequestCommandButtonTapped) {
			$0.$pullRequestMenuItems.withLock { $0.commands = [PullRequestCommand(id: UUID(0))] }
		}
		await store.send(.removePullRequestCommandButtonTapped(UUID(0))) {
			$0.$pullRequestMenuItems.withLock { $0.commands = [] }
		}

		await store.send(.addPullRequestCommandButtonTapped) {
			$0.$pullRequestMenuItems.withLock { $0.commands = [PullRequestCommand(id: UUID(1))] }
		}
		await store.send(.setPullRequestCommandTitle(UUID(1), "Review")) {
			$0.$pullRequestMenuItems.withLock { $0.commands[id: UUID(1)]?.title = "Review" }
		}
		await store.send(.setPullRequestCommandPrompt(UUID(1), "/review")) {
			$0.$pullRequestMenuItems.withLock { $0.commands[id: UUID(1)]?.prompt = "/review" }
		}
		for (trigger, index, expected) in [
			(.approved, nil, PullRequestTriggers([.approved])),
			(.ready, 0, PullRequestTriggers([.approved, .ready])),
			(.conflicts, nil, PullRequestTriggers([.approved, .ready], [.conflicts])),
		] as [(PullRequestTrigger, Int?, PullRequestTriggers)] {
			await store.send(.addPullRequestCommandTrigger(UUID(1), trigger, toAlternativeAt: index)) {
				$0.$pullRequestMenuItems.withLock { $0.commands[id: UUID(1)]?.triggers = expected }
			}
		}
		await store.send(.removePullRequestCommandTrigger(UUID(1), .ready, fromAlternativeAt: 0)) {
			$0.$pullRequestMenuItems.withLock {
				$0.commands[id: UUID(1)]?.triggers = PullRequestTriggers([.approved], [.conflicts])
			}
		}
		await store.send(.removePullRequestCommandTrigger(UUID(1), .conflicts, fromAlternativeAt: 1)) {
			$0.$pullRequestMenuItems.withLock { $0.commands[id: UUID(1)]?.triggers = PullRequestTriggers([.approved]) }
		}
		await store.send(.removePullRequestCommandButtonTapped(UUID(1))) {
			$0.alert = SettingsReducer.removePullRequestCommandAlert(
				PullRequestCommand(id: UUID(1), title: "Review", prompt: "/review", triggers: PullRequestTriggers([.approved]))
			)
		}
		await store.send(.alert(.presented(.confirmRemovePullRequestCommand(UUID(1))))) {
			$0.alert = nil
			$0.$pullRequestMenuItems.withLock { $0.commands = [] }
		}
	}
}
