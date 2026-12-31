import AppUI
import ComposableArchitecture
import Foundation
import GitActionsMenu
import GitHosting

// What the row's pull request menu switches on for the branch's open PR/MR: "merge when ready",
// which the host then does by itself, and fixing a failed pipeline with Claude, which this app
// starts after a refresh finds one.

// MARK: - Automatic fixing

/// A PR/MR whose failed pipelines Claude is started on without being asked each time.
nonisolated struct AutomaticPipelineFix: Codable, Equatable, Sendable {
	/// Claude pushes its fix, which starts the next pipeline, so a failure it cannot fix would
	/// otherwise go round for ever.
	static let maximumAttempts = 3

	/// The repository, and the worktree in it (or the repository's own folder) that has the branch.
	var repositoryPath: String
	var path: String
	/// How many times in a row Claude was started without a pipeline passing since.
	var attempts = 0
	/// The failure Claude was last started on, as `RepositoryRowReducer.State.pipelineFailure`.
	var startedFor: String?

	func isGone(from repositoryPath: String, with paths: Set<String>) -> Bool {
		self.repositoryPath == repositoryPath && !paths.contains(path)
	}
}

nonisolated extension SharedKey where Self == FileStorageKey<[String: AutomaticPipelineFix]> {
	/// Keyed by the PR/MR's address: a branch can get another PR, which nobody asked this for.
	static var automaticPipelineFixes: Self {
		let urls = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
		let appSupport = urls.first ?? URL(fileURLWithPath: NSHomeDirectory())
			.appending(component: "Library/Application Support")
		return .fileStorage(
			appSupport
				.appending(component: Bundle.main.bundleIdentifier ?? "BridgeCommander")
				.appending(component: "automaticPipelineFixes.json")
		)
	}
}

enum AutomaticPipelineFixStatus: Equatable {
	case off
	/// On, with no failed pipeline to fix.
	case watching
	/// Claude was started on the failure the row shows.
	case started
	/// The pipeline failed and Claude can be started on it.
	case due(failure: String)
	/// The pipeline failed, and something here keeps Claude from being started.
	case held(reason: String)

	/// What is going on, for the menu; nil when there is nothing to say beyond on or off.
	var explanation: String? {
		switch self {
		case .off, .watching: nil
		case .started: "Claude was started on this failure, in a terminal tab here"
		case .due: "Starts with a coming refresh, once no Claude is at work here"
		case let .held(reason): "On hold: \(reason)"
		}
	}
}

// MARK: - Row state

extension RepositoryRowReducer.State {
	/// Whether the row stands for the checkout of an open PR/MR. Not while the PR fields still
	/// answer for the previous branch, nor for a worktree whose folder is gone.
	var showsPullRequestMenu: Bool {
		prUrl != nil && prState?.isOpen == true && prBranch == branchName && !isFolderMissing
	}

	var pullRequestMenuTooltip: String {
		var parts = ["Fix with Claude or merge when ready"]
		if prAutoMerge?.isOn == true {
			parts.append("merges when ready")
		}
		switch automaticFix {
		case .off:
			break
		case .watching, .started, .due:
			parts.append("fixes failed pipelines automatically")
		case let .held(reason):
			parts.append("automatic fixing is on hold: \(reason)")
		}
		return parts.joined(separator: " · ")
	}

	/// Names the failure the row shows: the commit as well as the pipeline, since GitHub's address
	/// for the checks is the same for every commit. Nil unless a pipeline has failed.
	private var pipelineFailure: String? {
		pipelineState == .failed ? "\(prHeadCommit ?? "") \(pipelineUrl ?? "")" : nil
	}

	/// What about the folder keeps Claude from being started on the pipeline here, as the end of a
	/// sentence; nil when nothing does.
	var automaticFixObstacle: String? {
		if isStatusOutdated || headCommit == nil {
			return "the folder could not be read."
		}
		if gitActionsMenu.isMergeInProgress {
			return "a merge or rebase is in progress here."
		}
		if unstagedChangesCount + stagedChangesCount > 0 {
			return "there are uncommitted changes here."
		}
		if headCommit != prHeadCommit {
			return "the branch here is not at the pull request's last commit."
		}
		return nil
	}

	var automaticFix: AutomaticPipelineFixStatus {
		guard showsPullRequestMenu, let prUrl, let fix = automaticPipelineFixes[prUrl] else {
			return .off
		}
		guard let failure = pipelineFailure else {
			return .watching
		}

		// Before the checks of the folder, which Claude is changing while it works.
		if fix.startedFor == failure {
			return .started
		}
		if fix.attempts >= AutomaticPipelineFix.maximumAttempts {
			return .held(reason: "\(fix.attempts) tries did not fix it. Turn it off and on to try again.")
		}
		return automaticFixObstacle.map { .held(reason: $0) } ?? .due(failure: failure)
	}

