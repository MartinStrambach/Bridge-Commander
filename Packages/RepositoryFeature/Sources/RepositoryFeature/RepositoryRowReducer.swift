import ActionButtons
import ClaudeCode
import ComposableArchitecture
import CreateWorktreeFeature
import Foundation
import GitActionsMenu
import GitCore
import GitGraphFeature
import GitHosting
import Settings
import StagingFeature
import ToolsIntegration
import WorktreeRemovalFeature
import YouTrackMenu

// MARK: - Repository Row Reducer

@Reducer
struct RepositoryRowReducer {
	@ObservableState
	struct State: Equatable, Identifiable {
		let id: String
		let path: String
		/// The repository the row's group is for: the row's own path, or for a worktree the one it
		/// belongs to. Nil only for a row built outside a group.
		let repositoryPath: String?
		var ticketId: String?

		var name: String
		var isWorktree: Bool
		/// Nil when HEAD is detached (`detachedHead` then names the commit) or not read yet.
		var branchName: String?
		/// The commit a detached HEAD points at, from the last status read.
		var detachedHead: String?

		/// The commit HEAD points at, from the last status read; nil until one succeeds.
		var headCommit: String?

		var unstagedChangesCount: Int
		var stagedChangesCount: Int

		var unpushedCommitCount: Int
		var commitsBehindCount: Int
		var hasRemoteBranch: Bool
		var prUrl: String?
		var prState: PullRequestState?
		var prProvider: PullRequestProvider?
		/// The PR's own last commit (`PullRequestDetails.headCommit`). PRs are looked up by branch
		/// name, so a merged one says nothing about commits the branch has beyond this.
		var prHeadCommit: String?
		/// The branch the PR fields answer for. A scan can write a new `branchName` before its PR is
		/// looked up (`mergeGroupRows`), and until then the fields are the previous branch's.
		var prBranch: String?
		var pipelineState: PipelineState?
		var pipelineUrl: String?
		/// Whether the pipeline is a merge train's rather than the MR's own; changes its badge.
		var pipelineIsMergeTrain = false
		/// The open MR's place on a GitLab merge train, shown in the pipeline badge's tooltip.
		var prMergeTrain: MergeTrainStatus?
		/// Whether the open PR/MR conflicts with its target branch; tints the pipeline badge. Nil while
		/// the host has not worked it out, as after every push.
		var prHasConflicts: Bool?
		/// "Merge when ready" of the open PR/MR; nil when it cannot be told.
		var prAutoMerge: AutoMerge?
		/// The PRs/MRs whose "merge when ready" the host is being asked to change, by address.
		var autoMergeChanges: Set<String> = []
		var prUnresolvedDiscussions: Int?
		var prApprovals: ApprovalStatus?
		/// Why the last PR/MR fetch failed, as row-tooltip text. Nil while fetches
		/// succeed — including a confirmed "no PR" — so the warning self-clears.
		var prFetchError: String?
		var androidCR: CodeReviewState?
		var iosCR: CodeReviewState?
		var androidReviewerName: String?
		var iosReviewerName: String?
		var ticketState: TicketState?

		var xcodeButton: XcodeProjectButtonReducer.State
		var tuistButton: TuistButtonReducer.State
		var xcodeGenButton: XcodeGenButtonReducer.State
		var terminalButton: TerminalButtonReducer.State
		var claudeCodeButton: ClaudeCodeButtonReducer.State
		var androidStudioButton: AndroidStudioButtonReducer.State
		var ticketButton: TicketButtonReducer.State?
		/// Nil until a YouTrack fetch reports a state-machine State field with reachable
		/// transitions — there is nothing to offer otherwise, so the menu stays hidden.
		var youtrackButton: YouTrackButtonReducer.State?
		var webButton: WebButtonReducer.State?
		var shareButton: ShareButtonReducer.State
		var deleteWorktreeButton: DeleteWorktreeButtonReducer.State
		var createWorktreeButton: CreateWorktreeButtonReducer.State
		var gitActionsMenu: GitActionsMenuReducer.State

