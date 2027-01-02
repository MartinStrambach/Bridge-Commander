import AppSettings
import ComposableArchitecture
import Foundation
import TerminalFeature
import Testing
import ToolsIntegration
@testable import RepositoryFeature

@Suite("Closing finished automatic fixes' tabs")
@MainActor
struct IdleAutomaticTabTests {
	private let clock = TestClock()
	private let blocked = LockIsolated(false)
	private let hasWakeUp = LockIsolated(false)
	private let removedNotifications = LockIsolated<[UUID]>([])

	/// A tab whose Claude is at work.
	private func fixTab(kind: String = "fix") -> TerminalSession {
		var tab = TerminalSession(repositoryPath: "/repos/app", startupCommand: "claude 'fix'", runsCommandOnce: true)
		tab.automaticRun = .running
		tab.automaticRunKind = kind
		tab.status = .working
		return tab
	}

	private func makeStore(
		_ sessions: [TerminalSession],
		onScreen: TerminalSession? = nil,
		delay: AutomaticTabCloseDelay = .tenMinutes
	) -> TestStoreOf<RepositoryListReducer> {
		var state = RepositoryListReducer.State()
		state.terminalSessions = IdentifiedArray(uniqueElements: sessions)
		if let onScreen {
			state.terminalLayout = TerminalLayoutReducer.State()
			state.terminalLayout?.activate(onScreen)
		}
		state.$automaticTabCloseDelay.withLock { $0 = delay }
		let store = TestStore(initialState: state) {
			RepositoryListReducer()
		} withDependencies: {
			$0.continuousClock = clock
			$0[ClaudePaneClient.self].isBlockedOnDialog = { [blocked] _ in blocked.value }
			$0[ClaudeWakeUpClient.self].isPending = { [hasWakeUp] _ in hasWakeUp.value }
			$0[TerminalNotificationClient.self].isAppActive = { false }
			$0[TerminalNotificationClient.self].post = { _ in }
			$0[TerminalNotificationClient.self].remove = { [removedNotifications] id in
				removedNotifications.withValue { $0.append(id) }
			}
		}
		store.exhaustivity = .off
		return store
	}

	private func report(
		_ state: TerminalProgramReport.State,
		_ tab: TerminalSession,
		_ store: TestStoreOf<RepositoryListReducer>
	) async {
		await store.send(.view(.terminalSessionStatusChanged(
			sessionId: tab.id,
			status: state == .working ? .working : .waitingForInput,
			report: state == .working ? nil : TerminalProgramReport(program: "claude-code", state: state, message: nil)
		)))
	}

	/// Lets time pass, and a timer that is up ask about the tab and have it closed.
	private func wait(_ duration: Duration, _ store: TestStoreOf<RepositoryListReducer>) async {
		await clock.advance(by: duration)
		for _ in 0 ..< 10 {
			// Gives way to other tasks each time.
			await clock.advance()
		}
		await store.skipReceivedActions(strict: false)
	}

	private func isOpen(_ tab: TerminalSession, _ store: TestStoreOf<RepositoryListReducer>) -> Bool {
		store.state.terminalSessions[id: tab.id] != nil
	}

	@Test("closes once the time is up, and takes its notification with it")
	func closes() async {
		let tab = fixTab()
		let shell = TerminalSession(repositoryPath: "/repos/app")
		let store = makeStore([shell, tab], onScreen: shell)
		await report(.done, tab, store)
		await wait(.seconds(599), store)
		#expect(isOpen(tab, store))

		await clock.advance(by: .seconds(1))
		await store.receive(\.automaticTabIdle)
		#expect(store.state.terminalSessions.map(\.id) == [shell.id])
		#expect(store.state.terminalLayout?.activeSessionId == shell.id)
		await store.finish()
		#expect(removedNotifications.value.last == tab.id)
	}

	@Test("closes with the panel hidden too")
	func closesBehindTheList() async {
		let tab = fixTab()
		let store = makeStore([tab])
		await report(.done, tab, store)
		await clock.advance(by: .seconds(600))
		await store.receive(\.automaticTabIdle)
		#expect(store.state.terminalSessions.isEmpty)
		await store.finish()
	}

	@Test("the time starts again as the tab leaves the screen")
	func onScreen() async {
		let tab = fixTab()
		let shell = TerminalSession(repositoryPath: "/repos/app")
		let store = makeStore([shell, tab], onScreen: shell)
		await report(.done, tab, store)
		await wait(.seconds(500), store)
		await store.send(.terminalLayout(.selectTab(sessionId: tab.id)))
		await wait(.seconds(3600), store)
		#expect(isOpen(tab, store))

		await store.send(.terminalLayout(.selectTab(sessionId: shell.id)))
		await wait(.seconds(599), store)
		#expect(isOpen(tab, store))
		await clock.advance(by: .seconds(1))
		await store.receive(\.automaticTabIdle)
		#expect(!isOpen(tab, store))
		await store.finish()
	}

	@Test("a tab the user carried on in stays")
	func takenOver() async {
		let tab = fixTab()
		let store = makeStore([tab])
		await report(.done, tab, store)
		await wait(.seconds(500), store)
		await report(.working, tab, store)
		await report(.done, tab, store)
		await wait(.seconds(3600), store)
		#expect(isOpen(tab, store))
		await store.finish()
	}

