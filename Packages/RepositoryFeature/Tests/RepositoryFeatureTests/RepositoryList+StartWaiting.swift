import ComposableArchitecture
import Foundation
import TerminalFeature
@testable import RepositoryFeature

extension RepositoryListReducer.State {
	/// What a program reporting that it waits does to the list, for the assertions of tests about
	/// something else.
	mutating func startWaiting(_ sessionId: UUID, for state: TerminalProgramReport.State = .idle) {
		guard let session = terminalSessions[id: sessionId] else {
			return
		}

		terminalAttention.statusChanged(
			of: session,
			to: .waitingForInput,
			report: TerminalProgramReport(program: nil, state: state, message: nil)
		)
		terminalSessions[id: sessionId]?.status = .waitingForInput
	}
}
