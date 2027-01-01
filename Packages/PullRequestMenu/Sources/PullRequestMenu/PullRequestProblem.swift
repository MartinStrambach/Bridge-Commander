import AppSettings
import Foundation
import GitHosting

/// Something that keeps an open PR/MR from merging and that Claude can be asked to fix.
public enum PullRequestProblem: Equatable, Sendable {
	case conflicts
	case failedPipeline(url: String?)
	case unresolvedDiscussions(Int)

	public enum Kind: Sendable {
		case conflicts
		case failedPipeline
		case unresolvedDiscussions
	}

	var kind: Kind {
		switch self {
		case .conflicts: .conflicts
		case .failedPipeline: .failedPipeline
		case .unresolvedDiscussions: .unresolvedDiscussions
		}
	}

	/// The entry's title in the "Fix with Claude" menu.
	var menuTitle: String {
		switch self {
		case .conflicts:
			"Resolve Conflicts"
		case .failedPipeline:
			"Fix Failed Pipeline"
		case .unresolvedDiscussions(1):
			"Address 1 Unresolved Discussion"
		case let .unresolvedDiscussions(count):
			"Address \(count) Unresolved Discussions"
		}
	}

	/// What hides it from the menu.
	var menuEntry: PullRequestMenuItems.DefaultEntry {
		switch self {
		case .conflicts: .conflicts
		case .failedPipeline: .failedPipeline
		case .unresolvedDiscussions: .unresolvedDiscussions
		}
	}

	var systemImage: String {
		switch self {
		case .conflicts: "arrow.triangle.merge"
		case .failedPipeline: "xmark.octagon"
		case .unresolvedDiscussions: "bubble.left.and.bubble.right"
		}
	}

	/// The prompt that asks Claude to fix it.
	fileprivate var prompt: PullRequestPrompts.Kind {
		switch self {
		case .conflicts: .conflicts
		case .failedPipeline: .failedPipeline
		case .unresolvedDiscussions: .unresolvedDiscussions
		}
	}
}

extension [PullRequestProblem] {
	/// The prompt asking Claude to fix these problems of the PR/MR at `url`, or `nil` when there is
	/// nothing to fix or `url` is no web link.
	func claudePrompt(
		_ prompts: PullRequestPrompts,
		url: String,
		headCommit: String?,
		provider: PullRequestProvider?
	) -> String? {
		guard !isEmpty else {
			return nil
		}

		let pipelineUrl = lazy.compactMap { problem -> String? in
			if case let .failedPipeline(url) = problem { url } else { nil }
		}.first
		return prompts.prompt(
			for: map(\.prompt),
			url: url,
			pipelineUrl: pipelineUrl,
			headCommit: headCommit,
			provider: provider
		)
	}
}

extension PullRequestCommand {
	/// The prompt for the PR/MR in `details`, or `nil` when its address is no web link.
	func claudePrompt(for details: PullRequestDetails) -> String? {
		placeholderValues(
			url: details.url,
			pipelineUrl: details.pipeline?.url,
			headCommit: details.headCommit,
			provider: details.provider
		)
		.map { prompt(value: $0) }
	}
}

extension AutomaticFixKind {
	/// What hides it from the menu.
	var menuEntry: PullRequestMenuItems.DefaultEntry {
		switch self {
		case .conflicts: .automaticConflicts
		case .failedPipeline: .automaticFailedPipeline
		}
	}

	var prompt: PullRequestPrompts.Kind {
		switch self {
		case .conflicts: .automaticConflicts
		case .failedPipeline: .automaticFailedPipeline
		}
	}

	/// The prompt for a fix nobody is watching. Nil without a commit to name: the default for
	/// conflicts has it guard a forced push.
	func claudePrompt(
		_ prompts: PullRequestPrompts,
		url: String,
		pipelineUrl: String?,
		headCommit: String?,
		provider: PullRequestProvider?
	) -> String? {
		guard let headCommit = headCommit.flatMap(commitHash) else {
			return nil
		}

		return prompts.prompt(
			for: [prompt],
			url: url,
			pipelineUrl: pipelineUrl,
			headCommit: headCommit,
			provider: provider
		)
	}
}

private extension PullRequestPrompts {
	func prompt(
		for kinds: [Kind],
		url: String,
		pipelineUrl: String?,
		headCommit: String?,
		provider: PullRequestProvider?
	) -> String? {
		placeholderValues(url: url, pipelineUrl: pipelineUrl, headCommit: headCommit, provider: provider)
			.map { prompt(for: kinds, value: $0) }
	}
}

/// What the placeholders of a prompt about the PR/MR at `url` stand for, each checked before it is
/// typed into a terminal; `nil` when `url` is no web link.
private func placeholderValues(
	url: String,
	pipelineUrl: String?,
	headCommit: String?,
	provider: PullRequestProvider?
) -> ((PullRequestPrompts.Placeholder) -> String?)? {
	guard let link = webLink(url) else {
		return nil
	}

	let isGitLab = provider == .gitlab
	return { placeholder in
		switch placeholder {
		case .url: link
		case .pipeline: pipelineUrl.flatMap(webLink)
		case .commit: headCommit.flatMap(commitHash)
		case .request: isGitLab ? "merge request" : "pull request"
		case .tool: isGitLab ? "glab" : "gh"
		}
	}
}

private func commitHash(_ text: String) -> String? {
	!text.isEmpty && text.allSatisfy(\.isHexDigit) ? text : nil
}

/// `text` as a web link that can be typed into a terminal, where a control character would be a
/// key press: `URL` percent-encodes those, and anything that is not http(s) is refused.
private func webLink(_ text: String) -> String? {
	guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()) else {
		return nil
	}

	return url.absoluteString
}