		var isLoaded = false
		/// A status fetch for `onAppear`/`refresh` is under way. A change on disk cancels it and
		/// fetches again, and that fetch must then still do what the refresh would have.
		var isRefreshingStatus = false
		/// What to start Claude on once the status fetch under way lands
		/// (`startAutomaticFixIfDue`). Here so that a fetch replacing that one still does it.
		var fixAwaitingStatus: DueFix?
		/// The last `git status` failed, so what the row says of the folder is from an earlier one.
		var isStatusOutdated = false
		/// The stash moved in the same change on disk as something `git status` must read. The stash
		/// menu is keyed on the branch, which that read may change, so it is checked once the read
		/// lands rather than alongside it under the branch the row knew before.
		var isStashCheckPending = false

		var supportsIOS: Bool
		var supportsMacOS: Bool
		var supportsAndroid: Bool
		var supportsTuist: Bool
		var supportsXcodeGen: Bool
		/// Empty when not (supportsIOS && supportsAndroid). Passed to Terminal, Claude Code, Android Studio.
		var mobileSubfolderPath: String
		/// Passed to Tuist, XcodeGen and Xcode: the Xcode project path shared by the iOS and macOS apps.
		var iosSubfolderPath: String
		/// Regex for extracting ticket IDs from branch names. Empty = no ticket parsing.
		var ticketIdRegex: String
		/// Per-group YouTrack instance base URL. Empty = YouTrack integration off (no ticket
		/// button, no issue fetch); ticket ID parsing itself stays governed by `ticketIdRegex`.
		var youtrackBaseURL: String
		/// Per-group configured default branch. Empty = master/main fallback.
		var defaultBranch: String

		@Presents
		var repositoryDetail: RepositoryDetail.State?

		@Presents
		var gitGraph: GitGraphReducer.State?

		/// What the pull request menu asks or reports.
		@Presents
		var pullRequestAlert: AlertState<PullRequestMenuAction.Alert>?

		@Shared(.automaticFixes)
		var automaticFixes: [String: AutomaticFixes] = [:]

		var isChangingAutoMerge: Bool {
			prUrl.map(autoMergeChanges.contains) == true
		}

		/// Git finds no worktree at `path` any more (`ScannedRepository.isFolderMissing`). Kept on the
		/// delete button, whose confirmation says so too.
		var isFolderMissing: Bool {
			get { deleteWorktreeButton.isFolderMissing }
			set { deleteWorktreeButton.isFolderMissing = newValue }
		}

		var formattedBranchName: String {
			@Shared(.branchNameRegex)
			var regex = "[a-zA-Z]+-\\d+[_/]"

			guard let branchName else {
				return name
			}

			return BranchNameFormatter.format(branchName, ticketId: ticketId, branchNameRegex: regex)
		}

		/// The group builds an iOS or macOS app: the Xcode button and Tuist apply. Only iOS also
		/// brings the simulator pane.
		var usesXcode: Bool {
			supportsIOS || supportsMacOS
		}

		/// The group builds a macOS app and no iOS one: Run starts it on this Mac, from the terminal
		/// toolbar rather than the simulator pane.
		var isMacOnly: Bool {
			supportsMacOS && !supportsIOS
		}

		/// A ticket was extracted but the group has no YouTrack URL, so the integration this row
		/// is configured for silently does nothing — surface that where the ticket button would be.
		var showsMissingYouTrackURLWarning: Bool {
			ticketId != nil && YouTrackURLBuilder.normalizedBase(youtrackBaseURL).isEmpty
		}

