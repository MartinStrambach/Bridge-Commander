import AppUI
import ComposableArchitecture
import GitCore
import Testing
@testable import StagingFeature

@Suite("Merge banner of the changes panel")
@MainActor
struct MergeStatusTests {
	private func makeStore(
		_ operation: GitOngoingOperation = .merge,
		abort: @escaping @Sendable (GitOngoingOperation, String) async throws -> Void
	) -> TestStoreOf<MergeStatus> {
		var state = MergeStatus.State(repositoryPath: "/repo")
		state.ongoingOperation = operation
		return TestStore(initialState: state) {
			MergeStatus()
		} withDependencies: {
			$0[GitClient.self].abort = abort
		}
	}

	@Test("aborting asks first, then aborts this repository's operation and reports it", arguments: GitOngoingOperation.allCases)
	func abortAfterConfirmation(operation: GitOngoingOperation) async {
		let aborted = LockIsolated<[String]>([])
		let store = makeStore(operation) { operation, path in
			aborted.withValue { $0.append("\(operation.rawValue) \(path)") }
		}

		await store.send(.abortButtonTapped) {
			$0.confirmationDialog = MergeStatus.abortConfirmation(of: operation)
		}
		#expect(aborted.value.isEmpty)

		await store.send(.confirmationDialog(.presented(.confirmAbort(operation)))) {
			$0.confirmationDialog = nil
			$0.isLoading = true
		}
		await store.receive(\.abortCompleted) {
			$0.isLoading = false
		}
		await store.receive { action in
			if case .delegate(.operationCompleted(.success)) = action { true } else { false }
		}
		#expect(aborted.value == ["\(operation.rawValue) /repo"])
	}

	@Test("cancelling leaves the merge alone")
	func cancel() async {
		let store = makeStore { _, _ in Issue.record("the merge was aborted") }
		await store.send(.abortButtonTapped) {
			$0.confirmationDialog = MergeStatus.abortConfirmation(of: .merge)
		}
		await store.send(.confirmationDialog(.dismiss)) {
			$0.confirmationDialog = nil
		}
	}

	@Test("a merge that ends meanwhile takes the question with it")
	func mergeEndsWhileAsking() async {
		let store = makeStore { _, _ in Issue.record("the merge was aborted") }
		await store.send(.abortButtonTapped) {
			$0.confirmationDialog = MergeStatus.abortConfirmation(of: .merge)
		}
		await store.send(.loadStatusResponse(nil)) {
			$0.ongoingOperation = nil
			$0.confirmationDialog = nil
		}
	}

	@Test("a rebase cannot be finished with a commit")
	func rebaseHasNoFinish() async {
		let store = makeStore(.rebase) { _, _ in }
		#expect(!store.state.canFinish)
		await store.send(.finishMergeButtonTapped)
	}

	@Test("a failed abort is reported as one", arguments: GitOngoingOperation.allCases)
	func failureAlert(operation: GitOngoingOperation) async {
		let store = TestStore(
			initialState: RepositoryDetail.State(repositoryPath: "/repo", iosSubfolderPath: "")
		) {
			RepositoryDetail()
		}
		store.exhaustivity = .off
		await store.send(.mergeStatus(.abortCompleted(.failure(GitError.abortFailed(operation, "boom")))))
		await store.skipReceivedActions()
		#expect(store.state.alert?.title == "Abort \(operation.title) Failed")
	}
}