	@Test(
		"a tab that did not finish its work stays",
		arguments: [TerminalProgramReport.State.error, .blocked(.permission), .working]
	)
	func unfinished(state: TerminalProgramReport.State) async {
		let tab = fixTab()
		let store = makeStore([tab])
		await report(state, tab, store)
		await wait(.seconds(3600), store)
		#expect(isOpen(tab, store))
		await store.finish()
	}

	@Test("the tab of a command of the user's stays")
	func otherKind() async {
		let tab = fixTab(kind: "command review")
		let store = makeStore([tab])
		await report(.done, tab, store)
		await wait(.seconds(3600), store)
		#expect(isOpen(tab, store))
		await store.finish()
	}

	@Test("a dialog or a scheduled wake-up keeps the tab until it is gone", arguments: [true, false])
	func waitsForClaude(isDialog: Bool) async {
		let tab = fixTab()
		let store = makeStore([tab])
		let reason = isDialog ? blocked : hasWakeUp
		reason.setValue(true)
		await report(.done, tab, store)
		await wait(.seconds(1200), store)
		#expect(isOpen(tab, store))

		reason.setValue(false)
		await clock.advance(by: .seconds(600))
		await store.receive(\.automaticTabIdle)
		#expect(!isOpen(tab, store))
		await store.finish()
	}

	@Test("never means never, and turning it on starts the time of the tabs there are")
	func setting() async {
		let tab = fixTab()
		let store = makeStore([tab], delay: .never)
		await report(.done, tab, store)
		await wait(.seconds(7200), store)
		#expect(isOpen(tab, store))

		store.state.$automaticTabCloseDelay.withLock { $0 = .fiveMinutes }
		await store.send(.view(.automaticTabCloseDelayChanged))
		await clock.advance(by: .seconds(300))
		await store.receive(\.automaticTabIdle)
		#expect(!isOpen(tab, store))
		await store.finish()
	}

	/// Serialized: the cases of a test share its stored settings, and these set different ones.
	@Test(
		"a longer delay, or none, applies to a tab whose time has begun",
		.serialized,
		arguments: [AutomaticTabCloseDelay.oneHour, .never]
	)
	func settingRaised(delay: AutomaticTabCloseDelay) async {
		let tab = fixTab()
		let store = makeStore([tab], delay: .fiveMinutes)
		await report(.done, tab, store)
		await wait(.seconds(200), store)
		store.state.$automaticTabCloseDelay.withLock { $0 = delay }
		await store.send(.view(.automaticTabCloseDelayChanged))
		await wait(.seconds(3599), store)
		#expect(isOpen(tab, store))

		if delay == .never {
			await wait(.seconds(3600), store)
			#expect(isOpen(tab, store))
		}
		else {
			await clock.advance(by: .seconds(1))
			await store.receive(\.automaticTabIdle)
			#expect(!isOpen(tab, store))
		}
		await store.finish()
	}

	@Test("a tab restored at launch waits for its Claude to be back up")
	func restored() async {
		var tab = TerminalSession(
			repositoryPath: "/repos/app",
			resumingClaudeSession: "0A5B1A52-5E0C-4A8E-9C57-3C1F3A8D2B11"
		)
		tab.automaticRun = .finished
		tab.automaticRunKind = "fix"
		let store = makeStore([tab])
		await store.send(.view(.searchTextChanged("")))
		await wait(.seconds(3600), store)
		#expect(isOpen(tab, store))

		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .active)))
		await report(.idle, tab, store)
		await clock.advance(by: .seconds(600))
		await store.receive(\.automaticTabIdle)
		#expect(!isOpen(tab, store))
		await store.finish()
	}

	enum Ending: CaseIterable {
		case done
		case stillWorking
		case error
		case wakeUpScheduled
	}

	@Test("after a relaunch, only the tab of a fix that was done closes", arguments: Ending.allCases)
	func relaunched(after ending: Ending) async throws {
		var fix = fixTab()
		if ending != .stillWorking {
			fix.changeStatus(
				to: .waitingForInput,
				report: TerminalProgramReport(
					program: "claude-code",
					state: ending == .error ? .error : .done,
					message: nil
				)
			)
		}
		hasWakeUp.setValue(ending == .wakeUpScheduled)
		let panes = [
			fix.id: TerminalPaneSnapshot(
				directory: "/repos/app",
				claudeSessionId: "0a5b1a52-5e0c-4a8e-9c57-3c1f3a8d2b11"
			),
		]

		var store = makeStore([fix])
		// The second time, the panel has not been open in between.
		for panes in [panes, [:]] {
			let file = LockIsolated<Data?>(nil)
			store.dependencies[TerminalTabArchiveClient.self].save = { tabs in
				file.setValue(try? JSONEncoder().encode(tabs))
			}
			await store.send(.view(.saveTerminalTabsRequested(panes: panes)))
			let saved = try JSONDecoder().decode(SavedTerminalTabs.self, from: #require(file.value))

			// A wake-up is known by the session, and reopened tabs are new ones.
			hasWakeUp.setValue(false)
			store = makeStore([])
			store.dependencies[TerminalTabArchiveClient.self].load = { saved }
			await store.send(.restoreTerminalTabs)
		}

		let tab = try #require(store.state.terminalSessions.first)
		await store.send(.view(.terminalSessionStatusChanged(sessionId: tab.id, status: .active)))
		await report(.idle, tab, store)
		await wait(.seconds(600), store)
		#expect(isOpen(tab, store) == (ending != .done))
		await store.finish()
	}
}