		/// What the action bar's approval slot shows.
		///
		/// Draft PRs deliberately report `.draft` instead of their review state: nobody
		/// is expected to review yet, so an "awaiting review" icon would read as a
		/// missing sign-off rather than a change that is not ready to be looked at.
		///
		/// Nil while the fetch has not answered yet, and for merged/closed PRs, whose
		/// review state is no longer actionable.
		///
		/// Also nil when the project requires no approvals at all: every MR there is
		/// trivially signed off, so the slot would sit on every row saying nothing.
		/// Requested changes are the exception — a blocking review does not come from
		/// an approval rule, so it is real regardless of how many approvals are
		/// required, and it is the row's only sign that someone is holding the
		/// change up.
		var approvalSlot: ApprovalSlot? {
			switch prState {
			case .draft:
				.draft
			case .ready:
				if let prApprovals,
				   !prApprovals.requiresNoApprovals || prApprovals.decision == .changesRequested {
					.review(prApprovals)
				}
				else {
					nil
				}
			case .merged,
			     .closed,
			     .none:
				nil
			}
		}

		/// What Claude can be asked to fix about the branch's PR/MR. Nothing while the row does not
		/// stand for its checkout, since Claude would be told that PR is checked out here.
		var pullRequestProblems: [PullRequestProblem] {
			guard showsPullRequestMenu else {
				return []
			}

			var problems: [PullRequestProblem] = []
			if prHasConflicts == true {
				problems.append(.conflicts)
			}
			if pipelineState == .failed {
				problems.append(.failedPipeline(url: pipelineUrl))
			}
			if let count = prUnresolvedDiscussions, count > 0 {
				problems.append(.unresolvedDiscussions(count))
			}
			return problems
		}

		init(
			path: String,
			name: String,
			branchName: String?,
			isWorktree: Bool = false,
			repositoryPath: String? = nil,
			isFolderMissing: Bool = false,
			supportsIOS: Bool = false,
			supportsMacOS: Bool = false,
			supportsAndroid: Bool = false,
			mobileSubfolderPath: String = "",
			iosSubfolderPath: String = "",
			supportsTuist: Bool = false,
			supportsXcodeGen: Bool = false,
			ticketIdRegex: String = "",
			xcodeFilePreference: XcodeFilePreference = .auto,
			supportsWeb: Bool = false,
			webIndexPath: String = "",
			defaultBranch: String = "",
			youtrackBaseURL: String = ""
		) {
			self.id = path
			self.path = path
			self.repositoryPath = repositoryPath
			self.name = name
			self.isWorktree = isWorktree

			self.branchName = branchName

			let ticketId: String? =
				if ticketIdRegex.isEmpty {
					nil
				}
				else {
					GitBranchDetector.extractTicketId(from: branchName ?? name, pattern: ticketIdRegex)
				}
			self.ticketId = ticketId
			self.ticketIdRegex = ticketIdRegex
			self.youtrackBaseURL = youtrackBaseURL
			self.defaultBranch = defaultBranch
			self.unstagedChangesCount = 0
			self.stagedChangesCount = 0

			self.unpushedCommitCount = 0
			self.commitsBehindCount = 0
			self.hasRemoteBranch = true

			self.supportsIOS = supportsIOS
			self.supportsMacOS = supportsMacOS
			self.supportsAndroid = supportsAndroid
			self.supportsTuist = supportsTuist
			self.supportsXcodeGen = supportsXcodeGen
			self.mobileSubfolderPath = mobileSubfolderPath
			self.iosSubfolderPath = iosSubfolderPath

			self.xcodeButton = .init(
				repositoryPath: path,
				iosSubfolderPath: iosSubfolderPath,
				xcodeFilePreference: xcodeFilePreference
			)
			self.tuistButton = .init(repositoryPath: path, iosSubfolderPath: iosSubfolderPath)
			self.xcodeGenButton = .init(
				repositoryPath: path,
				iosSubfolderPath: iosSubfolderPath,
				xcodeFilePreference: xcodeFilePreference
			)
			self.terminalButton = .init(repositoryPath: path, mobileSubfolderPath: mobileSubfolderPath)
			self.claudeCodeButton = .init(repositoryPath: path, mobileSubfolderPath: mobileSubfolderPath)
			self.androidStudioButton = .init(repositoryPath: path, mobileSubfolderPath: mobileSubfolderPath)
			let issueURL = ticketId.flatMap { YouTrackURLBuilder.issueURL(baseURL: youtrackBaseURL, ticketId: $0) }
			if let ticketId, let issueURL {
				self.ticketButton = .init(ticketId: ticketId, ticketURL: issueURL)
			}
			if supportsWeb, !webIndexPath.isEmpty {
				self.webButton = .init(repositoryPath: path, webIndexPath: webIndexPath)
			}

			self.shareButton = .init(
				branchName: branchName ?? name,
				ticketURL: issueURL ?? ""
			)
			self.deleteWorktreeButton = .init(
				name: branchName ?? name,
				path: path,
				defaultBranch: defaultBranch,
				repositoryPath: repositoryPath,
				isFolderMissing: isFolderMissing
			)
			self.createWorktreeButton = .init(repositoryPath: path)
			// `branchName ?? name`, not `name`: the menu's stash lookup keys off the branch,
			// and the repository name is only a stand-in until the status fetch lands.
			self.gitActionsMenu = .init(
				repositoryPath: path,
				currentBranch: branchName ?? name,
				defaultBranch: defaultBranch
			)
		}
	}

