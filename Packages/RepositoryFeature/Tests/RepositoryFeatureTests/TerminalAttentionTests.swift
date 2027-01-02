import Foundation
import TerminalFeature
import Testing
@testable import RepositoryFeature

@Suite("Terminals that want the user")
struct TerminalAttentionTests {
	private static let permission = TerminalProgramReport.State.blocked(.permission)

	private let first = TerminalSession(repositoryPath: "/repos/alpha")
	private let second = TerminalSession(repositoryPath: "/repos/beta")
	private let third = TerminalSession(repositoryPath: "/repos/gamma")
	private let fourth = TerminalSession(repositoryPath: "/repos/delta")

	/// The queue once each session has reported its state, in the order given.
	private func attention(_ waits: [(TerminalSession, TerminalProgramReport.State)]) -> TerminalAttention {
		var attention = TerminalAttention()
		for (session, state) in waits {
			attention.wait(session, state)
		}
		return attention
	}

	@Test("dialogs come first, then failures, then finished work, each longest waiting first")
	func order() {
		let fifth = TerminalSession(repositoryPath: "/repos/epsilon")
		let attention = attention([
			(first, .done), (second, .error), (third, Self.permission), (fourth, .idle), (fifth, .blocked(nil)),
		])

		#expect(attention.queue == [third, fifth, second, first, fourth].map(\.id))
	}

	@Test("a dialog counts while it is up, seen or not; finished and failed work only until it is seen")
	func seen() {
		var attention = attention([(first, Self.permission), (second, .done), (third, .error)])

		for session in [first, second, third] {
			attention.look(at: session, of: [first, second, third])
		}

		#expect(attention.queue == [first.id])
	}

	@Test("going back to work, or the program exiting, takes the tab off", arguments: [
		TerminalSessionStatus.working, .active, .failed("gone"),
	])
	func backToWork(status: TerminalSessionStatus) {
		var attention = attention([(first, Self.permission), (second, .done)])

		attention.statusChanged(of: first, to: status, report: nil)

		#expect(attention.queue == [second.id])
	}

	@Test("work finished after the user last looked counts again")
	func finishedAgain() {
		var attention = attention([(first, .done)])
		attention.look(at: first, of: [first])

		attention.statusChanged(of: first, to: .working, report: nil)
		attention.wait(first, .done)

		#expect(attention.queue == [first.id])
	}

	@Test("a finished Claude turning idle is not news")
	func doneThenIdle() {
		var attention = attention([(first, .done), (second, .done)])
		attention.look(at: first, of: [first, second])

		attention.wait(first, .idle)
		#expect(attention.queue == [second.id])

		attention.wait(second, .idle)
		#expect(attention.entries.map(\.sessionId) == [first.id, second.id], "nor does it lose its place")
	}

	@Test("a dialog dismissed without any work is no longer a question, one that comes up is")
	func reasonChanges() {
		var attention = attention([(first, Self.permission), (second, Self.permission)])
		attention.look(at: first, of: [first, second])

		attention.wait(first, .idle)
		#expect(attention.queue == [second.id, first.id])

		attention.look(at: first, of: [first, second])
		attention.wait(first, Self.permission)
		#expect(attention.queue == [second.id, first.id], "behind the dialog that has been up longer")
	}

	@Test("a startup command's first prompt does not count, a dialog on the way to it does")
	func startup() {
		let fresh = TerminalSession(repositoryPath: "/repos/alpha", startupCommand: "claude")
		#expect(attention([(fresh, .idle)]).queue.isEmpty)

		var attention = attention([(fresh, Self.permission)])
		#expect(attention.queue == [fresh.id])

		// The list clears this with the first wait, so only the entry still knows.
		var later = fresh
		later.awaitsStartupPrompt = false
		attention.wait(later, .idle)
		#expect(attention.queue.isEmpty)

		attention.statusChanged(of: later, to: .working, report: nil)
		attention.wait(later, .done)
		#expect(attention.queue == [fresh.id])
	}

	@Test("a tab opened for one piece of work counts from its first wait")
	func oneTimeCommand() {
		let fix = TerminalSession(repositoryPath: "/repos/alpha", startupCommand: "claude 'fix'", runsCommandOnce: true)

		#expect(attention([(fix, .done)]).queue == [fix.id])
	}

	@Test("closed tabs are dropped")
	func closed() {
		var attention = attention([(first, Self.permission), (second, .done)])

		attention.settle(openSessions: [second.id], visibleSession: nil)

		#expect(attention.entries.map(\.sessionId) == [second.id])
	}

	@Test("repeated presses visit every waiting tab, unanswered dialogs again only after the rest")
	func visitsAll() {
		let sessions = [first, second, third, fourth]
		var attention = attention([(fourth, .done), (first, Self.permission), (second, Self.permission), (third, Self.permission)])

		var visited: [UUID] = []
		var onScreen: UUID?
		for _ in 0 ..< 5 {
			onScreen = attention.next(after: onScreen)
			visited.append(onScreen!)
			attention.look(at: sessions.first { $0.id == onScreen }!, of: sessions)
		}

		#expect(visited == [first, second, third, fourth, first].map(\.id))
	}

	@Test("the tab on screen is neither counted nor gone to")
	func onScreen() {
		let attention = attention([(first, Self.permission)])

		#expect(attention.count(besides: first.id) == 0)
		#expect(attention.next(after: first.id) == nil)
		#expect(attention.count(besides: second.id) == 1)
		#expect(attention.next(after: second.id) == first.id)
	}
}

private extension TerminalAttention {
	mutating func wait(_ session: TerminalSession, _ state: TerminalProgramReport.State) {
		statusChanged(
			of: session,
			to: .waitingForInput,
			report: TerminalProgramReport(program: "claude-code", state: state, message: nil)
		)
	}

	mutating func look(at session: TerminalSession, of open: [TerminalSession]) {
		settle(openSessions: open.map(\.id), visibleSession: session.id)
	}
}
