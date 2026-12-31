import ComposableArchitecture
import Foundation

/// What Claude can be started on without being asked each time. With both on, the conflicts come
/// first: the rebase that resolves them starts a new pipeline anyway.
public nonisolated enum AutomaticFixKind: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable {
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

/// What Claude is started on by itself for one PR/MR.
public nonisolated struct AutomaticFixes: Codable, Equatable, Sendable {
	struct Fix: Codable, Equatable, Sendable {
		/// How many times in a row Claude was started without the problem being gone since.
		var attempts = 0
		/// What Claude was last started on, as `DueFix.occurrence`.
		var startedFor: String?
	}

	/// Claude pushes its fix, after which the host looks again, so a problem it cannot fix would
	/// otherwise go round for ever.
	static let maximumAttempts = 3

	/// The repository, and the worktree in it (or the repository's own folder) that has the branch.
	var repositoryPath: String
	var path: String
	/// The kinds turned on; one that is off has no entry.
	var fixes: [AutomaticFixKind: Fix] = [:]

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

/// A problem Claude can be started on now.
public nonisolated struct DueFix: Equatable, Sendable {
	var kind: AutomaticFixKind
	/// Tells this occurrence of the problem from the next one, so that each gets one Claude.
	var occurrence: String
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
