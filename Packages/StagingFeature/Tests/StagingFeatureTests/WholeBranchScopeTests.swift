import AppUI
import ComposableArchitecture
import Foundation
import GitCore
import Testing
@testable import StagingFeature

@Suite("Whole Branch in the changes panel")
@MainActor
struct WholeBranchScopeTests {

	private let a = GitCore.FileChange(path: "a.swift", status: .modified, addedLines: 2, removedLines: 1)
	private let b = GitCore.FileChange(path: "b.swift", status: .added, addedLines: 5, removedLines: 0)

	private nonisolated func review(
		_ files: [GitCore.FileChange],
		base: String = "main",
		name: String = "origin/main",
		mergeBase: String = "0123456789",
		branch: String? = "feature",
		isRebaseInProgress: Bool = false,
		isMergeInProgress: Bool = false
	) -> GitBranchReview {
		GitBranchReview(
			base: GitBranchReview.Base(branch: base, name: name, mergeBase: mergeBase, isPullRequestTarget: false),
			files: files,
			branch: branch,
			isRebaseInProgress: isRebaseInProgress,
			isMergeInProgress: isMergeInProgress,
			unpushedCount: 3
		)
	}

	private nonisolated func diff(_ file: GitCore.FileChange) -> GitCore.FileDiff {
		let header = "@@ -1,1 +1,1 @@"
		return GitCore.FileDiff(fileChange: file, hunks: [
			GitCore.DiffHunk(header: header, oldStart: 1, oldCount: 0, newStart: 1, newCount: 1, lines: [
				GitCore.DiffLine(rawLine: "+let x = 1", id: "\(header):0", oldLineNumber: nil, newLineNumber: 1),
			]),
		])
	}

	/// A panel whose uncommitted changes are `uncommitted`, all unstaged, and whose branch answers
	/// `result`. Writing to git is unimplemented, so a test fails if anything is staged or discarded.
	private func makeStore(
		uncommitted: [GitCore.FileChange] = [],
		target: BranchReviewTarget = BranchReviewTarget(),
		branch result: @escaping @Sendable (BranchReviewTarget) async -> Result<GitBranchReview, GitBranchReviewProblem>
	) -> TestStoreOf<RepositoryDetail> {
		let state = RepositoryDetail.State(repositoryPath: "/repo", iosSubfolderPath: "", reviewTarget: target)
		let store = TestStore(initialState: state) {
			RepositoryDetail()
		} withDependencies: {
			$0[GitStagingClient.self].fetchFileChanges = { _ in GitFileChanges(staged: [], unstaged: uncommitted) }
			$0[GitStagingClient.self].fetchFileDiff = { [self] _, file, _ in diff(file) }
			$0[GitBranchReviewClient.self].fetchReview = { _, target in await result(target) }
			$0[GitBranchReviewClient.self].fetchFileDiff = { [self] _, file, _ in .success(diff(file)) }
		}
		store.exhaustivity = .off
		return store
	}

	private func settle(_ store: TestStoreOf<RepositoryDetail>) async {
		await store.finish()
		await store.skipReceivedActions()
	}

	// MARK: - Loading

	@Test("the panel opens on the uncommitted changes and does not read the branch")
	func opensOnUncommitted() async {
		let store = makeStore(uncommitted: [a]) { _ in
			Issue.record("the branch was read")
			return .failure(.noCommits)
		}
		await store.send(.loadChanges)
		await settle(store)

		#expect(store.state.changesScope == .uncommitted)
		#expect(store.state.unstaged.files == [a])
	}

	@Test("switching lists the branch's files against the given target and opens one diff only")
	func switchingLoadsTheBranch() async {
		let asked = LockIsolated<[BranchReviewTarget]>([])
		let diffs = LockIsolated<[String]>([])
		let target = BranchReviewTarget(pullRequestTarget: "develop", configuredDefaultBranch: "main")
		let answer = review([a, b])
		let store = makeStore(target: target) {
			asked.withValue { [target = $0] in $0.append(target) }
			return .success(answer)
		}
		store.dependencies[GitBranchReviewClient.self].fetchFileDiff = { [self] _, file, mergeBase in
			diffs.withValue { $0.append("\(file.path)@\(mergeBase)") }
			return .success(diff(file))
		}

		await store.send(.scopeChanged(.wholeBranch))
		#expect(store.state.branch.isLoading)
		await settle(store)

		#expect(asked.value == [target])
		#expect(diffs.value == ["a.swift@0123456789"])
		#expect(store.state.branch.files == [a, b])
		#expect(store.state.branch.selectedFileIds == [a.id])
		#expect(store.state.diffViewer.displayVersion == .branch(mergeBase: "0123456789"))
		#expect(store.state.totalAddedLines == 7)
		#expect(store.state.unpushedCommitsCount == 3)
		#expect(!store.state.isLoadingChanges)
	}

