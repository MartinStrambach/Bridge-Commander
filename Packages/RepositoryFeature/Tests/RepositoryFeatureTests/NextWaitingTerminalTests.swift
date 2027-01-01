import ComposableArchitecture
import Foundation
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature

@Suite("Going to the next waiting terminal")
@MainActor
struct NextWaitingTerminalTests {
	private let alpha = TerminalSession(repositoryPath: "/repos/alpha", tabIndex: 1)
	private let alphaSecond = TerminalSession(repositoryPath: "/repos/alpha", tabIndex: 2)
	private let beta = TerminalSession(repositoryPath: "/repos/beta")

	private func makeStore(onScreen: TerminalSession? = nil) -> TestStoreOf<RepositoryListReducer> {
		var state = RepositoryListReducer.State()
		state.terminalSessions = [alpha, alphaSecond, beta]
		if let onScreen {
			state.terminalLayout = TerminalLayoutReducer.State()
			state.terminalLayout?.activate(onScreen)
		}
		let store = TestStore(initialState: state) {
			RepositoryListReducer()
		} withDependencies: {
			$0[TerminalNotificationClient.self].post = { _ in }
			$0[TerminalNotificationClient.self].remove = { _ in }
			$0[TerminalNotificationClient.self].isAppActive = { true }
		}
		store.exhaustivity = .off
		return store
	}

	private func report(
		_ state: TerminalProgramReport.State,
		by session: TerminalSession,
		to store: TestStoreOf<RepositoryListReducer>
	) async {
		await store.send(.view(.terminalSessionStatusChanged(
			sessionId: session.id,
			status: .waitingForInput,
			report: TerminalProgramReport(program: "claude-code", state: state, message: nil)
		)))
	}

	@Test("opens the panel on the waiting tab, and seeing it takes it off the count")
	func opensThePanel() async {
		let store = makeStore()
		await store.send(.view(.appActivityChanged(isActive: true)))
		await report(.done, by: alphaSecond, to: store)
		#expect(store.state.waitingTerminalCount == 1)

		await store.send(.view(.nextWaitingTerminalRequested))

		#expect(store.state.terminalLayout?.activeSessionId == alphaSecond.id)
		#expect(store.state.terminalLayout?.activeRepositoryPath == "/repos/alpha")
		#expect(store.state.terminalAttention.queue.isEmpty)
	}

	@Test("moves the open panel to another repository, then on to the next tab")
	func movesOn() async {
		let store = makeStore(onScreen: alpha)
		await store.send(.view(.appActivityChanged(isActive: true)))
		await report(.done, by: alphaSecond, to: store)
		await report(.blocked(.permission), by: beta, to: store)
		#expect(store.state.waitingTerminalCount == 2)

		await store.send(.view(.nextWaitingTerminalRequested))
		#expect(store.state.terminalLayout?.activeSessionId == beta.id)
		#expect(store.state.waitingTerminalCount == 1)

		await store.send(.view(.nextWaitingTerminalRequested))
		#expect(store.state.terminalLayout?.activeSessionId == alphaSecond.id)
		#expect(store.state.waitingTerminalCount == 1, "beta's dialog is still up")
	}

	@Test("with nothing waiting it changes nothing")
	func nothingWaiting() async {
		let store = makeStore()
		store.exhaustivity = .on

		#expect(store.state.nextWaitingTerminalId == nil)
		await store.send(.view(.nextWaitingTerminalRequested))
	}

	@Test("work finished on screen behind another app counts as seen once the app is back in front")
	func seenOnReturn() async {
		let store = makeStore(onScreen: alpha)
		await report(.done, by: alpha, to: store)
		#expect(store.state.terminalAttention.queue == [alpha.id])

		await store.send(.view(.appActivityChanged(isActive: true)))
		#expect(store.state.terminalAttention.queue.isEmpty)

		await store.send(.view(.appActivityChanged(isActive: false)))
		await store.send(.view(.terminalSessionStatusChanged(sessionId: alpha.id, status: .working)))
		await report(.done, by: alpha, to: store)
		#expect(store.state.terminalAttention.queue == [alpha.id])
	}

	@Test("a prompt sent before a startup Claude first waited makes its first wait count", arguments: [
		TerminalSession(repositoryPath: "/repos/gamma", startupCommand: "claude"),
		TerminalSession(repositoryPath: "/repos/gamma", resumingClaudeSession: UUID().uuidString),
	])
	func promptBeforeTheFirstWait(tab: TerminalSession) async {
		var state = RepositoryListReducer.State()
		state.terminalSessions = [tab]
		let posted = LockIsolated(0)
		let store = TestStore(initialState: state) {
			RepositoryListReducer()
		} withDependencies: {
			$0[TerminalNotificationClient.self].post = { _ in posted.withValue { $0 += 1 } }
			$0[TerminalNotificationClient.self].isAppActive = { false }
		}
		store.exhaustivity = .off
		#expect(tab.awaitsStartupPrompt)

		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .working)))
		await report(.done, by: tab, to: store)

		#expect(store.state.terminalAttention.queue == [tab.id])
		#expect(posted.value == 1)
	}

	@Test("an action that changes no waiting tab does not redraw what shows them")
	func notifiesOnlyOfChanges() {
		var state = RepositoryListReducer.State()
		state.terminalSessions = [alpha, beta]
		let store = Store(initialState: state) {
			RepositoryListReducer()
		} withDependencies: {
			$0[TerminalNotificationClient.self].post = { _ in }
			$0[TerminalNotificationClient.self].remove = { _ in }
		}
		store.send(.view(.terminalSessionStatusChanged(
			sessionId: alpha.id,
			status: .waitingForInput,
			report: TerminalProgramReport(program: "claude-code", state: .done, message: nil)
		)))
		let isNotified = LockIsolated(false)
		withObservationTracking { _ = store.terminalAttention } onChange: { isNotified.setValue(true) }

		store.send(.view(.terminalSessionTitleChanged(sessionId: beta.id, title: "Reading")))
		#expect(!isNotified.value)

		store.send(.view(.terminalSessionStatusChanged(sessionId: alpha.id, status: .working)))
		#expect(isNotified.value, "the tab no longer waits")
	}

	@Test("selecting the tab by hand counts as seeing it")
	func seenBySelecting() async {
		let store = makeStore(onScreen: alpha)
		await store.send(.view(.appActivityChanged(isActive: true)))
		await report(.done, by: alphaSecond, to: store)

		await store.send(.terminalLayout(.selectTab(sessionId: alphaSecond.id)))

		#expect(store.state.terminalAttention.queue.isEmpty)
	}

	@Test("a closed tab no longer waits")
	func closedTab() async {
		let store = makeStore(onScreen: alpha)
		await report(.blocked(.question), by: alphaSecond, to: store)

		await store.send(.terminalLayout(.killTab(sessionId: alphaSecond.id)))

		#expect(store.state.terminalAttention.entries.isEmpty)
		#expect(store.state.waitingTerminalCount == 0)
	}
}