	enum Action {
		case onAppear
		case refresh
		/// Something the row shows changed on disk (`GitRepositoryWatcherClient`): a checkout in the
		/// terminal, an edit, a commit, a fetch. Unlike `refresh`, it asks the network only when the
		/// branch or its upstream moved — it can arrive on every save.
		case changedOnDisk(GitRepositoryChange.Kind)
		case didFetchStatus(GitPorcelainStatus, Bool)
		/// `didFetchStatus` for a fetch started by `changedOnDisk`.
		case didFetchStatusAfterChangeOnDisk(GitPorcelainStatus, Bool)
		/// `ticketId` is the ticket the fetch asked about; an answer for another one is dropped.
		case didFetchYouTrack(IssueDetails?, ticketId: String?)
		/// `branch` is the branch the fetch asked about; an answer for another one is dropped.
		case didFetchPullRequest(PullRequestDetails?, branch: String?)
		case didFetchPullRequestFailed(String, branch: String)
		case openRepositoryDetail
		case openTerminalForRepo
		case fixWithClaudeTapped([PullRequestProblem.Kind])
		case pullRequestMenu(PullRequestMenuAction)
		/// The list starts Claude on this in a background tab, if it still is due
		/// (`State.automaticFix`) and no Claude is at work here.
		case automaticFixDue(DueFix)
		/// The host refused a change to a PR/MR. The list says so: this row may be off screen, or
		/// behind another repository's terminal, by the time the answer comes.
		case pullRequestChangeFailed(title: String, message: String)
		/// The list opens a new terminal tab here that types `command`, once.
		case runInNewTerminalTab(command: String)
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
		case worktreeDeleted
		/// The list rescans the group, then opens `path` in the built-in terminal when `launch`
		/// asks for it.
		case worktreeCreated(path: String, launch: WorktreeTerminalLaunch?)
	}

	private nonisolated enum CancelID: Hashable {
		case statusFetch(String)
		case pullRequestFetch(String)
		case youTrackFetch(String)
	}

	@Dependency(GitClient.self)
	private var gitClient

	@Dependency(YouTrackClient.self)
	private var youTrackClient

	@Dependency(PullRequestClient.self)
	var pullRequestClient

	@Dependency(XcodeClient.self)
	private var xcodeClient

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

