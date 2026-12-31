# WorktreeRemovalFeature

Removing worktrees: the row's delete button with its confirmation, and the "Clean Up Merged Worktrees" sheet.

Design notes and gotchas for this package. Project-wide conventions are in the root `CLAUDE.md`.

## Notes

- `DeleteWorktreeButtonReducer` / `DeleteWorktreeButtonView` (confirmation: `DeleteWorktreeConfirmationReducer`) remove one worktree; `MergedWorktreeCleanupReducer` / `MergedWorktreeCleanupView` remove those whose PR/MR is merged
- The package knows nothing of rows, groups or terminals. RepositoryFeature turns its rows into `MergedWorktreeCleanupReducer.Target`s, acts on `removalEnded` and the delete button's results (closing terminal tabs, rescanning), and keeps a row while `holdsRowAfterRemoval` (RepositoryFeature README)
- `WorktreeRemovalClient` holds the steps of removing a worktree (resolve the branch, `git worktree remove`, delete the branch, delete DerivedData) for both the row's delete button and the cleanup of merged worktrees, so the two cannot drift apart. A caller that checked the worktree beforehand passes `expectedBranch`: the removal is refused, before anything is touched, unless that branch is still checked out at that commit, with no changes and no merge or rebase in progress. Git's own refusal is not enough there: with `status.showUntrackedFiles=no` it deletes untracked files without `--force`, and a merge in progress that changed no file does not stop it either (checked 2026-12-31 against git 2.54.0, Apple Git-157)
- The sheet checks every target. It asks the provider about any whose PR/MR is not already known as merged (`knownMerge`; merged is final, so that one is not asked for again), and reads git status afresh for the merged ones
- What the sheet ticks is `MergedWorktree.obstacles`, a pure rule. A PR/MR is found by branch name alone, so "merged" does not say that the branch holds only merged commits, and the branch goes with `git branch -D`: it has to be exactly at `PullRequestDetails.headCommit`. A branch merely behind that commit is left unticked too, since telling the two apart needs the PR's commits locally. Other commits, an unknown merged commit, an unreadable status, a merge or rebase in progress and uncommitted changes cannot be ticked; the row's own delete button still removes such a worktree. A working Claude only unticks, also when it starts while the sheet is up (`setWorkingPaths`)
- The cleanup removes one worktree at a time, never with force. Files git ignores (local configuration, build output) do not stop git and go with the folder; the sheet says so instead of unticking, since nearly every worktree has some. Stop lets the current one finish. The sheet closes by itself only when everything went cleanly, and otherwise stays with each worktree's result.
