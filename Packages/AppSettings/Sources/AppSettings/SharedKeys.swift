import Foundation
import Sharing

// MARK: - App Storage Shared Keys

public nonisolated extension SharedReaderKey where Self == AppStorageKey<String> {
	static var branchNameRegex: Self {
		appStorage("branchNameRegex")
	}

	static var worktreeBasePath: Self {
		appStorage("worktreeBasePath")
	}

	/// The folder the clone dialog last cloned into. Remembered from the dialog's last use rather
	/// than set in Settings; empty until then.
	static var cloneParentDirectory: Self {
		appStorage("cloneParentDirectory")
	}

	/// How a worktree created from a YouTrack ticket names its branch, with `{ticket}` and
	/// `{summary}` placeholders. See `BranchNameFormatter.branchName(ticketId:summary:template:)`;
	/// empty means its default.
	static var ticketBranchNameTemplate: Self {
		appStorage("ticketBranchNameTemplate")
	}

	/// Name of the built-in terminal's font, as `NSFont(name:size:)` takes it. Empty means the
	/// system monospaced face — see `TerminalFontFamily`.
	static var terminalFontName: Self {
		appStorage("terminalFontName")
	}

	/// Typed into the first built-in terminal tab of a repository once its shell is up (and into
	/// tabs opened with "+" too when `terminalStartupCommandInNewTabs` is on). A repository
	/// group's own `RepoGroupSettings.terminalStartupCommand` overrides it; empty = the shell
	/// starts idle.
	static var terminalStartupCommand: Self {
		appStorage("terminalStartupCommand")
	}
}

public extension SharedReaderKey where Self == AppStorageKey<Double> {
	/// Point size of the built-in terminal's font. See `TerminalFontSize` for the range and the
	/// default, which is the size SwiftTerm used before the setting existed.
	static var terminalFontSize: Self {
		appStorage("terminalFontSize")
	}

	/// Body text size of the app's own UI. See `UIFontSize` for the range and the default, which is
	/// the size macOS draws body text at.
	static var uiFontSize: Self {
		appStorage("uiFontSize")
	}
}

public extension SharedReaderKey where Self == AppStorageKey<PeriodicRefreshInterval> {
	static var periodicRefreshInterval: Self {
		appStorage("periodicRefreshInterval")
	}
}

public extension SharedReaderKey where Self == AppStorageKey<Bool> {
	static var openXcodeAfterGenerate: Self {
		appStorage("openXcodeAfterGenerate")
	}

	static var deleteDerivedDataOnWorktreeDelete: Self {
		appStorage("deleteDerivedDataOnWorktreeDelete")
	}

	/// Whether highlighting text in the built-in terminal copies it to the pasteboard right away.
	/// Off by default: every highlight would otherwise overwrite whatever the user had copied
	/// elsewhere and meant to paste into the terminal.
	static var terminalCopyOnSelect: Self {
		appStorage("terminalCopyOnSelect")
	}

	/// Whether the built-in terminal forwards mouse events (clicks, wheel) to the running program
	/// when that program asks for them. On by default, matching Terminal.app: without it a TUI
	/// such as lazygit or vim never learns where the pointer is, so on the alternate screen the
	/// wheel degrades into bare arrow keys that always move the focused pane rather than the one
	/// under the cursor. Turn it off to keep plain click-drag text selection in those programs
	/// (⇧-drag selects regardless).
	static var terminalMouseReporting: Self {
		appStorage("terminalMouseReporting")
	}

	/// Whether the built-in terminal draws Kitty graphics images that a program names by file path,
	/// reading the file itself, rather than only images whose bytes the program sends. Off by
	/// default: anything that prints to a pane, a remote host over ssh included, could then make the
	/// app read and show any image file the user can read. Claude Code plugins such as floofbot
	/// draw their pictures this way. Applies to terminals opened after the change.
	static var terminalReadsImageFiles: Self {
		appStorage("terminalReadsImageFiles")
	}

	/// Whether tabs opened with "+" / ⌘T also run the startup command. Off by default: the
	/// command (typically a long-running tool such as `claude`) belongs in the repository's first
	/// tab, and extra tabs are usually opened for a plain shell next to it.
	static var terminalStartupCommandInNewTabs: Self {
		appStorage("terminalStartupCommandInNewTabs")
	}

	/// Whether built-in terminal tabs post system notifications: when a program in one reports
	/// that it is waiting for the user (OSC 7501), and when a program asks for one with OSC 9 /
	/// OSC 777 (as Ghostty and iTerm2 do) — which of the two, `terminalNotificationSource` decides.
	/// On by default. Clicking the notification opens that tab.
	static var terminalNotifications: Self {
		appStorage("terminalNotifications")
	}

