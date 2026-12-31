import ComposableArchitecture
import Foundation
import Testing
import WorktreeRemovalFeature
@testable import RepositoryFeature

@Suite("Leftovers of removed worktrees")
@MainActor
struct RemovedWorktreeLeftoversTests {
	/// Without it, build output whose deletion a quit interrupted would stay for good.
	@Test("a full scan ends with clearing them in every tracked repository")
	func scanClearsLeftovers() async {
		// Not there, so the scan finds nothing; clearing goes by what is tracked.
		let paths = ["/nowhere/alpha", "/nowhere/beta"]
		let cleared = LockIsolated<[[String]]>([])
		// In memory, so the user's own list in Application Support is never touched.
		let store = withDependencies {
			$0.defaultFileStorage = .inMemory
		} operation: {
			let state = RepositoryListReducer.State()
			state.$trackedRepoPaths.withLock { $0 = paths }
			return TestStore(initialState: state) {
				RepositoryListReducer()
			} withDependencies: {
				$0[RemovedWorktreeLeftoversClient.self].delete = { paths in
					cleared.withValue { $0.append(paths) }
				}
			}
		}
		store.exhaustivity = .off

		await store.send(.startScan)
		await store.receive(\.scanCompleted, timeout: .seconds(30))
		await store.finish()

		#expect(cleared.value == [paths])
	}
}
