import AppSettings
import ClaudeCode
import ComposableArchitecture
import Foundation
import GitHosting

// What the menu offers for the PR/MR and the folder at hand, and when Claude is started by itself.

/// One of the user's commands that has triggers, and all that the menu needs of it.
struct AutomaticCommand: Identifiable {
	let id: PullRequestCommand.ID
	let title: String
	let prompt: String
	/// Never empty.
	let triggers: PullRequestTriggers

	/// Nil for one without triggers, and for one that is not finished.
	init?(_ command: PullRequestCommand) {
		guard !command.triggers.isEmpty, command.isComplete else {
			return nil
		}

		id = command.id
		title = command.menuTitle
		prompt = command.prompt
		triggers = command.triggers
	}
}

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
			!menuItems.hiddenEntries.contains($0.menuEntry) || automaticFix(.fix($0)) != .off
		}
	}

	/// The user's commands that can be run by themselves, in the order the menu shows them.
	var automaticCommands: [AutomaticCommand] {
		menuItems.commands.compactMap(AutomaticCommand.init)
	}

	func automaticCommand(_ id: PullRequestCommand.ID) -> AutomaticCommand? {
		menuItems.commands[id: id].flatMap(AutomaticCommand.init)
	}

	/// All that Claude can be started on by itself, what comes first first.
	var automaticTasks: [AutomaticTask] {
		AutomaticFixKind.allCases.map(AutomaticTask.fix) + automaticCommands.map { .command($0.id) }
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

	/// How many of the menu's switches are on for the PR/MR: merge when ready, each kind of
	/// automatic fixing and each command run by itself, also one on hold.
	var enabledCount: Int {
		let tasks = automaticTasks.count { automaticFix($0) != .off }
		return tasks + (checkedOutPullRequest?.details.autoMerge?.isOn == true ? 1 : 0)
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
			switch (automaticFix(.fix(kind)), kind) {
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
		for command in automaticCommands {
			switch automaticFix(.command(command.id)) {
			case .off:
				break
			case let .held(reason):
				parts.append("“\(command.title)” is on hold: \(reason)")
			case .watching, .started, .due:
				parts.append("runs “\(command.title)” automatically")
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
	/// Names the problem the PR/MR has, or what meets the command's conditions; nil when there is
	/// neither.
	private func occurrence(of task: AutomaticTask) -> String? {
		guard let details = pullRequest?.openDetails else {
			return nil
		}

		return switch task {
		case .fix(.conflicts): details.conflictsOccurrence
		case .fix(.failedPipeline): details.failedPipelineOccurrence
		case let .command(id):
			automaticCommand(id).map { $0.triggers.occurrences(in: details) }.flatMap { occurrences in
				occurrences.isEmpty ? nil : Set(occurrences.keys).ordered.compactMap { occurrences[$0] }
					.joined(separator: "\n")
			}
		}
	}

	/// What keeps Claude from being started on `task` here, as the end of a sentence;
	/// nil when nothing does. Also for one that is about to be turned on.
	func automaticFixObstacle(to task: AutomaticTask) -> String? {
		// Also once Claude has given up on the conflicts: the push of a pipeline fix, or of whatever a
		// command does, would be a new commit, and so start it on the same conflicts again.
		if
			let details = pullRequest?.openDetails, details.hasConflicts != false, !isAboutConflicts(task, in: details),
			automaticTasks.contains(where: { startsOnConflicts($0, in: details) && ($0 == task || turnedOn($0) != nil) })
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

	/// Whether conflicts are among what `task` is to be started on now.
	private func isAboutConflicts(_ task: AutomaticTask, in details: PullRequestDetails) -> Bool {
		switch task {
		case let .fix(kind): kind == .conflicts
		case let .command(id): automaticCommand(id)?.triggers.isMetByConflicts(in: details) == true
		}
	}

	/// Whether conflicts are all that `task` needs to be started. Nothing waits for a command that
	/// also needs something else, which may never come.
	private func startsOnConflicts(_ task: AutomaticTask, in details: PullRequestDetails) -> Bool {
		switch task {
		case let .fix(kind): kind == .conflicts
		case let .command(id): automaticCommand(id)?.triggers.startOnConflicts(in: details) == true
		}
	}

	/// What is remembered of `task` while it is on. Nil also for a command that has been removed, has
	/// no name or prompt now, or has other triggers than it was turned on with.
	private func turnedOn(_ task: AutomaticTask) -> AutomaticFixes.Fix? {
		guard
			let prUrl = checkedOutPullRequest?.details.url,
			let fix = automaticFixes[prUrl]?.fixes[task]
		else {
			return nil
		}
		if case let .command(id) = task {
			guard let command = automaticCommand(id), command.triggers == fix.command?.triggers else {
				return nil
			}
		}
		return fix
	}

	func automaticFix(_ task: AutomaticTask) -> AutomaticFixStatus {
		guard let fix = turnedOn(task) else {
			return .off
		}
		guard let occurrence = occurrence(of: task) else {
			return .watching
		}

		// Before the checks of the folder, which Claude is changing while it works.
		if isStarted(fix, on: occurrence) {
			return .started
		}
		if fix.attempts >= AutomaticFixes.maximumAttempts {
			return .held(
				reason: fix.command.map { $0.triggers.problems != nil } ?? true
					? "\(fix.attempts) tries did not fix it. Turn it off and on to try again."
					: "it was started \(fix.attempts) times. Turn it off and on to go on."
			)
		}
		return automaticFixObstacle(to: task).map { .held(reason: $0) }
			?? .due(DueFix(task: task, occurrence: occurrence))
	}

	/// Whether Claude was started on all there is now.
	private func isStarted(_ fix: AutomaticFixes.Fix, on occurrence: String) -> Bool {
		guard let command = fix.command, let details = pullRequest?.openDetails else {
			return fix.startedFor == occurrence
		}

		return command.triggers.occurrences(in: details).allSatisfy { command.startedOn[$0.key] == $0.value }
	}

	/// What to start Claude on first. The parent reads the folder again before it does: the PR/MR's
	/// answer can come seconds after the status it was asked with, and the user may have started on
	/// something in between.
	public var dueFix: DueFix? {
		for task in automaticTasks {
			if case let .due(fix) = automaticFix(task) {
				return fix
			}
		}
		return nil
	}

	/// The command that starts Claude on `fix`, which is remembered as started; nil when it is no
	/// longer due. For a parent that knows no other Claude to be at work in the folder.
	public func startAutomaticFix(_ fix: DueFix) -> String? {
		guard
			automaticFix(fix.task) == .due(fix),
			let details = pullRequest?.details,
			let prompt = claudePrompt(for: fix.task, details)
		else {
			return nil
		}

		recordFixStarted(fix.task, automatically: true)
		// Only the tabs of the app's own fixes are closed by themselves, which has to wait for a
		// wake-up.
		return ClaudeCommand.make(prompt: prompt, reportsWakeUps: fix.tabKind == DueFix.fixTabKind)
	}

	private func claudePrompt(for task: AutomaticTask, _ details: PullRequestDetails) -> String? {
		switch task {
		case let .fix(kind):
			kind.claudePrompt(
				prompts,
				url: details.url,
				pipelineUrl: details.pipeline?.url,
				headCommit: details.headCommit,
				provider: details.provider
			)
		case let .command(id):
			menuItems.commands[id: id]?.claudePrompt(for: details)
		}
	}

	/// Remembers that Claude is on the problem the PR/MR has, so it is not started on it again.
	/// Does nothing while that is not done automatically.
	func recordFixStarted(_ task: AutomaticTask, automatically: Bool) {
		guard
			let details = pullRequest?.openDetails, let occurrence = occurrence(of: task),
			var fix = turnedOn(task)
		else {
			return
		}

		if let command = fix.command {
			// The other alternatives keep what Claude was started on for them.
			fix.command?.startedOn.merge(command.triggers.occurrences(in: details)) { _, new in new }
		}
		else {
			fix.startedFor = occurrence
		}
		if automatically {
			fix.attempts += 1
		}
		$automaticFixes.withLock { $0[details.url]?.fixes[task] = fix }
	}

	func turnOnAutomaticFix(_ task: AutomaticTask, prUrl: String) {
		var command: AutomaticFixes.Command?
		if case let .command(id) = task {
			command = automaticCommand(id).map { AutomaticFixes.Command(triggers: $0.triggers) }
		}
		$automaticFixes.withLock {
			var record = $0[prUrl] ?? AutomaticFixes(repositoryPath: repositoryPath, path: path)
			record.fixes[task] = AutomaticFixes.Fix(command: command)
			$0[prUrl] = record
		}
	}

	func turnOffAutomaticFix(_ task: AutomaticTask) {
		guard
			let prUrl = pullRequest?.details.url,
			let record = automaticFixes[prUrl], record.fixes[task] != nil
		else {
			return
		}

		$automaticFixes.withLock {
			$0[prUrl]?.fixes[task] = nil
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
		for case let (.command(id), fix) in record.fixes {
			// Removed, or given other triggers or none: given the old ones back, it is not to start
			// unasked.
			if let command = fix.command, menuItems.commands[id: id]?.triggers == command.triggers {
				updated.fixes[.command(id)]?.update(command, for: details)
			}
			else {
				updated.fixes[.command(id)] = nil
			}
		}
		if checkedOutPullRequest != nil {
			// The branch may have moved to this folder, whose removal is then the one to forget it at.
			updated.path = path
			updated.repositoryPath = repositoryPath
		}
		if updated != record {
			$automaticFixes.withLock { $0[details.url] = updated.fixes.isEmpty ? nil : updated }
		}
	}
}
