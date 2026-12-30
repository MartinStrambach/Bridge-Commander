import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import Settings
import ToolsIntegration

/// The "Clean Up Merged Worktrees" sheet: checks every worktree of a group, lists those whose PR/MR
/// is merged, and removes the ticked ones one after another.
///
/// `RepositoryListReducer` presents it and acts on `removalEnded` (terminals, rescan). Presented by
/// the list, not by the group: a group's header can leave the screen while worktrees are removed (the
/// Active terminals filter, once their tabs close), which would take the summary with it.
@Reducer
struct MergedWorktreeCleanupReducer {
	@ObservableState
	struct State: Equatable {
		enum Phase: Equatable {
			case checking
			case choosing
			/// Carries the worktree being removed.
			case removing(MergedWorktree.ID)
			/// Something was left to report; a cleanup that went through closes the sheet.
			case finished
		}

		let groupId: RepoGroupReducer.State.ID
		/// The main checkout. Not the folder the group was added as, which can be one of the worktrees
		/// and gone after the first removal.
		let repositoryPath: String
		let repositoryName: String
		let defaultBranch: String
		let youtrackBaseURL: String
		let targets: [Target]

		var phase = Phase.checking
		var checkedCount = 0
		/// Why some worktrees could not be checked, each reason once.
		var checkErrors: [String] = []
		var worktrees: IdentifiedArrayOf<MergedWorktree> = []
		/// What was ticked when Remove was pressed. A Claude can untick one of them before its turn.
		var queue: [MergedWorktree.ID] = []
		/// The worktree under way is finished, the rest are left.
		var isStopping = false
		/// Worktrees with a Claude in the middle of a turn, by path.
		private(set) var workingPaths: Set<String>

		@Shared(.deleteDerivedDataOnWorktreeDelete)
		var deleteDerivedDataOnWorktreeDelete = true

		init(group: RepoGroupReducer.State, workingPaths: Set<String>) {
			self.groupId = group.id
			self.repositoryPath = group.header.path
			self.repositoryName = group.header.name
			self.defaultBranch = group.header.defaultBranch
			self.youtrackBaseURL = group.header.youtrackBaseURL
			self.targets = group.worktrees.compactMap(Target.init(row:))
			self.workingPaths = workingPaths
		}

		var isRemoving: Bool {
			if case .removing = phase {
				return true
			}
			return false
		}

		var selectedCount: Int {
			worktrees.count(where: \.isSelected)
		}

		/// Worktrees whose removal was tried, whether or not it worked.
		var endedCount: Int {
			worktrees.count { $0.outcome != nil }
		}

		var removedCount: Int {
			worktrees.count {
				if case .removed = $0.outcome {
					return true
				}
				return false
			}
		}

		/// A Claude that starts working while the sheet is up unticks its worktree, one waiting its
		/// turn included. The user can tick it again.
		mutating func setWorkingPaths(_ paths: Set<String>) {
			guard paths != workingPaths else {
				return
			}

			workingPaths = paths
			for id in worktrees.ids {
				let isWorking = paths.contains(id)
				if isWorking, worktrees[id: id]?.isClaudeWorking == false, worktrees[id: id]?.outcome == nil,
				   phase != .removing(id) {
					worktrees[id: id]?.isSelected = false
				}
				worktrees[id: id]?.isClaudeWorking = isWorking
			}
		}
	}

	/// A worktree to check, with what its row already knows.
	struct Target: Equatable, Sendable {
		struct Merge: Equatable, Sendable {
			let url: String
			let provider: PullRequestProvider
			let commit: String
		}

		let path: String
		let title: String
		let branchName: String
		let isFolderMissing: Bool
		let ticketId: String?
		let ticketState: TicketState?
		/// Set when the row has seen the PR/MR merged, which is final: it is not asked for again. Any
		/// other row is, since it may not have loaded (it does so once scrolled into view) or its
		/// PR/MR may have been merged since.
		let knownMerge: Merge?

