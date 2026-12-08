import Foundation

/// Holds each repository's changes until its events stop, so a burst — a checkout, a pull,
/// `git worktree add`/`remove`, a build writing into the tree — is reported once rather than on
/// every FSEvents batch. Each report starts a `git status` that the next one cancels, so a burst
/// reported per batch ran hundreds of them and let none finish.
///
/// A repository's changes are due `quietPeriod` after its last event, or `maxDelay` after its
/// first pending one when the events never stop, so a long operation still shows progress —
/// as long as a `git status` there takes less than `maxDelay`, or the next report cancels it.
/// Repositories settle independently: a build in one delays nothing in another.
///
/// Time is passed in, so the type is pure; `GitRepositoryWatcher` feeds it the continuous clock.
nonisolated struct GitChangeSettler {
	typealias Instant = ContinuousClock.Instant

	static let quietPeriod: Duration = .milliseconds(500)
	static let maxDelay: Duration = .seconds(2)

	private struct Pending {
		var kinds: GitRepositoryChange.Kind = []
		var workingTreePaths: Set<String> = []
		let firstEvent: Instant
		var lastEvent: Instant
	}

	let quietPeriod: Duration
	let maxDelay: Duration
	private var pending: [String: Pending] = [:]

	init(quietPeriod: Duration = Self.quietPeriod, maxDelay: Duration = Self.maxDelay) {
		self.quietPeriod = quietPeriod
		self.maxDelay = maxDelay
	}

	/// Adds one batch's classification, its events seen at `now`.
	mutating func add(_ classification: GitChangeClassifier.Classification, at now: Instant) {
		let repositoryPaths = Set(classification.kinds.keys).union(classification.workingTreePaths.keys)
		for repositoryPath in repositoryPaths {
			var entry = pending[repositoryPath] ?? Pending(firstEvent: now, lastEvent: now)
			entry.lastEvent = now
			entry.kinds.formUnion(classification.kinds[repositoryPath] ?? [])
			entry.workingTreePaths.formUnion(classification.workingTreePaths[repositoryPath] ?? [])
			pending[repositoryPath] = entry
		}
	}

	/// When the next repository's changes fall due; nil when nothing is held.
	var nextDeadline: Instant? {
		pending.values.map(deadline(of:)).min()
	}

	/// Removes and returns the changes due at `now`, as one classification.
	mutating func takeDue(at now: Instant) -> GitChangeClassifier.Classification {
		var due = GitChangeClassifier.Classification()
		for (repositoryPath, entry) in pending where deadline(of: entry) <= now {
			pending[repositoryPath] = nil
			if !entry.kinds.isEmpty {
				due.kinds[repositoryPath] = entry.kinds
			}
			if !entry.workingTreePaths.isEmpty {
				due.workingTreePaths[repositoryPath] = entry.workingTreePaths.sorted()
			}
		}
		return due
	}

	/// Removes and returns everything held, due or not: for a watch about to end.
	mutating func takeAll() -> GitChangeClassifier.Classification {
		guard let latest = pending.values.map(deadline(of:)).max() else {
			return GitChangeClassifier.Classification()
		}

		return takeDue(at: latest)
	}

	private func deadline(of entry: Pending) -> Instant {
		min(entry.lastEvent.advanced(by: quietPeriod), entry.firstEvent.advanced(by: maxDelay))
	}
}
