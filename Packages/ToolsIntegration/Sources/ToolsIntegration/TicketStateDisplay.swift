import SwiftUI

public nonisolated extension TicketState {
	/// The state as the app writes it, on a chip or a section header.
	var title: String {
		switch self {
		case .open: "Open"
		case .inProgress: "In progress"
		case .waitingToCodeReview: "Waiting to code review"
		case .waitingForTesting: "Waiting for testing"
		case .waitingToAcceptation: "Waiting to acceptation"
		case .accepted: "Accepted"
		case .done: "Done"
		}
	}

	/// The state's tint, `secondary` for the states that have none.
	var color: Color {
		switch self {
		case .done: .mint

		case .accepted,
		     .waitingToAcceptation: .blue

		case .inProgress: .orange

		case .open,
		     .waitingForTesting,
		     .waitingToCodeReview: .secondary
		}
	}
}
