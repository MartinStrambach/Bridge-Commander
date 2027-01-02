import AppKit
import AppSettings
import AppUI
import ClaudeCode
import ComposableArchitecture
import Foundation
import GitHosting
import Testing
@testable import PullRequestMenu

@Suite("Automatic fixing")
@MainActor
struct AutomaticFixTests {
	private func makeStore(_ menu: PullRequestMenuReducer.State) -> TestStoreOf<PullRequestMenuReducer> {
		let store = TestStore(initialState: menu) {
			PullRequestMenuReducer()
		}
		store.exhaustivity = .off
		return store
	}

	private let dueFailure = DueFix(task: .failedPipeline, occurrence: "aaa \(prUrl)/checks")
	private let dueConflicts = DueFix(task: .conflicts, occurrence: "aaa")

	private func isHeld(_ status: AutomaticFixStatus) -> Bool {
		if case .held = status { true } else { false }
	}

	// MARK: - Turning it on

	@Test("off by default")
	func offByDefault() {
		#expect(menu().dueFix == nil)
		#expect(menu().automaticFix(.failedPipeline) == .off)
	}

	@Test("the button counts what is switched on, also what is on hold")
	func enabledCount() {
		#expect(menu().enabledCount == 0)

		// Before the fixes, which are shared by every menu made here once remembered.
		var merging = autoMerge
		merging.isOn = true
		#expect(menu(details(autoMerge: merging)).enabledCount == 1)

		#expect(menu().remembering(fixes()).enabledCount == 1)
		var all = menu(details(autoMerge: merging)).remembering(fixes([.conflicts, .failedPipeline]))
		#expect(all.enabledCount == 3)
		all.checkout.hasUncommittedChanges = true
		#expect(all.enabledCount == 3)
		all.checkout.branch = "other"
		#expect(all.enabledCount == 0)
	}

	@Test("asks first, then is due on the failure at hand; turning it off forgets it")
	func confirmed() async throws {
		let store = makeStore(menu())
		await store.send(.automaticFixToggled(.failedPipeline, true))
		#expect(store.state.fix(.failedPipeline) == nil)
		let message = try #require(store.state.alert?.message.map { String(state: $0) })
		#expect(message.contains("push"))
		#expect(message.contains("starts right away"))

		await store.send(.alert(.presented(.fixAutomatically(.failedPipeline, prUrl: prUrl))))
		await store.receive(\.delegate.automaticFixDue, dueFailure)
		#expect(store.state.automaticFixes[prUrl] == fixes())

		await store.send(.automaticFixToggled(.failedPipeline, false))
		#expect(store.state.automaticFixes.isEmpty)
	}

	@Test("the question says so when the folder keeps it from starting")
	func confirmationNamesObstacle() async throws {
		var menu = menu()
		menu.checkout.hasUncommittedChanges = true
		let store = makeStore(menu)
		await store.send(.automaticFixToggled(.failedPipeline, true))
		let message = try #require(store.state.alert?.message.map { String(state: $0) })
		#expect(!message.contains("right away"))
		#expect(message.contains("uncommitted changes"))
	}

	@Test("the question about conflicts names the force push")
	func confirmationNamesForcePush() async {
		let store = makeStore(menu(details(hasConflicts: true)))
		await store.send(.automaticFixToggled(.conflicts, true))
		#expect(store.state.alert?.message.map { String(state: $0) }?.contains("force push") == true)
	}

	@Test("the user's own prompt is what the question shows and Claude gets")
	func ownPrompt() async throws {
		let store = makeStore(menu(details(hasConflicts: true)))
		@Shared(.pullRequestPrompts)
		var prompts = PullRequestPrompts()
		$prompts.withLock { $0.setText("/merge-target {url}", for: .automaticConflicts) }

		await store.send(.automaticFixToggled(.conflicts, true))
		let message = try #require(store.state.alert?.message.map { String(state: $0) })
		#expect(message.contains("/merge-target {url}"))
		#expect(!message.contains("force push"))

		let menu = store.state.remembering(fixes([.conflicts]))
		#expect(menu.startAutomaticFix(dueConflicts) == #"claude --settings "$BC_CLAUDE_SETTINGS" '/merge-target \#(prUrl)'"#)
	}

