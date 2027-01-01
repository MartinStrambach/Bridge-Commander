import AppSettings
import ComposableArchitecture
import Foundation
import GitCore
import Testing
@testable import CloneRepositoryFeature

@Suite("Clone a repository")
@MainActor
struct CloneRepositoryTests {
	private let url = "https://example.com/owner/app.git"
	private let step = GitCloneProgress(phase: "Receiving objects", fraction: 0.5)

	@Test("the folder is the URL's unless one is typed, and must be a plain name")
	func destination() {
		var state = makeState(tracking: ["/repos/alpha"])
		#expect(state.parentDirectory == "/repos")
		#expect(state.destination == nil)
		#expect(!state.canClone)

		state.url = url
		#expect(state.destination == "/repos/app")
		#expect(state.canClone)

		state.customFolderName = " mine "
		#expect(state.destination == "/repos/mine")
		#expect(!state.isCustomFolderNameInvalid)

		state.customFolderName = "../mine"
		#expect(state.destination == nil)
		#expect(state.isCustomFolderNameInvalid)
		#expect(!state.canClone)
	}

	@Test("a clone reports its progress and hands its path over, and its location is remembered")
	func clones() async {
		var state = makeState(tracking: ["/repos/alpha"])
		state.url = " \(url) "
		let store = TestStore(initialState: state) {
			CloneRepositoryReducer()
		} withDependencies: {
			$0[GitCloneClient.self].clone = { [url, step] in
				#expect($0 == url)
				#expect($1 == "/work/app")
				return AsyncThrowingStream {
					$0.yield(step)
					$0.finish()
				}
			}
		}
		// The reducer's own state cannot be written from an assertion closure (`fileprivate(set)`).
		store.exhaustivity = .off

		await store.send(.parentDirectoryChosen("/work"))
		await store.send(.cloneTapped)
		#expect(store.state.isCloning)
		#expect(!store.state.canClone)
		await store.receive(\.progressed)
		#expect(store.state.progress == step)
		await store.receive(\.delegate.cloned, "/work/app")
		#expect(store.state.lastParentDirectory == "/work")
	}

	@Test("a failure is shown until something is changed, and the clone can be tried again")
	func failure() async {
		var state = makeState(tracking: [])
		state.url = url
		let store = TestStore(initialState: state) {
			CloneRepositoryReducer()
		} withDependencies: {
			$0[GitCloneClient.self].clone = { _, _ in
				AsyncThrowingStream { $0.finish(throwing: GitError.cloneFailed("no such repository")) }
			}
		}
		store.exhaustivity = .off

		await store.send(.cloneTapped)
		await store.receive(\.cloneFailed)
		#expect(store.state.lastParentDirectory.isEmpty)
		#expect(store.state.errorMessage == "Failed to clone: no such repository")
		#expect(store.state.canClone)

		// What a text field sends when it gets the focus.
		await store.send(.binding(.set(\.url, url)))
		#expect(store.state.errorMessage != nil)

		await store.send(.binding(.set(\.url, "https://example.com/owner/other.git")))
		#expect(store.state.errorMessage == nil)
	}

	@Test("a remembered location that is gone gives way to the folder beside the last repository", arguments: [true, false])
	func rememberedLocation(exists: Bool) async {
		let state = withDependencies {
			$0.defaultAppStorage = .inMemory
		} operation: {
			@Shared(.cloneParentDirectory) var remembered = ""
			$remembered.withLock { $0 = "/Volumes/Work" }
			return CloneRepositoryReducer.State(trackedRepoPaths: ["/repos/alpha"])
		}
		#expect(state.parentDirectory == "/Volumes/Work")
		let store = TestStore(initialState: state) {
			CloneRepositoryReducer()
		} withDependencies: {
			$0[GitCloneClient.self].folderExists = { _ in exists }
		}
		store.exhaustivity = .off

		await store.send(.onAppear)
		await store.finish()
		await store.skipReceivedActions(strict: false)
		#expect(store.state.parentDirectory == (exists ? "/Volumes/Work" : "/repos"))
	}

	private func makeState(tracking paths: [String]) -> CloneRepositoryReducer.State {
		withDependencies {
			$0.defaultAppStorage = .inMemory
		} operation: {
			CloneRepositoryReducer.State(trackedRepoPaths: paths)
		}
	}
}