	@Test("the open file stays open across the switch, both ways")
	func openFileIsKept() async {
		let answer = review([a, b])
		let store = makeStore(uncommitted: [a, b]) { _ in .success(answer) }
		await store.send(.loadChanges)
		await settle(store)
		await store.send(.unstaged(.updateSelection([b.id])))
		await settle(store)

		await store.send(.scopeChanged(.wholeBranch))
		#expect(store.state.diffViewer.displayDiff == nil, "the other comparison must not stay on screen")
		await settle(store)
		#expect(store.state.branch.selectedFileIds == [b.id])

		await store.send(.scopeChanged(.uncommitted))
		await settle(store)
		#expect(store.state.unstaged.selectedFileIds == [b.id])
		#expect(store.state.diffViewer.fileVersion == .unstaged)
	}

	@Test("the answer of the scope that was left changes nothing")
	func lateAnswerIsDropped() async {
		let gate = AsyncStream.makeStream(of: Void.self)
		let answer = review([b])
		let store = makeStore(uncommitted: [a]) { _ in
			for await _ in gate.stream {}
			return .success(answer)
		}
		await store.send(.scopeChanged(.wholeBranch))
		await store.send(.scopeChanged(.uncommitted))
		gate.continuation.finish()
		await settle(store)
		await store.send(.loadBranchResponse(.success(answer)))
		await store.finish()

		#expect(store.state.branchReview == nil)
		#expect(store.state.diffViewer.fileId == a.id)
	}

	@Test("a refresh stays on the branch, follows a base that moved and keeps the open file")
	func refreshKeepsScopeAndFile() async {
		let first = review([a, b])
		let second = review([b], mergeBase: "fedcba9876")
		let answers = LockIsolated([first, second])
		let store = makeStore { _ in .success(answers.withValue { $0.removeFirst() }) }
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		await store.send(.branch(.moveSelection(by: 1)))
		await settle(store)
		#expect(store.state.diffViewer.fileId == b.id)

		await store.send(.loadChanges)
		await settle(store)

		#expect(store.state.branch.files == [b])
		#expect(store.state.diffViewer.fileId == b.id)
		#expect(store.state.diffViewer.displayVersion == .branch(mergeBase: "fedcba9876"))
	}

	@Test("a file whose diff turns out empty leaves the list, and the next one opens")
	func fileWithoutChangesLeaves() async {
		let answer = review([a, b])
		let store = makeStore { _ in .success(answer) }
		store.dependencies[GitBranchReviewClient.self].fetchFileDiff = { [self] _, file, _ in
			.success(file == a ? nil : diff(file))
		}
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)

