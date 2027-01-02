import ActionButtons
import AppSettings
import ComposableArchitecture
import CreateWorktreeFeature
import GitActionsMenu
import GitCore
import GitGraphFeature
import GitHosting
import PullRequestMenu
import StagingFeature
import ToolsIntegration
import WorktreeRemovalFeature
import YouTrackMenu

// MARK: - Repository Row Reducer

/// The state is in `RepositoryRowState.swift`, the folder, YouTrack and PR lookups in
/// `RepositoryRowFetching.swift`.
@Reducer
struct RepositoryRowReducer {
	enum Action {
		/// What the list has to do for the row. `RepoGroupReducer` passes it on with the row's path, so
		/// the list acts on this alone and on none of the row's other actions.
		@CasePathable
		enum Delegate: Equatable {
			/// Open the built-in terminal here.
			case openTerminal
			/// Open a new terminal tab here that types `command`, once.
			case runInNewTerminalTab(command: String)
			/// Start Claude on this in a background tab, if it still is due
			/// (`PullRequestMenuReducer.State.startAutomaticFix`) and no Claude is at work here.
			case automaticFixDue(DueFix)
			/// Paste the notes into the Claude running here.
			case sendNotesToClaude(messages: [String])
			/// The host refused a change to the PR/MR. The list's to show: this row may be off screen, or
			/// behind another repository's terminal, by the time the answer comes.
			case pullRequestChangeFailed(title: String, message: String)
			/// The git menu is up to date with the folder: after a status read, or when its poll saw a
			/// merge end.
			case gitStatusRead
			/// YouTrack answered about the row's ticket, whose state may have changed.
			case ticketFetched
			/// Rescan the group, then open `path` in the built-in terminal when `launch` asks for it.
			case worktreeCreated(path: String, launch: WorktreeTerminalLaunch?)
			/// The worktree is gone, but its row has to stay until the user has read the warning.
			/// `worktreeDeleted` follows then.
			case worktreeDeletedWithWarning
			case worktreeDeleted
		}

		case delegate(Delegate)
		case onAppear
		case refresh
		/// Something the row shows changed on disk (`GitRepositoryWatcherClient`): a checkout in the
		/// terminal, an edit, a commit, a fetch. Unlike `refresh`, it asks the network only when the
		/// branch or its upstream moved — it can arrive on every save.
		case changedOnDisk(GitRepositoryChange.Kind)
		case didFetchStatus(GitPorcelainStatus, GitOngoingOperation?)
		/// `didFetchStatus` for a fetch started by `changedOnDisk`.
		case didFetchStatusAfterChangeOnDisk(GitPorcelainStatus, GitOngoingOperation?)
		/// `ticketId` is the ticket the fetch asked about; an answer for another one is dropped.
		case didFetchYouTrack(IssueDetails?, ticketId: String?)
		/// `branch` is the branch the fetch asked about; an answer for another one is dropped.
		case didFetchPullRequest(PullRequestDetails?, branch: String?)
		case didFetchPullRequestFailed(String, branch: String)
		case openRepositoryDetail
		case openTerminalForRepo
		case pullRequestMenu(PullRequestMenuReducer.Action)
		/// The folder was read for this fix (`readFolder(beforeStarting:in:)`).
		case didReadFolder(beforeStarting: DueFix)
		case repositoryIconTapped
		case repositoryDetail(PresentationAction<RepositoryDetail.Action>)
		case gitGraph(PresentationAction<GitGraphReducer.Action>)
		case xcodeButton(XcodeProjectButtonReducer.Action)
		case tuistButton(TuistButtonReducer.Action)
		case xcodeGenButton(XcodeGenButtonReducer.Action)
		case terminalButton(TerminalButtonReducer.Action)
		case claudeCodeButton(ClaudeCodeButtonReducer.Action)
		case androidStudioButton(AndroidStudioButtonReducer.Action)
		case ticketButton(TicketButtonReducer.Action)
		case youtrackButton(YouTrackButtonReducer.Action)
		case webButton(WebButtonReducer.Action)
		case shareButton(ShareButtonReducer.Action)
		case deleteWorktreeButton(DeleteWorktreeButtonReducer.Action)
		case createWorktreeButton(CreateWorktreeButtonReducer.Action)
		case gitActionsMenu(GitActionsMenuReducer.Action)
	}

	@Dependency(GitClient.self)
	var gitClient