		Reduce { state, action in
			switch action {
			case .openRepositoryDetail:
				state.repositoryDetail = RepositoryDetail.State(
					repositoryPath: state.path,
					iosSubfolderPath: state.iosSubfolderPath
				)
				return .none

			case let .fixWithClaudeTapped(kinds):
				// Read afresh: a refresh can land while the menu is open, with other counts, or with
				// the problem gone (and this menu with it).
				let problems = state.pullRequestProblems.filter { kinds.contains($0.kind) }
				guard
					let prompt = problems.claudePrompt(url: state.prUrl ?? "", provider: state.prProvider)
				else {
					return .none
				}

				for kind in AutomaticFixKind.allCases where problems.contains(where: { $0.kind == kind.problem }) {
					state.recordFixStarted(kind, automatically: false)
				}
				return .send(.runInNewTerminalTab(command: ClaudeCommand.make(prompt: prompt)))

			case .automaticFixDue:
				state.fixAwaitingStatus = nil
				return .none

			case let .pullRequestMenu(action):
				return reduce(pullRequestMenu: action, into: &state)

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
				return .send(.worktreeCreated(path: path, launch: nil))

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

			case let .didFetchStatus(status, isMerge):
				state.isRefreshingStatus = false
				return applyStatus(status, isMerge: isMerge, afterChangeOnDisk: false, to: &state)

			case let .didFetchStatusAfterChangeOnDisk(status, isMerge):
				return applyStatus(status, isMerge: isMerge, afterChangeOnDisk: true, to: &state)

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
					baseURL: state.youtrackBaseURL,
					details: details,
					existing: state.youtrackButton
				)
				return .none

			case let .didFetchPullRequest(details, branch):
				// Same for a PR answer about a branch the row has left.
				guard branch == state.branchName else {
					return .none
				}

				state.prUrl = details?.url
				state.prState = details?.state
				state.prProvider = details?.provider
				state.prHeadCommit = details?.headCommit
				state.prBranch = branch
				state.pipelineState = details?.pipeline?.state
				state.pipelineUrl = details?.pipeline?.url
				state.pipelineIsMergeTrain = details?.pipeline?.isMergeTrain == true
				state.prMergeTrain = details?.state.isOpen == true ? details?.mergeTrain : nil
				state.prHasConflicts = details?.state.isOpen == true ? details?.hasConflicts : nil
				// Merged/closed PRs hide the badge — their discussions are no longer actionable.
				state.prUnresolvedDiscussions = details?.state.isOpen == true
					? details?.unresolvedDiscussionsCount
					: nil
				// Same reasoning for review state: once merged or closed there is nothing
				// left to approve. `approvalSlot` narrows this further for drafts.
				state.prApprovals = details?.state.isOpen == true
					? details?.approvals
					: nil
				state.prFetchError = nil
				state.prAutoMerge = details?.state.isOpen == true ? details?.autoMerge : nil
				state.shareButton.updatePRURL(details?.url)
				state.updateAutomaticFixes()
				return startAutomaticFixIfDue(in: &state)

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
					return .send(.worktreeDeleted)
				default:
					return .none
				}

			case let .createWorktreeButton(action):
				if case let .didCreateSuccessfully(_, _, worktreePath, launch) = action {
					return .send(.worktreeCreated(path: worktreePath, launch: launch))
				}
				return .none

			case let .gitActionsMenu(action):
				switch action {
				case .abortMergeButton(.abortMergeCompleted),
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
		.ifLet(\.$pullRequestAlert, action: \.pullRequestMenu.alert)
	}

	// MARK: - Private Helpers

	/// Builds the YouTrack menu's state, or nil when there is nothing to offer — no ticket, a
	/// failed fetch, or a State field that reports no reachable transitions.
	///
	/// A periodic refresh can land mid-transition, so the in-flight flag and any error alert are
	/// carried over from `existing`: dropping them would abort the progress indicator, dismiss
	/// the alert under the user, and re-open the double-tap the flag exists to prevent.
	private func makeYouTrackButton(
		ticketId: String?,
		baseURL: String,
		details: IssueDetails?,
		existing: YouTrackButtonReducer.State?
	) -> YouTrackButtonReducer.State? {
		guard
			let ticketId,
			let details,
			let stateFieldId = details.stateFieldId,
			!details.stateTransitions.isEmpty
		else {
			return nil
		}

		var button = YouTrackButtonReducer.State(
			ticketId: ticketId,
			baseURL: baseURL,
			stateFieldId: stateFieldId,
			currentState: details.ticketState,
			transitions: details.stateTransitions
		)
		if let existing, existing.ticketId == ticketId, existing.baseURL == baseURL {
			button.isApplying = existing.isApplying
			button.alert = existing.alert
		}
		return button
	}

