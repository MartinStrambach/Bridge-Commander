import ComposableArchitecture
import Foundation
import Testing
@testable import Settings

@Suite("Pull request menu items")
struct PullRequestMenuItemsTests {
	private let review = PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review {url}")

	@Test("hidden entries and commands read back; what this version does not know is dropped")
	func storage() {
		var items = PullRequestMenuItems()
		items.hiddenEntries = [.fixAll, .conflicts]
		items.commands = [review]
		#expect(PullRequestMenuItems(rawValue: items.rawValue) == items)
		#expect(items.hiddenEntryNames == ["conflicts", "fixAll"])

		let newer = PullRequestMenuItems(rawValue: #"{"hidden": ["someFutureEntry", "fixAll"], "more": 1}"#)
		#expect(newer?.hiddenEntries == [.fixAll])
		#expect(newer?.commands.isEmpty == true)
		#expect(PullRequestMenuItems(rawValue: "not json") == nil)
	}

	@Test("a repeated id keeps the first command")
	func repeatedId() {
		let items = PullRequestMenuItems(
			hiddenEntryNames: [],
			commands: [review, PullRequestCommand(id: review.id, title: "Other", prompt: "x")]
		)
		#expect(items.commands == [review])
	}

	@Test("a command needs a name and a prompt, and its name is one line")
	func completeness() {
		#expect(review.isComplete)
		#expect(!PullRequestCommand(id: UUID(1), title: " ", prompt: "x").isComplete)
		#expect(!PullRequestCommand(id: UUID(1), title: "x", prompt: "\n").isComplete)
		#expect(PullRequestCommand(id: UUID(1), title: " Two\nlines ", prompt: "x").menuTitle == "Two lines")
	}

	@Test("a command's placeholders are filled in, and a long one is known to be one")
	func prompt() {
		let command = PullRequestCommand(id: UUID(1), title: "x", prompt: " look at {url} {pipeline} with {tool}\n")
		#expect(command.prompt { $0 == .pipeline ? nil : "<\($0.rawValue)>" } == "look at <url> with <tool>")
		#expect(!command.canBeTooLong)
		#expect(PullRequestCommand(id: UUID(1), title: "x", prompt: String(repeating: "word ", count: 250)).canBeTooLong)
	}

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

	@Test("a command stored without one of its texts does not take the rest with it")
	func missingText() {
		let items = PullRequestMenuItems(
			rawValue: #"{"hidden": ["fixAll"], "commands": [{"id": "00000000-0000-0000-0000-000000000000", "title": "Review"}]}"#
		)
		#expect(items?.hiddenEntries == [.fixAll])
		#expect(items?.commands == [PullRequestCommand(id: UUID(0), title: "Review")])
	}

	@Test("a command's triggers read back in a fixed order; one this version does not know leaves it run by hand")
	func trigger() {
		var items = PullRequestMenuItems()
		items.commands = [PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review", triggers: PullRequestTriggers([.approved, .passedPipeline]))]
		#expect(PullRequestMenuItems(rawValue: items.rawValue) == items)

		#expect(items.rawValue.contains(#"["passedPipeline","approved"]"#))

		let newer = items.rawValue.replacingOccurrences(of: #""approved""#, with: #""someFutureTrigger""#)
		#expect(PullRequestMenuItems(rawValue: newer)?.commands == [
			PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review"),
		])
	}

	@Test("only the alternative with an unknown trigger is left out, and another shape leaves none")
	func unknownTriggers() {
		func triggers(_ json: String) -> PullRequestTriggers? {
			PullRequestMenuItems(
				rawValue: #"{"commands": [{"id": "00000000-0000-0000-0000-000000000000", "triggers": \#(json)}]}"#
			)?.commands.first?.triggers
		}
		#expect(triggers(#"[["approved", "someFutureTrigger"], ["conflicts"], []]"#) == PullRequestTriggers([.conflicts]))
		#expect(triggers(#"["approved"]"#)?.isEmpty == true)
	}

	@Test("conditions are named together, and only ones that can be met together are offered")
	func conditions() {
		#expect(Set<PullRequestTrigger>([.approved]).condition == "it is approved")
		#expect(Set<PullRequestTrigger>([.approved, .conflicts]).condition == "it has conflicts and it is approved")
		#expect(Set<PullRequestTrigger>().addable == PullRequestTrigger.allCases)
		#expect(Set<PullRequestTrigger>([.ready, .passedPipeline]).addable == [
			.conflicts, .unresolvedDiscussions, .changesRequested, .approved,
		])
		#expect(PullRequestTriggers([.conflicts], [.failedPipeline]).condition == "it has conflicts or its pipeline failed")
		#expect(PullRequestTriggers([.conflicts], [.approved, .ready]).condition
			== "it has conflicts, or it is approved and it is ready for review")
		#expect(!PullRequestTriggers([.conflicts], [.approved, .ready]).addable.contains(.conflicts))
		#expect(PullRequestTriggers([.conflicts], [.approved, .ready]).addable.contains(.draft))
		for trigger in PullRequestTrigger.allCases {
			#expect(trigger.opposite.map { $0.opposite == trigger } ?? true)
		}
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

	@Test("a command changes places with its neighbour, stays put at the ends, and the order is stored")
	@MainActor
	func order() async {
		let second = PullRequestCommand(id: UUID(1), title: "Second", prompt: "/second")
		let third = PullRequestCommand(id: UUID(2), title: "Third", prompt: "/third")
		var items = PullRequestMenuItems()
		items.commands = [review, second, third]
		#expect(!items.canMoveCommand(review.id, .up))
		#expect(items.canMoveCommand(review.id, .down))
		#expect(!items.canMoveCommand(third.id, .down))
		#expect(!items.canMoveCommand(UUID(9), .up))

		items.moveCommand(review.id, .up)
		items.moveCommand(third.id, .down)
		items.moveCommand(UUID(9), .down)
		#expect(items.commands == [review, second, third])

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
