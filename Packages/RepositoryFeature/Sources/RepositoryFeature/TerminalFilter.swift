import AppUI
import IdentifiedCollections
import PullRequestMenu
import SwiftUI
import TerminalFeature

/// What the wand beside a terminal filter does with the tabs automatic runs opened.
enum AutomaticRunFilter: String {
	case all
	case only
	/// Of the repositories with a terminal, leaves out those with no other tab than such ones. Means
	/// something only while the active-terminal filter is on, and waits for it while that is off.
	case hidden

	/// What applies now.
	func effective(activeTerminalsOnly: Bool) -> Self {
		self == .hidden && !activeTerminalsOnly ? .all : self
	}

	/// What the next click on the wand sets.
	func next(activeTerminalsOnly: Bool) -> Self {
		switch effective(activeTerminalsOnly: activeTerminalsOnly) {
		case .all:
			activeTerminalsOnly ? .hidden : .only
		case .hidden:
			.only
		case .only:
			.all
		}
	}

	/// What the wand does now, and what a click changes it to.
	func tooltip(activeTerminalsOnly: Bool) -> String {
		let now = switch effective(activeTerminalsOnly: activeTerminalsOnly) {
		case .all:
			"Tabs opened by automatic runs are not filtered"
		case .only:
			"Showing only repositories with a tab opened by an automatic run"
		case .hidden:
			"Hiding repositories whose only tabs were opened by automatic runs"
		}
		let click = switch next(activeTerminalsOnly: activeTerminalsOnly) {
		case .all:
			"stop filtering them"
		case .only:
			"show only those"
		case .hidden:
			"hide them"
		}
		return "\(now) (click to \(click))"
	}
}

extension Sequence<TerminalSession> {
	/// The repositories with a usable terminal. `.failed` sessions linger in state but show no dot;
	/// one whose first tab died but whose second is alive still counts.
	var livePaths: Set<String> {
		Set(filter(\.status.isLive).map(\.repositoryPath))
	}

	/// The repositories with a usable tab an automatic run opened.
	var automaticRunPaths: Set<String> {
		filter { $0.automaticRun != nil }.livePaths
	}

	/// The tabs automatic runs did not open.
	var withoutAutomaticRuns: [TerminalSession] {
		filter { $0.automaticRun == nil }
	}
}

extension RepositoryListReducer.State {
	/// The repositories the list's terminal filters let through, or nil when both are off.
	var filteredTerminalPaths: Set<String>? {
		switch automaticRunFilter.effective(activeTerminalsOnly: showsActiveTerminalsOnly) {
		case .only:
			// Each of them has a live terminal, so the other filter would take nothing away.
			terminals.sessions.automaticRunPaths
		case .hidden:
			terminals.sessions.withoutAutomaticRuns.livePaths
		case .all:
			showsActiveTerminalsOnly ? terminals.sessions.livePaths : nil
		}
	}
}

/// How a tab opened by an automatic run is marked, and the filters for it.
@MainActor
enum AutomaticRunStyle {
	/// The wand they are turned on under.
	static let systemImage = PullRequestMenuView.systemImage
	/// The wand's colour in a repository's row while something in its menu is switched on
	/// (`ActionMenuButton`), so it is one colour everywhere. Purple is a merged pull request's.
	static let color = Color.statusInfo
}

extension View {
	/// Strikes the wand through while it hides the automatic runs' tabs; the symbol has no slashed
	/// variant.
	func automaticRunSlash(_ isShown: Bool, scale: CGFloat = 1) -> some View {
		overlay {
			if isShown {
				Capsule()
					.fill(AutomaticRunStyle.color)
					.frame(width: 1.5, height: 18 * scale)
					// Across the wand, which leans the other way.
					.rotationEffect(.degrees(45))
					.allowsHitTesting(false)
			}
		}
	}
}
