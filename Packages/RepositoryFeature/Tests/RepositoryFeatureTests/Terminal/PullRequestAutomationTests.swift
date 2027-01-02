import AppSettings
import CloneRepositoryFeature
import ComposableArchitecture
import Foundation
import GitActionsMenu
import GitCore
import GitHosting
@_spi(Internals) import Sharing
import TerminalFeature
import Testing
import ToolsIntegration
@testable import PullRequestMenu
@testable import RepositoryFeature

private let prUrl = "https://github.com/owner/app/pull/7"

private let autoMerge = AutoMerge(
	isOn: false,
	method: .squash,
	headCommit: "aaa",
	target: .gitHub(owner: "owner", pullRequestId: "PR_1")
)

private func fixes(
	_ tasks: Set<AutomaticTask> = [.failedPipeline],
	repositoryPath: String = "/repos/app",
	path: String = "/repos/app-fix"
) -> AutomaticFixes {
	AutomaticFixes(
		repositoryPath: repositoryPath,
		path: path,
		fixes: Dictionary(uniqueKeysWithValues: tasks.map { ($0, AutomaticFixes.Fix()) })
	)
}

private let newFixes = fixes()

/// A clean checkout of a PR whose checks have failed.
@MainActor
private func failedRow() -> RepositoryRowReducer.State {
	var row = RepositoryRowReducer.State(path: "/repos/app-fix", name: "app-fix", branchName: "fix", isWorktree: true, repositoryPath: "/repos/app")
	row.headCommit = "aaa"
	row.showPullRequest(details())
	return row
}

/// What `git status` prints for the folder with nothing changed in it.
private func clean(at head: String = "aaa") -> String {
	"# branch.oid \(head)\n# branch.head fix\n# branch.upstream origin/fix\n# branch.ab +0 -0"
}

private func details(
	state: PullRequestState = .ready,
	pipeline: PipelineState = .failed,
	hasConflicts: Bool? = nil,
	head: String = "aaa"
) -> PullRequestDetails {
	PullRequestDetails(
		url: prUrl,
		state: state,
		provider: .github,
		pipeline: PipelineStatus(state: pipeline, url: prUrl + "/checks"),
		hasConflicts: hasConflicts,
		headCommit: head,
		autoMerge: autoMerge
	)
}

@Suite("Automatic fixing")
@MainActor
struct AutomaticFixTests {
	/// `folder` is what `git status` prints there, nil when it fails.
	private func makeStore(
		_ row: RepositoryRowReducer.State,
		sessions: IdentifiedArrayOf<TerminalSession> = [],
		terminalLayout: TerminalLayoutReducer.State? = nil,
		folder: LockIsolated<String?> = LockIsolated(clean()),
		blockedSessions: LockIsolated<[UUID]> = LockIsolated([]),
		now: LockIsolated<Date> = LockIsolated(.now),
		removedNotifications: LockIsolated<[UUID]> = LockIsolated([])
	) -> TestStoreOf<RepositoryListReducer> {
		var state = RepositoryListReducer.State()
		state.repositoryGroups = [
			RepoGroupReducer.State(
				id: "/repos/app",
				isCollapsed: false,
				header: RepositoryRowReducer.State(path: "/repos/app", name: "app", branchName: "main"),
				worktrees: [row],
				settings: RepoGroupSettings()
			),
		]
		state.terminalSessions = sessions
		state.terminalLayout = terminalLayout
		// `IdleAutomaticTabTests` is about that.
		state.$automaticTabCloseDelay.withLock { $0 = .never }
		let store = TestStore(initialState: state) {
			RepositoryListReducer()
		} withDependencies: {
			$0[GitClient.self].getOriginRemote = { _ in nil }
			$0[GitClient.self].getCurrentBranch = { _ in
				GitPorcelainStatus(parsing: folder.value ?? "", didSucceed: folder.value != nil)
			}
			$0[ClaudePaneClient.self].isBlockedOnDialog = { ids in
				ids.contains { blockedSessions.value.contains($0) }
			}
			$0[TerminalNotificationClient.self].isAppActive = { false }
			$0[TerminalNotificationClient.self].post = { _ in }
			$0[TerminalNotificationClient.self].remove = { id in removedNotifications.withValue { $0.append(id) } }
			$0.continuousClock = ImmediateClock()
			$0.date = DateGenerator { now.value }
		}
		store.exhaustivity = .off
		return store
	}

