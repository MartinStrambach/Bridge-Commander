import AppSettings
import AppUI
import ComposableArchitecture
import Foundation
import GitCore
import ToolsIntegration

public typealias FileChange = GitCore.FileChange
typealias FileChangeStatus = GitCore.FileChangeStatus

public struct PendingSelection: Equatable, Sendable {
	let sourceIndex: Int
	let sourceWasUnstaged: Bool
}

/// What came of handing the diff notes to the worktree's Claude.
public enum DiffNotesDelivery: Equatable, Sendable {
	case sent
	/// Claude has a dialog up, which would take the notes as its answer.
	case claudeBlocked
	case claudeNotRunning
}

@Reducer
public struct RepositoryDetail: Sendable {
	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		/// What the whole branch is compared with.
		let reviewTarget: BranchReviewTarget
		/// Not `scope`, which would hide the store's own `scope` method.
		var changesScope = ChangesScope.uncommitted
		var diffViewer: FileDiffViewer.State
		var mergeStatus: MergeStatus.State
		var staged: FileChangeList.State
		var unstaged: FileChangeList.State
		/// The whole branch's files.
		var branch: FileChangeList.State
		/// What `branch` lists, or why it lists nothing. Nil until the first answer.
		var branchReview: Result<GitBranchReview, GitBranchReviewProblem>?
		/// The file that was open when the scope was switched, to open again in the other one.
		var fileIdToKeep: String?
		/// The open PR's/MR's unresolved discussions, which the whole branch's diffs show.
		var discussions: ReviewDiscussions.State
		/// The discussions that are about none of the branch's files.
		var discussionsElsewhere: [DiffDiscussion] = []
		var alert: ScrollableAlert?
		@Presents
		var commitSheet: CommitReducer.State?
		var unpushedCommitsCount: Int = 0
		var isPushing: Bool = false
		var isLoadingChanges: Bool = false
		var pendingSelection: PendingSelection?

		/// The files of the scope on screen.
		private var listedFiles: [FileChange] {
			switch changesScope {
			case .uncommitted: staged.files + unstaged.files
			case .wholeBranch: branch.files
			}
		}

		var hasChanges: Bool {
			!listedFiles.isEmpty
		}

		var canCommit: Bool {
			changesScope == .uncommitted && !staged.files.isEmpty
		}

		var totalAddedLines: Int {
			listedFiles.compactMap(\.addedLines).reduce(0, +)
		}

		var totalRemovedLines: Int {
			listedFiles.compactMap(\.removedLines).reduce(0, +)
		}

		public init(
			repositoryPath: String,
			iosSubfolderPath: String,
			reviewTarget: BranchReviewTarget = BranchReviewTarget(),
			pullRequest: ReviewedPullRequest? = nil
		) {
			self.repositoryPath = repositoryPath
			self.reviewTarget = reviewTarget
			self.discussions = ReviewDiscussions.State(repositoryPath: repositoryPath, pullRequest: pullRequest)
			self.diffViewer = FileDiffViewer.State(repositoryPath: repositoryPath)
			self.mergeStatus = MergeStatus.State(repositoryPath: repositoryPath)
			self.staged = FileChangeList.State(repositoryPath: repositoryPath, iosSubfolderPath: iosSubfolderPath, listType: .staged)
			self.unstaged = FileChangeList.State(repositoryPath: repositoryPath, iosSubfolderPath: iosSubfolderPath, listType: .unstaged)
			self.branch = FileChangeList.State(repositoryPath: repositoryPath, iosSubfolderPath: iosSubfolderPath, listType: .branch)
		}

