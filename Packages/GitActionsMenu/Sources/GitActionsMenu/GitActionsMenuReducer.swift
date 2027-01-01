import AppUI
import ComposableArchitecture
import Foundation
import GitCore

// MARK: - Git Actions Menu Reducer

@Reducer
public struct GitActionsMenuReducer {
	@ObservableState
	public struct State: Equatable {
		/// The merge, rebase or `git am` under way. Changed through `setOngoingOperation`.
		public var ongoingOperation: GitOngoingOperation?
		/// Write through `setCurrentBranch` — the stash button keeps its own copy to look
		/// stashes up by branch, and it has to move with this one.
		public private(set) var currentBranch: String
		/// Per-group configured default branch. Empty = historical master/main.
		public var defaultBranch: String
		public var hasRemoteBranch = false
		public var unpushedCommitsCount = 0
		public var stashButton: StashButtonReducer.State
		public var discardButton: DiscardButtonReducer.State

		let repositoryPath: String
		var fetchButton: FetchButtonReducer.State
		var pullButton: PullButtonReducer.State
		var pushButton: PushButtonReducer.State
		var mergeMasterButton: MergeMasterButtonReducer.State
		var checkoutDefaultBranchButton: CheckoutDefaultBranchButtonReducer.State
		var abortButton: AbortButtonReducer.State
		@Presents
		var alert: ScrollableAlertReducer.State?
		/// The branch a "Push Failed" alert offers to force-push; its Force Push button pushes this.
		var forcePushOffer: GitRejectedPush?

		/// Whether any of them is under way; all hold back the same things.
		public var isMergeInProgress: Bool {
			ongoingOperation != nil
		}

		/// For the merge banner beside the menu, which offers the same abort.
		public var isAborting: Bool {
			abortButton.abortingOperation != nil
		}

		fileprivate var isLoaded = false

		public init(repositoryPath: String, currentBranch: String, defaultBranch: String = "") {
			self.repositoryPath = repositoryPath
			self.currentBranch = currentBranch
			self.defaultBranch = defaultBranch
			self.fetchButton = FetchButtonReducer.State(repositoryPath: repositoryPath)
			self.pullButton = PullButtonReducer.State(repositoryPath: repositoryPath)
			self.pushButton = PushButtonReducer.State(repositoryPath: repositoryPath)
			self.mergeMasterButton = MergeMasterButtonReducer.State(
				repositoryPath: repositoryPath,
				defaultBranch: defaultBranch
			)
			self.checkoutDefaultBranchButton = CheckoutDefaultBranchButtonReducer.State(
				repositoryPath: repositoryPath,
				defaultBranch: defaultBranch
			)
			self.abortButton = AbortButtonReducer.State(repositoryPath: repositoryPath)
			self.stashButton = StashButtonReducer.State(repositoryPath: repositoryPath, currentBranch: currentBranch)
			self.discardButton = DiscardButtonReducer.State(repositoryPath: repositoryPath)
		}

		/// Updates the checked-out branch and keeps the stash button in sync.
		///
		/// The row builds this state before it knows the branch (it seeds the repository name),
		/// and the real branch only arrives with the status fetch. The stash button looks its
		/// entry up by branch name, so leaving its copy behind made every lookup miss and the
		/// apply/clear items never appeared.
		public mutating func setCurrentBranch(_ branch: String) {
			currentBranch = branch
			stashButton.currentBranch = branch
		}

		/// Updates the operation under way. A question whether to abort the one before goes with it.
		public mutating func setOngoingOperation(_ operation: GitOngoingOperation?) {
			if operation != ongoingOperation {
				abortButton.confirmationDialog = nil
			}
			ongoingOperation = operation
		}

		/// Updates the configured default branch and keeps the merge and checkout buttons in sync.
		/// Called when group settings change (see RepositoryListReducer.applySettings).
		public mutating func setDefaultBranch(_ branch: String) {
			defaultBranch = branch
			mergeMasterButton.defaultBranch = branch
			checkoutDefaultBranchButton.defaultBranch = branch
		}
	}

	public enum Action: Equatable {
		case onAppear
		case refresh
		/// Merge status is owned by the parent: `RepositoryRowReducer` probes the repository once
		/// per status fetch and feeds the result in here, rather than the menu running the same
		/// filesystem check a second time on every refresh.
		case didCheckGitStatus(GitOngoingOperation?)
		case fetchButton(FetchButtonReducer.Action)
		case pullButton(PullButtonReducer.Action)
		case pushButton(PushButtonReducer.Action)
		case mergeMasterButton(MergeMasterButtonReducer.Action)
		case checkoutDefaultBranchButton(CheckoutDefaultBranchButtonReducer.Action)
		case abortButton(AbortButtonReducer.Action)
		case stashButton(StashButtonReducer.Action)
		case discardButton(DiscardButtonReducer.Action)
		case alert(PresentationAction<ScrollableAlertReducer.Action>)
	}

	@Dependency(\.continuousClock)
	private var clock

	private enum CancelID: Hashable {
		case mergeStatusPolling(String)
	}

