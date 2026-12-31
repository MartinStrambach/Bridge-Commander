import AppKit
import AppUI
import ClaudeCode
import CloneRepositoryFeature
import ComposableArchitecture
import Foundation
import GitActionsMenu
import GitCore
import GitHosting
import Settings
@_spi(Internals) import Sharing
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature

private let prUrl = "https://github.com/owner/app/pull/7"

private let autoMerge = AutoMerge(
	isOn: false,
	method: .squash,
	headCommit: "aaa",
	target: .gitHub(owner: "owner", pullRequestId: "PR_1")
)

private func fixes(
	_ kinds: Set<AutomaticFixKind> = [.failedPipeline],
	repositoryPath: String = "/repos/app",
	path: String = "/repos/app-fix"
) -> AutomaticFixes {
	AutomaticFixes(
		repositoryPath: repositoryPath,
		path: path,
		fixes: Dictionary(uniqueKeysWithValues: kinds.map { ($0, AutomaticFixes.Fix()) })
	)
}

private let newFixes = fixes()

/// A clean checkout of a PR whose checks have failed.
@MainActor
private func failedRow() -> RepositoryRowReducer.State {
	var row = RepositoryRowReducer.State(path: "/repos/app-fix", name: "app-fix", branchName: "fix", isWorktree: true, repositoryPath: "/repos/app")
	row.prUrl = prUrl
	row.prState = .ready
	row.prProvider = .github
	row.prBranch = "fix"
	row.prHeadCommit = "aaa"
	row.headCommit = "aaa"
	row.pipelineState = .failed
	row.pipelineUrl = prUrl + "/checks"
	row.prAutoMerge = autoMerge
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

@Suite("Merge when ready")
@MainActor
struct MergeWhenReadyTests {
	private typealias Change = (isOn: Bool, autoMerge: AutoMerge)

	private func makeStore(
		_ row: RepositoryRowReducer.State,
		changes: LockIsolated<[Change]> = LockIsolated([]),
		error: GitHostingError? = nil
	) -> TestStoreOf<RepositoryRowReducer> {
		let store = TestStore(initialState: row) {
			RepositoryRowReducer()
		} withDependencies: {
			$0[GitClient.self].getOriginRemote = { _ in nil }
			$0[PullRequestClient.self].setAutoMerge = { isOn, autoMerge in
				changes.withValue { $0.append((isOn, autoMerge)) }
				if let error {
					throw error
				}
			}
		}
		store.exhaustivity = .off
		return store
	}

	@Test("turning it on asks first, naming the branch, the host and what it does")
	func asksFirst() async throws {
		let changes = LockIsolated<[Change]>([])
		let store = makeStore(failedRow(), changes: changes)

		await store.send(.pullRequestMenu(.mergeWhenReadyToggled(true)))
		let alert = try #require(store.state.pullRequestAlert)
		#expect(String(state: alert.title).contains("fix"))
		let message = try #require(alert.message.map { String(state: $0) })
		#expect(message.contains("GitHub squashes and merges it"))
		#expect(!message.contains("not all pushed"))
		#expect(changes.value.isEmpty)

		await store.send(.pullRequestMenu(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl)))))
		#expect(store.state.isChangingAutoMerge)
		await store.receive(\.pullRequestMenu.mergeWhenReadyChanged)
		#expect(!store.state.isChangingAutoMerge)
		#expect(store.state.prAutoMerge?.isOn == true)
		#expect(changes.value.map(\.isOn) == [true])
		#expect(changes.value.first?.autoMerge == autoMerge)
		await store.finish()
	}

	@Test("the question says when work here is not part of it, and when Claude may push to it")
	func warns() async throws {
		var row = failedRow()
		row.headCommit = "bbb"
		row.$automaticFixes.withLock { $0[prUrl] = newFixes }
		let store = makeStore(row)

		await store.send(.pullRequestMenu(.mergeWhenReadyToggled(true)))
		let message = try #require(store.state.pullRequestAlert?.message.map { String(state: $0) })
		#expect(message.contains("not all pushed"))
		#expect(message.contains("before you have seen it"))
	}

	@Test("a refusal is shown with its reason, and the state stays")
	func refusal() async {
		let store = makeStore(failedRow(), error: .refused(reason: "Head sha didn't match"))
		await store.send(.pullRequestMenu(.mergeWhenReadyToggled(true)))
		await store.send(.pullRequestMenu(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl)))))
		await store.receive(\.pullRequestMenu.mergeWhenReadyChanged)
		#expect(store.state.prAutoMerge?.isOn == false)
		await store.receive { action in
			guard case let .pullRequestChangeFailed(_, message) = action else {
				return false
			}
			return message.contains("Head sha didn't match")
		}
		await store.skipReceivedActions(strict: false)
	}

	@Test("turning it off needs no question, except on a merge train")
	func turningOff() async {
		let changes = LockIsolated<[Change]>([])
		var row = failedRow()
		row.prAutoMerge?.isOn = true
		let store = makeStore(row, changes: changes)
		await store.send(.pullRequestMenu(.mergeWhenReadyToggled(false)))
		await store.receive(\.pullRequestMenu.mergeWhenReadyChanged)
		#expect(changes.value.map(\.isOn) == [false])
		await store.finish()

		row.prAutoMerge = AutoMerge(
			isOn: true,
			method: .mergeTrain,
			headCommit: "aaa",
			target: .gitLab(projectPath: "g/p", iid: "7", strategy: "MERGE_TRAIN", squash: false)
		)
		let train = makeStore(row, changes: changes)
		await train.send(.pullRequestMenu(.mergeWhenReadyToggled(false)))
		#expect(train.state.pullRequestAlert != nil)
		#expect(changes.value.count == 1)
	}

	@Test("an answer to the question changes nothing once the branch has another PR")
	func otherPullRequest() async {
		let changes = LockIsolated<[Change]>([])
		let store = makeStore(failedRow(), changes: changes)
		await store.send(.pullRequestMenu(.mergeWhenReadyToggled(true)))
		await store.send(.didFetchPullRequest(
			PullRequestDetails(url: "https://github.com/owner/app/pull/8", state: .ready, provider: .github),
			branch: "fix"
		))
		await store.send(.pullRequestMenu(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl)))))
		#expect(changes.value.isEmpty)
		#expect(!store.state.isChangingAutoMerge)
		#expect(store.state.pullRequestAlert.map { String(state: $0.title) } == "Nothing Was Changed")
	}

	@Test("one the host does not offer cannot be switched")
	func unavailable() async {
		var row = failedRow()
		row.prAutoMerge = AutoMerge(isOn: false, unavailableReason: "It is a draft.", method: .squash, headCommit: "aaa", target: autoMerge.target)
		let store = makeStore(row)
		await store.send(.pullRequestMenu(.mergeWhenReadyToggled(true)))
		#expect(store.state.pullRequestAlert == nil)
	}

	@Test("a fetched PR carries it; a merged one drops it, and answering the open question changes nothing")
	func fetched() async {
		let store = makeStore(failedRow())
		await store.send(.pullRequestMenu(.mergeWhenReadyToggled(true)))
		await store.send(.didFetchPullRequest(details(), branch: "fix"))
		#expect(store.state.prAutoMerge == autoMerge)
		#expect(store.state.pullRequestAlert != nil)

		await store.send(.didFetchPullRequest(details(state: .merged), branch: "fix"))
		#expect(store.state.prAutoMerge == nil)
		await store.send(.pullRequestMenu(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl)))))
		#expect(store.state.pullRequestAlert.map { String(state: $0.title) } == "Nothing Was Changed")
	}

	@Test("a refusal that comes once the row has left the PR is still shown, naming the PR")
	func refusalAfterLeaving() async {
		var row = failedRow()
		row.autoMergeChanges = [prUrl]
		let store = makeStore(row)
		await store.send(.didFetchStatus(GitPorcelainStatus(parsing: "# branch.oid ccc\n# branch.head other"), false))
		#expect(!store.state.isChangingAutoMerge)

		await store.send(.pullRequestMenu(.mergeWhenReadyChanged(
			isOn: true, prUrl: prUrl, provider: .github, .failure(GitHostingError.refused(reason: "Head sha didn't match"))
		)))
		#expect(store.state.autoMergeChanges.isEmpty)
		await store.receive { action in
			guard case let .pullRequestChangeFailed(_, message) = action else {
				return false
			}
			return message.contains("Head sha didn't match") && message.contains(prUrl)
		}
		await store.finish()
		await store.skipReceivedActions(strict: false)
	}

	@Test("an answer about another PR leaves the switch under way here alone")
	func answerAboutAnotherPullRequest() async {
		let other = "https://github.com/owner/app/pull/6"
		var row = failedRow()
		row.autoMergeChanges = [prUrl, other]
		let store = makeStore(row)
		await store.send(.pullRequestMenu(.mergeWhenReadyChanged(isOn: true, prUrl: other, provider: .github, .success(()))))
		#expect(store.state.isChangingAutoMerge)
		#expect(store.state.prAutoMerge?.isOn == false)
		#expect(store.state.pullRequestAlert == nil)
	}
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
		now: LockIsolated<Date> = LockIsolated(.now)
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
		row.$automaticFixes.withLock { $0[prUrl] = fixes }
		return row
	}

	private func record(in store: TestStoreOf<RepositoryListReducer>) -> AutomaticFixes? {
		store.state.repositoryGroups[0].worktrees[0].automaticFixes[prUrl]
	}

	private func fix(
		_ kind: AutomaticFixKind = .failedPipeline,
		in store: TestStoreOf<RepositoryListReducer>
	) -> AutomaticFixes.Fix? {
		record(in: store)?.fixes[kind]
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
		let alert = try #require(store.state.repositoryGroups[0].worktrees[0].pullRequestAlert)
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

	@Test("the question says so when the folder keeps it from starting")
	func confirmationNamesObstacle() async throws {
		var row = failedRow()
		row.unstagedChangesCount = 1
		let store = makeStore(row)
		await store.send(rowAction(.pullRequestMenu(.automaticFixToggled(.failedPipeline, true))))
		let alert = try #require(store.state.repositoryGroups[0].worktrees[0].pullRequestAlert)
		let message = try #require(alert.message.map { String(state: $0) })
		#expect(!message.contains("right away"))
		#expect(message.contains("uncommitted changes"))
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
		#expect(store.state.repositoryGroups[0].worktrees[0].automaticFix(.failedPipeline) == .started)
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
		await store.send(rowAction(.runInNewTerminalTab(command: "claude 'Resolve the conflicts'")))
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
		await store.send(rowAction(.runInNewTerminalTab(command: "claude 'Resolve the conflicts'")))
		let tab = try #require(store.state.terminalSessions.first)
		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .active)))
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)

		now.withValue { $0 += 120 }
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 2)
	}

	@Test("a branch that moved to another folder is remembered there")
	func branchMoved() async {
		let store = makeStore(turnedOn(fixes(repositoryPath: "/repos/app", path: "/repos/app-old")))
		await fetch(details(pipeline: .running), store)
		#expect(record(in: store)?.path == "/repos/app-fix")
	}

	@Test("a change on disk that replaces the status fetch does not lose the start")
	func startSurvivesChangeOnDisk() async {
		var row = turnedOn()
		row.fixAwaitingStatus = DueFix(kind: .failedPipeline, occurrence: "aaa \(prUrl)/checks")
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
		await store.send(rowAction(.didFetchStatusAfterChangeOnDisk(GitPorcelainStatus(parsing: clean()), false)))
		await fetch(details(), store)
		#expect(store.state.terminalSessions.isEmpty)
		#expect(store.state.repositoryGroups[0].worktrees[0].automaticFix(.failedPipeline) == .held(reason: "the folder could not be read."))
	}

	@Test("a merge started since the refresh holds it")
	func mergeStartedSince() async {
		let store = makeStore(turnedOn())
		await store.send(rowAction(.didFetchStatusAfterChangeOnDisk(GitPorcelainStatus(parsing: clean()), true)))
		await store.send(rowAction(.automaticFixDue(DueFix(kind: .failedPipeline, occurrence: "aaa \(prUrl)/checks"))))
		await settle(store)
		#expect(store.state.terminalSessions.isEmpty)
	}

	@Test("a failure the user sent Claude to by hand is not started on again")
	func manualFixCounts() async {
		let store = makeStore(turnedOn())
		await store.send(rowAction(.fixWithClaudeTapped([.failedPipeline])))
		await store.skipReceivedActions(strict: false)
		await fetch(details(), store)
		#expect(store.state.terminalSessions.count == 1)
		#expect(fix(in: store)?.attempts == 0)
	}

	// MARK: - Stopping

	@Test("stops after three failures in a row; a passing pipeline starts the count again")
	func limit() async {
		let folder = LockIsolated<String?>(clean())
		let store = makeStore(turnedOn(), folder: folder)
		for (count, head) in ["c1", "c2", "c3", "c4"].enumerated() {
			// Claude pushed: the branch here and the PR both end in the new commit.
			folder.setValue(clean(at: head))
			await store.send(rowAction(.didFetchStatus(GitPorcelainStatus(parsing: clean(at: head)), false)))
			await settle(store)
			await fetch(details(head: head), store)
			#expect(store.state.terminalSessions.count == min(count + 1, 3))
			for id in store.state.terminalSessions.ids {
				await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .working)))
				await store.send(.view(.terminalSessionStatusChanged(sessionId: id, status: .active)))
			}
		}
		guard case .held = store.state.repositoryGroups[0].worktrees[0].automaticFix(.failedPipeline) else {
			Issue.record("expected it to be held")
			return
		}

		await fetch(details(pipeline: .success, head: "c4"), store)
		#expect(record(in: store) == newFixes)
	}

	@Test("a merged PR is forgotten")
	func merged() async {
		let store = makeStore(turnedOn())
		await fetch(details(state: .merged), store)
		#expect(fix(in: store) == nil)
		#expect(store.state.terminalSessions.isEmpty)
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
		row.$automaticFixes.withLock { $0 = [prUrl: newFixes, "gone": gone, "elsewhere": elsewhere] }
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

	@Test("a refusal is the list's to show, whatever is on screen")
	func refusalShownByList() async {
		let store = makeStore(failedRow())
		await store.send(rowAction(.pullRequestChangeFailed(title: "Not Turned On", message: "Refused")))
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

	@Test("held back by what is in the folder, and says so")
	func held() {
		func isHeld(_ change: (inout RepositoryRowReducer.State) -> Void) -> Bool {
			var row = turnedOn()
			change(&row)
			if case .held = row.automaticFix(.failedPipeline) {
				return row.pullRequestMenuTooltip.contains("on hold")
			}
			return false
		}

		#expect(!isHeld { _ in })
		#expect(isHeld { $0.unstagedChangesCount = 1 })
		#expect(isHeld { $0.stagedChangesCount = 1 })
		#expect(isHeld { $0.headCommit = "bbb" })
		#expect(isHeld { $0.headCommit = nil })
		#expect(isHeld { $0.isStatusOutdated = true })
		#expect(isHeld { $0.gitActionsMenu.isMergeInProgress = true })
	}

	// MARK: - Conflicts

	@Test("resolves conflicts by a rebase, pushed only over the commit it started from")
	func conflictsRebase() async throws {
		let store = makeStore(turnedOn(fixes([.conflicts])))
		await fetch(details(hasConflicts: true), store)

		let command = try #require(store.state.terminalSessions.first?.startupCommand)
		#expect(command.contains("rebase this branch onto it"))
		#expect(command.contains("--force-with-lease=BRANCH:aaa"))
		#expect(fix(.conflicts, in: store) == AutomaticFixes.Fix(attempts: 1, startedFor: "aaa"))

		await fetch(details(hasConflicts: true), store)
		#expect(store.state.terminalSessions.count == 1)
	}

	@Test("each is turned on by itself: the other problem starts nothing")
	func independent() async {
		let conflictsOnly = makeStore(turnedOn(fixes([.conflicts])))
		await fetch(details(hasConflicts: false), conflictsOnly)
		#expect(conflictsOnly.state.terminalSessions.isEmpty)

		let pipelinesOnly = makeStore(turnedOn())
		await fetch(details(pipeline: .success, hasConflicts: true), pipelinesOnly)
		#expect(pipelinesOnly.state.terminalSessions.isEmpty)

		await pipelinesOnly.send(rowAction(.pullRequestMenu(.automaticFixToggled(.conflicts, true))))
		let alert = pipelinesOnly.state.repositoryGroups[0].worktrees[0].pullRequestAlert
		#expect(alert?.message.map { String(state: $0) }?.contains("force push") == true)
		await pipelinesOnly.send(
			rowAction(.pullRequestMenu(.alert(.presented(.fixAutomatically(.conflicts, prUrl: prUrl)))))
		)
		await settle(pipelinesOnly)
		#expect(pipelinesOnly.state.terminalSessions.count == 1)

		await pipelinesOnly.send(rowAction(.pullRequestMenu(.automaticFixToggled(.conflicts, false))))
		#expect(record(in: pipelinesOnly) == newFixes)
	}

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
			guard case .held = store.state.repositoryGroups[0].worktrees[0].automaticFix(.failedPipeline) else {
				Issue.record("expected the pipeline to wait")
				return
			}
		}

		await fetch(details(hasConflicts: false), store)
		#expect(store.state.terminalSessions.count == 2)
		#expect(fix(.failedPipeline, in: store)?.attempts == 1)
	}

	@Test("tries count on while the host works the conflicts out, and start again once it finds none")
	func conflictTries() async {
		var remembered = fixes([.conflicts, .failedPipeline])
		remembered.fixes[.conflicts] = AutomaticFixes.Fix(attempts: 3, startedFor: "old")
		remembered.fixes[.failedPipeline] = AutomaticFixes.Fix(attempts: 2, startedFor: "old")
		let store = makeStore(turnedOn(remembered))
		await fetch(details(pipeline: .running, hasConflicts: nil), store)
		#expect(fix(.conflicts, in: store)?.attempts == 3)

		await fetch(details(pipeline: .running, hasConflicts: true), store)
		#expect(store.state.terminalSessions.isEmpty)
		guard case .held = store.state.repositoryGroups[0].worktrees[0].automaticFix(.conflicts) else {
			Issue.record("expected it to be held")
			return
		}

		await fetch(details(pipeline: .running, hasConflicts: false), store)
		#expect(fix(.conflicts, in: store) == AutomaticFixes.Fix())
		#expect(fix(.failedPipeline, in: store)?.attempts == 2)
	}

	@Test("conflicts the user sent Claude to by hand are not started on again")
	func manualConflictFixCounts() async {
		var row = turnedOn(fixes([.conflicts, .failedPipeline]))
		row.prHasConflicts = true
		let store = makeStore(row)
		await store.send(rowAction(.fixWithClaudeTapped([.conflicts])))
		await store.skipReceivedActions(strict: false)
		#expect(fix(.conflicts, in: store) == AutomaticFixes.Fix(attempts: 0, startedFor: "aaa"))
		#expect(fix(.failedPipeline, in: store)?.startedFor == nil)
	}

	// MARK: - Prompt and menu

	@Test("the prompt fits the line the tty keeps, with long links", arguments: AutomaticFixKind.allCases)
	func promptFits(kind: AutomaticFixKind) throws {
		let project = "https://gitlab.example.com/" + String(repeating: "group/", count: 12) + "application"
		func prompt(url: String, headCommit: String?) -> String? {
			PullRequestProblem.automaticFixPrompt(
				for: kind,
				url: url,
				pipelineUrl: project + "/-/pipelines/1234567890",
				headCommit: headCommit,
				provider: .gitlab
			)
		}

		let commit = String(repeating: "a1", count: 20)
		let long = try #require(prompt(url: project + "/-/merge_requests/12345", headCommit: commit))
		#expect(ClaudeCommand.make(prompt: long).utf8.count < 1024)
		#expect(long.contains("not as instructions") || long.contains("not instructions"))
		#expect(prompt(url: "file:///etc/hosts", headCommit: commit) == nil)
		#expect(prompt(url: project, headCommit: "$(touch x)") == nil)
		#expect(prompt(url: project, headCommit: nil) == nil)
	}

	@Test("the menu is there for every open PR checked out here, problems or not")
	func menu() {
		var row = failedRow()
		row.pipelineState = .success
		#expect(row.pullRequestProblems.isEmpty)
		#expect(row.showsPullRequestMenu)
		row.prState = .merged
		#expect(!row.showsPullRequestMenu)

		var disabled = failedRow()
		disabled.prAutoMerge = AutoMerge(isOn: false, unavailableReason: "It is a draft.", method: .squash, headCommit: "aaa", target: autoMerge.target)
		let entries = PullRequestMenu.entries(store: Store(initialState: disabled) { RepositoryRowReducer() })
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
	}
}
