import AppSettings
import AppUI
import ComposableArchitecture
import Foundation
import GitHosting
import Testing
@testable import PullRequestMenu

// The entries the user hid, and the ones they added.
@Suite("Menu items")
@MainActor
struct MenuItemsTests {
	private let review = PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review {url} {pipeline} {commit} {tool}")

	private func menu(
		_ details: PullRequestDetails,
		hidden: Set<PullRequestMenuItems.DefaultEntry> = [],
		commands: IdentifiedArrayOf<PullRequestCommand> = []
	) -> PullRequestMenuReducer.State {
		@Shared(.pullRequestMenuItems)
		var items = PullRequestMenuItems()
		$items.withLock {
			$0.hiddenEntries = hidden
			$0.commands = commands
		}
		return PullRequestMenuTests.menu(details)
	}

	/// Section titles in brackets, each followed by its entries.
	private func titles(_ state: PullRequestMenuReducer.State) -> [String] {
		PullRequestMenuView.entries(store: Store(initialState: state) { PullRequestMenuReducer() }).flatMap { entry in
			guard case let .section(title, entries) = entry else {
				return [String]()
			}
			return ["[\(title)]"] + entries.compactMap {
				if case let .action(action) = $0 { action.title } else { nil }
			}
		}
	}

	@Test("hidden entries are left out, and Fix All asks only for the ones shown")
	func hidden() {
		let details = details(hasConflicts: true, discussions: 1)
		#expect(titles(menu(details, hidden: [.conflicts, .automaticConflicts, .mergeWhenReady])) == [
			"[Fix with Claude]",
			"Fix Failed Pipeline",
			"Address 1 Unresolved Discussion",
			"Fix All",
			"Fix Failed Pipelines Automatically",
		])
		#expect(!titles(menu(details, hidden: [.fixAll])).contains("Fix All"))
		#expect(!titles(menu(details, hidden: [.conflicts, .failedPipeline])).contains("Fix All"))
	}

	@Test("commands stand in a section of their own, without the unfinished ones")
	func commands() {
		let unfinished = PullRequestCommand(id: UUID(1), title: "Unfinished")
		let hidden = Set(PullRequestMenuItems.DefaultEntry.allCases)
		#expect(titles(menu(details(), hidden: hidden, commands: [review, unfinished])) == ["[Your Commands]", "Review"])
	}

	@Test("the tooltip names only what the menu offers")
	func tooltip() {
		#expect(menu(details()).tooltip == "Fix with Claude or merge when ready")
		let all = Set(PullRequestMenuItems.DefaultEntry.allCases)
		#expect(menu(details(), hidden: all, commands: [review]).tooltip == "Run your commands")
	}

	@Test("a menu with nothing left in it is not there")
	func nothingLeft() {
		let all = Set(PullRequestMenuItems.DefaultEntry.allCases)
		#expect(!menu(details(), hidden: all).isAvailable)
		#expect(menu(details(), hidden: all, commands: [review]).isAvailable)
		#expect(menu(details(), hidden: all.subtracting([.failedPipeline])).isAvailable)
		#expect(!menu(details(pipeline: .success), hidden: all.subtracting([.failedPipeline])).isAvailable)
		#expect(!menu(details(autoMerge: nil), hidden: all.subtracting([.mergeWhenReady])).isAvailable)
	}

	@Test("what is on for the PR stays in its menu though hidden, and goes once turned off")
	func hiddenButOn() async {
		let all = Set(PullRequestMenuItems.DefaultEntry.allCases)
		var merging = autoMerge
		merging.isOn = true
		#expect(titles(menu(details(autoMerge: merging), hidden: all)) == ["[Merge]", "Merge When Ready"])

		let fixing = menu(details(), hidden: all).remembering(fixes())
		#expect(titles(fixing) == ["[Fix with Claude]", "Fix Failed Pipelines Automatically"])
		let store = TestStore(initialState: fixing) { PullRequestMenuReducer() }
		store.exhaustivity = .off
		await store.send(.automaticFixToggled(.failedPipeline, false))
		#expect(!store.state.isAvailable)
	}

	@Test("a hidden menu still forgets the tries once the pipeline passes")
	func hiddenStillCounts() {
		var state = menu(details(), hidden: Set(PullRequestMenuItems.DefaultEntry.allCases)).remembering(fixes())
		state.$automaticFixes.withLock { $0[prUrl]?.fixes[.failedPipeline]?.attempts = 2 }
		state.show(details(pipeline: .success), of: "fix")
		#expect(state.fix(.failedPipeline)?.attempts == 0)
	}

	@Test("a command starts Claude with its prompt, whatever state the pipeline is in")
	func runsCommand() async {
		let store = TestStore(initialState: menu(details(pipeline: .success), commands: [review])) {
			PullRequestMenuReducer()
		}
		await store.send(.commandTapped(review.id))
		await store.receive(\.delegate.claudeRequested, "claude '/review \(prUrl) \(prUrl)/checks aaa gh'")
	}

	@Test("a command does nothing once it is removed, or the PR merged, or for an address that is no web link")
	func runsNothing() async {
		let merged = TestStore(initialState: menu(details(state: .merged), commands: [review])) { PullRequestMenuReducer() }
		await merged.send(.commandTapped(review.id))
		let noLink = TestStore(initialState: menu(details(url: "file:///etc/hosts"), commands: [review])) { PullRequestMenuReducer() }
		await noLink.send(.commandTapped(review.id))
		let removed = TestStore(initialState: menu(details())) { PullRequestMenuReducer() }
		await removed.send(.commandTapped(review.id))
	}
}