	public var body: some Reducer<State, Action> {
		Scope(\.fetchButton, action: \.fetchButton) {
			FetchButtonReducer()
		}

		Scope(\.pullButton, action: \.pullButton) {
			PullButtonReducer()
		}

		Scope(\.pushButton, action: \.pushButton) {
			PushButtonReducer()
		}

		Scope(\.mergeMasterButton, action: \.mergeMasterButton) {
			MergeMasterButtonReducer()
		}

		Scope(\.checkoutDefaultBranchButton, action: \.checkoutDefaultBranchButton) {
			CheckoutDefaultBranchButtonReducer()
		}

		Scope(\.abortButton, action: \.abortButton) {
			AbortButtonReducer()
		}

		Scope(\.stashButton, action: \.stashButton) {
			StashButtonReducer()
		}

		Scope(\.discardButton, action: \.discardButton) {
			DiscardButtonReducer()
		}

		Reduce { state, action in
			switch action {
			case let .fetchButton(.fetchCompleted(result, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(
						title: "Fetch Failed",
						message: error.localizedDescription,
						isError: true
					)
				}
				else if let result {
					let message =
						if result.isAlreadyUpToDate {
							"Already up to date. No new remote changes found."
						}
						else if result.fetchedBranches > 0 {
							"Successfully fetched updates for \(result.fetchedBranches) branch\(result.fetchedBranches == 1 ? "" : "es")."
						}
						else {
							"Fetch completed successfully."
						}
					state.alert = ScrollableAlertReducer.State(title: "Fetch Successful", message: message, isError: false)
				}
				return refreshStashStatusEffect

			case let .pullButton(.pullCompleted(result, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(
						title: "Pull Failed",
						message: error.localizedDescription,
						isError: true
					)
				}
				else if let result {
					let message =
						if result.isAlreadyUpToDate {
							"Your branch is already up to date with the remote branch."
						}
						else if result.commitCount > 0 {
							"Successfully pulled \(result.commitCount) commit\(result.commitCount == 1 ? "" : "s") from remote branch."
						}
						else {
							"Pull completed successfully."
						}
					state.alert = ScrollableAlertReducer.State(title: "Pull Successful", message: message, isError: false)
				}
				return refreshStashStatusEffect

			case let .pushButton(.pushCompleted(result, error)):
				if let error {
					state.alert = Self.pushFailedAlert(for: error)
					state.forcePushOffer = error.nonFastForwardRejection
				}
				else if let result {
					let message = result.isUpToDate
						? "Everything is already up to date with the remote branch."
						: "Successfully pushed commits to remote branch."
					state.alert = ScrollableAlertReducer.State(title: "Push Successful", message: message, isError: false)
				}
				return refreshStashStatusEffect

			case let .mergeMasterButton(.mergeMasterCompleted(result)):
				switch result {
				case let .success(mergeResult):
					// Use the branch git actually merged: an empty setting is auto-detected
					// (master vs. main), so the state alone can't name it.
					let branchName = mergeResult.baseBranch
					let (title, message) = mergeResult.commitsMerged
						? ("Merge Successful", "Successfully merged commits from \(branchName).")
						: ("Already Up to Date", "Branch is already up to date with \(branchName). No commits were merged.")
					state.alert = ScrollableAlertReducer.State(title: title, message: message, isError: false)

				case let .failure(error):
					state.alert = ScrollableAlertReducer.State(
						title: "Merge Failed",
						message: error.localizedDescription,
						isError: true
					)
				}
				return refreshStashStatusEffect

			case let .checkoutDefaultBranchButton(.checkoutCompleted(result)):
				switch result {
				case let .success(branch):
					state.alert = ScrollableAlertReducer.State(
						title: "Checkout Successful",
						message: "Switched to \(branch).",
						isError: false
					)

				case let .failure(error):
					state.alert = ScrollableAlertReducer.State(
						title: "Checkout Failed",
						message: error.localizedDescription,
						isError: true
					)
				}
				return refreshStashStatusEffect

			case let .checkoutDefaultBranchButton(.checkoutAndPullCompleted(result)):
				switch result {
				case let .success(outcome):
					switch outcome.pull {
					case let .success(pullResult):
						let pulled =
							if pullResult.isAlreadyUpToDate {
								"It is already up to date with the remote branch."
							}
							else if pullResult.commitCount > 0 {
								"Pulled \(pullResult.commitCount) commit\(pullResult.commitCount == 1 ? "" : "s") from the remote branch."
							}
							else {
								"Pull completed successfully."
							}
						state.alert = ScrollableAlertReducer.State(
							title: "Checkout & Pull Successful",
							message: "Switched to \(outcome.branch). \(pulled)",
							isError: false
						)

					case let .failure(error):
						// The checkout stands; only the pull needs the user's attention.
						state.alert = ScrollableAlertReducer.State(
							title: "Pull Failed",
							message: "Switched to \(outcome.branch), but the pull failed:\n\(error.localizedDescription)",
							isError: true
						)
					}

				case let .failure(error):
					state.alert = ScrollableAlertReducer.State(
						title: "Checkout Failed",
						message: error.localizedDescription,
						isError: true
					)
				}
				return refreshStashStatusEffect

			case let .abortButton(.abortCompleted(operation, success, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(
						title: "Abort \(operation.title) Failed",
						message: error,
						isError: true
					)
				}
				else if success {
					state.alert = ScrollableAlertReducer.State(
						title: "\(operation.title) Aborted",
						message: "The \(operation.name) has been successfully aborted.",
						isError: false
					)
				}
				return refreshStashStatusEffect

			case let .stashButton(.stashCompleted(success, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(title: "Stash Failed", message: error, isError: true)
				}
				else if success {
					state.alert = ScrollableAlertReducer.State(
						title: "Stash Successful",
						message: "Changes have been stashed successfully.",
						isError: false
					)
				}
				return .send(.stashButton(.checkStashStatus))

			case let .stashButton(.stashApplyCompleted(success, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(
						title: "Apply Stash Failed",
						message: error,
						isError: true
					)
				}
				else if success {
					state.alert = ScrollableAlertReducer.State(
						title: "Stash Applied",
						message: "Stashed changes have been restored. The stash is still available.",
						isError: false
					)
				}
				return .send(.stashButton(.checkStashStatus))

			case let .stashButton(.stashPopCompleted(success, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(
						title: "Pop Stash Failed",
						message: error,
						isError: true
					)
				}
				else if success {
					state.alert = ScrollableAlertReducer.State(
						title: "Stash Popped",
						message: "Stashed changes have been restored and the stash was removed.",
						isError: false
					)
				}
				return .send(.stashButton(.checkStashStatus))

			case let .stashButton(.stashClearCompleted(success, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(
						title: "Clear Stash Failed",
						message: error,
						isError: true
					)
				}
				else if success {
					state.alert = ScrollableAlertReducer.State(
						title: "Stash Cleared",
						message: "The stash has been deleted without being restored.",
						isError: false
					)
				}
				return .send(.stashButton(.checkStashStatus))

			case let .discardButton(.discardCompleted(success, error)):
				if let error {
					state.alert = ScrollableAlertReducer.State(title: "Discard Failed", message: error, isError: true)
				}
				else if success {
					state.alert = ScrollableAlertReducer.State(
						title: "Changes Discarded",
						message: "Local changes have been discarded successfully.",
						isError: false
					)
				}
				// No stash re-check here (unlike the other completions): the row reducer
				// routes .discardButton(.discardCompleted) to its own .refresh, which re-runs
				// the status fetch and recomputes the discard-button visibility flags.
				return .none

			case .alert(.presented(.actionTapped)):
				// The only alert here with an action is "Push Failed" offering a force push
				// (`pushFailedAlert`). Another alert that gets one has to be told apart here.
				state.alert = nil
				guard let rejected = state.forcePushOffer else {
					return .none
				}

				state.forcePushOffer = nil
				return .send(.pushButton(.forcePushTapped(rejected)))

			case .onAppear:
				guard !state.isLoaded else {
					return .none
				}

				state.isLoaded = true
				return refreshStashStatusEffect

			case .refresh:
				return refreshStashStatusEffect

			case let .didCheckGitStatus(operation):
				state.setOngoingOperation(operation)
				guard let operation else {
					return .cancel(id: CancelID.mergeStatusPolling(state.repositoryPath))
				}
				// A merge can be finished (or aborted) from the embedded terminal, where
				// no app action fires. Poll the cheap file check until the operation ends, or
				// gives way to the other one, so the banner follows without waiting for the
				// periodic refresh.
				return .run { [path = state.repositoryPath, clock] send in
					while true {
						try await clock.sleep(for: .seconds(2))
						let current = GitMergeDetector.ongoingOperation(at: path)
						if current != operation {
							await send(.didCheckGitStatus(current))
							return
						}
					}
				}
				.cancellable(id: CancelID.mergeStatusPolling(state.repositoryPath), cancelInFlight: true)

			default:
				return .none
			}
		}
		.ifLet(\.$alert, action: \.alert) {
			ScrollableAlertReducer()
		}
	}

	public init() {}

	/// A push git refused as non-fast-forward (the branch was rebased or amended) offers a force
	/// push with lease; any other failure only reports git's output.
	static func pushFailedAlert(for error: GitError) -> ScrollableAlertReducer.State {
		guard let rejected = error.nonFastForwardRejection else {
			return ScrollableAlertReducer.State(title: "Push Failed", message: error.localizedDescription, isError: true)
		}

		return ScrollableAlertReducer.State(
			title: "Push Failed",
			message: error.localizedDescription + "\n\n" + PushButtonReducer.forcePushExplanation(for: rejected),
			isError: true,
			actionTitle: "Force Push"
		)
	}

	/// Merge status deliberately isn't probed here — see `didCheckGitStatus`. Every action that
	/// returns this effect also routes up to `RepositoryRowReducer.refresh`, whose status fetch
	/// performs the single merge probe and feeds it back down, so the banner still updates after
	/// fetch/pull/push/merge/abort.
	private var refreshStashStatusEffect: EffectOf<GitActionsMenuReducer> {
		.send(.stashButton(.checkStashStatus))
	}
}