	private func rowAction(_ action: RepositoryRowReducer.Action) -> RepositoryListReducer.Action {
		.repositoryGroups(.element(id: "/repos/app", action: .worktrees(.element(id: "/repos/app-fix", action: action))))
	}

	private func fetch(_ details: PullRequestDetails, _ store: TestStoreOf<RepositoryListReducer>) async {
		await store.send(rowAction(.didFetchPullRequest(details, branch: "fix")))
		await settle(store)
	}

	/// Lets the folder be read and the panes be asked, which a start waits for.
	private func settle(_ store: TestStoreOf<RepositoryListReducer>) async {
		await store.finish()
		await store.skipReceivedActions(strict: false)
	}

	private func turnedOn(_ fixes: AutomaticFixes = newFixes) -> RepositoryRowReducer.State {
		let row = failedRow()
		row.pullRequestMenu.$automaticFixes.withLock { $0[prUrl] = fixes }
		return row
	}

	private func record(in store: TestStoreOf<RepositoryListReducer>) -> AutomaticFixes? {
		store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.automaticFixes[prUrl]
	}

	private func fix(
		_ task: AutomaticTask = .failedPipeline,
		in store: TestStoreOf<RepositoryListReducer>
	) -> AutomaticFixes.Fix? {
		record(in: store)?.fixes[task]
	}

	// MARK: - Turning it on

	@Test("off by default: a failed pipeline starts nothing")
	func offByDefault() async {
		let store = makeStore(failedRow())
		await fetch(details(), store)
		#expect(store.state.terminalSessions.isEmpty)
	}

	@Test("asks first, then starts on the failure at hand; turning it off forgets it")
	func confirmed() async throws {
		let store = makeStore(failedRow())
		await store.send(rowAction(.pullRequestMenu(.automaticFixToggled(.failedPipeline, true))))
		#expect(fix(in: store) == nil)
		let alert = try #require(store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.alert)
		let message = try #require(alert.message.map { String(state: $0) })
		#expect(message.contains("push"))
		#expect(message.contains("starts right away"))

		await store.send(rowAction(.pullRequestMenu(.alert(.presented(.fixAutomatically(.failedPipeline, prUrl: prUrl))))))
		await settle(store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(fix(in: store)?.attempts == 1)

		await store.send(rowAction(.pullRequestMenu(.automaticFixToggled(.failedPipeline, false))))
		#expect(fix(in: store) == nil)
	}

	// MARK: - Starting

	@Test("opens a tab without showing it, once per failure")
	func startsInBackground() async throws {
		let store = makeStore(turnedOn())
		await fetch(details(), store)

		let tab = try #require(store.state.terminalSessions.first)
		#expect(tab.repositoryPath == "/repos/app-fix")
		#expect(tab.runsCommandOnce)
		#expect(tab.startupCommand?.contains(prUrl) == true)
		#expect(tab.startupCommand?.contains("push it, never with force") == true)
		#expect(store.state.terminalLayout == nil)
		#expect(BackgroundTerminalStarter.waiting(in: store.state.terminalSessions) == [tab])

		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.automaticFix(.failedPipeline) == .started)
	}

	@Test("the tab on screen stays on screen")
	func keepsTabOnScreen() async {
		var shown = TerminalSession(repositoryPath: "/repos/app-fix")
		shown.status = .active
		var layout = TerminalLayoutReducer.State()
		layout.activate(shown)
		let store = makeStore(turnedOn(), sessions: [shown], terminalLayout: layout)
		await fetch(details(), store)

		#expect(store.state.terminalSessions.map(\.tabIndex) == [1, 2])
		#expect(store.state.terminalLayout?.activeSessionId == shown.id)
	}

