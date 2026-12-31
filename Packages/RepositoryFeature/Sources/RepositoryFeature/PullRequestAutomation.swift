import AppUI
import ComposableArchitecture
import Foundation
import GitActionsMenu
import GitHosting

// What the row's pull request menu switches on for the branch's open PR/MR: "merge when ready",
// which the host then does by itself, and having Claude resolve its conflicts or fix its failed
// pipeline, which this app starts after a refresh finds one.

// MARK: - Automatic fixing

/// What Claude can be started on without being asked each time. With both on, the conflicts come
/// first: the rebase that resolves them starts a new pipeline anyway.
nonisolated enum AutomaticFixKind: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
	case conflicts
	case failedPipeline

	var problem: PullRequestProblem.Kind {
		switch self {
		case .conflicts: .conflicts
		case .failedPipeline: .failedPipeline
		}
	}

	var menuTitle: String {
		switch self {
		case .conflicts: "Resolve Conflicts Automatically"
		case .failedPipeline: "Fix Failed Pipelines Automatically"
		}
	}
}

/// What Claude is started on by itself for one PR/MR.
nonisolated struct AutomaticFixes: Codable, Equatable, Sendable {
	struct Fix: Codable, Equatable, Sendable {
		/// How many times in a row Claude was started without the problem being gone since.
		var attempts = 0
		/// What Claude was last started on, as `DueFix.occurrence`.
		var startedFor: String?
	}

	/// Claude pushes its fix, after which the host looks again, so a problem it cannot fix would
	/// otherwise go round for ever.
	static let maximumAttempts = 3

	/// The repository, and the worktree in it (or the repository's own folder) that has the branch.
	var repositoryPath: String
	var path: String
	/// The kinds turned on; one that is off has no entry.
	var fixes: [AutomaticFixKind: Fix] = [:]

	func isGone(from repositoryPath: String, with paths: Set<String>) -> Bool {
		self.repositoryPath == repositoryPath && !paths.contains(path)
	}
}

nonisolated extension SharedKey where Self == FileStorageKey<[String: AutomaticFixes]> {
	/// Keyed by the PR/MR's address: a branch can get another PR, which nobody asked this for.
	static var automaticFixes: Self {
		let urls = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
		let appSupport = urls.first ?? URL(fileURLWithPath: NSHomeDirectory())
			.appending(component: "Library/Application Support")
		return .fileStorage(
			appSupport
				.appending(component: Bundle.main.bundleIdentifier ?? "BridgeCommander")
				.appending(component: "automaticFixes.json")
		)
	}
}

/// A problem Claude can be started on now.
nonisolated struct DueFix: Equatable, Sendable {
	var kind: AutomaticFixKind
	/// Tells this occurrence of the problem from the next one, so that each gets one Claude.
	var occurrence: String
}

enum AutomaticFixStatus: Equatable {
	case off
	/// On, with nothing to fix.
	case watching
	/// Claude was started on the problem the row shows.
	case started
	/// The problem is there and Claude can be started on it.
	case due(DueFix)
	/// The problem is there, and something here keeps Claude from being started.
	case held(reason: String)