		/// Nil for a row that cannot have a PR/MR of its own (detached HEAD, the default branch) and
		/// for one already being removed.
		init?(row: RepositoryRowReducer.State) {
			guard
				let branchName = row.branchName,
				!DefaultBranchResolver.isDefaultBranch(branchName, configured: row.defaultBranch),
				!row.deleteWorktreeButton.holdsRowAfterRemoval
			else {
				return nil
			}

			path = row.path
			title = row.formattedBranchName
			self.branchName = branchName
			isFolderMissing = row.isFolderMissing
			ticketId = row.ticketId
			ticketState = row.ticketState
			if row.isPullRequestMerged, let url = row.prUrl, let provider = row.prProvider,
			   let commit = row.prHeadCommit {
				knownMerge = Merge(url: url, provider: provider, commit: commit)
			}
			else {
				knownMerge = nil
			}
		}
	}

	enum CheckResult: Equatable, Sendable {
		case notMerged
		case merged(MergedWorktree)
		case failed(String)
	}

	enum Action {
		case task
		case checked(CheckResult)
		case checkFinished
		case selectionChanged(id: MergedWorktree.ID, isSelected: Bool)
		case removeTapped
		case removalEnded(id: MergedWorktree.ID, MergedWorktree.Outcome)
		case stopTapped
		case closeTapped
	}

	/// Each check is a request and a `git status`; all at once would be one of each per worktree.
	private static let concurrentChecks = 6

	@Dependency(GitClient.self)
	private var gitClient

	@Dependency(PullRequestClient.self)
	private var pullRequestClient

	@Dependency(YouTrackClient.self)
	private var youTrackClient

	@Dependency(WorktreeRemovalClient.self)
	private var worktreeRemovalClient

	@Dependency(\.dismiss)
	private var dismiss

	var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case .task:
				return checkTargets(of: state)

			case let .checked(result):
				state.checkedCount += 1
				switch result {
				case .notMerged:
					break

				case var .merged(worktree):
					worktree.isClaudeWorking = state.workingPaths.contains(worktree.path)
					worktree.isSelected = worktree.isSafeToRemove
					state.worktrees.append(worktree)
					// Checks finish in any order; the list keeps the group's.
					let order = Dictionary(
						state.targets.enumerated().map { ($0.element.path, $0.offset) },
						uniquingKeysWith: { first, _ in first }
					)
					state.worktrees.sort { order[$0.path, default: .max] < order[$1.path, default: .max] }

				case let .failed(message):
					if !state.checkErrors.contains(message) {
						state.checkErrors.append(message)
					}
				}
				return .none

			case .checkFinished:
				state.phase = .choosing
				return .none

			case let .selectionChanged(id, isSelected):
				guard
					state.phase == .checking || state.phase == .choosing,
					state.worktrees[id: id]?.canBeRemoved == true
				else {
					return .none
				}

				state.worktrees[id: id]?.isSelected = isSelected
				return .none

			case .removeTapped:
				guard state.phase == .choosing, state.selectedCount > 0 else {
					return .none
				}

				state.queue = state.worktrees.filter(\.isSelected).map(\.id)
				return removeNext(in: &state)

			case let .removalEnded(id, outcome):
				state.worktrees[id: id]?.outcome = outcome
				return removeNext(in: &state)

			case .stopTapped:
				state.isStopping = true
				return .none

			case .closeTapped:
				guard !state.isRemoving else {
					return .none
				}

