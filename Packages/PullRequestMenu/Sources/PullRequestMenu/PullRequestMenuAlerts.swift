import AppUI
import ComposableArchitecture
import Foundation
import GitHosting
import Settings

extension AlertState<PullRequestMenuReducer.Action.Alert> {
	static let otherPullRequest = Self.okAlert(
		title: "Nothing Was Changed",
		message: "The branch here is not that pull request's any more, or it has been merged or closed."
	)

	static func mergeWhenReady(
		_ isOn: Bool,
		_ autoMerge: AutoMerge,
		for pullRequest: BranchPullRequest,
		in state: PullRequestMenuReducer.State
	) -> Self {
		let branch = pullRequest.branch
		let prUrl = pullRequest.details.url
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
		if state.checkout.headCommit != autoMerge.headCommit || state.checkout.hasUncommittedChanges {
			message += "\n\nWhat you have here is not all pushed, or not the pull request's last commit. "
				+ "Only what is on \(host) is merged."
		}
		if AutomaticFixKind.allCases.contains(where: { state.automaticFix($0) != .off }) {
			message += "\n\nClaude can push automatic fixes to it, so one can be merged before you have seen it."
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
		for pullRequest: BranchPullRequest,
		in state: PullRequestMenuReducer.State
	) -> Self {
		let branch = pullRequest.branch
		let prUrl = pullRequest.details.url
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
			problemNow = pullRequest.details.hasConflicts == true ? "It has conflicts now." : nil

		case .failedPipeline:
			title = "Fix Failed Pipelines of “\(branch)” Automatically?"
			trigger = "Whenever a refresh finds its pipeline failed"
			request = "fix the cause, commit it and push it to “\(branch)”"
			limit = "\(tries) tries in a row without a pipeline passing"
			button = "Fix Automatically"
			problemNow = pullRequest.details.pipeline?.state == .failed ? "The pipeline has failed now." : nil
		}

		// The user's own prompt can ask for anything, so it speaks for itself.
		let asked = state.prompts.customText(for: kind.prompt)
			.map { "with your prompt from Settings ▸ Fix with Claude:\n\n“\($0)”\n\n" }
			?? "and asked to \(request). "
		var message = "\(trigger), Claude Code is started in a new terminal tab, in the background, "
			+ "\(asked)It keeps to the permissions Claude Code has here, "
			+ "and stops after \(limit)."
		if let problemNow {
			message += "\n\n\(problemNow) "
				+ (state.automaticFixObstacle(to: kind).map { "Claude is not started on it yet: \($0)" }
					?? "This starts right away, unless another Claude is at work here.")
		}
		if pullRequest.details.autoMerge?.isOn == true {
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