		#expect(store.state.branch.files == [b])
		#expect(store.state.diffViewer.fileId == b.id)
	}

	@Test("a file whose diff cannot be read stays listed and open, says why, and is tried again")
	func unreadableDiffKeepsTheFile() async {
		let answer = review([a, b])
		let fails = LockIsolated(true)
		let store = makeStore { _ in .success(answer) }
		store.dependencies[GitBranchReviewClient.self].fetchFileDiff = { [self] _, file, _ in
			fails.value ? .failure(GitFileDiffFailure(message: "fatal: bad object")) : .success(diff(file))
		}
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)

		#expect(store.state.branch.files == [a, b])
		#expect(store.state.branch.selectedFileIds == [a.id])
		#expect(store.state.diffViewer.loadFailure == .init(path: "a.swift", message: "fatal: bad object"))
		#expect(store.state.diffViewer.displayDiff == nil)

		fails.setValue(false)
		await store.send(.loadChanges)
		await settle(store)
		#expect(store.state.diffViewer.loadFailure == nil)
		#expect(store.state.diffViewer.displayDiff?.fileChange.id == a.id)
	}

	@Test("a failed refresh takes the old diff and its selection away")
	func failedRefreshLeavesNoOldDiff() async {
		let answer = review([a])
		let store = makeStore { _ in .success(answer) }
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		let lineId = store.state.diffViewer.displayDiff?.hunks.first?.lines.first?.id ?? ""
		await store.send(.diffViewer(.lineSelectionChanged([lineId])))

		store.dependencies[GitBranchReviewClient.self].fetchFileDiff = { _, _, _ in
			.failure(GitFileDiffFailure(message: "fatal"))
		}
		await store.send(.loadChanges)
		await settle(store)

		#expect(store.state.diffViewer.displayDiff == nil)
		#expect(store.state.diffViewer.noteLocation == nil)
		#expect(store.state.branch.files == [a])

		await store.send(.scopeChanged(.uncommitted))
		#expect(store.state.diffViewer.loadFailure == nil)
		await settle(store)
	}

	@Test("a selection reported by a list that is not on screen changes nothing")
	func selectionOfTheOtherScopeIsIgnored() async {
		let answer = review([a, b])
		let store = makeStore(uncommitted: [a, b]) { _ in .success(answer) }
		await store.send(.loadChanges)
		await settle(store)
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		let shown = store.state.diffViewer

		for ids: Set<String> in [[], [b.id]] {
			await store.send(.unstaged(.updateSelection(ids)))
			await store.send(.staged(.updateSelection(ids)))
			await store.finish()
			#expect(store.state.diffViewer == shown)
		}

		await store.send(.scopeChanged(.uncommitted))
		await settle(store)
		let uncommitted = store.state.diffViewer
		await store.send(.branch(.updateSelection([])))
		await store.finish()
		#expect(store.state.diffViewer == uncommitted)
	}

	@Test("a merge can be finished or aborted from the uncommitted changes only")
	func finishMergeIsOff() async {
		let answer = review([a], isMergeInProgress: true)
		let store = makeStore { _ in .success(answer) }
		#expect(store.state.mergeStatus.canWrite)
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		await store.send(.mergeStatus(.loadStatusResponse(.merge)))
		#expect(!store.state.mergeStatus.canWrite)

		await store.send(.mergeStatus(.finishMergeButtonTapped))
		#expect(!store.state.mergeStatus.isLoading, "nothing was started")
		await store.send(.mergeStatus(.abortButtonTapped))
		#expect(store.state.mergeStatus.confirmationDialog == nil, "nothing to confirm")
		#expect(store.state.mergeStatus.ongoingOperation == .merge, "the banner stays")

		await store.send(.scopeChanged(.uncommitted))
		#expect(store.state.mergeStatus.canWrite)
		await settle(store)
	}

	@Test("a branch that cannot be compared says why and shows no old list")
	func problemReplacesTheList() async {
		let first = review([a])
		let answers = LockIsolated<[Result<GitBranchReview, GitBranchReviewProblem>]>([
			.success(first),
			.failure(.noCommonHistory(baseName: "origin/main")),
		])
		let store = makeStore { _ in answers.withValue { $0.removeFirst() } }
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		await store.send(.loadChanges)
		await settle(store)

		#expect(store.state.branchReview == .failure(.noCommonHistory(baseName: "origin/main")))
		#expect(store.state.branch.files.isEmpty)
		#expect(store.state.diffViewer.displayDiff == nil)
	}

	@Test("files discarded just before the switch do not bring their list back")
	func discardFinishingAfterTheSwitch() async {
		let answer = review([b])
		let store = makeStore(uncommitted: [a]) { _ in .success(answer) }
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		await store.send(.discardFilesCompleted([a]))
		await settle(store)

		#expect(store.state.diffViewer.fileVersion == .branch(mergeBase: "0123456789"))
	}

	// MARK: - Read-only

	@Test("no key, button or menu stages or discards a branch's file or hunk")
	func nothingIsWritten() async {
		let answer = review([a, b])
		let store = makeStore { _ in .success(answer) }
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		let hunkId = store.state.diffViewer.fileDiff?.hunks.first?.id ?? ""
		store.exhaustivity = .on

		await store.send(.branch(.spaceKeyPressed))
		await store.send(.branch(.toggleTapped(a)))
		await store.send(.branch(.toggleSelectedTapped))
		await store.send(.branch(.toggleAllTapped))
		await store.send(.branch(.delegate(.toggleAll([a]))))
		await store.send(.branch(.delegate(.discardChanges([a]))))
		await store.send(.branch(.delegate(.deleteUntracked([a]))))
		await store.send(.branch(.delegate(.deleteConflicted([a]))))
		await store.send(.diffViewer(.stageHunk(hunkId: hunkId)))
		await store.send(.diffViewer(.unstageHunk(hunkId: hunkId)))
		await store.send(.diffViewer(.discardHunk(hunkId: hunkId)))
	}

	@Test("staged files are not offered for a commit while they are not listed")
	func noCommitInWholeBranch() {
		var state = RepositoryDetail.State(repositoryPath: "/repo", iosSubfolderPath: "")
		state.staged.files = [a]
		#expect(state.canCommit)
		state.changesScope = .wholeBranch
		#expect(!state.canCommit)
	}

	@Test("a note on a branch's line goes to Claude with the number the file on disk has")
	func notesWork() async {
		let answer = review([a])
		let store = makeStore { _ in .success(answer) }
		await store.send(.scopeChanged(.wholeBranch))
		await settle(store)
		let lineId = store.state.diffViewer.displayDiff?.hunks.first?.lines.first?.id ?? ""

		await store.send(.diffViewer(.lineSelectionChanged([lineId])))
		await store.send(.diffViewer(.noteDraftChanged("why?")))

		#expect(store.state.diffViewer.canSendNotes)
		#expect(store.state.diffViewer.noteLocation?.description == "a.swift:1")
	}

	// MARK: - Wording

	@Test("the remarks name what makes the list differ from the branch's own work")
	func remarks() {
		#expect(review([]).remarks.isEmpty)
		#expect(review([], branch: nil).remarks.map { $0.contains("detached") } == [true])
		#expect(review([], isRebaseInProgress: true).remarks.map { $0.contains("rebase") } == [true])
		#expect(review([], isMergeInProgress: true).remarks.map { $0.contains("merge") } == [true])
		#expect(review([], branch: "main").remarks.map { $0.contains("origin/main does not have yet") } == [true])
		#expect(review([], name: "main", branch: "main").remarks.map { $0.contains("only uncommitted") } == [true])
	}
}