	/// Writes a status fetch into the row, then asks YouTrack and the PR provider about the
	/// branch it found — always after a refresh, and after a change on disk only when the branch
	/// or its upstream moved.
	private func applyStatus(
		_ status: GitPorcelainStatus,
		isMerge: Bool,
		afterChangeOnDisk: Bool,
		to state: inout State
	) -> EffectOf<RepositoryRowReducer> {
		// `fetchBranchInfo` is the only place the repository is probed for an in-progress
		// merge; the menu used to repeat the same filesystem check on every refresh, so it
		// now takes the answer from here instead. Sent before the success guard so the
		// banner still clears when the status fetch itself fails.
		let syncMergeStatus: EffectOf<RepositoryRowReducer> =
			.send(.gitActionsMenu(.didCheckGitStatus(isMergeInProgress: isMerge)))
		// Sent after this reduce has written the branch, so the check reads under the new one.
		let pendingStashCheck: EffectOf<RepositoryRowReducer> =
			state.isStashCheckPending ? .send(.gitActionsMenu(.refresh)) : .none
		state.isStashCheckPending = false

		state.isStatusOutdated = !status.didSucceed
		guard status.didSucceed else {
			// The row keeps the branch and ticket it knew, and neither YouTrack nor the PR provider
			// needs the folder: a worktree whose folder is gone never gets a status, and showed no
			// ticket state at all while the lookups waited for one. A change on disk asks nothing,
			// as below.
			guard !afterChangeOnDisk else {
				return .merge(syncMergeStatus, pendingStashCheck)
			}

			return .merge(
				syncMergeStatus,
				fetchYouTrack(for: state),
				fetchPullRequest(for: state, afterFailedStatus: true),
				pendingStashCheck
			)
		}

		// A detached HEAD is on no branch, as the scan reports it too. Falling back to the folder
		// name there made the scan and each status read disagree, so every refresh flipped the
		// row's title and branch line, and looked up a PR for a branch named like the folder.
		let branch = status.isDetached ? nil : status.branch ?? state.branchName ?? state.name
		let branchChanged = branch != state.branchName
		let upstreamMoved = status.hasRemoteBranch != state.hasRemoteBranch
			|| status.behindCount != state.commitsBehindCount
			|| status.unpushedCount < state.unpushedCommitCount
		let unstaged = isMerge ? 0 : status.unstagedCount
		let staged = isMerge ? 0 : status.stagedCount
		// Failed YouTrack/PR fetches keep last-known state, so it must be dropped
		// here the moment its key changes — otherwise a checkout followed by a
		// failed fetch would keep showing the previous branch's data.
		if branchChanged {
			state.prUrl = nil
			state.prState = nil
			state.prProvider = nil
			state.prHeadCommit = nil
			state.prBranch = nil
			state.pipelineState = nil
			state.pipelineUrl = nil
			state.pipelineIsMergeTrain = false
			state.prMergeTrain = nil
			state.prHasConflicts = nil
			state.prAutoMerge = nil
			state.prUnresolvedDiscussions = nil
			state.prApprovals = nil
			state.prFetchError = nil
			state.shareButton.updatePRURL(nil)
		}
		state.branchName = branch
		state.detachedHead = status.isDetached ? status.headOid : nil
		state.headCommit = status.headOid
		let newTicketId = state.ticketIdRegex.isEmpty
			? nil
			: GitBranchDetector.extractTicketId(from: branch ?? state.name, pattern: state.ticketIdRegex)
		if newTicketId != state.ticketId {
			state.androidCR = nil
			state.iosCR = nil
			state.androidReviewerName = nil
			state.iosReviewerName = nil
			state.ticketState = nil
			state.youtrackButton = nil
		}
		state.ticketId = newTicketId
		state.ticketButton = newTicketId.flatMap { id in
			YouTrackURLBuilder.issueURL(baseURL: state.youtrackBaseURL, ticketId: id)
				.map { TicketButtonReducer.State(ticketId: id, ticketURL: $0) }
		}
		state.shareButton.updateTicketURL(state.ticketButton?.ticketURL ?? "")
		state.unstagedChangesCount = unstaged
		state.stagedChangesCount = staged
		state.gitActionsMenu.setCurrentBranch(branch ?? state.name)
		state.commitsBehindCount = status.behindCount
		state.hasRemoteBranch = status.hasRemoteBranch
		state.unpushedCommitCount = status.unpushedCount
		let hasChanges = unstaged > 0 || staged > 0
		state.gitActionsMenu.stashButton.hasChanges = hasChanges
		// Untracked files are reported in the unstaged array (status `.untracked`);
		// distinguish them so each discard button only shows when it would do work.
		let hasUntracked = !isMerge && status.unstaged.contains { $0.status == .untracked }
		let hasTrackedChanges = !isMerge
			&& (staged > 0 || status.unstaged.contains { $0.status != .untracked })
		state.gitActionsMenu.discardButton.hasTrackedChanges = hasTrackedChanges
		state.gitActionsMenu.discardButton.hasUntrackedFiles = hasUntracked
		state.gitActionsMenu.unpushedCommitsCount = status.unpushedCount
		state.gitActionsMenu.hasRemoteBranch = status.hasRemoteBranch
		// YouTrack and PR fetches are keyed on the ticket/branch resolved
		// above — running them in parallel with the status fetch would use
		// the pre-refresh values and resurrect stale state after a branch switch.
		guard afterChangeOnDisk else {
			return .merge(
				syncMergeStatus,
				fetchYouTrack(for: state),
				fetchPullRequest(for: state),
				pendingStashCheck
			)
		}

		// A change on disk can be any saved file, so the network is asked only when what it
		// answers about moved: the branch (its ticket and PR, and the stash the menu offers is
		// keyed on it too), or its upstream — a push, a fetch or a pull can change what the PR
		// shows. A local commit only adds to the unpushed count and asks nothing.
		if branchChanged {
			// Covers a pending stash check too.
			return .merge(
				syncMergeStatus,
				fetchYouTrack(for: state),
				fetchPullRequest(for: state),
				.send(.gitActionsMenu(.refresh))
			)
		}
		if upstreamMoved {
			return .merge(syncMergeStatus, fetchPullRequest(for: state), pendingStashCheck)
		}
		return .merge(syncMergeStatus, pendingStashCheck)
	}

