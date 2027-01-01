import ClaudeCode
import ComposableArchitecture
import Foundation
import GitHosting
import Settings

// What the menu offers for the PR/MR and the folder at hand, and when Claude is started by itself.

extension PullRequestMenuReducer.State {
	/// The open PR/MR the folder is a checkout of. Nil while `pullRequest` still answers for the
	/// previous branch, and for a worktree whose folder is gone.
	var checkedOutPullRequest: BranchPullRequest? {
		guard
			let pullRequest, pullRequest.openDetails != nil,
			pullRequest.branch == checkout.branch, !checkout.isFolderMissing
		else {
			return nil
		}

		return pullRequest
	}

	/// Whether there is anything to show a menu for: an open PR/MR, and an entry for it that the
	/// user has not hidden.
	public var isAvailable: Bool {
		checkedOutPullRequest != nil && (
			!offeredAutomaticFixes.isEmpty
				|| !menuItems.completeCommands.isEmpty
				|| offeredAutoMerge != nil
				|| !offeredProblems.isEmpty
		)
	}

	/// The problems with an entry in the menu.
	var offeredProblems: [PullRequestProblem] {
		problems.filter { !menuItems.hiddenEntries.contains($0.menuEntry) }
	}

	/// The automatic fixes with an entry in the menu. Also a hidden one that is on for this PR/MR:
	/// Claude would otherwise go on being started with no way to stop it.
	var offeredAutomaticFixes: [AutomaticFixKind] {
		AutomaticFixKind.allCases.filter {
			!menuItems.hiddenEntries.contains($0.menuEntry) || automaticFix($0) != .off
		}
	}

	/// The PR/MR's auto-merge when the menu has an entry for it; while it is on, also a hidden one.
	var offeredAutoMerge: AutoMerge? {
		guard
			let autoMerge = pullRequest?.openDetails?.autoMerge,
			!menuItems.hiddenEntries.contains(.mergeWhenReady) || autoMerge.isOn
		else {
			return nil
		}

		return autoMerge
	}

	var isChangingAutoMerge: Bool {
		pullRequest.map { autoMergeChanges.contains($0.details.url) } == true
	}

	/// What Claude can be asked to fix. Nothing while the folder is not the PR/MR's checkout, since
	/// Claude would be told that it is.
	var problems: [PullRequestProblem] {
		guard let details = checkedOutPullRequest?.details else {
			return []
		}

		var problems: [PullRequestProblem] = []
		if details.hasConflicts == true {
			problems.append(.conflicts)
		}
		if let pipeline = details.pipeline, pipeline.state == .failed {
			problems.append(.failedPipeline(url: pipeline.url))
		}
		if let count = details.unresolvedDiscussionsCount, count > 0 {
			problems.append(.unresolvedDiscussions(count))
		}
		return problems
	}

	/// How many of the menu's switches are on for the PR/MR: merge when ready and each kind of
	/// automatic fixing, also one on hold.
	var enabledCount: Int {
		let fixes = AutomaticFixKind.allCases.count { automaticFix($0) != .off }
		return fixes + (checkedOutPullRequest?.details.autoMerge?.isOn == true ? 1 : 0)
	}

