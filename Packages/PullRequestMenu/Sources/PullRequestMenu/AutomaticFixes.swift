import AppSettings
import ComposableArchitecture
import Foundation

/// What the app itself can have Claude fix without being asked each time. With both on, the
/// conflicts come first: the rebase that resolves them starts a new pipeline anyway.
public nonisolated enum AutomaticFixKind: String, CaseIterable, Sendable {
	case conflicts
	case failedPipeline

	var problem: PullRequestProblem.Kind {
		switch self {
		case .conflicts: .conflicts
		case .failedPipeline: .failedPipeline
		}
	}

	var menuTitle: String {
		switch self {
		case .conflicts: "Resolve Conflicts Automatically"
		case .failedPipeline: "Fix Failed Pipelines Automatically"
		}
	}
}

/// What Claude can be started on without being asked each time: a fix of the app's own, or one of
/// the user's commands that has triggers.
public nonisolated enum AutomaticTask: Codable, CodingKeyRepresentable, Hashable, RawRepresentable, Sendable {
	case fix(AutomaticFixKind)
	case command(PullRequestCommand.ID)

	static let conflicts = Self.fix(.conflicts)
	static let failedPipeline = Self.fix(.failedPipeline)

	private static let commandPrefix = "command "

	public init?(rawValue: String) {
		if let kind = AutomaticFixKind(rawValue: rawValue) {
			self = .fix(kind)
		}
		else if
			rawValue.hasPrefix(Self.commandPrefix),
			let id = UUID(uuidString: String(rawValue.dropFirst(Self.commandPrefix.count)))
		{
			self = .command(id)
		}
		else {
			return nil
		}
	}

	/// What `automaticFixes.json` has it under.
	public var rawValue: String {
		switch self {
		case let .fix(kind): kind.rawValue
		case let .command(id): Self.commandPrefix + id.uuidString
		}
	}
}

/// What Claude is started on by itself for one PR/MR.
public nonisolated struct AutomaticFixes: Codable, Equatable, Sendable {
	struct Fix: Codable, Equatable, Sendable {
		/// How many times in a row Claude was started without the problem being gone since.
		var attempts = 0
		/// What Claude was last started on, as `DueFix.occurrence`; only for the app's own fixes.
		var startedFor: String?
		/// Nil for the app's own fixes.
		var command: Command?
	}

	struct Command: Codable, Equatable, Sendable {
		/// The triggers it was turned on with. Given others, the command is off, since nobody agreed
		/// to those.
		var triggers: PullRequestTriggers
		/// What met each of them when Claude was last started on it.
		var startedOn: [PullRequestTrigger: String] = [:]
	}

	/// Claude pushes its fix, after which the host looks again, so a problem it cannot fix would
	/// otherwise go round for ever.
	static let maximumAttempts = 3

	/// The repository, and the worktree in it (or the repository's own folder) that has the branch.
	var repositoryPath: String
	var path: String
	/// What is turned on; what is off has no entry.
	var fixes: [AutomaticTask: Fix] = [:]

	public func isGone(from repositoryPath: String, with paths: Set<String>) -> Bool {
		self.repositoryPath == repositoryPath && !paths.contains(path)
	}
}

nonisolated extension SharedKey where Self == FileStorageKey<[String: AutomaticFixes]> {
	/// Keyed by the PR/MR's address: a branch can get another PR, which nobody asked this for.
	public static var automaticFixes: Self {
		let urls = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
		let appSupport = urls.first ?? URL(fileURLWithPath: NSHomeDirectory())
			.appending(component: "Library/Application Support")
		return .fileStorage(
			appSupport
				.appending(component: Bundle.main.bundleIdentifier ?? "BridgeCommander")
				.appending(component: "automaticFixes.json")
		)
	}
}

/// A problem Claude can be started on now, or a command whose triggers are met.
public nonisolated struct DueFix: Equatable, Sendable {
	var task: AutomaticTask
	/// Tells this occurrence of the problem from the next one, so that each gets one Claude.
	var occurrence: String

	/// The `tabKind` of the app's own fixes.
	public static let fixTabKind = "fix"

	/// Starts with the same kind make each other's tabs obsolete. The app's own fixes are one kind:
	/// what they did is in the branch. What a command of the user's found, a review say, may be in
	/// its tab alone, so only the same command makes it obsolete.
	public var tabKind: String {
		switch task {
		case .fix: Self.fixTabKind
		case .command: task.rawValue
		}
	}
}

enum AutomaticFixStatus: Equatable {
	case off
	/// On, with nothing to fix.
	case watching
	/// Claude was started on the problem the row shows.
	case started
	/// The problem is there and Claude can be started on it.
	case due(DueFix)
	/// The problem is there, and something here keeps Claude from being started.
	case held(reason: String)

	/// What is going on, for the menu; nil when there is nothing to say beyond on or off.
	var explanation: String? {
		switch self {
		case .off, .watching: nil
		case .started: "Claude was started on it, in a terminal tab here"
		case .due: "Starts with a coming refresh, once no Claude is at work here"
		case let .held(reason): "On hold: \(reason)"
		}
	}
}
