import Foundation

// MARK: - Scanned Repository

public struct ScannedRepository: Equatable, Sendable {
	public var path: String
	public var name: String
	public var directory: String
	public var isWorktree: Bool
	public var branchName: String?
	/// Git still has the worktree registered (`prunable` in its list) but nothing is at `path`: the
	/// folder was deleted without `git worktree remove`. Git cannot run there.
	public var isFolderMissing: Bool

	public init(
		path: String,
		name: String,
		directory: String,
		isWorktree: Bool,
		branchName: String? = nil,
		isFolderMissing: Bool = false
	) {
		self.path = path
		self.name = name
		self.directory = directory
		self.isWorktree = isWorktree
		self.branchName = branchName
		self.isFolderMissing = isFolderMissing
	}
}