	// MARK: - Private Effect Builders

	/// Starts a status fetch, cancelling any still under way: during a long checkout or pull,
	/// changes on disk still arrive every 2 s (`GitChangeSettler`), and a slower, older
	/// `git status` landing after a newer one would leave the row showing a snapshot from the
	/// middle of it. A refresh superseded this way is not lost — the fetch replacing it reports
	/// as one.
	func fetchBranchInfo(
		for state: inout State,
		afterChangeOnDisk: Bool = false
	) -> EffectOf<RepositoryRowReducer> {
		let reportsAsRefresh = !afterChangeOnDisk || state.isRefreshingStatus
		state.isRefreshingStatus = reportsAsRefresh
		return .run { [path = state.path, fix = state.fixAwaitingStatus] send in
			let info = await gitClient.getCurrentBranch(at: path)
			let isMerge = GitMergeDetector.isGitOperationInProgress(at: path)
			await send(
				reportsAsRefresh
					? .didFetchStatus(info, isMerge)
					: .didFetchStatusAfterChangeOnDisk(info, isMerge)
			)
			if let fix {
				await send(.automaticFixDue(fix))
			}
		}
		.cancellable(id: CancelID.statusFetch(state.path), cancelInFlight: true)
	}

	/// Asks YouTrack about the row's ticket, cancelling a lookup still under way: the newer one
	/// asks about the ticket as it is now, and the older answer landing last would overwrite it.
	/// The answer names its ticket too, so one for a ticket the row has since left is dropped
	/// even if nothing cancelled it (a rescan writes the branch without fetching anything).
	private func fetchYouTrack(for state: State) -> EffectOf<RepositoryRowReducer> {
		let cancelID = CancelID.youTrackFetch(state.path)
		// No configured instance = integration disabled; report nil so stale CR
		// state and the state menu clear on the next refresh.
		let baseURL = YouTrackURLBuilder.normalizedBase(state.youtrackBaseURL)
		guard let ticketId = state.ticketId, !baseURL.isEmpty else {
			return .merge(
				.cancel(id: cancelID),
				.send(.didFetchYouTrack(nil, ticketId: state.ticketId))
			)
		}

		@Shared(.youtrackAuthToken)
		var authToken = ""

		return .run { [authToken] send in
			do {
				let details = try await youTrackClient.fetchIssueDetails(
					for: ticketId,
					baseURL: baseURL,
					authToken: authToken
				)
				await send(.didFetchYouTrack(details, ticketId: ticketId))
			}
			catch {
				// YouTrack unreachable or unauthorized — the answer is unknown, so keep
				// the last-known code review state instead of clearing it.
				print("Failed to fetch YouTrack details for \(ticketId): \(error.localizedDescription)")
			}
		}
		.cancellable(id: cancelID, cancelInFlight: true)
	}

