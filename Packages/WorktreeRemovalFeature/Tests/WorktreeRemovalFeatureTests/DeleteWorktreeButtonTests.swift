import AppSettings
import ComposableArchitecture
import Foundation
import GitCore
import Testing
@testable import WorktreeRemovalFeature

@Suite("Deleting a worktree from its row")
@MainActor
struct DeleteWorktreeButtonTests {
	/// A rescan clears the row's own mark while the sheet still says the folder is gone.
	@Test("a folder that came back while the sheet said it was gone is not deleted")
	func returnedFolderSurvivesTheDelete() async throws {
		let repository = try TestRepository()
		defer { repository.remove() }
		@Shared(.deleteDerivedDataOnWorktreeDelete) var deletesDerivedData = true
		$deletesDerivedData.withLock { $0 = false }
		let rows = await GitWorktreeScanner.listWorktrees(forRepo: repository.path)
		let worktree = try #require(rows.first { $0.isWorktree })

		var state = DeleteWorktreeButtonReducer.State(
			name: "feature",
			path: worktree.path,
			defaultBranch: "",
			repositoryPath: repository.path,
			isFolderMissing: false
		)
		state.confirmationSheet = DeleteWorktreeConfirmationReducer.State(name: "feature", isFolderMissing: true)
		let store = TestStore(initialState: state) {
			DeleteWorktreeButtonReducer()
		} withDependencies: {
			$0[WorktreeRemovalClient.self] = .liveValue
		}
		store.exhaustivity = .off

		await store.send(.confirmationSheet(.presented(.confirmTapped(forceRemoval: false, deleteLocalBranch: true))))
		await store.receive(\.didFailWithError, timeout: .seconds(30))

		#expect(store.state.errorAlert != nil)
		#expect(FileManager.default.fileExists(atPath: worktree.path))
		#expect(try !repository.git("branch", "--list", "feature").isEmpty)
	}

	@Test("the confirmation names DerivedData when Xcode has built the worktree", arguments: [true, false])
	func confirmationNamesDerivedData(hasDerivedData: Bool) async {
		let store = makeStore {
			$0.hasDerivedData = { path in path == "/wt/a" && hasDerivedData }
		}

		await store.send(.showConfirmation)
		await store.receive(\.derivedDataChecked)

		#expect(store.state.confirmationSheet?.deletesDerivedData == hasDerivedData)
	}

	@Test("with the setting off, DerivedData is neither looked up nor deleted")
	func derivedDataSettingOff() async {
		@Shared(.deleteDerivedDataOnWorktreeDelete) var deletesDerivedData = true
		$deletesDerivedData.withLock { $0 = false }
		let removals = LockIsolated<[WorktreeRemoval]>([])
		// No `hasDerivedData`: calling it fails the test.
		let store = makeStore {
			$0.remove = { removal in
				removals.withValue { $0.append(removal) }
				return []
			}
		}

		await store.send(.showConfirmation)
		#expect(store.state.confirmationSheet?.deletesDerivedData == false)
		await store.send(.confirmationSheet(.presented(.confirmTapped(forceRemoval: false, deleteLocalBranch: true))))
		await store.receive(\.didRemoveSuccessfully)

		#expect(removals.value.map(\.deletesDerivedData) == [false])
	}

	@Test("the removal is what the sheet's choices say")
	func removalFollowsTheSheet() async {
		let removals = LockIsolated<[WorktreeRemoval]>([])
		let store = makeStore {
			$0.hasDerivedData = { _ in true }
			$0.remove = { removal in
				removals.withValue { $0.append(removal) }
				return []
			}
		}

		await store.send(.showConfirmation)
		await store.receive(\.derivedDataChecked)
		await store.send(.confirmationSheet(.presented(.confirmTapped(forceRemoval: true, deleteLocalBranch: false))))
		#expect(store.state.isRemoving)
		await store.receive(\.didRemoveSuccessfully)

		#expect(removals.value == [
			WorktreeRemoval(
				name: "a",
				path: "/wt/a",
				repositoryPath: "/repo",
				defaultBranch: "main",
				force: true,
				deletesLocalBranch: false,
				deletesDerivedData: true
			),
		])
		#expect(!store.state.holdsRowAfterRemoval)
	}

	@Test("a cleanup that failed after the removal is shown as a warning, and holds the row for it")
	func warningsAreShown() async {
		let store = makeStore {
			$0.hasDerivedData = { _ in true }
			$0.remove = { _ in ["branch kept", "DerivedData cleanup failed"] }
		}

		await store.send(.showConfirmation)
		await store.send(.confirmationSheet(.presented(.confirmTapped(forceRemoval: false, deleteLocalBranch: true))))
		await store.receive(\.didRemoveSuccessfullyWithWarning, "branch kept\n\nDerivedData cleanup failed")

		#expect(store.state.removalWarningAlert != nil)
		#expect(store.state.errorAlert == nil)
		#expect(!store.state.isRemoving)
		#expect(store.state.holdsRowAfterRemoval)
	}

	@Test("Cancel closes the sheet and removes nothing")
	func cancel() async {
		// No `remove`: calling it fails the test.
		let store = makeStore { $0.hasDerivedData = { _ in false } }

		await store.send(.showConfirmation)
		await store.send(.confirmationSheet(.presented(.cancelTapped)))

		#expect(store.state.confirmationSheet == nil)
		#expect(!store.state.isRemoving)
	}

	private func makeStore(
		client: (inout WorktreeRemovalClient) -> Void
	) -> TestStoreOf<DeleteWorktreeButtonReducer> {
		let store = TestStore(
			initialState: DeleteWorktreeButtonReducer.State(
				name: "a",
				path: "/wt/a",
				defaultBranch: "main",
				repositoryPath: "/repo"
			)
		) {
			DeleteWorktreeButtonReducer()
		} withDependencies: {
			client(&$0[WorktreeRemovalClient.self])
		}
		store.exhaustivity = .off
		return store
	}
}
