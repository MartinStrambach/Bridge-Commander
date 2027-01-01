import ComposableArchitecture
import Foundation
import TerminalFeature

/// The terminal tabs that want the user, from what the programs in them report: one with a dialog
/// up wants an answer for as long as the dialog stands, one that finished or failed wants only to
/// be seen.
///
/// Kept apart from the sessions' own status, which says only that a tab waits: a finished Claude
/// goes on waiting, and its dot stays amber, long after the user has read what it did.
struct TerminalAttention: Equatable {
	/// Why a tab wants the user, most pressing first.
	enum Reason: Int, CaseIterable {
		case blocked
		case failed
		case finished
	}

	struct Entry: Equatable {
		let sessionId: UUID
		var reason: Reason
		/// The tab has been on screen, in the active app, since it began to wait for this reason.
		var isSeen = false
		/// The program has done no work yet: coming to its prompt is it having started.
		var isStartingUp = false
	}

	/// Every waiting tab, seen or not, in the order they began to wait. A seen one is kept so that
	/// a program saying the same thing another way (`done`, later `idle`) is not news.
	private(set) var entries: [Entry] = []

	/// Takes in a status a pane reported. `session` is the tab as it was before, which tells a
	/// startup command's first prompt from a wait the user should hear of.
	mutating func statusChanged(
		of session: TerminalSession,
		to status: TerminalSessionStatus,
		report: TerminalProgramReport?
	) {
		let index = entries.firstIndex { $0.sessionId == session.id }
		guard status == .waitingForInput else {
			if let index {
				entries.remove(at: index)
			}
			return
		}

		let reason = Reason(report?.state)
		let isStartingUp: Bool
		if let index {
			guard entries[index].reason != reason else {
				return
			}

			isStartingUp = entries[index].isStartingUp
			entries.remove(at: index)
		}
		else {
			isStartingUp = session.awaitsStartupPrompt
		}
		entries.append(Entry(
			sessionId: session.id,
			reason: reason,
			isSeen: isStartingUp && reason == .finished,
			isStartingUp: isStartingUp
		))
	}

	/// Drops the tabs that are gone and marks the one the user is looking at as seen.
	mutating func settle(openSessions: some Collection<UUID>, visibleSession: UUID?) {
		guard !entries.isEmpty else {
			return
		}

		entries.removeAll { !openSessions.contains($0.sessionId) }
		if let index = entries.firstIndex(where: { $0.sessionId == visibleSession }) {
			entries[index].isSeen = true
		}
	}

	/// The tabs to visit: those with a dialog up, then the failed and the finished ones not seen
	/// yet, and of each the one waiting longest first.
	var queue: [UUID] {
		Reason.allCases.flatMap { reason in
			entries.filter { $0.reason == reason && (reason == .blocked || !$0.isSeen) }.map(\.sessionId)
		}
	}

	/// How many tabs want the user besides the one on screen.
	func count(besides onScreen: UUID?) -> Int {
		queue.count { $0 != onScreen }
	}

	/// The tab to go to from the one on screen: the one after it in the queue, around the end, so
	/// that dialogs left unanswered are all visited rather than the first two in turn. From a tab
	/// that is not in the queue, the first.
	func next(after onScreen: UUID?) -> UUID? {
		let queue = queue
		guard let onScreen, let index = queue.firstIndex(of: onScreen) else {
			return queue.first
		}

		return (queue[(index + 1)...] + queue[..<index]).first
	}
}

extension TerminalAttention.Reason {
	/// A pane always says why it waits; without a reason the tab is at least worth a look.
	init(_ state: TerminalProgramReport.State?) {
		switch state {
		case .blocked:
			self = .blocked
		case .error:
			self = .failed
		case .done,
		     .idle,
		     .working,
		     nil:
			self = .finished
		}
	}
}

extension RepositoryListReducer.State {
	/// The tab the terminal panel shows, whether or not the app is in front.
	private var terminalOnScreenId: UUID? {
		terminalLayout?.activeSessionId
	}

	var nextWaitingTerminalId: UUID? {
		terminalAttention.next(after: terminalOnScreenId)
	}

	var waitingTerminalCount: Int {
		terminalAttention.count(besides: terminalOnScreenId)
	}
}

/// Keeps `terminalAttention` in line with the tabs that are open and the one on screen. Runs after
/// every action of the list rather than on the ones that close or show a tab, which are many.
struct TerminalAttentionReducer: Reducer {
	typealias State = RepositoryListReducer.State
	typealias Action = RepositoryListReducer.Action

	func reduce(into state: inout State, action _: Action) -> Effect<Action> {
		// Settled on a copy: calling a mutating method on observed state notifies its observers even
		// when it changes nothing, and the whole list would be drawn again on every action.
		var settled = state.terminalAttention
		settled.settle(
			openSessions: state.terminalSessions.ids,
			visibleSession: state.isAppActive ? state.terminalLayout?.activeSessionId : nil
		)
		if settled != state.terminalAttention {
			state.terminalAttention = settled
		}
		return .none
	}
}
