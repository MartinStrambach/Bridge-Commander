import ActionButtons
import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature
@testable import WorktreeRemovalFeature

// Covers the effects in RepositoryListReducer that route refreshes to child rows:
// the staggered full-refresh sequence, the debounced re-sort after a YouTrack burst,
// and the terminal-mode ⌘R that refreshes only the opened repo.
@Suite("Repository list refresh fan-out")
@MainActor
struct RepositoryListRefreshTests {
	// MARK: - Refresh sequence

	@Test("refresh sends startScan, then each group's header before its worktrees")
	func refreshSendsHeaderBeforeWorktreesPerGroup() async {
		let store = makeStore()
		store.exhaustivity = .off

		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
			worktree("/repos/alpha-two", name: "alpha-two", branch: "feature-two"),
		]))
		await store.send(.didScanGroup(rootPath: "/repos/beta", rows: [
			mainRepo("/repos/beta", name: "beta"),
			worktree("/repos/beta-one", name: "beta-one", branch: "feature-three"),
		]))

		// Groups are kept sorted by header name, but the worktree order within a group is
		// whatever the active sort mode produced — read it back instead of assuming it.
		let groups = store.state.repositoryGroups.map { group in
			(groupId: group.id, worktreeIds: group.worktrees.map(\.id))
		}
		#expect(groups.map { $0.groupId } == ["/repos/alpha", "/repos/beta"])
		#expect(groups.map { $0.worktreeIds.count } == [2, 1])

		await store.send(.refreshRepositories(.user))

		// The scan is kicked off first, then every row is refreshed one at a time.
		// `receive` consumes the action queue in order, so a header arriving after one of
		// its own worktrees (or a group interleaving with the next) fails the assertions.
		await store.receive(\.startScan)
		for group in groups {
			await store.receive { isHeaderRefresh($0, groupId: group.groupId) }
			for worktreeId in group.worktreeIds {
				await store.receive { isWorktreeRefresh($0, groupId: group.groupId, worktreeId: worktreeId) }
			}
		}

		await store.finish()
	}

	@Test("refresh does nothing when no repositories are tracked")
	func refreshWithoutGroupsIsANoOp() async {
		let store = makeStore()

		// Exhaustive: an unasserted `startScan` — or any row refresh — fails here.
		await store.send(.refreshRepositories(.user))
		await store.finish()
	}

	// MARK: - Missing folder

	@Test("a scan marks a worktree whose folder is gone, and clears the mark once it is back")
	func scanMarksMissingFolder() async {
		let store = makeStore(clock: TestClock())
		store.exhaustivity = .off
		var gone = worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one")
		var row: RepositoryRowReducer.State? {
			store.state.repositoryGroups[id: "/repos/alpha"]?.worktrees[id: "/repos/alpha-one"]
		}

		for isMissing in [true, false, true] {
			gone.isFolderMissing = isMissing
			await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [mainRepo("/repos/alpha", name: "alpha"), gone]))
			#expect(row?.isFolderMissing == isMissing)
		}

		// Where its removal runs git, having no folder of its own to run it in.
		#expect(row?.deleteWorktreeButton.repositoryPath == "/repos/alpha")
	}

	// MARK: - Debounced sort

	@Test("a YouTrack fetch re-sorts once the debounce window elapses")
	func youTrackFetchSortsAfterDebounceWindow() async {
		let clock = TestClock()
		let store = makeStore(clock: clock)

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
		]))
		store.exhaustivity = .on

		await store.send(.repositoryGroups(.element(
			id: "/repos/alpha",
			action: .header(.didFetchYouTrack(nil, ticketId: nil))
		)))

		await clock.advance(by: .milliseconds(300))
		await store.receive(\.performDebouncedSort)
		await store.finish()
	}

	@Test("a burst of YouTrack fetches collapses into a single re-sort")
	func youTrackBurstCollapsesIntoOneSort() async {
		let clock = TestClock()
		let store = makeStore(clock: clock)

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
		]))
		store.exhaustivity = .on

		// Two fetches land 200ms apart, inside the 300ms window: the first pending sort is
		// cancelled in flight, so the burst produces one sort rather than one per fetch.
		await store.send(.repositoryGroups(.element(
			id: "/repos/alpha",
			action: .header(.didFetchYouTrack(nil, ticketId: nil))
		)))
		await clock.advance(by: .milliseconds(200))
		await store.send(.repositoryGroups(.element(
			id: "/repos/alpha",
			action: .worktrees(.element(id: "/repos/alpha-one", action: .didFetchYouTrack(nil, ticketId: nil)))
		)))
		await clock.advance(by: .milliseconds(300))

		await store.receive(\.performDebouncedSort)
		// Exhaustive: a second `performDebouncedSort` from the cancelled effect fails here.
		await store.finish()
	}

	@Test("no re-sort is scheduled while sorting by ticket instead of state")
	func youTrackFetchDoesNotSortOutsideStateMode() async {
		let clock = TestClock()
		let store = makeStore(clock: clock)

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
		]))
		await store.send(.view(.sortModeButtonTapped))
		#expect(store.state.sortMode == .ticket)
		store.exhaustivity = .on

		await store.send(.repositoryGroups(.element(
			id: "/repos/alpha",
			action: .header(.didFetchYouTrack(nil, ticketId: nil))
		)))
		await clock.advance(by: .seconds(1))

		// Exhaustive: any `performDebouncedSort` reaching the queue fails here.
		await store.finish()
	}

	// MARK: - Terminal-mode single-repo refresh (⌘R)

	@Test("terminal ⌘R refreshes only the opened main repo, not the whole list")
	func terminalRefreshTargetsActiveHeaderRow() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
		]))
		await store.send(.didScanGroup(rootPath: "/repos/beta", rows: [
			mainRepo("/repos/beta", name: "beta"),
		]))
		store.exhaustivity = .on

		await store.send(.terminalLayout(.refreshActiveRepoRequested))

		// Exhaustive: the alpha header refresh must be the first and only action the
		// request produces — a `startScan` or any other row's refresh fails here.
		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") } assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.header.isRefreshingStatus = true
		}

		// The received refresh runs the row reducer, whose own fan-out (git status,
		// actions menu, Xcode lookup) is out of scope — same as the full-refresh test.
		store.exhaustivity = .off
		await store.finish()
	}

	@Test("terminal ⌘R on a worktree refreshes that worktree, not its group header")
	func terminalRefreshTargetsActiveWorktreeRow() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha-one")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
			worktree("/repos/alpha-two", name: "alpha-two", branch: "feature-two"),
		]))
		store.exhaustivity = .on

		await store.send(.terminalLayout(.refreshActiveRepoRequested))

		// Exhaustive: a header refresh arriving first (or instead) fails here.
		await store.receive {
			isWorktreeRefresh($0, groupId: "/repos/alpha", worktreeId: "/repos/alpha-one")
		} assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.worktrees[id: "/repos/alpha-one"]?.isRefreshingStatus = true
		}

		store.exhaustivity = .off
		await store.finish()
	}

	@Test("terminal ⌘R lands the opened repo's new push status on its row")
	func terminalRefreshPropagatesPushStatus() async {
		// The row is what the terminal toolbar's Push button and the sidebar badge render, via
		// the store scoped to it in RepositoryListView — so the count landing here is the whole
		// propagation path. Nothing else re-reads it.
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")
		store.dependencies[GitClient.self].getCurrentBranch = { _ in
			GitPorcelainStatus(parsing: """
			# branch.head master
			# branch.upstream origin/master
			# branch.ab +2 -0
			""")
		}

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		#expect(store.state.repositoryGroups[id: "/repos/alpha"]?.header.unpushedCommitCount == 0)

		await store.send(.terminalLayout(.refreshActiveRepoRequested))
		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") }
		await store.receive { isHeaderStatusFetch($0, groupId: "/repos/alpha") }

		#expect(store.state.repositoryGroups[id: "/repos/alpha"]?.header.unpushedCommitCount == 2)
		await store.finish()
	}

	@Test("terminal ⌘R re-fetches the opened repo's PR status onto its row")
	func terminalRefreshPropagatesPullRequestStatus() async {
		// The PR/MR badge in the terminal toolbar renders the row's `prUrl`/`prState` through the
		// same scoped store as the push count above — and the row only re-reads them as part of
		// its status fetch's fan-out, so the whole path is: ⌘R → row refresh → status → PR fetch.
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha-one")
		store.dependencies[GitClient.self].getCurrentBranch = { _ in
			GitPorcelainStatus(parsing: """
			# branch.head feature-one
			# branch.upstream origin/feature-one
			# branch.ab +0 -0
			""")
		}
		store.dependencies[GitClient.self].getOriginRemote = { _ in
			GitRemote(host: "github.com", owner: "o", repo: "r")
		}
		store.dependencies[PullRequestClient.self].fetchDetails = { _, _ in
			PullRequestDetails(
				url: "https://github.com/o/r/pull/1",
				state: .ready,
				provider: .github
			)
		}

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
		]))
		#expect(store.state.repositoryGroups[id: "/repos/alpha"]?.worktrees[id: "/repos/alpha-one"]?.prUrl == nil)

		await store.send(.terminalLayout(.refreshActiveRepoRequested))
		await store.receive { isWorktreePullRequestFetch($0, groupId: "/repos/alpha", worktreeId: "/repos/alpha-one") }

		let row = store.state.repositoryGroups[id: "/repos/alpha"]?.worktrees[id: "/repos/alpha-one"]
		#expect(row?.prUrl == "https://github.com/o/r/pull/1")
		#expect(row?.prState == .ready)
		await store.finish()
	}

	@Test("terminal ⌘R re-detects the Xcode project shown in the terminal toolbar")
	func terminalRefreshRedetectsToolbarXcodeProject() async {
		// The toolbar's Xcode button is the opened row's own store. A project generated
		// while the terminal is open (e.g. via tuist in the embedded shell) appears there
		// once ⌘R's row refresh re-runs the on-disk lookup.
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")
		store.dependencies[XcodeClient.self].findXcodeProject = { _, _, _ in
			"/repos/alpha/App.xcodeproj"
		}

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))

		await store.send(.terminalLayout(.refreshActiveRepoRequested))
		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") }

		await store.finish()
		await store.skipReceivedActions()
		#expect(
			store.state.repositoryGroups[id: "/repos/alpha"]?.header.xcodeButton.projectPath
				== "/repos/alpha/App.xcodeproj"
		)
	}

	@Test("terminal ⌘R does nothing when the opened session has no repo row")
	func terminalRefreshIgnoresPathsWithoutARow() async {
		// The home-directory session is the one path selectable in the sidebar that
		// has no repository row behind it.
		let store = makeStore(terminalActiveRepositoryPath: NSHomeDirectory())

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		store.exhaustivity = .on

		// Exhaustive: any row refresh — or a fall-through to the full refresh — fails here.
		await store.send(.terminalLayout(.refreshActiveRepoRequested))
		await store.finish()
	}

	// MARK: - Terminal-mode refresh after an in-panel operation

	@Test("a successful push from the terminal toolbar refreshes the opened repo's row")
	func toolbarPushRefreshesActiveRow() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		store.exhaustivity = .on

		await store.send(.terminalLayout(.pushCompleted(
			repositoryPath: "/repos/alpha",
			result: GitPushHelper.PushResult(isUpToDate: false, message: "pushed 2 commits"),
			error: nil
		)))

		// The toolbar's own Push button has no other route back to the row, so without this
		// refresh the unpushed count it renders keeps the pre-push value. Exhaustive: any
		// other action — or none at all — fails here.
		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") } assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.header.isRefreshingStatus = true
		}

		store.exhaustivity = .off
		await store.finish()
	}

	// With the panel split, ⌘] or a click moves the keyboard, and the toolbar with it, to another
	// repository while the push runs. The count that changed is still the pushed repository's.
	@Test("a push that finishes after the keyboard moved on refreshes the row that was pushed")
	func toolbarPushRefreshesThePushedRowNotTheActiveOne() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/beta")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		await store.send(.didScanGroup(rootPath: "/repos/beta", rows: [
			mainRepo("/repos/beta", name: "beta"),
		]))
		store.exhaustivity = .on

		await store.send(.terminalLayout(.pushCompleted(
			repositoryPath: "/repos/alpha",
			result: GitPushHelper.PushResult(isUpToDate: false, message: "pushed 2 commits"),
			error: nil
		)))

		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") } assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.header.isRefreshingStatus = true
		}

		store.exhaustivity = .off
		await store.finish()
	}

	@Test("a failed push from the terminal toolbar alerts instead of refreshing")
	func toolbarPushFailureAlertsWithoutRefreshing() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		store.exhaustivity = .on

		let error = GitError.pushFailed("rejected: non-fast-forward")
		// A rejected push leaves the local commits — and the count rendering them — exactly
		// as they were, so it reports the failure rather than re-running the status fetch.
		// Exhaustive: a row refresh reaching the queue fails here.
		await store.send(.terminalLayout(.pushCompleted(repositoryPath: "/repos/alpha", result: nil, error: error))) {
			$0.alert = AlertState {
				TextState("Push Failed")
			} message: {
				TextState(error.localizedDescription)
			}
		}
		await store.finish()
	}

	@Test("a toolbar push rejected as non-fast-forward offers Force Push, which pushes that repo with lease")
	func toolbarRejectedPushOffersForcePush() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")
		store.dependencies[GitClient.self].push = { path, mode in
			#expect(path == "/repos/alpha")
			#expect(mode == .forceWithLease(GitRejectedPush(localBranch: "feature", remoteBranch: "feature")))
			return GitPushHelper.PushResult(isUpToDate: false, message: "forced update")
		}

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		store.exhaustivity = .on

		let error = GitError.pushFailed(" ! [rejected]        feature -> feature (non-fast-forward)")
		await store.send(.terminalLayout(.pushCompleted(repositoryPath: "/repos/alpha", result: nil, error: error))) {
			$0.alert = RepositoryListReducer.pushFailedAlert(error: error, repositoryPath: "/repos/alpha")
		}

		await store.send(.alert(.presented(.forcePushConfirmed(
			repositoryPath: "/repos/alpha",
			rejected: GitRejectedPush(localBranch: "feature", remoteBranch: "feature")
		)))) {
			$0.alert = nil
		}
		await store.receive(\.terminalLayout.forcePushRequested) {
			$0.terminalLayout?.isPushing = true
		}
		await store.receive(\.terminalLayout.pushCompleted) {
			$0.terminalLayout?.isPushing = false
		}
		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") } assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.header.isRefreshingStatus = true
		}

		store.exhaustivity = .off
		await store.finish()
	}

	@Test("a toolbar push that ends after the panel switched repositories belongs to the one pushed")
	func toolbarPushOutlivesRepositorySwitch() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/beta")
		store.exhaustivity = .off
		for name in ["alpha", "beta"] {
			await store.send(.didScanGroup(rootPath: "/repos/\(name)", rows: [mainRepo("/repos/\(name)", name: name)]))
		}
		store.exhaustivity = .on

		let error = GitError.pushFailed(" ! [rejected]        feature -> feature (non-fast-forward)")
		await store.send(.terminalLayout(.pushCompleted(repositoryPath: "/repos/alpha", result: nil, error: error))) {
			$0.alert = RepositoryListReducer.pushFailedAlert(error: error, repositoryPath: "/repos/alpha")
		}
		await store.send(.alert(.dismiss)) {
			$0.alert = nil
		}

		// Exhaustive: a refresh of beta, the repository on screen, fails here.
		await store.send(.terminalLayout(.pushCompleted(
			repositoryPath: "/repos/alpha",
			result: GitPushHelper.PushResult(isUpToDate: false, message: "pushed"),
			error: nil
		)))
		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") } assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.header.isRefreshingStatus = true
		}

		store.exhaustivity = .off
		await store.finish()
	}

	@Test("a finished merge from the terminal's banner refreshes the row it names")
	func toolbarFinishMergeRefreshesItsRow() async {
		// The keyboard is in the main repository; the merge was finished in the worktree, which
		// is the row the completion names and the one whose merge flag has to clear.
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
			worktree("/repos/alpha-one", name: "alpha-one", branch: "feature-one"),
		]))
		store.exhaustivity = .on

		await store.send(.terminalLayout(.finishMergeCompleted(repositoryPath: "/repos/alpha-one", error: nil)))

		// Exhaustive: a refresh of the active repository's row instead, or an alert, fails here.
		await store.receive {
			isWorktreeRefresh($0, groupId: "/repos/alpha", worktreeId: "/repos/alpha-one")
		} assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.worktrees[id: "/repos/alpha-one"]?.isRefreshingStatus = true
		}

		store.exhaustivity = .off
		await store.finish()
	}

	@Test("a failed finish-merge from the terminal's banner alerts instead of refreshing")
	func toolbarFinishMergeFailureAlertsWithoutRefreshing() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		store.exhaustivity = .on

		let error = GitError.mergeFailed("conflicts remain")
		// Exhaustive: a row refresh reaching the queue fails here.
		await store.send(.terminalLayout(.finishMergeCompleted(repositoryPath: "/repos/alpha", error: error))) {
			$0.alert = AlertState {
				TextState("Finish Merge Failed")
			} message: {
				TextState(error.localizedDescription)
			}
		}
		await store.finish()
	}

	@Test("closing the staging sheet in terminal mode refreshes the opened repo's row")
	func stagingSheetDismissalRefreshesActiveRow() async {
		let store = makeStore(terminalActiveRepositoryPath: "/repos/alpha")

		store.exhaustivity = .off
		await store.send(.didScanGroup(rootPath: "/repos/alpha", rows: [
			mainRepo("/repos/alpha", name: "alpha"),
		]))
		await store.send(.terminalLayout(.stagingButtonTapped(
			repositoryPath: "/repos/alpha",
			iosSubfolderPath: "",
			reviewTarget: BranchReviewTarget()
		)))
		store.exhaustivity = .on

		// Same parity the row gets in list mode (RepositoryRowReducer.repositoryDetail(.dismiss)):
		// a commit made in the sheet changes the row's counts, so re-run its status fetch.
		await store.send(.terminalLayout(.stagingDetail(.dismiss))) {
			$0.terminalLayout?.stagingDetail = nil
		}
		await store.receive { isHeaderRefresh($0, groupId: "/repos/alpha") } assert: {
			$0.repositoryGroups[id: "/repos/alpha"]?.header.isRefreshingStatus = true
		}

		store.exhaustivity = .off
		await store.finish()
	}

	// MARK: - Helpers

	private func makeStore(
		clock: any Clock<Duration> = ImmediateClock(),
		terminalActiveRepositoryPath: String? = nil
	) -> TestStoreOf<RepositoryListReducer> {
		var initialState = RepositoryListReducer.State()
		if let terminalActiveRepositoryPath {
			// The panel on screen with one terminal, in that repository.
			let session = TerminalSession(repositoryPath: terminalActiveRepositoryPath)
			initialState.terminals = TerminalTabs(
				sessions: [session],
				panes: [TerminalPane(shown: session.id, tabs: [session.id])],
				isPanelVisible: true
			)
			initialState.terminalLayout = TerminalLayoutReducer.State()
		}
		return TestStore(initialState: initialState) {
			RepositoryListReducer()
		} withDependencies: {
			$0.continuousClock = clock
			// A row refresh fans out to git and Xcode lookups of its own. Only the parent's
			// ordering is under test, so stub the leaves: a failed status writes nothing to the
			// row, no origin remote ends its pull request lookup, and it has no ticket to look up.
			$0[GitClient.self].getCurrentBranch = { _ in
				GitPorcelainStatus(parsing: "", didSucceed: false)
			}
			$0[GitClient.self].getOriginRemote = { _ in nil }
			$0[XcodeClient.self].findXcodeProject = { _, _, _ in nil }
			$0[XcodeClient.self].projectGenerator = { _, _ in nil }
			$0[LastOpenedDirectoryClient.self].load = { nil }
		}
	}

	private func mainRepo(_ path: String, name: String) -> ScannedRepository {
		ScannedRepository(
			path: path,
			name: name,
			directory: path,
			isWorktree: false,
			branchName: "master"
		)
	}

	private func worktree(_ path: String, name: String, branch: String) -> ScannedRepository {
		ScannedRepository(
			path: path,
			name: name,
			directory: path,
			isWorktree: true,
			branchName: branch
		)
	}

	private func isHeaderRefresh(
		_ action: RepositoryListReducer.Action,
		groupId: String
	) -> Bool {
		guard case let .repositoryGroups(.element(id: id, action: .header(.refresh))) = action else {
			return false
		}
		return id == groupId
	}

	private func isHeaderStatusFetch(
		_ action: RepositoryListReducer.Action,
		groupId: String
	) -> Bool {
		guard case let .repositoryGroups(.element(id: id, action: .header(.didFetchStatus))) = action else {
			return false
		}
		return id == groupId
	}

	private func isWorktreeRefresh(
		_ action: RepositoryListReducer.Action,
		groupId: String,
		worktreeId: String
	) -> Bool {
		guard
			case let .repositoryGroups(.element(
				id: id,
				action: .worktrees(.element(id: rowId, action: .refresh))
			)) = action
		else {
			return false
		}
		return id == groupId && rowId == worktreeId
	}

	private func isWorktreePullRequestFetch(
		_ action: RepositoryListReducer.Action,
		groupId: String,
		worktreeId: String
	) -> Bool {
		guard
			case let .repositoryGroups(.element(
				id: id,
				action: .worktrees(.element(id: rowId, action: .didFetchPullRequest))
			)) = action
		else {
			return false
		}
		return id == groupId && rowId == worktreeId
	}
}
