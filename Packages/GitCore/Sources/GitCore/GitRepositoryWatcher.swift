import Dependencies
import DependenciesMacros
import Foundation
import ProcessExecution

// MARK: - Client

/// Reports changes on disk to repositories, so their rows can update without waiting for the
/// periodic refresh — a checkout in the built-in terminal, an edit in an editor, a fetch.
@DependencyClient
public struct GitRepositoryWatcherClient: Sendable {
	/// Batches of changes to `repositoryPaths` until the stream is dropped. Each repository
	/// appears at most once per batch, under the path it was passed in as.
	public var changes: @Sendable (_ repositoryPaths: [String]) -> AsyncStream<[GitRepositoryChange]> = { _ in
		.finished
	}
}

extension GitRepositoryWatcherClient: DependencyKey {
	public static var liveValue: GitRepositoryWatcherClient {
		GitRepositoryWatcherClient(
			changes: { repositoryPaths in
				GitRepositoryWatcher.changes(repositoryPaths: repositoryPaths)
			}
		)
	}
}

extension GitRepositoryWatcherClient: TestDependencyKey {
	/// Nothing ever changes on disk in a test unless the test says so. Not left unimplemented:
	/// every scan starts a watch, and most tests that scan are about something else.
	public static var testValue: GitRepositoryWatcherClient {
		GitRepositoryWatcherClient(changes: { _ in .finished })
	}
}

// MARK: - Live Implementation