	/// What is going on, for the menu; nil when there is nothing to say beyond on or off.
	var explanation: String? {
		switch self {
		case .off, .watching: nil
		case .started: "Claude was started on it, in a terminal tab here"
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
		for kind in AutomaticFixKind.allCases {
			switch (automaticFix(kind), kind) {
			case (.off, _):
				break
			case let (.held(reason), .conflicts):
				parts.append("automatic conflict resolution is on hold: \(reason)")
			case let (.held(reason), .failedPipeline):
				parts.append("automatic pipeline fixing is on hold: \(reason)")
			case (_, .conflicts):
				parts.append("resolves conflicts automatically")
			case (_, .failedPipeline):
				parts.append("fixes failed pipelines automatically")
			}
		}
		return parts.joined(separator: " · ")
	}

	/// Names the problem the row shows; nil when there is none.
	private func occurrence(of kind: AutomaticFixKind) -> String? {
		switch kind {
		case .conflicts:
			// Not the target's commit: a target that moves on would start another Claude on conflicts
			// the last one could not resolve.
			prHasConflicts == true ? prHeadCommit ?? "" : nil
		case .failedPipeline:
			// The commit too, since GitHub's address for the checks is the same for every commit.
			pipelineState == .failed ? "\(prHeadCommit ?? "") \(pipelineUrl ?? "")" : nil
		}
	}

	/// What keeps Claude from being started on a problem of this kind here, as the end of a sentence;
	/// nil when nothing does.
	func automaticFixObstacle(to kind: AutomaticFixKind) -> String? {
		// Also once Claude has given up on the conflicts: the push of a pipeline fix would be a new
		// commit, and so start it on the same conflicts again.
		if
			kind == .failedPipeline, prHasConflicts != false,
			let prUrl, automaticFixes[prUrl]?.fixes[.conflicts] != nil
		{
			return prHasConflicts == nil
				? "it is not known yet whether there are conflicts, which come first."
				: "the conflicts have to be resolved first."
		}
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

	func automaticFix(_ kind: AutomaticFixKind) -> AutomaticFixStatus {
		guard showsPullRequestMenu, let prUrl, let fix = automaticFixes[prUrl]?.fixes[kind] else {
			return .off
		}
		guard let occurrence = occurrence(of: kind) else {
			return .watching
		}

		// Before the checks of the folder, which Claude is changing while it works.
		if fix.startedFor == occurrence {
			return .started
		}
		if fix.attempts >= AutomaticFixes.maximumAttempts {
			return .held(reason: "\(fix.attempts) tries did not fix it. Turn it off and on to try again.")
		}
		return automaticFixObstacle(to: kind).map { .held(reason: $0) }
			?? .due(DueFix(kind: kind, occurrence: occurrence))
	}

	/// What to start Claude on first.
	var dueFix: DueFix? {
		for kind in AutomaticFixKind.allCases {
			if case let .due(fix) = automaticFix(kind) {
				return fix
			}
		}
		return nil
	}

	/// Remembers that Claude is on the problem the row shows, so it is not started on it again.
	/// Does nothing while fixing it automatically is off.
	func recordFixStarted(_ kind: AutomaticFixKind, automatically: Bool) {
		guard
			let prUrl, let occurrence = occurrence(of: kind),
			automaticFixes[prUrl]?.fixes[kind] != nil
		else {
			return
		}

		$automaticFixes.withLock {
			$0[prUrl]?.fixes[kind]?.startedFor = occurrence
			if automatically {
				$0[prUrl]?.fixes[kind]?.attempts += 1
			}
		}
	}

	func turnOnAutomaticFix(_ kind: AutomaticFixKind, prUrl: String) {
		$automaticFixes.withLock {
			var record = $0[prUrl] ?? AutomaticFixes(repositoryPath: repositoryPath ?? path, path: path)
			record.fixes[kind] = AutomaticFixes.Fix()
			$0[prUrl] = record
		}
	}

	func turnOffAutomaticFix(_ kind: AutomaticFixKind) {
		guard let prUrl, let record = automaticFixes[prUrl], record.fixes[kind] != nil else {
			return
		}

		$automaticFixes.withLock {
			$0[prUrl]?.fixes[kind] = nil
			if $0[prUrl]?.fixes.isEmpty == true {
				$0[prUrl] = nil
			}
		}
	}

	/// Brings what is remembered in line with the PR/MR just fetched. While the host does not
	/// know whether there are conflicts, as after every push, the count of tries has to stand.
	func updateAutomaticFixes() {
		guard let prUrl, let record = automaticFixes[prUrl] else {
			return
		}
		guard prState?.isOpen == true else {
			$automaticFixes.withLock { $0[prUrl] = nil }
			return
		}

		var updated = record
		if prHasConflicts == false, record.fixes[.conflicts] != nil {
			updated.fixes[.conflicts] = AutomaticFixes.Fix()
		}
		if pipelineState == .success, record.fixes[.failedPipeline] != nil {
			updated.fixes[.failedPipeline] = AutomaticFixes.Fix()
		}
		if showsPullRequestMenu {
			// The branch may have moved to this folder, whose removal is then the one to forget it at.
			updated.path = path
			updated.repositoryPath = repositoryPath ?? path
		}
		if updated != record {
			$automaticFixes.withLock { $0[prUrl] = updated }
		}
	}
}

// MARK: - Menu

@CasePathable
enum PullRequestMenuAction {
	case mergeWhenReadyToggled(Bool)
	/// `prUrl` is the PR/MR the change was made to, which the row may have left since.
	case mergeWhenReadyChanged(isOn: Bool, prUrl: String, provider: PullRequestProvider, Result<Void, any Error>)
	case automaticFixToggled(AutomaticFixKind, Bool)
	case alert(PresentationAction<Alert>)

	/// Each names what the alert was about: the row can be on another branch by the time it is
	/// answered.
	enum Alert: Equatable {
		case mergeWhenReady(Bool, AutoMerge, prUrl: String)
		case fixAutomatically(AutomaticFixKind, prUrl: String)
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

		case let .automaticFixToggled(kind, false):
			state.turnOffAutomaticFix(kind)
			return .none

		case let .automaticFixToggled(kind, true):
			guard state.showsPullRequestMenu, let prUrl = state.prUrl, state.automaticFix(kind) == .off else {
				return .none
			}

			state.pullRequestAlert = .fixAutomatically(kind, prUrl: prUrl, row: state)
			return .none

		case let .alert(.presented(.fixAutomatically(kind, prUrl))):
			guard state.showsPullRequestMenu, state.prUrl == prUrl else {
				state.pullRequestAlert = .otherPullRequest
				return .none
			}

			state.turnOnAutomaticFix(kind, prUrl: prUrl)
			return startAutomaticFixIfDue(in: &state)

		case .alert(.dismiss):
			return .none
		}
	}

	/// Reads the folder again first: the PR/MR's answer can come seconds after the status it was
	/// asked with, and the user may have started on something in between. The list starts Claude,
	/// since only it knows whether one is at work in the folder.
	func startAutomaticFixIfDue(in state: inout State) -> EffectOf<RepositoryRowReducer> {
		guard let dueFix = state.dueFix else {
			return .none
		}

		state.fixAwaitingStatus = dueFix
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
		if AutomaticFixKind.allCases.contains(where: { row.automaticFix($0) != .off }) {
			message += "\n\nClaude pushes automatic fixes to it, so one can be merged before you have seen it."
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

	static func fixAutomatically(
		_ kind: AutomaticFixKind,
		prUrl: String,
		row: RepositoryRowReducer.State
	) -> Self {
		let branch = row.branchName ?? row.name
		let tries = AutomaticFixes.maximumAttempts
		let title, trigger, request, limit, button: String
		let problemNow: String?
		switch kind {
		case .conflicts:
			title = "Resolve Conflicts of “\(branch)” Automatically?"
			trigger = "Whenever a refresh finds that it conflicts with its target branch"
			request = "rebase “\(branch)” onto that branch, resolve the conflicts and push the result. "
				+ "That rewrites the commits of “\(branch)” with a force push, "
				+ "refused if somebody else has pushed to it meanwhile"
			limit = "\(tries) tries in a row that leave conflicts"
			button = "Resolve Automatically"
			problemNow = row.prHasConflicts == true ? "It has conflicts now." : nil

		case .failedPipeline:
			title = "Fix Failed Pipelines of “\(branch)” Automatically?"
			trigger = "Whenever a refresh finds its pipeline failed"
			request = "fix the cause, commit it and push it to “\(branch)”"
			limit = "\(tries) tries in a row without a pipeline passing"
			button = "Fix Automatically"
			problemNow = row.pipelineState == .failed ? "The pipeline has failed now." : nil
		}

		var message = "\(trigger), Claude Code is started in a new terminal tab, in the background, "
			+ "and asked to \(request). It keeps to the permissions Claude Code has here, "
			+ "and stops after \(limit)."
		if let problemNow {
			message += "\n\n\(problemNow) "
				+ (row.automaticFixObstacle(to: kind).map { "Claude is not started on it yet: \($0)" }
					?? "This starts right away, unless another Claude is at work here.")
		}
		if row.prAutoMerge?.isOn == true {
			message += "\n\nMerge when ready is on, so a fix can be merged before you have seen it."
		}
		return AlertState {
			TextState(title)
		} actions: {
			ButtonState(action: .fixAutomatically(kind, prUrl: prUrl)) {
				TextState(button)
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