	/// Remembers that Claude is on the failure the row shows, so it is not started on it again.
	/// Does nothing while automatic fixing is off.
	func recordFixStarted(automatically: Bool) {
		guard let prUrl, let failure = pipelineFailure, automaticPipelineFixes[prUrl] != nil else {
			return
		}

		$automaticPipelineFixes.withLock {
			$0[prUrl]?.startedFor = failure
			if automatically {
				$0[prUrl]?.attempts += 1
			}
		}
	}

	var newAutomaticFix: AutomaticPipelineFix {
		AutomaticPipelineFix(repositoryPath: repositoryPath ?? path, path: path)
	}

	func stopAutomaticFixes() {
		guard let prUrl, automaticPipelineFixes[prUrl] != nil else {
			return
		}

		$automaticPipelineFixes.withLock { $0[prUrl] = nil }
	}

	/// Brings what is remembered in line with the PR/MR just fetched.
	func updateAutomaticFixes() {
		guard let prUrl, let fix = automaticPipelineFixes[prUrl] else {
			return
		}

		if prState?.isOpen != true {
			stopAutomaticFixes()
		}
		else if pipelineState == .success, fix.attempts > 0 || fix.startedFor != nil {
			$automaticPipelineFixes.withLock { $0[prUrl] = newAutomaticFix }
		}
		else if showsPullRequestMenu, fix.path != path {
			// The branch moved to this folder, whose removal is now the one to forget it at.
			$automaticPipelineFixes.withLock {
				$0[prUrl]?.path = path
				$0[prUrl]?.repositoryPath = repositoryPath ?? path
			}
		}
	}
}

// MARK: - Menu

@CasePathable
enum PullRequestMenuAction {
	case mergeWhenReadyToggled(Bool)
	/// `prUrl` is the PR/MR the change was made to, which the row may have left since.
	case mergeWhenReadyChanged(isOn: Bool, prUrl: String, provider: PullRequestProvider, Result<Void, any Error>)
	case automaticFixToggled(Bool)
	case alert(PresentationAction<Alert>)

	/// Each names what the alert was about: the row can be on another branch by the time it is
	/// answered.
	enum Alert: Equatable {
		case mergeWhenReady(Bool, AutoMerge, prUrl: String)
		case fixAutomatically(prUrl: String)
	}
}

extension RepositoryRowReducer {
	func reduce(
		pullRequestMenu action: PullRequestMenuAction,
		into state: inout State
	) -> EffectOf<RepositoryRowReducer> {
		switch action {
		case let .mergeWhenReadyToggled(isOn):
			// Read afresh, like the problems: a refresh can land while the menu is open.
			guard
				state.showsPullRequestMenu, !state.isChangingAutoMerge,
				let prUrl = state.prUrl, let autoMerge = state.prAutoMerge,
				autoMerge.isOn != isOn, autoMerge.unavailableReason == nil
			else {
				return .none
			}
			if !isOn, autoMerge.method != .mergeTrain {
				return changeMergeWhenReady(to: false, autoMerge, prUrl: prUrl, in: &state)
			}

			state.pullRequestAlert = .mergeWhenReady(isOn, autoMerge, prUrl: prUrl, row: state)
			return .none

		case let .alert(.presented(.mergeWhenReady(isOn, autoMerge, prUrl))):
			guard state.showsPullRequestMenu, state.prUrl == prUrl else {
				state.pullRequestAlert = .otherPullRequest
				return .none
			}
			guard !state.isChangingAutoMerge else {
				return .none
			}

			return changeMergeWhenReady(to: isOn, autoMerge, prUrl: prUrl, in: &state)

		case let .mergeWhenReadyChanged(isOn, prUrl, provider, result):
			state.autoMergeChanges.remove(prUrl)
			let isShown = prUrl == state.prUrl
			var failure: EffectOf<RepositoryRowReducer> = .none
			switch result {
			case .success:
				// Shown at once; the fetch brings what the host made of it.
				if isShown {
					state.prAutoMerge?.isOn = isOn
				}

			case let .failure(error):
				// Said whatever the row shows by now, so it names the PR/MR.
				failure = .send(.pullRequestChangeFailed(
					title: isOn ? "Merge When Ready Was Not Turned On" : "Merge When Ready Is Still On",
					message: GitHostingError.autoMergeFailureMessage(for: error, provider: provider) + "\n\n" + prUrl
				))
			}
			// After a failure too: somebody may have pushed, merged or switched it in the meantime.
			return .merge(failure, isShown ? fetchPullRequest(for: state) : .none)

		case .automaticFixToggled(false):
			state.stopAutomaticFixes()
			return .none

		case .automaticFixToggled(true):
			guard state.showsPullRequestMenu, let prUrl = state.prUrl, state.automaticFix == .off else {
				return .none
			}

			state.pullRequestAlert = .fixAutomatically(prUrl: prUrl, row: state)
			return .none

		case let .alert(.presented(.fixAutomatically(prUrl))):
			guard state.showsPullRequestMenu, state.prUrl == prUrl else {
				state.pullRequestAlert = .otherPullRequest
				return .none
			}

			state.$automaticPipelineFixes.withLock { $0[prUrl] = state.newAutomaticFix }
			return startAutomaticFixIfDue(in: &state)

		case .alert(.dismiss):
			return .none
		}
	}

