import GitCore

/// What the panel lists.
public enum ChangesScope: CaseIterable, Equatable, Sendable {
	/// What is staged and not staged, to work with.
	case uncommitted
	/// Everything since the branch left its base, uncommitted edits included, to read.
	case wholeBranch

	var title: String {
		switch self {
		case .uncommitted: "Uncommitted"
		case .wholeBranch: "Whole Branch"
		}
	}
}

/// Which two versions of a file its diff compares.
public enum DiffVersion: Equatable, Sendable {
	/// The index with the file on disk.
	case unstaged
	/// HEAD with the index.
	case staged
	/// The commit the branch left its base at with the file on disk.
	case branch(mergeBase: String)

	var isBranch: Bool {
		if case .branch = self { true } else { false }
	}

	/// The same comparison, though perhaps from another commit: lines can be followed between them.
	func isSameKind(as other: DiffVersion) -> Bool {
		isBranch ? other.isBranch : self == other
	}
}

// MARK: - Wording

extension GitBranchReview {
	/// What the files are compared with.
	var baseDescription: String {
		let role = base.isPullRequestTarget ? "the open PR/MR's target" : "the default branch"
		return "Compared with \(base.name), \(role), at the commit this branch left it (\(base.mergeBase.prefix(8))). Uncommitted changes are included."
	}

	/// What makes the list differ from what "the whole branch" promises.
	var remarks: [String] {
		var remarks: [String] = []
		if isRebaseInProgress {
			remarks.append("A rebase is in progress: commits it has not replayed yet are missing here.")
		}
		if isMergeInProgress {
			remarks.append("A merge is in progress: until it is committed, what it brings in shows here too.")
		}
		if isOnBaseBranch {
			remarks.append(base.name == base.branch
				? "\(base.branch) is the base branch itself, so only uncommitted changes show."
				: "\(base.branch) is the base branch itself, so only what \(base.name) does not have yet shows.")
		}
		else if branch == nil {
			remarks.append("HEAD is detached: this is the checked-out commit's history, not a branch's.")
		}
		return remarks
	}
}

extension GitBranchReviewProblem {
	var title: String {
		switch self {
		case .noCommits: "No Commits Yet"
		case .baseNotFound: "Base Branch Not Found"
		case .noCommonHistory: "No Common History"
		case .gitFailed: "Could Not Compare the Branch"
		}
	}

	var explanation: String {
		switch self {
		case .noCommits:
			"This branch has no commits, so there is nothing to compare it with."
		case let .baseNotFound(branch, isPullRequestTarget: true):
			"The open PR/MR targets \(branch), but there is neither origin/\(branch) nor a local \(branch) here. Fetch, then refresh."
		case let .baseNotFound(branch, isPullRequestTarget: false):
			"The default branch is taken to be \(branch), but there is neither origin/\(branch) nor a local \(branch) here. Fetch, or set the default branch in this repository's settings, then reopen this panel."
		case let .noCommonHistory(baseName):
			"What is checked out shares no commit with \(baseName). In a shallow clone the shared part may only be missing: git fetch --unshallow gets it."
		case let .gitFailed(message):
			message.isEmpty ? "git reported no reason." : message
		}
	}
}