	/// Whether a new branch made by the create-worktree dialog starts at the local base branch
	/// rather than at `origin`'s, as just fetched. Off by default. Remembered from the dialog's
	/// last use rather than set in Settings.
	static var worktreeStartFromLocalBase: Self {
		appStorage("worktreeStartFromLocalBase")
	}

	/// The create-worktree dialog's PR/MR tab lists only the user's own. Remembered from the
	/// dialog's last use rather than set in Settings.
	static var worktreeOnlyMyPullRequests: Self {
		appStorage("worktreeOnlyMyPullRequests")
	}

	/// The create-worktree dialog's New Ticket tab assigns the new ticket to the token's user.
	/// Remembered from the dialog's last use rather than set in Settings.
	static var newTicketAssignToMe: Self {
		appStorage("newTicketAssignToMe")
	}

	/// The create-worktree dialog's New Ticket tab moves the new ticket to In Progress once the
	/// worktree exists. Remembered from the dialog's last use rather than set in Settings.
	static var newTicketMoveToInProgress: Self {
		appStorage("newTicketMoveToInProgress")
	}

	/// Whether the app puts an icon in the menu bar showing how many terminal tabs are waiting on
	/// the user and where each repository stands against its remote. On by default. Also cleared
	/// by ⌘-dragging the icon out of the menu bar.
	static var showsMenuBarExtra: Self {
		appStorage("showsMenuBarExtra")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<WorktreeSource> {
	/// The tab the create-worktree dialog opened on before the choice moved to each group
	/// (`RepoGroupSettings.defaultWorktreeSource`). No longer written; read only for groups that
	/// have not picked one of their own, so an existing choice carries over.
	static var defaultWorktreeSource: Self {
		appStorage("defaultWorktreeSource")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<WorktreeCreationFollowUp> {
	/// What the create-worktree dialog does once the worktree exists. Remembered from the
	/// dialog's last use rather than set in Settings.
	static var worktreeCreationFollowUp: Self {
		appStorage("worktreeCreationFollowUp")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<RepositoryRowLayout> {
	/// Which action bar items a repository row shows, their order and the tool buttons' size.
	static var repositoryRowLayout: Self {
		appStorage("repositoryRowLayout")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<PullRequestPrompts> {
	/// What the pull request menu asks Claude to do, where the user changed it.
	static var pullRequestPrompts: Self {
		appStorage("pullRequestPrompts")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<PullRequestMenuItems> {
	/// The pull request menu's hidden entries and the user's own commands in it.
	static var pullRequestMenuItems: Self {
		appStorage("pullRequestMenuItems")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<TerminalNotificationSource> {
	/// Which notifications built-in terminal tabs post: a program's status reports, its own
	/// notifications, or (by default) the one its program speaks.
	static var terminalNotificationSource: Self {
		appStorage("terminalNotificationSource")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<TerminalThemeSelection> {
	/// Keeps the key the built-in-only setting used: a `TerminalThemeSelection` raw value for a
	/// built-in theme is the bare theme name, so a previously stored theme migrates by itself.
	static var terminalColorTheme: Self {
		appStorage("terminalColorTheme")
	}
}

public nonisolated extension SharedReaderKey where Self == FileStorageKey<[TerminalProfile]> {
	/// Color profiles imported from Terminal.app. On disk rather than in user defaults: a
	/// profile carries 20 colors, and defaults are the wrong place for payloads that size.
	static var terminalProfiles: Self {
		.fileStorage(applicationSupportURL(name: "terminalProfiles.json"))
	}
}

public nonisolated extension SharedReaderKey where Self == FileStorageKey<[String]> {
	static var trackedRepoPaths: Self {
		.fileStorage(applicationSupportURL(name: "trackedRepoPaths.json"))
	}

	static var collapsedRepoPaths: Self {
		.fileStorage(applicationSupportURL(name: "collapsedRepoPaths.json"))
	}
}

public nonisolated extension SharedReaderKey where Self == FileStorageKey<[String: RepoGroupSettings]> {
	static var groupSettings: Self {
		.fileStorage(applicationSupportURL(name: "groupSettings.json"))
	}
}

private nonisolated func applicationSupportURL(name: String) -> URL {
	let urls = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
	let appSupport = urls.first ?? URL(fileURLWithPath: NSHomeDirectory())
		.appending(component: "Library/Application Support")
	return appSupport
		.appending(component: Bundle.main.bundleIdentifier ?? "BridgeCommander")
		.appending(component: name)
}
