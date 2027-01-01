import AppUI
import ComposableArchitecture
import Testing
@testable import StagingFeature

@Suite("Closing the changes panel's alerts")
@MainActor
struct AlertDismissalTests {
	private let alert = ScrollableAlert(title: "Push Failed", message: "rejected", isError: true)

	@Test("the panel's alert goes away")
	func panel() async {
		var state = RepositoryDetail.State(repositoryPath: "/repo", iosSubfolderPath: "")
		state.alert = alert
		let store = TestStore(initialState: state) {
			RepositoryDetail()
		}

		await store.send(.alertDismissed) {
			$0.alert = nil
		}
	}

	@Test("the commit sheet's alert goes away and leaves the message")
	func commitSheet() async {
		let store = TestStore(
			initialState: CommitReducer.State(repositoryPath: "/repo", message: "feat: x", alert: alert)
		) {
			CommitReducer()
		}

		await store.send(.alertDismissed) {
			$0.alert = nil
		}
	}
}
