# CloneRepositoryFeature

The sheet that clones a repository from a URL.

Design notes and gotchas for this package. Project-wide conventions are in the root `CLAUDE.md`.

## Notes

- `CloneRepositoryReducer` / `CloneRepositoryView`. The package ends at `Delegate.cloned(path:)`; RepositoryFeature's list presents the sheet, closes it and adds the repository. The git side is `GitCloneClient` (GitCore README)
- The clone runs in the sheet, which stays up with git's progress until it ends, so closing it (Cancel) stops git, and git removes the half-made folder
- The folder name field is blank until the user types one, with the URL's name as its prompt, so there is no typed-or-derived state to keep
- The location starts at the last one cloned into (`cloneParentDirectory`, stored once a clone succeeds) while that folder exists, else beside the list's last repository. Whether it exists is asked after the sheet is up (`onAppear`), not on the main thread; for the same reason paths are built with a directory hint, without which `URL` asks the disk
- An error is cleared when a field changes, not on every `.binding`: a text field writes its unchanged text back when it gets the focus, which took the error away as soon as it was shown (seen on macOS 27.3.1, 2026-12-31)