nonisolated enum GitRepositoryWatcher {
	/// How long FSEvents gathers events into one batch; `GitChangeSettler` then holds a
	/// repository's batches until its events stop, which is what a row waits for.
	static let latency: TimeInterval = 0.3

	/// Paths per `git check-ignore` call, keeping a large batch well under `ARG_MAX`.
	static let checkIgnoreChunkSize = 200

	/// How often a watch that does not cover every repository tries again: a path that was not a
	/// repository yet (a `git worktree add` still writing its `.git` file when the scan listed it),
	/// or a stream FSEvents refused. The caller restarts the watch only when its rows change, so
	/// without this such a row would stay unwatched until then.
	static let retryInterval: Duration = .seconds(30)

	/// Runs until the stream is dropped, never finishing by itself: a watch that cannot start, or
	/// cannot cover every repository, keeps trying every `retryInterval`.
	static func changes(
		repositoryPaths: [String],
		retryInterval: Duration = GitRepositoryWatcher.retryInterval
	) -> AsyncStream<[GitRepositoryChange]> {
		AsyncStream { continuation in
			let task = Task {
				while !Task.isCancelled {
					let targets = resolveTargets(repositoryPaths)
					let didStart = await watch(
						targets,
						recheckingEvery: targets.count < repositoryPaths.count ? retryInterval : nil,
						of: repositoryPaths,
						into: continuation
					)
					if !didStart {
						try? await Task.sleep(for: retryInterval)
					}
				}
				continuation.finish()
			}
			continuation.onTermination = { _ in
				task.cancel()
			}
		}
	}

	private static func resolveTargets(_ repositoryPaths: [String]) -> [GitWatchTarget] {
		repositoryPaths.compactMap(GitWatchTarget.init(repositoryPath:))
	}

	/// Watches `targets` until the task is cancelled or, when `recheckInterval` is set, until
	/// `repositoryPaths` resolve to a different set of targets.
	///
	/// - Returns: Whether the stream started; when not, it returns at once.
	private static func watch(
		_ targets: [GitWatchTarget],
		recheckingEvery recheckInterval: Duration?,
		of repositoryPaths: [String],
		into continuation: AsyncStream<[GitRepositoryChange]>.Continuation
	) async -> Bool {
		let roots = GitChangeClassifier.watchRoots(for: targets)
		let (inputs, inputContinuation) = AsyncStream<WatchInput>.makeStream()
		guard
			!roots.isEmpty,
			let stream = FileSystemEventStream(
				paths: roots,
				latency: latency,
				deliver: { inputContinuation.yield(.events($0)) }
			)
		else {
			return false
		}

		defer { stream.stop() }
		guard stream.start() else {
			return false
		}

		await withTaskGroup(of: Void.self) { group in
			if let recheckInterval {
				group.addTask {
					// Ending the inputs ends the watch below, and the caller starts a new one.
					while (try? await Task.sleep(for: recheckInterval)) != nil {
						if resolveTargets(repositoryPaths) != targets {
							inputContinuation.finish()
							return
						}
					}
				}
			}

			// One input at a time, in arrival order: reporting may wait on `git check-ignore`.
			// Batches are held until their repository settles (`GitChangeSettler`); a wake-up
			// is scheduled for the next one due. Iteration also ends when the task is cancelled.
			var settler = GitChangeSettler()
			var wakeUp: Task<Void, Never>?
			for await input in inputs {
				if case let .events(batch) = input {
					settler.add(GitChangeClassifier.classify(batch, targets: targets), at: .now)
				}
				let due = settler.takeDue(at: .now)
				if !due.kinds.isEmpty || !due.workingTreePaths.isEmpty {
					let changes = await changes(in: due, targets: targets)
					if !changes.isEmpty {
						continuation.yield(changes)
					}
				}
				wakeUp?.cancel()
				wakeUp = settler.nextDeadline.map { deadline in
					Task {
						if (try? await Task.sleep(until: deadline, clock: .continuous)) != nil {
							inputContinuation.yield(.wakeUp)
						}
					}
				}
			}
			wakeUp?.cancel()
			// The inputs ended because the targets changed (the recheck above): report what is
			// still held, or it is lost. A cancelled watch has no one left to report to.
			if !Task.isCancelled {
				let held = settler.takeAll()
				if !held.kinds.isEmpty || !held.workingTreePaths.isEmpty {
					let changes = await changes(in: held, targets: targets)
					if !changes.isEmpty {
						continuation.yield(changes)
					}
				}
			}
			group.cancelAll()
		}
		return true
	}

	/// What the watch loop waits on: a batch from FSEvents, or the moment held changes fall due.
	private enum WatchInput {
		case events([FileSystemEvent])
		case wakeUp
	}

	/// One batch, reported at once — what the watch does once a batch has settled.
	static func changes(in batch: [FileSystemEvent], targets: [GitWatchTarget]) async -> [GitRepositoryChange] {
		await changes(in: GitChangeClassifier.classify(batch, targets: targets), targets: targets)
	}

	/// Turns classified changes into what is reported: drops removed working trees, and asks
	/// `git check-ignore` whether changed working-tree paths count.
	static func changes(
		in classification: GitChangeClassifier.Classification,
		targets: [GitWatchTarget]
	) async -> [GitRepositoryChange] {
		var classification = classification
		dropRemovedWorkTrees(from: &classification, targets: targets)
		for (repositoryPath, paths) in classification.workingTreePaths {
			guard
				classification.kinds[repositoryPath]?.contains(.status) != true,
				let target = targets.first(where: { $0.repositoryPath == repositoryPath })
			else {
				continue
			}

			if await containsUnignoredPath(paths, inWorkTree: target.workTree) {
				classification.kinds[repositoryPath, default: []].insert(.status)
			}
		}

		return classification.kinds
			.filter { !$0.value.isEmpty }
			.map { GitRepositoryChange(repositoryPath: $0.key, kinds: $0.value) }
			.sorted { $0.repositoryPath < $1.repositoryPath }
	}

	/// Drops what a batch says about a working tree whose `.git` or git directory is gone.
	/// `git worktree remove` deletes the files first and unregisters the worktree last, so a
	/// report in between would start a `git check-ignore` and a `git status` that fail — not a
	/// repository any more, or no folder to start in. A removal that could not delete every file leaves the folder with a `.git`
	/// pointing to nothing (`GitWorktreeRemover.Outcome.removedLeavingFiles`): its git directory,
	/// which git deletes on unregistering either way, is what tells. The `.worktreeList` that the
	/// unregistering brings (reported for the main checkout) is kept, and its rescan drops the row.
	static func dropRemovedWorkTrees(
		from classification: inout GitChangeClassifier.Classification,
		targets: [GitWatchTarget]
	) {
		let fileManager = FileManager.default
		let reported = Set(classification.kinds.keys).union(classification.workingTreePaths.keys)
		let removed = targets.filter {
			reported.contains($0.repositoryPath)
				&& !(fileManager.fileExists(atPath: $0.workTree + "/.git") && fileManager.fileExists(atPath: $0.gitDirectory))
		}
		for target in removed {
			classification.workingTreePaths[target.repositoryPath] = nil
			classification.kinds[target.repositoryPath]?.subtract([.status, .stash])
			if classification.kinds[target.repositoryPath]?.isEmpty == true {
				classification.kinds[target.repositoryPath] = nil
			}
		}
	}

	/// Whether any of `paths` (relative to `workTree`) is one `git status` would report on.
	///
	/// A build writes thousands of files into ignored output folders; asking git which of them
	/// are ignored is one cheap process per report, where refreshing on each would be a full
	/// `git status` every report for as long as the build runs. Tracked files are never reported
	/// as ignored, so an edit to one counts even when it matches a pattern. When git cannot
	/// answer, the paths count as changed: a needless refresh beats a missed one.
	static func containsUnignoredPath(_ paths: [String], inWorkTree workTree: String) async -> Bool {
		let unique = Array(Set(paths)).sorted()
		for start in stride(from: 0, to: unique.count, by: checkIgnoreChunkSize) {
			let chunk = Array(unique[start ..< min(start + checkIgnoreChunkSize, unique.count)])
			let result = await ProcessRunner.runGit(
				arguments: ["--no-optional-locks", "check-ignore", "--"] + chunk,
				at: workTree
			)
			switch result.exitCode {
			case 0:
				// Some were ignored; one line per ignored path.
				let ignoredCount = result.outputString.split(separator: "\n").count
				if ignoredCount < chunk.count {
					return true
				}

			case 1:
				// None were ignored.
				return true

			default:
				return true
			}
		}
		return false
	}
}