	@Dependency(YouTrackClient.self)
	var youTrackClient

	@Dependency(PullRequestClient.self)
	var pullRequestClient

	var body: some Reducer<State, Action> {
		Scope(\.xcodeButton, action: \.xcodeButton) {
			XcodeProjectButtonReducer()
		}

		Scope(\.tuistButton, action: \.tuistButton) {
			TuistButtonReducer()
		}

		Scope(\.xcodeGenButton, action: \.xcodeGenButton) {
			XcodeGenButtonReducer()
		}

		Scope(\.terminalButton, action: \.terminalButton) {
			TerminalButtonReducer()
		}

		Scope(\.claudeCodeButton, action: \.claudeCodeButton) {
			ClaudeCodeButtonReducer()
		}

		Scope(\.androidStudioButton, action: \.androidStudioButton) {
			AndroidStudioButtonReducer()
		}

		Scope(\.shareButton, action: \.shareButton) {
			ShareButtonReducer()
		}

		Scope(\.deleteWorktreeButton, action: \.deleteWorktreeButton) {
			DeleteWorktreeButtonReducer()
		}

		Scope(\.createWorktreeButton, action: \.createWorktreeButton) {
			CreateWorktreeButtonReducer()
		}

		Scope(\.gitActionsMenu, action: \.gitActionsMenu) {
			GitActionsMenuReducer()
		}

		Scope(\.pullRequestMenu, action: \.pullRequestMenu) {
			PullRequestMenuReducer()
		}

		Reduce { state, action in
			switch action {
			case .openRepositoryDetail:
				state.repositoryDetail = RepositoryDetail.State(
					repositoryPath: state.path,
					iosSubfolderPath: state.settings.iosSubfolderPath,
					reviewTarget: state.reviewTarget
				)
				return .none

			case .openTerminalForRepo:
				return .send(.delegate(.openTerminal))

			case let .didReadFolder(fix):
				state.fixAwaitingStatus = nil
				return .send(.delegate(.automaticFixDue(fix)))

			case let .pullRequestMenu(.delegate(action)):
				switch action {
				case let .claudeRequested(command):
					return .send(.delegate(.runInNewTerminalTab(command: command)))
				case let .automaticFixDue(fix):
					return readFolder(beforeStarting: fix, in: &state)
				case .pullRequestOutdated:
					return fetchPullRequest(for: state)
				case let .changeFailed(title, message):
					return .send(.delegate(.pullRequestChangeFailed(title: title, message: message)))
				}

			case .repositoryIconTapped:
				// Opening and browsing only read (`git log`/`git show`); the graph writes only
				// through its commit menu, and reports back through its delegate.
				state.gitGraph = .forRepository(path: state.path, name: state.name)
				return .none

			case .gitGraph(.presented(.delegate(.repositoryChanged))):
				return .send(.refresh)

			case let .gitGraph(.presented(.delegate(.worktreeCreated(path)))):
				// The list rescans the group on this, which is what makes the new worktree's row
				// appear. The rescan merges rows, so this one — and the open graph — survive it.
				return .send(.delegate(.worktreeCreated(path: path, launch: nil)))

			case .onAppear:
				guard !state.isLoaded else {
					return .none
				}

				state.isLoaded = true
				return .merge(
					fetchBranchInfo(for: &state),
					.send(.gitActionsMenu(.onAppear)),
					.send(.xcodeButton(.onAppear))
				)

			case .refresh:
				return .merge(
					fetchBranchInfo(for: &state),
					.send(.gitActionsMenu(.refresh)),
					.send(.xcodeButton(.refresh))
				)

			case let .changedOnDisk(kinds):
				guard kinds.contains(.status) else {
					return kinds.contains(.stash) ? .send(.gitActionsMenu(.refresh)) : .none
				}

				if kinds.contains(.stash) {
					state.isStashCheckPending = true
				}
				return fetchBranchInfo(for: &state, afterChangeOnDisk: true)

			case let .didFetchStatus(status, operation):
				state.isRefreshingStatus = false
				return applyStatus(status, ongoingOperation: operation, afterChangeOnDisk: false, to: &state)

			case let .didFetchStatusAfterChangeOnDisk(status, operation):
				return applyStatus(status, ongoingOperation: operation, afterChangeOnDisk: true, to: &state)

			case let .didFetchYouTrack(details, ticketId):
				// The row moved to another ticket while this was in flight; `applyStatus` already
				// cleared that ticket's state, and an answer about it must not bring it back.
				guard ticketId == state.ticketId else {
					return .none
				}

				state.androidCR = details?.androidCR
				state.iosCR = details?.iosCR
				state.androidReviewerName = details?.androidReviewerName
				state.iosReviewerName = details?.iosReviewerName
				state.ticketState = details?.ticketState
				state.youtrackButton = makeYouTrackButton(
					ticketId: state.ticketId,
					baseURL: state.settings.youtrackBaseURL,
					details: details,
					existing: state.youtrackButton
				)
				return .send(.delegate(.ticketFetched))

			case let .didFetchPullRequest(details, branch):
				// Same for a PR answer about a branch the row has left.
				guard branch == state.branchName else {
					return .none
				}

				state.pullRequestMenu.show(details, of: branch)
				state.prFetchError = nil
				state.shareButton.updatePRURL(details?.url)
				guard let fix = state.pullRequestMenu.dueFix else {
					return .none
				}

				return readFolder(beforeStarting: fix, in: &state)

			case let .didFetchPullRequestFailed(message, branch):
				guard branch == state.branchName else {
					return .none
				}

				state.prFetchError = message
				return .none

			case let .deleteWorktreeButton(action):
				switch action {
				// On the warning path the rescan waits for the alert's dismissal —
				// refreshing immediately would rebuild the rows and destroy the
				// alert before the user can read it.
				case .didRemoveSuccessfully, .removalWarningAlert(.dismiss):
					return .send(.delegate(.worktreeDeleted))
				case .didRemoveSuccessfullyWithWarning:
					return .send(.delegate(.worktreeDeletedWithWarning))
				default:
					return .none
				}

			case let .createWorktreeButton(action):
				if case let .didCreateSuccessfully(_, _, worktreePath, launch) = action {
					return .send(.delegate(.worktreeCreated(path: worktreePath, launch: launch)))
				}
				return .none

			case let .gitActionsMenu(action):
				switch action {
				case .abortButton(.abortCompleted),
				     .checkoutDefaultBranchButton(.checkoutAndPullCompleted),
				     .checkoutDefaultBranchButton(.checkoutCompleted),
				     .discardButton(.discardCompleted),
				     .fetchButton(.fetchCompleted),
				     .mergeMasterButton(.mergeMasterCompleted),
				     .pullButton(.pullCompleted),
				     .pushButton(.pushCompleted),
				     .stashButton(.stashApplyCompleted),
				     .stashButton(.stashClearCompleted),
				     .stashButton(.stashCompleted),
				     .stashButton(.stashPopCompleted):
					return .send(.refresh)

				case .didCheckGitStatus:
					// Comes after each status read, once the row took the status in, and from the menu's own
					// poll when a merge ends in between. The menu has run by now either way.
					return .send(.delegate(.gitStatusRead))

				default:
					return .none
				}

			case let .xcodeGenButton(.actionCompleted(xcodeGenAction, _)) where xcodeGenAction.generatesProject:
				// A first generate creates the project the Xcode button reported missing. Checked
				// after a failure too: XcodeGen may have written the project before opening it failed.
				return .send(.xcodeButton(.refresh))

			case .youtrackButton(.delegate(.stateChanged)):
				// Re-read the issue: the state chip and the set of reachable transitions both
				// changed, and only YouTrack knows the new ones.
				return fetchYouTrack(for: state)

			case let .repositoryDetail(.presented(.delegate(.sendNotesToClaude(_, messages)))):
				return .send(.delegate(.sendNotesToClaude(messages: messages)))

			case .repositoryDetail(.dismiss):
				// Refresh when detail view is closed to pick up any staging changes
				return .send(.refresh)

			default:
				return .none
			}
		}
		.ifLet(\.ticketButton, action: \.ticketButton) {
			TicketButtonReducer()
		}
		.ifLet(\.youtrackButton, action: \.youtrackButton) {
			YouTrackButtonReducer()
		}
		.ifLet(\.webButton, action: \.webButton) {
			WebButtonReducer()
		}
		.ifLet(\.$repositoryDetail, action: \.repositoryDetail) {
			RepositoryDetail()
		}
		.ifLet(\.$gitGraph, action: \.gitGraph) {
			GitGraphReducer()
		}

		// Last, so that it has whatever the action changed.
		Reduce { state, _ in
			state.updatePullRequestMenu()
			return .none
		}
	}
}
