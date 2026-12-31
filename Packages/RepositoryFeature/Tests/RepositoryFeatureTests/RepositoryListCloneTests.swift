import CloneRepositoryFeature
import ComposableArchitecture
import Foundation
import GitCore
import Testing
@testable import RepositoryFeature

// The list's side of cloning; the sheet's own tests are in CloneRepositoryFeature.
@Suite("Clone a repository into the list")
@MainActor
struct RepositoryListCloneTests {
	@Test("cancelling closes the sheet and stops the clone")
	func cancelStopsTheClone() async {
		let stopped = LockIsolated(false)
		let store = makeListStore(tracking: ["/repos/alpha"]) { _, _ in
			AsyncThrowingStream { continuation in
				continuation.onTermination = { _ in stopped.setValue(true) }
			}
		}

		await store.send(.view(.cloneRepositoryButtonTapped))
		await store.send(.cloneRepository(.presented(.binding(.set(\.url, "https://example.com/owner/app.git")))))
		await store.send(.cloneRepository(.presented(.cloneTapped)))
		await store.send(.cloneRepository(.presented(.cancelTapped)))
		await store.receive(\.cloneRepository.dismiss)
		await store.finish()

		#expect(store.state.cloneRepository == nil)
		#expect(stopped.value)
	}

	@Test("the cloned repository is added to the list, also one still tracked from before", arguments: [false, true])
	func clonedRepositoryIsListed(isTracked: Bool) async throws {
		let repository = FileManager.default.temporaryDirectory
			.appendingPathComponent("RepositoryListCloneTests-\(UUID().uuidString)")
			.standardizedFileURL.path
		defer { try? FileManager.default.removeItem(atPath: repository) }
		let git = try Process.run(URL(fileURLWithPath: "/usr/bin/git"), arguments: ["init", "--quiet", repository])
		git.waitUntilExit()

		let store = makeListStore(tracking: isTracked ? [repository] : [])
		await store.send(.view(.cloneRepositoryButtonTapped))
		await store.send(.cloneRepository(.presented(.delegate(.cloned(path: repository)))))
		#expect(store.state.cloneRepository == nil)
		await store.finish()
		await store.skipReceivedActions(strict: false)

		#expect(store.state.trackedRepoPaths == [repository])
		#expect(store.state.repositoryGroups.map(\.id) == [repository])
		#expect(!store.state.isScanning)
	}

	private func makeListStore(
		tracking paths: [String],
		clone: @escaping @Sendable (String, String) -> AsyncThrowingStream<GitCloneProgress, any Error> = { _, _ in
			AsyncThrowingStream { $0.finish() }
		}
	) -> TestStoreOf<RepositoryListReducer> {
		// In memory, so the user's own list and settings are never touched.
		withDependencies {
			$0.defaultFileStorage = .inMemory
			$0.defaultAppStorage = .inMemory
		} operation: {
			let state = RepositoryListReducer.State()
			state.$trackedRepoPaths.withLock { $0 = paths }
			let store = TestStore(initialState: state) {
				RepositoryListReducer()
			} withDependencies: {
				$0[GitCloneClient.self].clone = clone
			}
			store.exhaustivity = .off
			return store
		}
	}
}