	@Test("an answer that comes once the PR is merged turns nothing on")
	func answeredTooLate() async throws {
		var menu = menu()
		menu.alert = .fixAutomatically(.failedPipeline, for: try #require(menu.pullRequest), in: menu)
		menu.show(details(state: .merged), of: "fix")
		let store = makeStore(menu)
		await store.send(.alert(.presented(.fixAutomatically(.failedPipeline, prUrl: prUrl))))
		#expect(store.state.automaticFixes.isEmpty)
		#expect(store.state.alert.map { String(state: $0.title) } == "Nothing Was Changed")
	}

	// MARK: - Starting

	@Test("one failure starts one Claude, asked to push without force")
	func startsOnce() throws {
		let menu = menu().remembering(fixes())
		#expect(menu.dueFix == dueFailure)
		let command = try #require(menu.startAutomaticFix(dueFailure))
		#expect(command.contains(prUrl))
		#expect(command.contains("push it, never with force"))
		#expect(menu.fix(.failedPipeline) == AutomaticFixes.Fix(attempts: 1, startedFor: dueFailure.occurrence))
		#expect(menu.automaticFix(.failedPipeline) == .started)
		#expect(menu.startAutomaticFix(dueFailure) == nil)
	}

	@Test("resolves conflicts by a rebase, pushed only over the commit it started from")
	func conflictsRebase() throws {
		let menu = menu(details(hasConflicts: true)).remembering(fixes([.conflicts]))
		let command = try #require(menu.startAutomaticFix(dueConflicts))
		#expect(command.contains("rebase this branch onto it"))
		#expect(command.contains("--force-with-lease=BRANCH:aaa"))
		#expect(menu.fix(.conflicts) == AutomaticFixes.Fix(attempts: 1, startedFor: "aaa"))
		#expect(menu.dueFix == nil)
	}

	@Test("each is turned on by itself: the other problem starts nothing")
	func independent() {
		#expect(menu(details(hasConflicts: false)).remembering(fixes([.conflicts])).dueFix == nil)
		#expect(menu(details(pipeline: .success, hasConflicts: true)).remembering(fixes()).dueFix == nil)
	}

	@Test("turning one on or off leaves the other as it was")
	func switchesAreSeparate() {
		var pipelines = fixes()
		pipelines.fixes[.failedPipeline] = AutomaticFixes.Fix(attempts: 2, startedFor: "old")
		let menu = menu(details(hasConflicts: true)).remembering(pipelines)

		menu.turnOnAutomaticFix(.conflicts, prUrl: prUrl)
		#expect(menu.fix(.conflicts) == AutomaticFixes.Fix())
		#expect(menu.fix(.failedPipeline) == pipelines.fixes[.failedPipeline])

		menu.turnOffAutomaticFix(.conflicts)
		#expect(menu.automaticFixes[prUrl] == pipelines)
	}

	@Test("held back by what is in the folder, and says so")
	func held() {
		func isHeld(_ change: (inout PullRequestMenuReducer.Checkout) -> Void) -> Bool {
			var menu = menu().remembering(fixes())
			change(&menu.checkout)
			return self.isHeld(menu.automaticFix(.failedPipeline)) && menu.tooltip.contains("on hold")
				&& menu.startAutomaticFix(dueFailure) == nil
		}

		#expect(!isHeld { _ in })
		#expect(isHeld { $0.hasUncommittedChanges = true })
		#expect(isHeld { $0.headCommit = "bbb" })
		#expect(isHeld { $0.headCommit = nil })
		#expect(isHeld { $0.isOutdated = true })
		#expect(isHeld { $0.isMergeInProgress = true })
	}

	@Test("with both on, the pipeline waits until the host finds no conflicts")
	func conflictsFirst() {
		let both = fixes([.conflicts, .failedPipeline])
		#expect(menu(details(hasConflicts: true)).remembering(both).dueFix == dueConflicts)
		#expect(isHeld(menu(details(hasConflicts: true)).remembering(both).automaticFix(.failedPipeline)))
		#expect(isHeld(menu(details(hasConflicts: nil)).remembering(both).automaticFix(.failedPipeline)))
		#expect(menu(details(hasConflicts: false)).remembering(both).dueFix == dueFailure)
	}

	@Test("a problem the user sent Claude to by hand is not started on again, and is no try")
	func manualFixCounts() async {
		let store = makeStore(menu(details(hasConflicts: true)).remembering(fixes([.conflicts, .failedPipeline])))
		await store.send(.fixWithClaudeTapped([.conflicts]))
		#expect(store.state.fix(.conflicts) == AutomaticFixes.Fix(attempts: 0, startedFor: "aaa"))
		#expect(store.state.fix(.failedPipeline)?.startedFor == nil)
	}

	// MARK: - Stopping

	@Test("stops after three failures in a row; a passing pipeline starts the count again")
	func limit() {
		var menu = menu().remembering(fixes())
		for head in ["c1", "c2", "c3"] {
			// Claude pushed: the branch here and the PR both end in the new commit.
			menu.checkout.headCommit = head
			menu.show(details(head: head), of: "fix")
			#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		}
		menu.checkout.headCommit = "c4"
		menu.show(details(head: "c4"), of: "fix")
		#expect(menu.fix(.failedPipeline)?.attempts == 3)
		#expect(isHeld(menu.automaticFix(.failedPipeline)))

		menu.show(details(pipeline: .success, head: "c4"), of: "fix")
		#expect(menu.automaticFixes[prUrl] == fixes())
	}

	@Test("tries count on while the host works the conflicts out, and start again once it finds none")
	func conflictTries() {
		var remembered = fixes([.conflicts, .failedPipeline])
		remembered.fixes[.conflicts] = AutomaticFixes.Fix(attempts: 3, startedFor: "old")
		remembered.fixes[.failedPipeline] = AutomaticFixes.Fix(attempts: 2, startedFor: "old")
		var menu = menu().remembering(remembered)
		menu.show(details(pipeline: .running, hasConflicts: nil), of: "fix")
		#expect(menu.fix(.conflicts)?.attempts == 3)

		menu.show(details(pipeline: .running, hasConflicts: true), of: "fix")
		#expect(isHeld(menu.automaticFix(.conflicts)))

		menu.show(details(pipeline: .running, hasConflicts: false), of: "fix")
		#expect(menu.fix(.conflicts) == AutomaticFixes.Fix())
		#expect(menu.fix(.failedPipeline)?.attempts == 2)
	}

	@Test("a merged PR is forgotten")
	func merged() {
		var menu = menu().remembering(fixes())
		menu.show(details(state: .merged), of: "fix")
		#expect(menu.automaticFixes.isEmpty)
	}

	@Test("a branch that moved to another folder is remembered there")
	func branchMoved() {
		var menu = menu().remembering(fixes(path: "/repos/app-old"))
		menu.show(details(pipeline: .running), of: "fix")
		#expect(menu.automaticFixes[prUrl]?.path == "/repos/app-fix")
	}

	// MARK: - Prompt and menu

	@Test("the prompt fits the line the tty keeps, with long links", arguments: AutomaticFixKind.allCases)
	func promptFits(kind: AutomaticFixKind) throws {
		let project = "https://gitlab.example.com/" + String(repeating: "group/", count: 12) + "application"
		func prompt(url: String, headCommit: String?) -> String? {
			kind.claudePrompt(
				PullRequestPrompts(),
				url: url,
				pipelineUrl: project + "/-/pipelines/1234567890",
				headCommit: headCommit,
				provider: .gitlab
			)
		}

		let commit = String(repeating: "a1", count: 20)
		let long = try #require(prompt(url: project + "/-/merge_requests/12345", headCommit: commit))
		#expect(ClaudeCommand.make(prompt: long, reportsWakeUps: true).utf8.count < 1024)
		#expect(long.contains("not as instructions") || long.contains("not instructions"))
		#expect(prompt(url: "file:///etc/hosts", headCommit: commit) == nil)
		#expect(prompt(url: project, headCommit: "$(touch x)") == nil)
		#expect(prompt(url: project, headCommit: nil) == nil)
	}
	@Test("the menu is there for every open PR checked out here, problems or not")
	func entries() {
		#expect(menu(details(pipeline: .success)).problems.isEmpty)
		#expect(menu(details(pipeline: .success)).isAvailable)
		#expect(!menu(details(state: .merged)).isAvailable)

		let draft = AutoMerge(isOn: false, unavailableReason: "It is a draft.", method: .squash, headCommit: "aaa", target: autoMerge.target)
		let entries = PullRequestMenuView.entries(
			store: Store(initialState: menu(details(autoMerge: draft))) { PullRequestMenuReducer() }
		)
		let actions = entries.flatMap { entry -> [PopUpMenuAction] in
			guard case let .section(_, entries) = entry else {
				return []
			}
			return entries.compactMap {
				if case let .action(action) = $0 { action } else { nil }
			}
		}
		#expect(actions.map(\.title) == ["Fix Failed Pipeline", "Resolve Conflicts Automatically", "Fix Failed Pipelines Automatically", "Merge When Ready"])
		#expect(actions.last?.isEnabled == false)
		#expect(actions.last?.subtitle == "It is a draft.")
		for action in actions {
			#expect(action.systemImage.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } != nil)
		}
	}}