	var tooltip: String {
		var offers: [String] = []
		if !offeredAutomaticFixes.isEmpty || !offeredProblems.isEmpty {
			offers.append("fix with Claude")
		}
		if !menuItems.completeCommands.isEmpty {
			offers.append("run your commands")
		}
		if offeredAutoMerge != nil {
			offers.append("merge when ready")
		}
		let offered = offers.joined(separator: " or ")
		var parts = [offered.prefix(1).uppercased() + offered.dropFirst()]
		if pullRequest?.openDetails?.autoMerge?.isOn == true {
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

	/// Takes what the host said about `branch`: its PR/MR, or nil for none.
	public mutating func show(_ details: PullRequestDetails?, of branch: String?) {
		if let details, let branch {
			pullRequest = BranchPullRequest(details: details, branch: branch)
		}
		else {
			pullRequest = nil
		}
		mergedBranch = details?.state == .merged ? branch : nil
		updateAutomaticFixes()
	}
}

// MARK: - Automatic fixing

extension PullRequestMenuReducer.State {
	/// Names the problem the PR/MR has; nil when there is none.
	private func occurrence(of kind: AutomaticFixKind) -> String? {
		guard let details = pullRequest?.openDetails else {
			return nil
		}

		let headCommit = details.headCommit ?? ""
		return switch kind {
		case .conflicts:
			// Not the target's commit: a target that moves on would start another Claude on conflicts
			// the last one could not resolve.
			details.hasConflicts == true ? headCommit : nil
		case .failedPipeline:
			// The commit too, since GitHub's address for the checks is the same for every commit.
			details.pipeline?.state == .failed ? "\(headCommit) \(details.pipeline?.url ?? "")" : nil
		}
	}

	/// What keeps Claude from being started on a problem of this kind here, as the end of a sentence;
	/// nil when nothing does.
	func automaticFixObstacle(to kind: AutomaticFixKind) -> String? {
		// Also once Claude has given up on the conflicts: the push of a pipeline fix would be a new
		// commit, and so start it on the same conflicts again.
		if
			kind == .failedPipeline, let details = pullRequest?.openDetails, details.hasConflicts != false,
			automaticFixes[details.url]?.fixes[.conflicts] != nil
		{
			return details.hasConflicts == nil
				? "it is not known yet whether there are conflicts, which come first."
				: "the conflicts have to be resolved first."
		}
		if checkout.isOutdated || checkout.headCommit == nil {
			return "the folder could not be read."
		}
		if checkout.isMergeInProgress {
			return "a merge or rebase is in progress here."
		}
		if checkout.hasUncommittedChanges {
			return "there are uncommitted changes here."
		}
		if checkout.headCommit != pullRequest?.details.headCommit {
			return "the branch here is not at the pull request's last commit."
		}
		return nil
	}

	func automaticFix(_ kind: AutomaticFixKind) -> AutomaticFixStatus {
		guard
			let prUrl = checkedOutPullRequest?.details.url,
			let fix = automaticFixes[prUrl]?.fixes[kind]
		else {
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

	/// What to start Claude on first. The parent reads the folder again before it does: the PR/MR's
	/// answer can come seconds after the status it was asked with, and the user may have started on
	/// something in between.
	public var dueFix: DueFix? {
		for kind in AutomaticFixKind.allCases {
			if case let .due(fix) = automaticFix(kind) {
				return fix
			}
		}
		return nil
	}

	/// The command that starts Claude on `fix`, which is remembered as started; nil when it is no
	/// longer due. For a parent that knows no other Claude to be at work in the folder.
	public func startAutomaticFix(_ fix: DueFix) -> String? {
		guard
			automaticFix(fix.kind) == .due(fix),
			let details = pullRequest?.details,
			let prompt = fix.kind.claudePrompt(
				prompts,
				url: details.url,
				pipelineUrl: details.pipeline?.url,
				headCommit: details.headCommit,
				provider: details.provider
			)
		else {
			return nil
		}

		recordFixStarted(fix.kind, automatically: true)
		return ClaudeCommand.make(prompt: prompt)
	}

	/// Remembers that Claude is on the problem the PR/MR has, so it is not started on it again.
	/// Does nothing while fixing it automatically is off.
	func recordFixStarted(_ kind: AutomaticFixKind, automatically: Bool) {
		guard
			let prUrl = pullRequest?.details.url, let occurrence = occurrence(of: kind),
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
			var record = $0[prUrl] ?? AutomaticFixes(repositoryPath: repositoryPath, path: path)
			record.fixes[kind] = AutomaticFixes.Fix()
			$0[prUrl] = record
		}
	}

	func turnOffAutomaticFix(_ kind: AutomaticFixKind) {
		guard
			let prUrl = pullRequest?.details.url,
			let record = automaticFixes[prUrl], record.fixes[kind] != nil
		else {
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
	private func updateAutomaticFixes() {
		guard let details = pullRequest?.details, let record = automaticFixes[details.url] else {
			return
		}
		guard details.state.isOpen else {
			$automaticFixes.withLock { $0[details.url] = nil }
			return
		}

		var updated = record
		if details.hasConflicts == false, record.fixes[.conflicts] != nil {
			updated.fixes[.conflicts] = AutomaticFixes.Fix()
		}
		if details.pipeline?.state == .success, record.fixes[.failedPipeline] != nil {
			updated.fixes[.failedPipeline] = AutomaticFixes.Fix()
		}
		if checkedOutPullRequest != nil {
			// The branch may have moved to this folder, whose removal is then the one to forget it at.
			updated.path = path
			updated.repositoryPath = repositoryPath
		}
		if updated != record {
			$automaticFixes.withLock { $0[details.url] = updated }
		}
	}
}