	/// Reads the folder again first: the PR/MR's answer can come seconds after the status it was
	/// asked with, and the user may have started on something in between. The list starts Claude,
	/// since only it knows whether one is at work in the folder.
	func startAutomaticFixIfDue(in state: inout State) -> EffectOf<RepositoryRowReducer> {
		guard case let .due(failure) = state.automaticFix else {
			return .none
		}

		state.fixAwaitingStatus = failure
		return fetchBranchInfo(for: &state, afterChangeOnDisk: true)
	}

	private func changeMergeWhenReady(
		to isOn: Bool,
		_ autoMerge: AutoMerge,
		prUrl: String,
		in state: inout State
	) -> EffectOf<RepositoryRowReducer> {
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
			await send(.pullRequestMenu(
				.mergeWhenReadyChanged(isOn: isOn, prUrl: prUrl, provider: autoMerge.provider, result)
			))
		}
	}
}

// MARK: - Alerts

private extension AlertState<PullRequestMenuAction.Alert> {
	static let otherPullRequest = Self.okAlert(
		title: "Nothing Was Changed",
		message: "The branch here is not that pull request's any more, or it has been merged or closed."
	)

	static func mergeWhenReady(
		_ isOn: Bool,
		_ autoMerge: AutoMerge,
		prUrl: String,
		row: RepositoryRowReducer.State
	) -> Self {
		let branch = row.branchName ?? row.name
		let host = autoMerge.provider == .gitlab ? "GitLab" : "GitHub"
		guard isOn else {
			return AlertState {
				TextState("Take “\(branch)” Off the Merge Train?")
			} actions: {
				ButtonState(role: .destructive, action: .mergeWhenReady(false, autoMerge, prUrl: prUrl)) {
					TextState("Take Off")
				}
				ButtonState(role: .cancel) { TextState("Cancel") }
			} message: {
				TextState("It loses its place, and the pipelines of the ones behind it start again.")
			}
		}

		var message = "\(host) \(autoMerge.method.sentence) as soon as everything it requires has passed, "
			+ "without asking again."
		if row.headCommit != autoMerge.headCommit || row.unstagedChangesCount + row.stagedChangesCount > 0 {
			message += "\n\nWhat you have here is not all pushed, or not the pull request's last commit. "
				+ "Only what is on \(host) is merged."
		}
		if row.automaticFix != .off {
			message += "\n\nFailed pipelines are fixed automatically, so a fix by Claude can be merged "
				+ "before you have seen it."
		}
		return AlertState {
			TextState("Merge “\(branch)” When Ready?")
		} actions: {
			ButtonState(action: .mergeWhenReady(true, autoMerge, prUrl: prUrl)) {
				TextState("Merge When Ready")
			}
			ButtonState(role: .cancel) { TextState("Cancel") }
		} message: {
			TextState(message)
		}
	}

	static func fixAutomatically(prUrl: String, row: RepositoryRowReducer.State) -> Self {
		let branch = row.branchName ?? row.name
		var message = "Whenever a refresh finds its pipeline failed, Claude Code is started in a new terminal tab, "
			+ "in the background, and asked to fix the cause, commit it and push it to “\(branch)”. "
			+ "It keeps to the permissions Claude Code has here, and stops after "
			+ "\(AutomaticPipelineFix.maximumAttempts) tries in a row without a pipeline passing."
		if row.pipelineState == .failed {
			message += "\n\nThe pipeline has failed now. "
				+ (row.automaticFixObstacle.map { "Claude is not started on it yet: \($0)" }
					?? "This starts right away, unless another Claude is at work here.")
		}
		if row.prAutoMerge?.isOn == true {
			message += "\n\nMerge when ready is on, so a fix can be merged before you have seen it."
		}
		return AlertState {
			TextState("Fix Failed Pipelines of “\(branch)” Automatically?")
		} actions: {
			ButtonState(action: .fixAutomatically(prUrl: prUrl)) {
				TextState("Fix Automatically")
			}
			ButtonState(role: .cancel) { TextState("Cancel") }
		} message: {
			TextState(message)
		}
	}
}

private extension AutoMerge.Method {
	var sentence: String {
		switch self {
		case .mergeCommit: "merges it"
		case .squash: "squashes and merges it"
		case .rebase: "rebases and merges it"
		case .mergeQueue: "adds it to the merge queue"
		case .mergeTrain: "adds it to the merge train"
		}
	}
}
