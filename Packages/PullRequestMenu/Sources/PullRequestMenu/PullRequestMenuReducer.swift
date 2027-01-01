import AppSettings
import ClaudeCode
import ComposableArchitecture
import Foundation
import GitHosting

/// The PR/MR last found for a branch, with the branch it was looked up for.
public struct BranchPullRequest: Equatable, Sendable {
	public var details: PullRequestDetails
	public var branch: String

	public init(details: PullRequestDetails, branch: String) {
		self.details = details
		self.branch = branch
	}

	/// The details while the PR/MR is open. Its conflicts, discussions, approvals and the like can no
	/// longer be acted on once it is merged or closed.
	public var openDetails: PullRequestDetails? {
		details.state.isOpen ? details : nil
	}
}

/// What can be done about the open PR/MR of the branch checked out in one folder: "merge when
/// ready", which the host then does by itself, and having Claude fix what keeps it from merging,
/// when asked or whenever a refresh finds it.
///
/// The parent fetches the PR/MR (`State.show`), says how the folder stands (`State.checkout`) and
/// does what the delegate actions ask for.
@Reducer
public struct PullRequestMenuReducer: Sendable {
	/// How the folder stands, as the parent last read it.
	public struct Checkout: Equatable, Sendable {
		/// Nil when HEAD is detached or not read yet.
		public var branch: String?
		public var headCommit: String?
		public var hasUncommittedChanges: Bool
		public var isMergeInProgress: Bool
		/// The last read failed, so the rest is from an earlier one.
		public var isOutdated: Bool
		public var isFolderMissing: Bool

		public init(
			branch: String?,
			headCommit: String? = nil,
			hasUncommittedChanges: Bool = false,
			isMergeInProgress: Bool = false,
			isOutdated: Bool = false,
			isFolderMissing: Bool = false
		) {
			self.branch = branch
			self.headCommit = headCommit
			self.hasUncommittedChanges = hasUncommittedChanges
			self.isMergeInProgress = isMergeInProgress
			self.isOutdated = isOutdated
			self.isFolderMissing = isFolderMissing
		}
	}

	@ObservableState
	public struct State: Equatable {
		let path: String
		/// The repository the folder belongs to: its own path unless it is a linked worktree.
		let repositoryPath: String

		public var checkout: Checkout
		/// Can be the previous branch's for a while: a scan writes a new branch before its PR/MR is
		/// looked up.
		public internal(set) var pullRequest: BranchPullRequest?
		/// The branch of `pullRequest` when that is merged. Stored, so that a view which only counts
		/// merged ones is not evaluated again for every change of a pipeline.
		public internal(set) var mergedBranch: String?
		/// The PRs/MRs whose "merge when ready" the host is being asked to change, by address.
		var autoMergeChanges: Set<String> = []

		/// What the menu asks or reports.
		@Presents
		var alert: AlertState<Action.Alert>?

		@Shared(.automaticFixes)
		var automaticFixes: [String: AutomaticFixes] = [:]

		@SharedReader(.pullRequestPrompts)
		var prompts = PullRequestPrompts()

		@SharedReader(.pullRequestMenuItems)
		var menuItems = PullRequestMenuItems()

		public init(path: String, repositoryPath: String, checkout: Checkout) {
			self.path = path
			self.repositoryPath = repositoryPath
			self.checkout = checkout
		}
	}

	public enum Action {
		case fixWithClaudeTapped([PullRequestProblem.Kind])
		/// One of the user's own entries.
		case commandTapped(PullRequestCommand.ID)
		case mergeWhenReadyToggled(Bool)
		/// `prUrl` is the PR/MR the change was made to, which the folder may have left since.
		case mergeWhenReadyChanged(isOn: Bool, prUrl: String, provider: PullRequestProvider, Result<Void, any Error>)
		case automaticFixToggled(AutomaticTask, Bool)
		case alert(PresentationAction<Alert>)
		case delegate(Delegate)

		/// Each names what the alert was about: the folder can be on another branch by the time it is
		/// answered.
		public enum Alert: Equatable, Sendable {
			case mergeWhenReady(Bool, AutoMerge, prUrl: String)
			case fixAutomatically(AutomaticFixKind, prUrl: String)
			/// The command as the question showed it.
			case runAutomatically(PullRequestCommand, prUrl: String)
		}

		@CasePathable
		public enum Delegate: Equatable, Sendable {
			/// The user sent Claude to a problem or chose a command of their own: `command` starts it,
			/// in a new terminal tab here.
			case claudeRequested(command: String)
			/// Claude can be started on this once the parent has read the folder again
			/// (`State.startAutomaticFix`).
			case automaticFixDue(DueFix)
			/// The PR/MR may have changed on the host, so it has to be fetched again.
			case pullRequestOutdated
			/// The host refused a change to a PR/MR. For a parent that stays on screen to say: this
			/// folder's row may be scrolled away by the time the answer comes.
			case changeFailed(title: String, message: String)
		}
	}

	@Dependency(PullRequestClient.self)
	private var pullRequestClient

	public init() {}

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case let .fixWithClaudeTapped(kinds):
				// Read afresh: a refresh can land while the menu is open, with other counts, or with
				// the problem gone (and this menu with it).
				let problems = state.problems.filter { kinds.contains($0.kind) }
				guard
					let details = state.pullRequest?.details,
					let prompt = problems.claudePrompt(
						state.prompts,
						url: details.url,
						headCommit: details.headCommit,
						provider: details.provider
					)
				else {
					return .none
				}

