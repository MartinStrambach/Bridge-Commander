import ComposableArchitecture
import Foundation
import Testing

@testable import Settings

@MainActor
struct ClaudeUsageSettingsReducerTests {
	private struct Problem: LocalizedError {
		let errorDescription: String? = "No."
	}

	private func makeStore(
		status: ClaudeUsageConnectionStatus? = nil,
		_ setUp: (inout ClaudeUsageClient) -> Void
	) -> TestStoreOf<ClaudeUsageSettingsReducer> {
		var state = ClaudeUsageSettingsReducer.State()
		state.status = status
		var client = ClaudeUsageClient()
		setUp(&client)
		return TestStore(initialState: state) {
			ClaudeUsageSettingsReducer()
		} withDependencies: {
			$0[ClaudeUsageClient.self] = client
		}
	}

	@Test func showingThePageOnlyReadsTheStatus() async {
		// The unset endpoints fail the test when called.
		let store = makeStore { $0.status = { .replaced } }
		await store.send(.refreshStatus)
		await store.receive(\.statusRefreshed.success) { $0.status = .replaced }
	}

	@Test func connects() async {
		let store = makeStore(status: .notConnected) {
			$0.connect = {}
			$0.status = { .connected }
		}
		await store.send(.connectButtonTapped) { $0.isWorking = true }
		await store.receive(\.connectFinished.success) {
			$0.isWorking = false
			$0.status = .connected
		}
	}

	@Test func aFailedConnectSaysWhy() async {
		let store = makeStore(status: .notConnected) { $0.connect = { throw Problem() } }
		await store.send(.connectButtonTapped) { $0.isWorking = true }
		await store.receive(\.connectFinished.failure) {
			$0.isWorking = false
			$0.problem = "No."
		}
	}

	@Test func disconnectingSaysWhatItDid() async {
		let store = makeStore(status: .replaced) {
			$0.disconnect = { .leftChanged }
			$0.status = { .notConnected }
		}
		await store.send(.disconnectButtonTapped) { $0.isWorking = true }
		await store.receive(\.disconnectFinished.success) {
			$0.isWorking = false
			$0.status = .notConnected
			$0.disconnection = .leftChanged
		}
		// Coming back to the page does not take the message away.
		await store.send(.refreshStatus)
		await store.receive(\.statusRefreshed.success)
	}

	@Test func disconnectingBesideAnotherBuildLeavesTheScriptInPlace() async {
		let store = makeStore(status: .connected) { $0.disconnect = { .keptForOtherApp } }
		await store.send(.disconnectButtonTapped) { $0.isWorking = true }
		await store.receive(\.disconnectFinished.success) {
			$0.isWorking = false
			$0.status = .inSettingsOnly(usedByOtherApp: true)
			$0.disconnection = .keptForOtherApp
		}
	}

	@Test func settingsThatCannotBeReadLeaveTheStatusUnknown() async {
		let store = makeStore(status: .connected) { $0.status = { throw Problem() } }
		await store.send(.refreshStatus)
		await store.receive(\.statusRefreshed.failure) {
			$0.status = nil
			$0.problem = "No."
		}
	}
}