		/// Shows the discussions on the files listed now. Before they were read there is nothing to
		/// show, and what the user chose earlier is kept.
		mutating func updateDiscussions() {
			guard let placed = discussions.placed else {
				return
			}

			diffViewer.showDiscussions(placed)
			branch.discussionCounts = placed.counts(in: branch.files)
			discussionsElsewhere = placed.displayElsewhere(than: branch.files)
		}
	}

	public enum Action {
		case alertDismissed
		case cancelButtonTapped
		case commitButtonTapped
		case commitSheet(PresentationAction<CommitReducer.Action>)
		case pushButtonTapped
		case pushCompleted(result: GitPushHelper.PushResult?, error: GitError?)
		case deleteFilesCompleted([FileChange])
		case discardFilesCompleted([FileChange])
		case diffViewer(FileDiffViewer.Action)
		case discussions(ReviewDiscussions.Action)
		case loadChanges
		case loadChangesResponse(GitFileChanges)
		case loadBranchResponse(Result<GitBranchReview, GitBranchReviewProblem>)
		case scopeChanged(ChangesScope)
		case mergeStatus(MergeStatus.Action)
		case openTerminalButtonTapped
		case selectFile(FileChange, isStaged: Bool)
		case branch(FileChangeList.Action)
		case staged(FileChangeList.Action)
		case stageFilesCompleted(PendingSelection)
		case unstaged(FileChangeList.Action)
		case unstageFilesCompleted(PendingSelection)
		case operationCompleted(Result<Void, Error>)
		/// The parent's answer to `Delegate.sendNotesToClaude`.
		case notesDelivered(DiffNotesDelivery)
		case delegate(Delegate)

		@CasePathable
		public enum Delegate: Equatable {
			/// Put these lines in the prompt of the repository's Claude tab, unsent. The terminals
			/// belong to the presenting feature, which answers with `notesDelivered`.
			case sendNotesToClaude(repositoryPath: String, messages: [String])
		}
	}

	private nonisolated enum CancellableId: Hashable {
		case loadChanges
	}

	@Dependency(GitStagingClient.self)
	private var gitStagingClient

	@Dependency(GitBranchReviewClient.self)
	private var gitBranchReviewClient

	@Dependency(GitClient.self)
	private var gitClient

	@Dependency(\.dismiss)
	private var dismiss

	@Shared(.terminalApp)
	private var terminalApp = TerminalApp.systemTerminal

	@Shared(.terminalOpeningBehavior)
	private var terminalOpeningBehavior = TerminalOpeningBehavior.newTab

	public init() {}

	public var body: some Reducer<State, Action> {
		Scope(\.staged, action: \.staged) { FileChangeList() }
		Scope(\.unstaged, action: \.unstaged) { FileChangeList() }
		Scope(\.branch, action: \.branch) { FileChangeList() }
		Scope(\.diffViewer, action: \.diffViewer) { FileDiffViewer() }
		Scope(\.discussions, action: \.discussions) { ReviewDiscussions() }
		Scope(\.mergeStatus, action: \.mergeStatus) { MergeStatus() }

		Reduce { state, action in
			switch action {
			case .loadChanges,
			     .operationCompleted(.success):
				return loadChanges(state: &state)

			case let .scopeChanged(scope):
				guard scope != state.changesScope else {
					return .none
				}

				state.changesScope = scope
				state.mergeStatus.canWrite = scope == .uncommitted
				state.pendingSelection = nil
				state.fileIdToKeep = state.diffViewer.fileId ?? state.fileIdToKeep
				// The base may have moved since the branch was last looked at, so that starts afresh.
				state.branchReview = nil
				state.branch.files = []
				state.branch.selectedFileIds = []
				state.branch.isLoading = true
				state.diffViewer.clearSelection()
				return loadChanges(state: &state)

			case let .loadBranchResponse(result):
				guard state.changesScope == .wholeBranch else {
					return .none
				}

				state.isLoadingChanges = false
				state.branch.isLoading = false
				state.branchReview = result
				let review = try? result.get()
				state.branch.files = review?.files ?? []
				state.unpushedCommitsCount = review?.unpushedCount ?? state.unpushedCommitsCount
				let fileId = state.diffViewer.fileId ?? state.fileIdToKeep
				state.fileIdToKeep = nil
				state.updateDiscussions()
				let selection = selectBranchFile(at: state.branch.files.firstIndex { $0.id == fileId } ?? 0, state: &state)
				guard let review else {
					return selection
				}
				return .merge(selection, .send(.discussions(.branchRead(mergeBase: review.base.mergeBase))))

			case .discussions(.located):
				state.updateDiscussions()
				return .none

			case let .loadChangesResponse(changes):
				guard state.changesScope == .uncommitted else {
					return .none
				}

				state.isLoadingChanges = false
				state.staged.isLoading = false
				state.staged.files = changes.staged
				state.unstaged.isLoading = false
				state.unstaged.files = changes.unstaged
				state.unpushedCommitsCount = changes.unpushedCount
				let pendingSelection = state.pendingSelection
				state.pendingSelection = nil
				let fileIdToKeep = state.fileIdToKeep
				state.fileIdToKeep = nil
				if pendingSelection == nil, state.diffViewer.fileId == nil, let fileIdToKeep {
					if let file = changes.unstaged.first(where: { $0.id == fileIdToKeep }) {
						return .send(.selectFile(file, isStaged: false))
					}
					if let file = changes.staged.first(where: { $0.id == fileIdToKeep }) {
						return .send(.selectFile(file, isStaged: true))
					}
				}
				return handleAutoSelection(
					state: &state,
					staged: changes.staged,
					unstaged: changes.unstaged,
					pendingSelection: pendingSelection
				)

			case let .selectFile(file, isStaged):
				if isStaged {
					state.staged.selectedFileIds = [file.id]
					state.unstaged.selectedFileIds = []
				}
				else {
					state.unstaged.selectedFileIds = [file.id]
					state.staged.selectedFileIds = []
				}
				return .send(.diffViewer(.load(file, isStaged ? .staged : .unstaged)))

			case let .unstaged(.delegate(.toggleAll(files))):
				guard !files.isEmpty else {
					return .none
				}

				let stagedFileIds = Set(files.map(\.id))
				let lastIndex = state.unstaged.files.lastIndex(where: { stagedFileIds.contains($0.id) }) ?? 0
				let selection = PendingSelection(sourceIndex: lastIndex, sourceWasUnstaged: true)
				return .run { [path = state.repositoryPath, paths = files.map(\.path)] send in
					do {
						try await gitStagingClient.stageFiles(path, paths)
						await send(.stageFilesCompleted(selection))
					}
					catch { await send(.operationCompleted(.failure(error))) }
				}

			case let .staged(.delegate(.toggleAll(files))):
				guard !files.isEmpty else {
					return .none
				}

				let unstagingFileIds = Set(files.map(\.id))
				let lastIndex = state.staged.files.lastIndex(where: { unstagingFileIds.contains($0.id) }) ?? 0
				let selection = PendingSelection(sourceIndex: lastIndex, sourceWasUnstaged: false)
				return .run { [path = state.repositoryPath, paths = files.map(\.path)] send in
					do {
						try await gitStagingClient.unstageFiles(path, paths)
						await send(.unstageFilesCompleted(selection))
					}
					catch { await send(.operationCompleted(.failure(error))) }
				}

			// The selection is stored only now, so a refresh that answers while git is still
			// staging cannot take it; the load below cancels any refresh still in flight.
			case let .stageFilesCompleted(selection),
			     let .unstageFilesCompleted(selection):
				state.pendingSelection = selection
				return loadChanges(state: &state)

			case let .unstaged(.delegate(.discardChanges(files))):
				guard !files.isEmpty else {
					return .none
				}

				return .run { [path = state.repositoryPath, paths = files.map(\.path)] send in
					do {
						try await gitStagingClient.discardFileChanges(path, paths)
						await send(.discardFilesCompleted(files))
					}
					catch { await send(.operationCompleted(.failure(error))) }
				}

			case let .deleteFilesCompleted(files),
			     let .discardFilesCompleted(files):
				return removeFromUnstaged(files, state: &state)

			case let .unstaged(.delegate(.deleteUntracked(files))):
				guard !files.isEmpty else {
					return .none
				}

				return .run { [path = state.repositoryPath, paths = files.map(\.path)] send in
					do {
						try await gitStagingClient.deleteUntrackedFiles(path, paths)
						await send(.deleteFilesCompleted(files))
					}
					catch { await send(.operationCompleted(.failure(error))) }
				}

			case let .unstaged(.delegate(.deleteConflicted(files))):
				guard !files.isEmpty else {
					return .none
				}

				return .run { [path = state.repositoryPath, paths = files.map(\.path)] send in
					do {
						try await gitStagingClient.deleteConflictedFiles(path, paths)
						await send(.deleteFilesCompleted(files))
					}
					catch {
						await send(.operationCompleted(.failure(error)))
					}
				}

			case let .diffViewer(.loadResponse(.success(_?), _, .branch(mergeBase))):
				// The file may have been edited since the branch was read, and its numbers are new ones.
				return .send(.discussions(.branchRead(mergeBase: mergeBase)))

			case let .diffViewer(.delegate(.fileHasNoChanges(fileId, .branch))):
				let index = state.branch.files.firstIndex { $0.id == fileId } ?? 0
				state.branch.files.removeAll { $0.id == fileId }
				state.updateDiscussions()
				return selectBranchFile(at: index, state: &state)

			case let .diffViewer(.delegate(.fileHasNoChanges(fileId, version))):
				let isStaged = version == .staged
				let list = isStaged ? state.staged.files : state.unstaged.files
				let index = list.firstIndex(where: { $0.id == fileId }) ?? 0
				if isStaged {
					state.staged.files.removeAll { $0.id == fileId }
				}
				else {
					state.unstaged.files.removeAll { $0.id == fileId }
				}
				let pending = PendingSelection(sourceIndex: index, sourceWasUnstaged: !isStaged)
				return handleAutoSelection(
					state: &state,
					staged: state.staged.files,
					unstaged: state.unstaged.files,
					pendingSelection: pending
				)

			case let .diffViewer(.delegate(.stageHunk(file, hunk))):
				return .run { [path = state.repositoryPath] send in
					await send(.operationCompleted(Result { try await gitStagingClient.stageHunk(path, file, hunk) }))
				}

			case let .diffViewer(.delegate(.unstageHunk(file, hunk))):
				return .run { [path = state.repositoryPath] send in
					await send(.operationCompleted(Result { try await gitStagingClient.unstageHunk(path, file, hunk) }))
				}

			case let .diffViewer(.delegate(.discardHunk(file, hunk))):
				return .run { [path = state.repositoryPath] send in
					await send(.operationCompleted(Result { try await gitStagingClient.discardHunk(path, file, hunk) }))
				}

			case let .diffViewer(.delegate(.sendNotes(messages))):
				return .send(.delegate(.sendNotesToClaude(repositoryPath: state.repositoryPath, messages: messages)))

			case .notesDelivered(.sent):
				state.diffViewer.updateNotes {
					$0.notes = []
					$0.discussions = []
				}
				// Out of the way of the tab the notes now wait in.
				return .run { _ in await dismiss() }

			case .notesDelivered(.claudeBlocked):
				state.alert = ScrollableAlert(
					title: "Claude Is Waiting for an Answer",
					message: "Claude is asking something in this worktree's terminal. Answer it, then send the notes again. They are kept until then.",
					isError: true
				)
				return .none

			case .notesDelivered(.claudeNotRunning):
				state.alert = ScrollableAlert(
					title: "Claude Is Not Running Here",
					message: "None of this worktree's terminal tabs has Claude Code at its prompt. Start it in one, then send the notes again. They are kept until then.",
					isError: true
				)
				return .none

			// selection — child already updated its own selectedFileIds via Scope;
			// parent clears the other list and triggers diff load. A list on its way out of the window
			// can still report one, which must not replace what the scope on screen shows.
			case .staged(.updateSelection) where state.changesScope != .uncommitted,
			     .unstaged(.updateSelection) where state.changesScope != .uncommitted,
			     .branch(.updateSelection) where state.changesScope != .wholeBranch:
				return .none

			case let .staged(.updateSelection(ids)):
				state.unstaged.selectedFileIds = []
				guard
					let firstId = ids.first,
					let file = state.staged.files.first(where: { $0.id == firstId })
				else {
					state.diffViewer.clearSelection()
					return .none
				}

				return .send(.diffViewer(.load(file, .staged)))

			case let .unstaged(.updateSelection(ids)):
				state.staged.selectedFileIds = []
				guard
					let firstId = ids.first,
					let file = state.unstaged.files.first(where: { $0.id == firstId })
				else {
					state.diffViewer.clearSelection()
					return .none
				}

				return .send(.diffViewer(.load(file, .unstaged)))

			case let .branch(.updateSelection(ids)):
				guard
					case let .success(review) = state.branchReview,
					let firstId = ids.first,
					let file = state.branch.files.first(where: { $0.id == firstId })
				else {
					state.diffViewer.clearSelection()
					return .none
				}

				return .send(.diffViewer(.load(file, .branch(mergeBase: review.base.mergeBase))))

			case let .mergeStatus(.delegate(.operationCompleted(result))):
				return .send(.operationCompleted(result))

			case let .operationCompleted(.failure(error)):
				let title: String
				if let gitError = error as? GitError, case .mergeFailed = gitError {
					title = "Finish Merge Failed"
				} else if let gitError = error as? GitError, case let .abortFailed(operation, _) = gitError {
					title = "Abort \(operation.title) Failed"
				} else {
					title = "Operation Failed"
				}
				state.alert = ScrollableAlert(
					title: title,
					message: error.localizedDescription,
					isError: true
				)
				return .none

			case .pushButtonTapped:
				state.isPushing = true
				return .run { [path = state.repositoryPath] send in
					do {
						let result = try await GitPushHelper.push(at: path)
						await send(.pushCompleted(result: result, error: nil))
					}
					catch let error as GitError {
						await send(.pushCompleted(result: nil, error: error))
					}
					catch {
						await send(.pushCompleted(result: nil, error: nil))
					}
				}

			case let .pushCompleted(result: _, error: error):
				state.isPushing = false
				if let error {
					state.alert = ScrollableAlert(
						title: "Push Failed",
						message: error.localizedDescription,
						isError: true
					)
					return .none
				}
				return .send(.loadChanges)

			case .commitButtonTapped:
				state.commitSheet = CommitReducer.State(repositoryPath: state.repositoryPath)
				return .none

			case .commitSheet(.presented(.delegate(.commitSucceeded))):
				return .send(.operationCompleted(.success(())))

			case .alertDismissed:
				state.alert = nil
				return .none

			case .cancelButtonTapped:
				return .run { _ in await dismiss() }

			case .openTerminalButtonTapped:
				return .run { [path = state.repositoryPath, app = terminalApp, behavior = terminalOpeningBehavior] _ in
					try? await TerminalLauncher.openTerminal(at: path, app: app, behavior: behavior)
				}

			default:
				return .none
			}
		}
		.ifLet(\.$commitSheet, action: \.commitSheet) {
			CommitReducer()
		}
	}

	// MARK: - Helpers

	/// Every file-list load goes through here, under one cancel id: a newer load cancels the one
	/// in flight, so an older snapshot, or the other scope's, can never answer last and overwrite a
	/// newer one.
	private func loadChanges(state: inout State) -> EffectOf<RepositoryDetail> {
		state.isLoadingChanges = true
		let files: EffectOf<RepositoryDetail> = .merge(
			.run { [path = state.repositoryPath, scope = state.changesScope, target = state.reviewTarget] send in
				guard scope == .uncommitted else {
					await send(.loadBranchResponse(gitBranchReviewClient.fetchReview(path, target)))
					return
				}

				// Retry logic to handle git index race conditions
				var changes = await gitStagingClient.fetchFileChanges(path)
				if changes.staged.isEmpty, changes.unstaged.isEmpty {
					try await Task.sleep(nanoseconds: 200_000_000) // 200ms
					changes = await gitStagingClient.fetchFileChanges(path)
				}
				await send(.loadChangesResponse(changes))
			},
			.run { [path = state.repositoryPath] send in
				let operation = GitMergeDetector.ongoingOperation(at: path)
				await send(.mergeStatus(.loadStatusResponse(operation)))
			}
		)
		.cancellable(id: CancellableId.loadChanges, cancelInFlight: true)
		// The host is asked only while its discussions are on screen.
		return state.changesScope == .wholeBranch ? .merge(files, .send(.discussions(.load))) : files
	}

	/// Opens the branch's file at `index`, or the last one when there are fewer by now.
	private func selectBranchFile(at index: Int, state: inout State) -> EffectOf<RepositoryDetail> {
		let files = state.branch.files
		let selection: Set<FileChange.ID> = files.isEmpty ? [] : [files[min(index, files.count - 1)].id]
		return .send(.branch(.updateSelection(selection)))
	}

	private func removeFromUnstaged(_ files: [FileChange], state: inout State) -> EffectOf<RepositoryDetail> {
		// The scope was switched while git was still at it.
		guard state.changesScope == .uncommitted else {
			return loadChanges(state: &state)
		}

		let fileIds = Set(files.map(\.id))
		let lastIndex = state.unstaged.files.lastIndex(where: { fileIds.contains($0.id) }) ?? 0
		state.unstaged.files.removeAll { fileIds.contains($0.id) }
		let pending = PendingSelection(sourceIndex: lastIndex, sourceWasUnstaged: true)
		return handleAutoSelection(
			state: &state,
			staged: state.staged.files,
			unstaged: state.unstaged.files,
			pendingSelection: pending
		)
	}

	private func handleAutoSelection(
		state: inout State,
		staged: [FileChange],
		unstaged: [FileChange],
		pendingSelection: PendingSelection? = nil
	) -> EffectOf<RepositoryDetail> {
		if let pending = pendingSelection {
			let sourceList = pending.sourceWasUnstaged ? unstaged : staged
			let targetList = pending.sourceWasUnstaged ? staged : unstaged
			let sourceIsStaged = !pending.sourceWasUnstaged
			if pending.sourceIndex < sourceList.count {
				return .send(.selectFile(sourceList[pending.sourceIndex], isStaged: sourceIsStaged))
			}
			else if let last = sourceList.last {
				return .send(.selectFile(last, isStaged: sourceIsStaged))
			}
			else if let first = targetList.first {
				return .send(.selectFile(first, isStaged: !sourceIsStaged))
			}
		}
		else if let selectedFileId = state.diffViewer.fileId, let version = state.diffViewer.fileVersion {
			let wasStaged = version == .staged
			if wasStaged, let file = staged.first(where: { $0.id == selectedFileId }) {
				return .send(.selectFile(file, isStaged: true))
			}
			else if !wasStaged, let file = unstaged.first(where: { $0.id == selectedFileId }) {
				return .send(.selectFile(file, isStaged: false))
			}
			else if let firstUnstaged = unstaged.first {
				return .send(.selectFile(firstUnstaged, isStaged: false))
			}
			else if let firstStaged = staged.first {
				return .send(.selectFile(firstStaged, isStaged: true))
			}
		}
		else {
			if let firstUnstaged = unstaged.first {
				return .send(.selectFile(firstUnstaged, isStaged: false))
			}
			else if let firstStaged = staged.first {
				return .send(.selectFile(firstStaged, isStaged: true))
			}
		}
		state.diffViewer.clearSelection()
		return .none
	}
}
