/// A git command that stopped half-way, usually on conflicts, and waits to be finished or aborted.
/// The raw value is its git command.
public nonisolated enum GitOngoingOperation: String, Equatable, Sendable, CaseIterable {
	case merge
	case rebase
	/// `git am`, applying patches from files. Only the terminal starts one.
	case applyPatches = "am"

	/// For titles and buttons: "Merge in Progress", "Abort Rebase".
	public var title: String {
		switch self {
		case .merge: "Merge"
		case .rebase: "Rebase"
		case .applyPatches: "Patch"
		}
	}

	/// For use inside a sentence: "Abort the merge?"
	public var name: String {
		title.lowercased()
	}

	/// What aborting it does, for the question asked first. In files the operation never touched,
	/// `git rebase --abort` throws away every uncommitted change, the other two only staged ones
	/// (checked with git 2.54.0).
	public var abortExplanation: String {
		let lost = switch self {
		case .merge, .applyPatches:
			"any conflicts resolved so far and all staged changes are lost"
		case .rebase:
			"any conflicts resolved so far and all uncommitted changes to tracked files are lost"
		}
		return "The branch goes back to where it was before the \(name), and \(lost). This cannot be undone."
	}
}