	/// Asks the PR provider about the row's branch; cancels and keys its answer like
	/// `fetchYouTrack`, so neither an older refresh nor a branch the row has left wins.
	///
	/// After a failed status the row's folder may be gone, so the origin remote is read from the
	/// group's repository, which has the same one. Finding none there may only mean that it cannot
	/// be read either, so the row keeps the PR it knew rather than taking it for "no PR".
	func fetchPullRequest(
		for state: State,
		afterFailedStatus: Bool = false
	) -> EffectOf<RepositoryRowReducer> {
		.run { [
			path = afterFailedStatus ? state.repositoryPath ?? state.path : state.path,
			branchName = state.branchName,
			defaultBranch = state.defaultBranch
		] send in
			// A detached HEAD has no branch a PR could come from.
			guard
				let branchName,
				!DefaultBranchResolver.isDefaultBranch(branchName, configured: defaultBranch)
			else {
				await send(.didFetchPullRequest(nil, branch: branchName))
				return
			}
			guard let remote = await gitClient.getOriginRemote(at: path) else {
				guard !afterFailedStatus else {
					return
				}

				await send(.didFetchPullRequest(nil, branch: branchName))
				return
			}

			do {
				let details = try await pullRequestClient.fetchDetails(remote: remote, branch: branchName)
				await send(.didFetchPullRequest(details, branch: branchName))
			}
			catch GitHostingError.missingToken {
				// No token is a deliberate absence (PR integration not set up), not a
				// failure — stay silent instead of flagging every feature-branch row.
			}
			catch {
				// Provider unreachable or unauthorized — the answer is unknown, so keep
				// the last-known PR state instead of clearing it like a confirmed "no PR",
				// and surface the reason on the row.
				print("Failed to fetch PR details for \(branchName): \(error)")
				await send(.didFetchPullRequestFailed(
					GitHostingError.fetchFailureMessage(for: error, host: remote.host),
					branch: branchName
				))
			}
		}
		.cancellable(id: CancelID.pullRequestFetch(state.path), cancelInFlight: true)
	}
}
