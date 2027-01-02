import AppSettings
import ComposableArchitecture
import Foundation
import GitActionsMenu
import GitCore
import GitHosting
import PullRequestMenu
import ToolsIntegration
import YouTrackMenu

// Reading the row's folder, and asking YouTrack and the PR provider about the branch found there.

extension RepositoryRowReducer {
	private nonisolated enum CancelID: Hashable {
		case statusFetch(String)
		case pullRequestFetch(String)
		case youTrackFetch(String)
	}

	/// Builds the YouTrack menu's state, or nil when there is nothing to offer — no ticket, a
	/// failed fetch, or a State field that reports no reachable transitions.
	///
	/// A periodic refresh can land mid-transition, so the in-flight flag and any error alert are
	/// carried over from `existing`: dropping them would abort the progress indicator, dismiss
	/// the alert under the user, and re-open the double-tap the flag exists to prevent.
	func makeYouTrackButton(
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
	func applyStatus(
		_ status: GitPorcelainStatus,
		ongoingOperation: GitOngoingOperation?,
		afterChangeOnDisk: Bool,
		to state: inout State
	) -> EffectOf<RepositoryRowReducer> {
		// `fetchBranchInfo` is the only place the repository is probed for an in-progress
		// merge; the menu used to repeat the same filesystem check on every refresh, so it
		// now takes the answer from here instead. Sent before the success guard so the
		// banner still clears when the status fetch itself fails.
		let syncMergeStatus: EffectOf<RepositoryRowReducer> =
			.send(.gitActionsMenu(.didCheckGitStatus(ongoingOperation)))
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
		let isMerge = ongoingOperation != nil
		let unstaged = isMerge ? 0 : status.unstagedCount
		let staged = isMerge ? 0 : status.stagedCount
		// Failed YouTrack/PR fetches keep last-known state, so it must be dropped
		// here the moment its key changes — otherwise a checkout followed by a
		// failed fetch would keep showing the previous branch's data.
		if branchChanged {
			state.pullRequestMenu.show(nil, of: nil)
			state.prFetchError = nil
			state.shareButton.updatePRURL(nil)
		}
		state.branchName = branch
		state.detachedHead = status.isDetached ? status.headOid : nil
		state.headCommit = status.headOid
		let previousTicketId = state.ticketId
		state.updateTicket()
		if state.ticketId != previousTicketId {
			state.androidCR = nil
			state.iosCR = nil
			state.androidReviewerName = nil
			state.iosReviewerName = nil
			state.ticketState = nil
			state.youtrackButton = nil
		}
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

	/// The PR/MR's answer can come seconds after the status it was
	/// asked with, and the user may have started on something in between. The list starts Claude,
	/// since only it knows whether one is at work in the folder.
	func readFolder(beforeStarting fix: DueFix, in state: inout State) -> EffectOf<RepositoryRowReducer> {
		state.fixAwaitingStatus = fix
		return fetchBranchInfo(for: &state, afterChangeOnDisk: true)
	}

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
			let operation = GitMergeDetector.ongoingOperation(at: path)
			await send(
				reportsAsRefresh
					? .didFetchStatus(info, operation)
					: .didFetchStatusAfterChangeOnDisk(info, operation)
			)
			if let fix {
				await send(.didReadFolder(beforeStarting: fix))
			}
		}
		.cancellable(id: CancelID.statusFetch(state.path), cancelInFlight: true)
	}

	/// Asks YouTrack about the row's ticket, cancelling a lookup still under way: the newer one
	/// asks about the ticket as it is now, and the older answer landing last would overwrite it.
	/// The answer names its ticket too, so one for a ticket the row has since left is dropped
	/// even if nothing cancelled it (a rescan writes the branch without fetching anything).
	func fetchYouTrack(for state: State) -> EffectOf<RepositoryRowReducer> {
		let cancelID = CancelID.youTrackFetch(state.path)
		// No configured instance = integration disabled; report nil so stale CR
		// state and the state menu clear on the next refresh.
		let baseURL = YouTrackURLBuilder.normalizedBase(state.settings.youtrackBaseURL)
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
			defaultBranch = state.settings.defaultBranch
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