				for kind in AutomaticFixKind.allCases where problems.contains(where: { $0.kind == kind.problem }) {
					state.recordFixStarted(.fix(kind), automatically: false)
				}
				return .send(.delegate(.claudeRequested(command: ClaudeCommand.make(prompt: prompt))))

			case let .commandTapped(id):
				// Read afresh, like the problems: the PR can be gone by the time the entry is chosen.
				guard
					let details = state.checkedOutPullRequest?.details,
					let command = state.menuItems.commands[id: id], command.isComplete,
					let prompt = command.claudePrompt(for: details)
				else {
					return .none
				}

				state.recordFixStarted(.command(id), automatically: false)
				return .send(.delegate(.claudeRequested(command: ClaudeCommand.make(prompt: prompt))))

			case let .mergeWhenReadyToggled(isOn):
				// Read afresh, like the problems: a refresh can land while the menu is open.
				guard
					!state.isChangingAutoMerge,
					let pullRequest = state.checkedOutPullRequest, let autoMerge = pullRequest.details.autoMerge,
					autoMerge.isOn != isOn, autoMerge.unavailableReason == nil
				else {
					return .none
				}
				if !isOn, autoMerge.method != .mergeTrain {
					return changeMergeWhenReady(to: false, autoMerge, prUrl: pullRequest.details.url, in: &state)
				}

				state.alert = .mergeWhenReady(isOn, autoMerge, for: pullRequest, in: state)
				return .none

			case let .alert(.presented(.mergeWhenReady(isOn, autoMerge, prUrl))):
				guard state.checkedOutPullRequest?.details.url == prUrl else {
					state.alert = .otherPullRequest
					return .none
				}
				guard !state.isChangingAutoMerge else {
					return .none
				}

				return changeMergeWhenReady(to: isOn, autoMerge, prUrl: prUrl, in: &state)

			case let .mergeWhenReadyChanged(isOn, prUrl, provider, result):
				state.autoMergeChanges.remove(prUrl)
				let isShown = prUrl == state.pullRequest?.details.url
				var failure: EffectOf<Self> = .none
				switch result {
				case .success:
					// Shown at once; the fetch brings what the host made of it.
					if isShown {
						state.pullRequest?.details.autoMerge?.isOn = isOn
					}

				case let .failure(error):
					// Said whatever the folder has by now, so it names the PR/MR.
					failure = .send(.delegate(.changeFailed(
						title: isOn ? "Merge When Ready Was Not Turned On" : "Merge When Ready Is Still On",
						message: GitHostingError.autoMergeFailureMessage(for: error, provider: provider) + "\n\n" + prUrl
					)))
				}
				// After a failure too: somebody may have pushed, merged or switched it in the meantime.
				return .merge(failure, isShown ? .send(.delegate(.pullRequestOutdated)) : .none)

			case let .automaticFixToggled(task, false):
				state.turnOffAutomaticFix(task)
				return .none

			case let .automaticFixToggled(task, true):
				guard let pullRequest = state.checkedOutPullRequest, state.automaticFix(task) == .off else {
					return .none
				}

				switch task {
				case let .fix(kind):
					state.alert = .fixAutomatically(kind, for: pullRequest, in: state)
				case let .command(id):
					// Read afresh: the command can be gone by the time the entry is chosen.
					if let command = state.menuItems.commands[id: id], let automatic = AutomaticCommand(command) {
						state.alert = .runAutomatically(command, automatic, for: pullRequest, in: state)
					}
				}
				return .none

			case let .alert(.presented(.fixAutomatically(kind, prUrl))):
				guard state.checkedOutPullRequest?.details.url == prUrl else {
					state.alert = .otherPullRequest
					return .none
				}

				state.turnOnAutomaticFix(.fix(kind), prUrl: prUrl)
				return state.dueFix.map { .send(.delegate(.automaticFixDue($0))) } ?? .none

			case let .alert(.presented(.runAutomatically(command, prUrl))):
				guard state.checkedOutPullRequest?.details.url == prUrl else {
					state.alert = .otherPullRequest
					return .none
				}
				guard state.menuItems.commands[id: command.id] == command else {
					state.alert = .changedCommand
					return .none
				}

				state.turnOnAutomaticFix(.command(command.id), prUrl: prUrl)
				return state.dueFix.map { .send(.delegate(.automaticFixDue($0))) } ?? .none

			case .alert(.dismiss),
			     .delegate:
				return .none
			}
		}
		.ifLet(\.$alert, action: \.alert)
	}

	private func changeMergeWhenReady(
		to isOn: Bool,
		_ autoMerge: AutoMerge,
		prUrl: String,
		in state: inout State
	) -> EffectOf<Self> {
		state.autoMergeChanges.insert(prUrl)
		return .run { [pullRequestClient] send in
			let result: Result<Void, any Error>
			do {
				try await pullRequestClient.setAutoMerge(isOn, autoMerge)
				result = .success(())
			}
			catch {
				result = .failure(error)
			}
			await send(.mergeWhenReadyChanged(isOn: isOn, prUrl: prUrl, provider: autoMerge.provider, result))
		}
	}
}