	@Test("waits while a Claude is at work in the folder, and starts at a later refresh")
	func waitsForWorkingClaude() async {
		var busy = TerminalSession(repositoryPath: "/repos/app-fix")
		busy.status = .working
		let store = makeStore(turnedOn(), sessions: [busy])
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(fix(in: store)?.attempts == 0)

		await store.send(.view(.terminalSessionStatusChanged(sessionId: busy.id, status: .active)))
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 2)
	}

	@Test("waits for a Claude just started here to say what it is doing")
	func waitsForStartingClaude() async throws {
		let store = makeStore(turnedOn())
		await store.send(rowAction(.delegate(.runInNewTerminalTab(command: "claude 'Resolve the conflicts'"))))
		await store.receive(\.repositoryGroups[id: "/repos/app"].rowDelegate)
		let tab = try #require(store.state.terminalSessions.first)
		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .active)))
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)

		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .working)))
		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .active)))
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 2)
	}

	@Test("a one-time command that never reports stops counting after a minute")
	func silentProgram() async throws {
		let now = LockIsolated(Date.now)
		let store = makeStore(turnedOn(), now: now)
		await store.send(rowAction(.delegate(.runInNewTerminalTab(command: "claude 'Resolve the conflicts'"))))
		await store.receive(\.repositoryGroups[id: "/repos/app"].rowDelegate)
		let tab = try #require(store.state.terminalSessions.first)
		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .active)))
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)

		now.withValue { $0 += 120 }
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 2)
	}

	@Test("a change on disk that replaces the status fetch does not lose the start")
	func startSurvivesChangeOnDisk() async {
		var row = turnedOn()
		row.fixAwaitingStatus = DueFix(task: .failedPipeline, occurrence: "aaa \(prUrl)/checks")
		let store = makeStore(row)
		await store.send(rowAction(.changedOnDisk(.status)))
		await settle(store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(store.state.repositoryGroups[0].worktrees[0].fixAwaitingStatus == nil)
	}

	@Test("waits for a Claude that asks for a permission, which its status does not tell from a finished one")
	func waitsForBlockedClaude() async {
		var asking = TerminalSession(repositoryPath: "/repos/app-fix")
		asking.status = .waitingForInput
		let askingId = asking.id
		let blocked = LockIsolated<[UUID]>([askingId])
		let store = makeStore(turnedOn(), sessions: [asking], blockedSessions: blocked)
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(fix(in: store)?.attempts == 0)

		blocked.setValue([])
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 2)
	}

	@Test("the folder is read again before a start: what changed since the refresh holds it")
	func readsFolderAgain() async {
		let folder = LockIsolated<String?>(clean() + "\n1 .M N... 100644 100644 100644 aaa aaa App.swift")
		let store = makeStore(turnedOn(), folder: folder)
		await fetch(details(), store)
		#expect(store.state.terminalSessions.isEmpty)
		#expect(store.state.repositoryGroups[0].worktrees[0].unstagedChangesCount == 1)

		folder.setValue(nil)
		await store.send(rowAction(.didFetchStatusAfterChangeOnDisk(GitPorcelainStatus(parsing: clean()), nil)))
		await fetch(details(), store)
		#expect(store.state.terminalSessions.isEmpty)
		#expect(store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.automaticFix(.failedPipeline) == .held(reason: "the folder could not be read."))
	}

	@Test("a merge started since the refresh holds it")
	func mergeStartedSince() async {
		let store = makeStore(turnedOn())
		await store.send(rowAction(.didFetchStatusAfterChangeOnDisk(GitPorcelainStatus(parsing: clean()), .merge)))
		await store.send(rowAction(.didReadFolder(beforeStarting: DueFix(task: .failedPipeline, occurrence: "aaa \(prUrl)/checks"))))
		await settle(store)
		#expect(store.state.terminalSessions.isEmpty)
	}

	@Test("a failure the user sent Claude to by hand is not started on again")
	func manualFixCounts() async {
		let store = makeStore(turnedOn())
		await store.send(rowAction(.pullRequestMenu(.fixWithClaudeTapped([.failedPipeline]))))
		await store.skipReceivedActions(strict: false)
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(fix(in: store)?.attempts == 0)
	}

	// MARK: - Replacing the finished tab

	/// Lets Claude start and end its turn in the tab.
	private func finishTurn(_ id: UUID, _ store: TestStoreOf<RepositoryListReducer>) async {
		await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .active)))
		await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .working)))
		await store.send(.view(.terminalSessionStatusChanged(
			sessionId: id,
			status: .waitingForInput,
			report: TerminalProgramReport(program: "claude-code", state: .done, message: nil)
		)))
	}

	/// The pipeline fails again on a new commit.
	private func failAgain(
		at head: String,
		_ folder: LockIsolated<String?>,
		_ store: TestStoreOf<RepositoryListReducer>
	) async {
		folder.setValue(clean(at: head))
		await store.send(rowAction(.didFetchStatus(GitPorcelainStatus(parsing: clean(at: head)), nil)))
		await settle(store)
		await fetch(details(head: head), store)
	}

	@Test("the next fix takes the finished one's place, and leaves the user's tabs")
	func replacesFinished() async throws {
		var shell = TerminalSession(repositoryPath: "/repos/app-fix")
		shell.status = .waitingForInput
		let folder = LockIsolated<String?>(clean())
		let removed = LockIsolated<[UUID]>([])
		let store = makeStore(turnedOn(), sessions: [shell], folder: folder, removedNotifications: removed)
		await fetch(details(), store)
		let first = try #require(store.state.terminalSessions.last)
		await finishTurn(first.id, store)

		await failAgain(at: "c1", folder, store)
		#expect(store.state.terminalSessions.count == 2)
		#expect(store.state.terminalSessions.first?.id == shell.id)
		let second = try #require(store.state.terminalSessions.last)
		#expect(second.id != first.id)
		#expect(second.automaticRun == .running)
		#expect(removed.value.last == first.id)
		#expect(second.tabIndex == first.tabIndex)
		#expect(fix(in: store)?.attempts == 2)
	}

	@Test("a finished tab on screen stays, and goes at a later fix once it is not")
	func keepsFinishedTabOnScreen() async throws {
		let folder = LockIsolated<String?>(clean())
		let store = makeStore(turnedOn(), terminalLayout: TerminalLayoutReducer.State(), folder: folder)
		await fetch(details(), store)
		let first = try #require(store.state.terminalSessions.first)
		await finishTurn(first.id, store)
		await store.send(.terminalLayout(.selectTab(sessionId: first.id)))

		await failAgain(at: "c1", folder, store)
		#expect(store.state.terminalSessions.count == 2)
		#expect(store.state.terminalLayout?.activeSessionId == first.id)

		let second = try #require(store.state.terminalSessions.last)
		await finishTurn(second.id, store)
		await store.send(.terminalLayout(.hideTerminalMode))
		await failAgain(at: "c2", folder, store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(store.state.terminalSessions.allSatisfy { $0.id != first.id && $0.id != second.id })
	}

	@Test("a tab the user carried on in is theirs; answering a permission is not carrying on")
	func keepsTakenOver() async throws {
		let folder = LockIsolated<String?>(clean())
		let store = makeStore(turnedOn(), folder: folder)
		await fetch(details(), store)
		let first = try #require(store.state.terminalSessions.first)
		let statuses: [(TerminalSessionStatus, TerminalProgramReport.State?)] = [
			(.active, nil), (.working, nil), (.waitingForInput, .blocked(.permission)), (.working, nil), (.waitingForInput, .done),
		]
		for (status, state) in statuses {
			await store.send(.view(.terminalSessionStatusChanged(
				sessionId: first.id,
				status: status,
				report: state.map { TerminalProgramReport(program: "claude-code", state: $0, message: nil) }
			)))
		}
		#expect(store.state.terminalSessions[id: first.id]?.isReplaceable == true)

		await store.send(.view(.terminalSessionStatusChanged(sessionId: first.id, status: .working)))
		await store.send(.view(.terminalSessionStatusChanged(sessionId: first.id, status: .waitingForInput)))
		await failAgain(at: "c1", folder, store)
		#expect(store.state.terminalSessions.count == 2)
		#expect(store.state.terminalSessions.first?.id == first.id)
		// Still marked as what opened it.
		#expect(store.state.terminalSessions.first?.automaticRun == .takenOver)
	}

	@Test("a retried tab is still an automatic fix's")
	func retryKeepsMark() async throws {
		let store = makeStore(turnedOn(), terminalLayout: TerminalLayoutReducer.State())
		await fetch(details(), store)
		let first = try #require(store.state.terminalSessions.first)
		await store.send(.view(.terminalSessionStatusChanged(sessionId: first.id, status: .failed("exited"))))
		await store.send(.terminalLayout(.retryTab(sessionId: first.id)))
		let retried = try #require(store.state.terminalSessions.first)
		#expect(retried.id != first.id)
		#expect(retried.automaticRun == .running)
	}

	@Test("a finished tab restored at launch is replaced although its shell was never started")
	func replacesRestored() async throws {
		var restored = TerminalSession(repositoryPath: "/repos/app-fix")
		restored.automaticRun = .finished
		restored.automaticRunKind = "fix"
		#expect(restored.status == .launching)
		let store = makeStore(turnedOn(), sessions: [restored])
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(store.state.terminalSessions.first?.id != restored.id)
	}

	@Test("a fix does not replace the tab of a command of the user's")
	func keepsOtherKind() async throws {
		var review = TerminalSession(repositoryPath: "/repos/app-fix")
		review.status = .waitingForInput
		review.automaticRun = .finished
		review.automaticRunKind = "command review"
		let store = makeStore(turnedOn(), sessions: [review])
		await fetch(details(), store)
		#expect(store.state.terminalSessions.map(\.automaticRunKind) == ["command review", "fix"])
	}

	@Test("a declined permission ends the turn: carrying on after it makes the tab the user's")
	func declinedPermission() async throws {
		let store = makeStore(turnedOn())
		await fetch(details(), store)
		let id = try #require(store.state.terminalSessions.first?.id)
		let statuses: [(TerminalSessionStatus, TerminalProgramReport.State?)] = [
			(.active, nil), (.working, nil), (.waitingForInput, .blocked(.permission)), (.waitingForInput, .idle), (.working, nil),
		]
		for (status, state) in statuses {
			await store.send(.view(.terminalSessionStatusChanged(
				sessionId: id,
				status: status,
				report: state.map { TerminalProgramReport(program: "claude-code", state: $0, message: nil) }
			)))
		}
		#expect(store.state.terminalSessions.first?.automaticRun == .takenOver)
	}

	@Test("a tab opened by Fix with Claude is not replaced")
	func keepsManualFix() async throws {
		let folder = LockIsolated<String?>(clean())
		let store = makeStore(turnedOn(), folder: folder)
		await store.send(rowAction(.delegate(.runInNewTerminalTab(command: "claude 'Resolve the conflicts'"))))
		await store.receive(\.repositoryGroups[id: "/repos/app"].rowDelegate)
		let manual = try #require(store.state.terminalSessions.first)
		await finishTurn(manual.id, store)
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 2)
		#expect(store.state.terminalSessions.first?.id == manual.id)
		#expect(store.state.terminalSessions.first?.automaticRun == nil)
	}

	// MARK: - Stopping

	@Test("stops after three failures in a row; a passing pipeline starts the count again")
	func limit() async {
		let folder = LockIsolated<String?>(clean())
		let store = makeStore(turnedOn(), folder: folder)
		for (count, head) in ["c1", "c2", "c3", "c4"].enumerated() {
			// Claude pushed: the branch here and the PR both end in the new commit.
			folder.setValue(clean(at: head))
			await store.send(rowAction(.didFetchStatus(GitPorcelainStatus(parsing: clean(at: head)), nil)))
			await settle(store)
			await fetch(details(head: head), store)
			#expect(store.state.terminalSessions.count == min(count + 1, 3))
			for id in store.state.terminalSessions.ids {
				await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .working)))
				await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .active)))
			}
		}
		guard case .held = store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.automaticFix(.failedPipeline) else {
			Issue.record("expected it to be held")
			return
		}

		await fetch(details(pipeline: .success, head: "c4"), store)
		#expect(record(in: store) == newFixes)
	}

	@Test("a worktree removed outside the app is forgotten")
	func removedWorktree() async {
		let store = makeStore(turnedOn())
		await store.send(.didScanGroup(rootPath: "/repos/app", rows: [
			ScannedRepository(path: "/repos/app", name: "app", directory: "/repos/app", isWorktree: false, branchName: "main"),
		]))
		#expect(store.state.automaticFixes.isEmpty)
	}

	@Test("one removed while the app was closed is forgotten by the first scan, other repositories' are not")
	func removedWhileClosed() async {
		let row = failedRow()
		let gone = fixes(repositoryPath: "/repos/app", path: "/repos/app-gone")
		let elsewhere = fixes(repositoryPath: "/repos/other", path: "/repos/other-fix")
		row.pullRequestMenu.$automaticFixes.withLock { $0 = [prUrl: newFixes, "gone": gone, "elsewhere": elsewhere] }
		let store = makeStore(row)
		await store.send(.didScanGroup(rootPath: "/repos/app", rows: []))
		#expect(store.state.automaticFixes.count == 3)

		await store.send(.didScanGroup(rootPath: "/repos/app", rows: [
			ScannedRepository(path: "/repos/app", name: "app", directory: "/repos/app", isWorktree: false, branchName: "main"),
			ScannedRepository(path: "/repos/app-fix", name: "app-fix", directory: "/repos/app-fix", isWorktree: true, branchName: "fix"),
		]))
		#expect(store.state.automaticFixes == [prUrl: newFixes, "elsewhere": elsewhere])
	}

	@Test("the scan that first brings the repository in forgets too, also one added through a symlink")
	func forgottenAtLaunch() async {
		@Shared(.automaticFixes)
		var remembered: [String: AutomaticFixes] = [:]
		$remembered.withLock { $0 = ["gone": fixes(repositoryPath: "/link/app", path: "/repos/app-gone")] }
		let store = TestStore(initialState: RepositoryListReducer.State()) {
			RepositoryListReducer()
		}
		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/link/app", rows: [
			ScannedRepository(path: "/repos/app", name: "app", directory: "/repos/app", isWorktree: false, branchName: "main"),
		]))
		#expect(store.state.repositoryGroups.count == 1)
		#expect(store.state.automaticFixes.isEmpty)
		await store.finish()
	}

	@Test("a repository added again starts with none, also where the same folders are back")
	func addedAgain() async {
		let elsewhere = fixes(repositoryPath: "/repos/other", path: "/repos/other-fix")
		@Shared(.automaticFixes)
		var remembered: [String: AutomaticFixes] = [:]
		$remembered.withLock {
			$0 = [
				"main": fixes(repositoryPath: "/repos/app", path: "/repos/app"),
				"worktree": newFixes,
				"elsewhere": elsewhere,
			]
		}
		let store = TestStore(initialState: RepositoryListReducer.State()) {
			RepositoryListReducer()
		}
		store.exhaustivity = .off
		await store.send(.addRepositorySucceeded(rootPath: "/repos/app", scanned: [
			ScannedRepository(path: "/repos/app", name: "app", directory: "/repos/app", isWorktree: false, branchName: "main"),
			ScannedRepository(path: "/repos/app-fix", name: "app-fix", directory: "/repos/app-fix", isWorktree: true, branchName: "fix"),
		]))
		#expect(store.state.automaticFixes == ["elsewhere": elsewhere])
		await store.skipInFlightEffects(strict: false)
	}

	@Test("a clone over a repository still in the list starts with none")
	func clonedAgain() async {
		let store = makeStore(turnedOn())
		store.state.$trackedRepoPaths.withLock { $0 = ["/repos/app"] }
		await store.send(.view(.cloneRepositoryButtonTapped))
		await store.send(.cloneRepository(.presented(.delegate(.cloned(path: "/repos/app")))))
		#expect(store.state.automaticFixes.isEmpty)
		await store.skipInFlightEffects(strict: false)
	}

	@Test("the menu follows how the folder stands, also where a scan writes the row")
	func menuFollowsFolder() async {
		let store = makeStore(failedRow())
		await store.send(rowAction(.didFetchStatusAfterChangeOnDisk(
			GitPorcelainStatus(parsing: clean() + "\n1 .M N... 100644 100644 100644 aaa aaa App.swift"), nil
		)))
		#expect(store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.checkout.hasUncommittedChanges)
		await store.send(rowAction(.didFetchStatusAfterChangeOnDisk(
			GitPorcelainStatus(parsing: clean() + "\n1 M. N... 100644 100644 100644 aaa aaa App.swift"), nil
		)))
		await store.send(rowAction(.gitActionsMenu(.didCheckGitStatus(.merge))))
		#expect(store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.checkout == .init(
			branch: "fix", headCommit: "aaa", hasUncommittedChanges: true, isMergeInProgress: true
		))
		#expect(store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.isAvailable)

		await store.send(.didScanGroup(rootPath: "/repos/app", rows: [
			ScannedRepository(path: "/repos/app", name: "app", directory: "/repos/app", isWorktree: false, branchName: "main"),
			ScannedRepository(path: "/repos/app-fix", name: "app-fix", directory: "/repos/app-fix", isWorktree: true, branchName: "other"),
		]))
		#expect(!store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.isAvailable)

		await store.send(.didScanGroup(rootPath: "/repos/app", rows: [
			ScannedRepository(path: "/repos/app", name: "app", directory: "/repos/app", isWorktree: false, branchName: "main"),
			ScannedRepository(
				path: "/repos/app-fix", name: "app-fix", directory: "/repos/app-fix",
				isWorktree: true, branchName: "fix", isFolderMissing: true
			),
		]))
		#expect(store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.checkout.isFolderMissing)
		#expect(!store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.isAvailable)
		await store.skipInFlightEffects(strict: false)
	}

	@Test("a refusal is the list's to show, whatever is on screen")
	func refusalShownByList() async {
		let store = makeStore(failedRow())
		await store.send(rowAction(.pullRequestMenu(.delegate(.changeFailed(title: "Not Turned On", message: "Refused")))))
		await store.receive(\.repositoryGroups[id: "/repos/app"].rowDelegate)
		#expect(store.state.alert.map { String(state: $0.title) } == "Not Turned On")
	}

	@Test("every change is on disk without waiting for file storage's timer, which a quit cuts off")
	func savedAtOnce() async throws {
		let files = LockIsolated<[URL: Data]>([:])
		try await withDependencies {
			$0.defaultFileStorage = .inMemory(fileSystem: files, asyncAfter: { _, _ in })
		} operation: {
			let store = makeStore(turnedOn())
			await fetch(details(), store)
			#expect(fix(in: store)?.attempts == 1)
			let data = try #require(files.value.first { $0.key.lastPathComponent == "automaticFixes.json" }?.value)
			#expect(try JSONDecoder().decode([String: AutomaticFixes].self, from: data)[prUrl]?.fixes[.failedPipeline]?.attempts == 1)
		}
	}

	// MARK: - Conflicts

	@Test("with both on, the pipeline waits until the host finds no conflicts, also once Claude gave up on them")
	func conflictsFirst() async {
		let store = makeStore(turnedOn(fixes([.conflicts, .failedPipeline])))
		await fetch(details(hasConflicts: true), store)
		await fetch(details(hasConflicts: true), store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(fix(.conflicts, in: store)?.attempts == 1)

		// Claude is done, and has changed nothing.
		for id in store.state.terminalSessions.ids {
			await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .working)))
			await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .active)))
		}
		for hasConflicts in [true, nil] {
			await fetch(details(hasConflicts: hasConflicts), store)
			#expect(store.state.terminalSessions.count == 1)
			guard case .held = store.state.repositoryGroups[0].worktrees[0].pullRequestMenu.automaticFix(.failedPipeline) else {
				Issue.record("expected the pipeline to wait")
				return
			}
		}

		await fetch(details(hasConflicts: false), store)
		#expect(store.state.terminalSessions.count == 2)
		#expect(fix(.failedPipeline, in: store)?.attempts == 1)
	}
}