				return .run { [dismiss] _ in await dismiss() }
			}
		}
	}

	// MARK: - Checking

	private func checkTargets(of state: State) -> Effect<Action> {
		@Shared(.youtrackAuthToken)
		var youtrackToken = ""

		return .run { [
			targets = state.targets,
			repositoryPath = state.repositoryPath,
			youtrackBaseURL = YouTrackURLBuilder.normalizedBase(state.youtrackBaseURL),
			youtrackToken
		] send in
			// The group's worktrees share their remotes, and a missing folder has none to read.
			let remote = await gitClient.getOriginRemote(at: repositoryPath)
			await withTaskGroup(of: CheckResult.self) { group in
				var remaining = targets.makeIterator()
				func startNext() {
					guard let target = remaining.next() else {
						return
					}

					group.addTask {
						await check(
							target,
							remote: remote,
							repositoryPath: repositoryPath,
							youtrackBaseURL: youtrackBaseURL,
							youtrackToken: youtrackToken
						)
					}
				}
				for _ in 0 ..< Self.concurrentChecks {
					startNext()
				}
				for await result in group {
					await send(.checked(result))
					startNext()
				}
			}
			await send(.checkFinished)
		}
	}

	private func check(
		_ target: Target,
		remote: GitRemote?,
		repositoryPath: String,
		youtrackBaseURL: String,
		youtrackToken: String
	) async -> CheckResult {
		let url: String
		let provider: PullRequestProvider
		let mergedCommit: String?
		if let merge = target.knownMerge {
			(url, provider, mergedCommit) = (merge.url, merge.provider, merge.commit)
		}
		else {
			guard let remote else {
				return .notMerged
			}

			do {
				let details = try await pullRequestClient.fetchDetails(remote: remote, branch: target.branchName)
				guard let details, details.state == .merged else {
					return .notMerged
				}

				(url, provider, mergedCommit) = (details.url, details.provider, details.headCommit)
			}
			catch {
				return .failed(RepositoryRowReducer.fetchErrorMessage(for: error, host: remote.host))
			}
		}

		var worktree = MergedWorktree(
			path: target.path,
			title: target.title,
			branchName: target.branchName,
			isFolderMissing: target.isFolderMissing,
			pullRequestURL: url,
			provider: provider,
			ticketId: target.ticketId,
			ticketState: target.ticketState,
			mergedCommit: mergedCommit
		)
		if target.isFolderMissing {
			worktree.localCommit = await gitClient.branchCommit(at: repositoryPath, branch: target.branchName)
		}
		else {
			let status = await gitClient.getCurrentBranch(at: target.path)
			if status.didSucceed {
				// Another branch was checked out since the scan; the PR/MR says nothing about it.
				guard status.branch == target.branchName else {
					return .notMerged
				}

				worktree.localCommit = status.headOid
				worktree.changeCount = Set((status.staged + status.unstaged).map(\.path)).count
			}
			worktree.isOperationInProgress = await gitClient.isOperationInProgress(at: target.path)
		}
		if worktree.ticketState == nil, let ticketId = target.ticketId, !youtrackBaseURL.isEmpty, !youtrackToken.isEmpty {
			// Only shown, so a failed lookup just leaves the state out.
			worktree.ticketState = try? await youTrackClient.fetchIssueDetails(
				for: ticketId,
				baseURL: youtrackBaseURL,
				authToken: youtrackToken
			).ticketState
		}
		return .merged(worktree)
	}

	// MARK: - Removing

	/// One at a time: they share a repository, whose worktree list and refs git locks as it writes,
	/// and stopping between two leaves nothing half done.
	private func removeNext(in state: inout State) -> Effect<Action> {
		guard
			!state.isStopping,
			let nextId = state.queue.first(where: { id in
				guard let worktree = state.worktrees[id: id] else {
					return false
				}
				return worktree.isSelected && worktree.canBeRemoved && worktree.outcome == nil
			}),
			let next = state.worktrees[id: nextId],
			let commit = next.localCommit
		else {
			state.phase = .finished
			// Nothing to report once every one went cleanly. One skipped, by Stop or by a Claude that
			// started working, is.
			let wentThrough = state.queue.allSatisfy { state.worktrees[id: $0]?.outcome == .removed(warnings: []) }
			return wentThrough ? .run { [dismiss] _ in await dismiss() } : .none
		}

		state.phase = .removing(next.id)
		let removal = WorktreeRemoval(
			name: next.branchName,
			path: next.path,
			repositoryPath: state.repositoryPath,
			defaultBranch: state.defaultBranch,
			deletesDerivedData: state.deleteDerivedDataOnWorktreeDelete,
			onlyIfFolderMissing: next.isFolderMissing,
			expectedBranch: WorktreeRemoval.ExpectedBranch(name: next.branchName, commit: commit)
		)
		return .run { [worktreeRemovalClient] send in
			do {
				let warnings = try await worktreeRemovalClient.remove(removal)
				await send(.removalEnded(id: removal.path, .removed(warnings: warnings)))
			}
			catch {
				await send(.removalEnded(id: removal.path, .failed(error.localizedDescription)))
			}
		}
	}
}
