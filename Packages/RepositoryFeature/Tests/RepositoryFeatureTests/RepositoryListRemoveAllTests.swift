import ComposableArchitecture
import Foundation
import Testing
@testable import RepositoryFeature

// The list header's ✕ empties the whole list and loses its order. It used to do so on the first
// click; these pin that it asks first.
@Suite("Remove all repositories")
@MainActor
struct RepositoryListRemoveAllTests {
	@Test("the button only asks")
	func buttonAsksFirst() async {
		let store = makeStore(tracking: ["/repos/alpha", "/repos/beta"])

		await store.send(.view(.clearButtonTapped)) {
			$0.alert = RepositoryListReducer.removeAllRepositoriesAlert(count: 2)
		}

		#expect(store.state.trackedRepoPaths == ["/repos/alpha", "/repos/beta"])
	}

	@Test("cancelling keeps every repository")
	func cancelKeepsTheList() async {
		let store = makeStore(tracking: ["/repos/alpha", "/repos/beta"])
		await store.send(.view(.clearButtonTapped)) {
			$0.alert = RepositoryListReducer.removeAllRepositoriesAlert(count: 2)
		}

		await store.send(.alert(.presented(.dismiss))) {
			$0.alert = nil
		}

		#expect(store.state.trackedRepoPaths == ["/repos/alpha", "/repos/beta"])
	}

	@Test("confirming empties the list")
	func confirmEmptiesTheList() async {
		let store = makeStore(tracking: ["/repos/alpha", "/repos/beta"])
		await store.send(.view(.clearButtonTapped)) {
			$0.alert = RepositoryListReducer.removeAllRepositoriesAlert(count: 2)
		}

		// The tracked paths cannot be written from an assertion closure (`fileprivate(set)`).
		store.exhaustivity = .off
		await store.send(.alert(.presented(.removeAllRepositoriesConfirmed)))

		#expect(store.state.alert == nil)
		#expect(store.state.trackedRepoPaths.isEmpty)
		#expect(store.state.repositoryGroups.isEmpty)
	}

	/// A real repository, because the scan has to have something to bring back.
	@Test("a scan still running does not bring the repositories back")
	func runningScanBringsNothingBack() async throws {
		let repository = FileManager.default.temporaryDirectory
			.appendingPathComponent("RepositoryListRemoveAllTests-\(UUID().uuidString)")
			.path
		try FileManager.default.createDirectory(atPath: repository, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(atPath: repository) }
		let git = try Process.run(
			URL(fileURLWithPath: "/usr/bin/git"),
			arguments: ["init", "--quiet", repository]
		)
		git.waitUntilExit()

		let store = makeStore(tracking: [repository])
		store.exhaustivity = .off
		await store.send(.view(.clearButtonTapped))
		await store.send(.startScan)
		#expect(store.state.isScanning)
		await store.send(.alert(.presented(.removeAllRepositoriesConfirmed)))

		await store.finish()
		await store.skipReceivedActions(strict: false)
		#expect(store.state.repositoryGroups.isEmpty)
		#expect(!store.state.isScanning)
	}

	private func makeStore(tracking paths: [String]) -> TestStoreOf<RepositoryListReducer> {
		// In memory, so the user's own list in Application Support is never touched.
		withDependencies {
			$0.defaultFileStorage = .inMemory
		} operation: {
			let state = RepositoryListReducer.State()
			state.$trackedRepoPaths.withLock { $0 = paths }
			return TestStore(initialState: state) {
				RepositoryListReducer()
			}
		}
	}
}
