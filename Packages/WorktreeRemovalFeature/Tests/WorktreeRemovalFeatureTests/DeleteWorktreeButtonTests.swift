import ComposableArchitecture
import Foundation
import GitCore
import Settings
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
}
