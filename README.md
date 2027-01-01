# Bridge Commander

A macOS application for managing Git repositories and worktrees, built with SwiftUI and the Composable Architecture (TCA). Bridge Commander provides a powerful interface for discovering, monitoring, and interacting with Git repositories across your system.

## Features

### Repository Management
- **Smart Scanning**: Recursively scan directories for Git repositories
- **Clone**: Clone a repository from its URL straight into the list, with progress
- **Worktree Support**: Detect both standard repositories and git worktrees
- **Branch Detection**: Display current branch for each repository
- **Status Monitoring**: Track staged and unstaged changes in real-time
- **Merge Detection**: Identify repositories with merge-in-progress status

### Git Operations
- **Pull**: Pull latest changes from remote with one click
- **Merge Master**: Merge main/master branch into current branch
- **Checkout Default Branch**: Switch back to the default branch from a feature branch
- **Create Worktree**: Create new git worktrees from any branch, with the gitignored files (such as `.env`) copied in that the repository's `.worktreeinclude` or the settings select
- **Delete Worktree**: Remove worktrees safely
- **Clean Up Merged Worktrees**: Remove the worktrees whose pull request is merged, all at once
- **Push Changes**: Push commits to remote repository
- **Review a Whole Branch**: In the changes panel, switch from the uncommitted changes to everything since the branch left its base (the open pull request's target, or the default branch), uncommitted edits included, and send Claude notes about it
- **Abort Merge or Rebase**: Go back to before a merge or rebase that stopped on conflicts, from the banner over the terminal, the changes panel or the Git Actions menu

### IDE & Tool Integration
- **Terminal**: Open repositories in Terminal.app
- **Xcode**: Detect and open Xcode projects, generate projects from Swift packages
- **Android Studio**: Detect and open Android/Gradle projects
- **Claude Code**: Launch Claude Code CLI in repository context, and send notes about selected diff lines to the Claude running in a worktree's terminal tab
- **Next waiting terminal**: ⇧⌘U goes to the next terminal tab that wants you, in any repository: Claudes with a question or a permission prompt first, then those that failed or finished since you last looked. A "2 waiting" button shows how many there are
- **Merge conflicts**: See on the row and in the terminal panel when a pull request conflicts with its target branch, with or without a pipeline
- **Fix with Claude**: Ask Claude Code to resolve a pull request's conflicts, fix its failed pipeline or address its unresolved discussions, in a new terminal tab; hide the menu's entries you do not use and add commands of your own, such as a review
- **Automatic conflict resolution**: Per pull request, have Claude Code started in a background tab whenever a refresh finds conflicts, to rebase onto the target branch, resolve them and force-push with a lease; it stops after three tries in a row
- **Automatic pipeline fixing**: Per pull request, have Claude Code started in a background tab whenever a refresh finds its pipeline failed, to fix, commit and push; it stops after three tries in a row
- **Commands that run by themselves**: Give a command of your own one or more conditions, joined by “and” and “or” (conflicts, a failed or passed pipeline, unresolved discussions, requested changes, an approval, draft or ready for review) and turn it on per pull request; it stops after three starts
- **Merge when ready**: Turn GitHub's auto-merge or GitLab's "merge when checks pass" on and off from the repository list or the terminal toolbar
- **Finder**: Quick access to repository location
- **YouTrack**: Integration with YouTrack ticket tracking

### UI Features
- **Copy Paths**: Copy repository paths to clipboard
- **Share**: Export repository information
- **Progress Indicators**: Visual feedback for long-running operations
- **Settings**: Customize directory, YouTrack configuration, and text abbreviation modes

## Requirements

- macOS 26.0 or later
- Xcode 26.2 or later (for building)
- Git installed and available in PATH

## Building and Running

### Using Xcode

1. Open the project:
   ```bash
   open BridgeCommander.xcodeproj
   ```

2. Build and run (⌘R)

### Building from Command Line

```bash
xcodebuild -project BridgeCommander.xcodeproj -scheme BridgeCommander build
```

### Creating an Archive

To create a release archive for distribution:

```bash
xcodebuild -project BridgeCommander.xcodeproj \
  -scheme BridgeCommander \
  -configuration Release \
  clean archive \
  -archivePath ./build/BridgeCommander.xcarchive
```

The archive will be created at `./build/BridgeCommander.xcarchive`

### Secrets scan

Pushes and pull requests are scanned with [Betterleaks](https://github.com/betterleaks/betterleaks). Turn on the pre-push hook once per clone:

```bash
brew install betterleaks
make hooks
```

`make secrets` runs the same scan by hand.

## Architecture

Bridge Commander uses the **Composable Architecture (TCA)** for state management, providing:
- Predictable state changes through reducers
- Testable business logic
- Effect-based async operations
- Dependency injection for services

### Key Technologies
- **SwiftUI**: Modern declarative UI framework
- **TCA**: State management and architecture pattern
- **Protocol-based Services**: Clean separation of concerns
- **Swift Concurrency**: Async/await for modern async operations

## How It Works

1. **Directory Selection**: Select a directory to scan via Settings or the scan button
2. **Automatic Scanning**: The app recursively discovers all Git repositories, detecting:
   - Standard repos (directories with a `.git` folder)
   - Worktrees (directories with a `.git` file containing a gitdir pointer)
   - Current branch name
   - Staged and unstaged changes
   - Merge status
3. **Repository List**: All repositories are displayed with:
   - Repository name and location
   - Current branch (if detected)
   - Change indicators (staged/unstaged counts)
   - Merge-in-progress status
4. **Actions**: Perform operations on any repository:
   - Git operations (pull, merge, push, create/delete worktrees)
   - Open in IDEs (Xcode, Android Studio, Claude Code)
   - Open in Terminal or Finder
   - Copy paths, view tickets, share information

## Permissions

The app requires the following permissions:
- **File System Access**: To scan directories for repositories
- **Terminal.app Automation**: To open repositories in Terminal (you'll be prompted on first use)
- **Browser Automation** (Chrome, Safari): To switch to a ticket's or PR/MR's tab that is already open instead of opening another one (you'll be prompted on first use; without it a new tab opens; can be turned off in Settings ▸ External Apps)
- **Network Access**: For YouTrack integration (if configured)

## Configuration

Access Settings (⌘,) to configure:
- **Refresh interval**: The interval for automatic repositories refresh
- **YouTrack Settings**: Base URL, token, and project IDs for ticket integration

## License

MIT
