import Foundation

public nonisolated struct RepoGroupSettings: Codable, Equatable, Sendable {
	/// Which Xcode file the group's Xcode button opens. The raw values are what is stored; the row
	/// turns it into ToolsIntegration's `XcodeFilePreference`, which the detector takes.
	public enum XcodeFile: String, Codable, Equatable, Sendable, CaseIterable {
		case auto
		case workspace
		case project

		public var displayName: String {
			switch self {
			case .auto: "Auto"
			case .workspace: "Workspace"
			case .project: "Project"
			}
		}
	}

	/// iOS app: Xcode and Tuist (with `usesXcode`), the simulator pane, and the mobile subfolder.
	public var supportsIOS: Bool = false
	/// macOS app: Xcode and Tuist only (with `usesXcode`) — no simulator, not counted as mobile.
	public var supportsMacOS: Bool = false
	public var supportsAndroid: Bool = false
	/// Configurable only when both supportsIOS && supportsAndroid.
	/// Used by built-in Terminal, Claude Code, and Android Studio.
	/// Read it through `effectiveMobileSubfolderPath`: with one platform or none it does not apply.
	public var mobileSubfolderPath: String = ""
	/// Where the Xcode project / Tuist manifest lives, shared by the iOS and macOS apps. Used by
	/// Tuist, Xcode and Staging; shown in Settings as "Xcode Project Path" whenever `usesXcode`.
	/// Keeps its pre-macOS name because it is the key in saved settings and backup files.
	public var iosSubfolderPath: String = ""
	/// When false, the Tuist button is hidden even if `usesXcode` is true.
	public var supportsTuist: Bool = false
	/// When false, the XcodeGen menu is hidden even if `usesXcode` is true.
	public var supportsXcodeGen: Bool = false
	/// Regex pattern to extract ticket IDs from branch names (e.g. "MOB-[0-9]+").
	/// When empty, ticket parsing is disabled — ticket button, YouTrack fetch, and branch formatting are all
	/// suppressed.
	public var ticketIdRegex: String = ""
	/// Controls whether the Xcode button prefers .xcworkspace, .xcodeproj, or auto-detects.
	public var xcodeFilePreference: XcodeFile = .auto
	/// Which gitignored files to copy from the source repository into a newly created worktree:
	/// `.gitignore` patterns, with the rules of Claude Code's `.worktreeinclude`. They add to what the repository's own
	/// `.worktreeinclude` selects.
	/// Named for the plain paths it used to hold, because it is the key in saved settings and backup files.
	public var worktreeCopyPaths: [String] = []
	/// When true and `webIndexPath` is non-empty, shows the Web globe button.
	public var supportsWeb: Bool = false
	/// Repo-relative (or absolute) path to an HTML file opened in the default browser.
	public var webIndexPath: String = ""
	/// The repo's default/integration branch (e.g. "main", "develop").
	/// When empty, the app auto-resolves: the remote's `origin/HEAD` where known,
	/// otherwise prefers "master", then "main".
	public var defaultBranch: String = ""
	/// Base URL of the group's YouTrack instance (e.g. "https://org.youtrack.cloud"); may include
	/// a path for path-hosted instances. When empty, the YouTrack integration is disabled —
	/// no ticket button, no issue fetch, no state menu. Ticket ID parsing stays available.
	public var youtrackBaseURL: String = ""
	/// Typed into every new built-in terminal tab of this group once its shell is up, as if the
	/// user had entered it (e.g. "mise install" or "claude"). Overrides the global
	/// `terminalStartupCommand` key; empty = fall back to that global command, unless
	/// `skipGlobalTerminalStartupCommand` is set.
	public var terminalStartupCommand: String = ""
	/// When true and `terminalStartupCommand` is blank, this group's tabs start idle instead of
	/// running the global startup command. Has no effect while the group has a command of its own.
	public var skipGlobalTerminalStartupCommand: Bool = false
	/// The tab the create-worktree dialog opens on in this group. Nil until the group picks one,
	/// which means the app-wide `defaultWorktreeSource` key — the setting this replaced.
	public var defaultWorktreeSource: WorktreeSource?
	/// The YouTrack project (its database id) the create-worktree dialog's New Ticket tab last
	/// filed a ticket in here, preselected next time. Remembered by the dialog, not set in
	/// Settings; empty until the first pick.
	public var newTicketProjectId: String = ""

	/// Memberwise initializer with default values
	public init(
		supportsIOS: Bool = false,
		supportsMacOS: Bool = false,
		supportsAndroid: Bool = false,
		mobileSubfolderPath: String = "",
		iosSubfolderPath: String = "",
		supportsTuist: Bool = false,
		supportsXcodeGen: Bool = false,
		ticketIdRegex: String = "",
		xcodeFilePreference: XcodeFile = .auto,
		worktreeCopyPaths: [String] = [],
		supportsWeb: Bool = false,
		webIndexPath: String = "",
		defaultBranch: String = "",
		youtrackBaseURL: String = "",
		terminalStartupCommand: String = "",
		skipGlobalTerminalStartupCommand: Bool = false,
		defaultWorktreeSource: WorktreeSource? = nil,
		newTicketProjectId: String = ""
	) {
		self.supportsIOS = supportsIOS
		self.supportsMacOS = supportsMacOS
		self.supportsAndroid = supportsAndroid
		self.mobileSubfolderPath = mobileSubfolderPath
		self.iosSubfolderPath = iosSubfolderPath
		self.supportsTuist = supportsTuist
		self.supportsXcodeGen = supportsXcodeGen
		self.ticketIdRegex = ticketIdRegex
		self.xcodeFilePreference = xcodeFilePreference
		self.worktreeCopyPaths = worktreeCopyPaths
		self.supportsWeb = supportsWeb
		self.webIndexPath = webIndexPath
		self.defaultBranch = defaultBranch
		self.youtrackBaseURL = youtrackBaseURL
		self.terminalStartupCommand = terminalStartupCommand
		self.skipGlobalTerminalStartupCommand = skipGlobalTerminalStartupCommand
		self.defaultWorktreeSource = defaultWorktreeSource
		self.newTicketProjectId = newTicketProjectId
	}

	/// The group builds an Apple app (iOS, macOS or both), so the Xcode button, Tuist and the
	/// shared Xcode project path apply.
	public var usesXcode: Bool {
		supportsIOS || supportsMacOS
	}

	/// The folder the built-in Terminal, Claude Code and Android Studio start in: the mobile
	/// subfolder when the group builds both mobile apps, else empty (the repository's root).
	public var effectiveMobileSubfolderPath: String {
		supportsIOS && supportsAndroid ? mobileSubfolderPath : ""
	}

	/// The tab the create-worktree dialog opens on: the group's own pick, else `fallback` (the
	/// app-wide key), and Branch when that tab is not offered (`WorktreeSource.offered`).
	public func openingWorktreeSource(fallback: WorktreeSource, hasYouTrack: Bool) -> WorktreeSource {
		let source = defaultWorktreeSource ?? fallback
		return WorktreeSource.offered(hasYouTrack: hasYouTrack).contains(source) ? source : .branch
	}

	// Custom decoder: uses decodeIfPresent so keys missing from older JSON
	// (saved before a property was added) fall back to defaults instead of
	// throwing. Without this, TCA's FileStorageKey resets the entire store to
	// empty on any keyNotFound error, wiping all saved presets.
	//
	// CONVENTION: when adding a new property, add:
	//   1. A parameter (with the same default) to the memberwise init above.
	//   2. A corresponding decodeIfPresent line here with the same default value.
	public init(from decoder: any Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		self.supportsIOS = try c.decodeIfPresent(Bool.self, forKey: .supportsIOS) ?? false
		// Missing from settings saved before the macOS toggle existed: those groups keep `supportsIOS`
		// and so the Xcode, Tuist and simulator buttons they had.
		self.supportsMacOS = try c.decodeIfPresent(Bool.self, forKey: .supportsMacOS) ?? false
		self.supportsAndroid = try c.decodeIfPresent(Bool.self, forKey: .supportsAndroid) ?? false
		self.mobileSubfolderPath = try c.decodeIfPresent(String.self, forKey: .mobileSubfolderPath) ?? ""
		self.iosSubfolderPath = try c.decodeIfPresent(String.self, forKey: .iosSubfolderPath) ?? ""
		self.supportsTuist = try c.decodeIfPresent(Bool.self, forKey: .supportsTuist) ?? false
		self.supportsXcodeGen = try c.decodeIfPresent(Bool.self, forKey: .supportsXcodeGen) ?? false
		self.ticketIdRegex = try c.decodeIfPresent(String.self, forKey: .ticketIdRegex) ?? ""
		// `try?`, like `defaultWorktreeSource`: a preference this build does not know (from a newer
		// version's settings backup) reads as the default rather than failing the whole decode.
		self.xcodeFilePreference = (try? c.decodeIfPresent(XcodeFile.self, forKey: .xcodeFilePreference)) ?? .auto
		self.worktreeCopyPaths = try c.decodeIfPresent([String].self, forKey: .worktreeCopyPaths) ?? []
		self.supportsWeb = try c.decodeIfPresent(Bool.self, forKey: .supportsWeb) ?? false
		self.webIndexPath = try c.decodeIfPresent(String.self, forKey: .webIndexPath) ?? ""
		self.defaultBranch = try c.decodeIfPresent(String.self, forKey: .defaultBranch) ?? ""
		self.youtrackBaseURL = try c.decodeIfPresent(String.self, forKey: .youtrackBaseURL) ?? ""
		self.terminalStartupCommand = try c.decodeIfPresent(String.self, forKey: .terminalStartupCommand) ?? ""
		self.skipGlobalTerminalStartupCommand = try c.decodeIfPresent(
			Bool.self,
			forKey: .skipGlobalTerminalStartupCommand
		) ?? false
		// `try?`: a tab this build does not know reads as "not picked" rather than failing the
		// whole decode, which would wipe every group's settings.
		self.defaultWorktreeSource = (try? c.decodeIfPresent(WorktreeSource.self, forKey: .defaultWorktreeSource)) ?? nil
		self.newTicketProjectId = try c.decodeIfPresent(String.self, forKey: .newTicketProjectId) ?? ""
	}
}
