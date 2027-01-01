import ComposableArchitecture
import Foundation
import GitCore
import Testing
@testable import GitActionsMenu

@MainActor
struct AbortButtonTests {
	@Test(
		"Abort asks first, then aborts that operation and reports the outcome",
		arguments: GitOngoingOperation.allCases, [nil, "boom"]
	)
	func abortAfterConfirmation(operation: GitOngoingOperation, failure: String?) async {
		let aborted = LockIsolated<[String]>([])
		let store = TestStore(initialState: AbortButtonReducer.State(repositoryPath: "/tmp/repo")) {
			AbortButtonReducer()
		} withDependencies: {
			$0[GitClient.self].abort = { operation, path in
				aborted.withValue { $0.append("\(operation.rawValue) \(path)") }
				if let failure {
					throw GitError.abortFailed(operation, failure)
				}
			}
		}

		await store.send(.abortTapped(operation)) {
			$0.confirmationDialog = AbortButtonReducer.confirmation(for: operation)
		}
		#expect(aborted.value.isEmpty)

		await store.send(.confirmationDialog(.presented(.confirmAbort(operation)))) {
			$0.confirmationDialog = nil
			$0.abortingOperation = operation
		}
		await store.receive(.abortCompleted(
			operation,
			success: failure == nil,
			error: failure.map { GitError.abortFailed(operation, $0).localizedDescription }
		)) {
			$0.abortingOperation = nil
		}
		#expect(aborted.value == ["\(operation.rawValue) /tmp/repo"])
	}

	@Test("The question goes when its operation ends or gives way to another", arguments: [nil, GitOngoingOperation.rebase])
	func operationEndsWhileAsking(next: GitOngoingOperation?) {
		var state = GitActionsMenuReducer.State(repositoryPath: "/tmp/repo", currentBranch: "feature")
		state.setOngoingOperation(.merge)
		state.abortButton.confirmationDialog = AbortButtonReducer.confirmation(for: .merge)

		state.setOngoingOperation(.merge)
		#expect(state.abortButton.confirmationDialog != nil)

		state.setOngoingOperation(next)
		#expect(state.abortButton.confirmationDialog == nil)
	}

	@Test("Cancelling leaves the operation alone")
	func cancel() async {
		let store = TestStore(initialState: AbortButtonReducer.State(repositoryPath: "/tmp/repo")) {
			AbortButtonReducer()
		}
		await store.send(.abortTapped(.merge)) {
			$0.confirmationDialog = AbortButtonReducer.confirmation(for: .merge)
		}
		await store.send(.confirmationDialog(.dismiss)) {
			$0.confirmationDialog = nil
		}
	}
}
