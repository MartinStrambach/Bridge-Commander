import GitHosting
import Testing
@testable import WorktreeRemovalFeature

@Suite("Which merged worktrees are safe to remove")
struct MergedWorktreeTests {
	private nonisolated static func worktree(_ change: (inout MergedWorktree) -> Void = { _ in }) -> MergedWorktree {
		var worktree = MergedWorktree(
			path: "/wt/a",
			title: "a",
			branchName: "a",
			isFolderMissing: false,
			pullRequestURL: "https://github.com/o/app/pull/12",
			provider: .github,
			mergedCommit: "aaa",
			localCommit: "aaa"
		)
		change(&worktree)
		return worktree
	}

	@Test("a clean worktree at the merged commit is safe")
	func safe() {
		#expect(Self.worktree().isSafeToRemove)
		#expect(Self.worktree().canBeRemoved)
	}

	@Test("commits, changes and operations that could be lost rule it out", arguments: [
		(MergedWorktree.Obstacle.otherCommits, worktree { $0.localCommit = "bbb" }),
		(.mergedCommitUnknown, worktree { $0.mergedCommit = nil }),
		(.unreadable, worktree { $0.localCommit = nil }),
		(.operationInProgress, worktree { $0.isOperationInProgress = true }),
		(.uncommittedChanges(2), worktree { $0.changeCount = 2 }),
	])
	func ruledOut(obstacle: MergedWorktree.Obstacle, worktree: MergedWorktree) {
		#expect(worktree.obstacles == [obstacle])
		#expect(!worktree.isSafeToRemove)
		#expect(!worktree.canBeRemoved)
	}

	@Test("a working Claude or a missing folder leaves it to the user", arguments: [
		(MergedWorktree.Obstacle.claudeWorking, worktree { $0.isClaudeWorking = true }),
		(.folderMissing, worktree { $0.isFolderMissing = true }),
	])
	func leftToTheUser(obstacle: MergedWorktree.Obstacle, worktree: MergedWorktree) {
		#expect(worktree.obstacles == [obstacle])
		#expect(!worktree.isSafeToRemove)
		#expect(worktree.canBeRemoved)
	}

	@Test("every reason is listed")
	func severalObstacles() {
		let worktree = Self.worktree {
			$0.localCommit = "bbb"
			$0.changeCount = 1
			$0.isClaudeWorking = true
		}
		#expect(worktree.obstacles == [.otherCommits, .uncommittedChanges(1), .claudeWorking])
	}

	@Test("the PR is named as its provider names it")
	func pullRequestLabel() {
		#expect(Self.worktree().pullRequestLabel == "PR #12")
		let mergeRequest = MergedWorktree(
			path: "/wt/a",
			title: "a",
			branchName: "a",
			isFolderMissing: false,
			pullRequestURL: "https://gitlab.com/g/app/-/merge_requests/7",
			provider: .gitlab
		)
		#expect(mergeRequest.pullRequestLabel == "MR !7")
	}
}
