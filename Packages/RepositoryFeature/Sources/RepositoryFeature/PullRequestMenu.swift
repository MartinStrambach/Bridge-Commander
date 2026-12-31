import AppUI
import ComposableArchitecture
import GitHosting
import SwiftUI

/// What can be done about the branch's open PR/MR: have Claude fix what keeps it from merging, now
/// or whenever it comes up, and have the host merge it once it is ready.
///
/// Drawn like the icon buttons beside it, in the row and in the terminal panel's toolbar; callers
/// hide it unless `showsPullRequestMenu`. Every entry that sets something going names it before the
/// click, or asks first. What it asks is presented by the row or the panel around it
/// (`pullRequestMenuPresentations`).
struct PullRequestMenu: View {
	static let title = "Pull Request Actions"
	static let systemImage = "wand.and.sparkles"

	let store: StoreOf<RepositoryRowReducer>

	var body: some View {
		ActionMenuButton(
			icon: .systemImage(Self.systemImage),
			tooltip: store.pullRequestMenuTooltip,
			isProcessing: store.isChangingAutoMerge
		) {
			Self.entries(store: store)
		}
	}

	/// The menu's entries, shared with the submenu in the row's "⋯" menu.
	@PopUpMenuBuilder
	static func entries(store: StoreOf<RepositoryRowReducer>) -> [PopUpMenuEntry] {
		let problems = store.pullRequestProblems
		PopUpMenuEntry.section("Fix with Claude") {
			for problem in problems {
				PopUpMenuAction(problem.menuTitle, systemImage: problem.systemImage) {
					store.send(.fixWithClaudeTapped([problem.kind]))
				}
			}
			if problems.count > 1 {
				PopUpMenuAction("Fix All", systemImage: systemImage) {
					store.send(.fixWithClaudeTapped(problems.map(\.kind)))
				}
			}
			for kind in AutomaticFixKind.allCases {
				let status = store.state.automaticFix(kind)
				PopUpMenuAction(
					kind.menuTitle,
					subtitle: status.explanation,
					systemImage: "arrow.trianglehead.2.clockwise.rotate.90",
					isOn: status != .off
				) {
					store.send(.pullRequestMenu(.automaticFixToggled(kind, status == .off)))
				}
			}
		}
		if let autoMerge = store.prAutoMerge {
			PopUpMenuEntry.section("Merge") {
				PopUpMenuAction(
					"Merge When Ready",
					subtitle: autoMerge.unavailableReason,
					systemImage: "checkmark.arrow.trianglehead.counterclockwise",
					isEnabled: autoMerge.unavailableReason == nil && !store.isChangingAutoMerge,
					isOn: autoMerge.isOn
				) {
					store.send(.pullRequestMenu(.mergeWhenReadyToggled(!autoMerge.isOn)))
				}
			}
		}
	}
}

extension View {
	/// Presents the menu's alerts. For a view that stays: the menu goes with the open PR, and an
	/// answer given after that still has to say that nothing was changed.
	func pullRequestMenuPresentations(store: StoreOf<RepositoryRowReducer>) -> some View {
		modifier(PullRequestMenuPresentations(store: store))
	}
}

private struct PullRequestMenuPresentations: ViewModifier {
	@Bindable
	var store: StoreOf<RepositoryRowReducer>

	@Environment(\.presentsButtonAlerts)
	private var presentsAlerts

	func body(content: Content) -> some View {
		content
			.alert(
				presentsAlerts
					? $store.scope(\.$pullRequestAlert, action: \.pullRequestMenu.alert)
					: .constant(nil)
			)
	}
}

#Preview {
	var state = RepositoryRowReducer.State(path: "/repo", name: "repo", branchName: "fix")
	state.prUrl = "https://github.com/owner/repo/pull/7"
	state.prState = .ready
	state.prBranch = "fix"
	state.prHasConflicts = true
	return PullRequestMenu(store: Store(initialState: state) { RepositoryRowReducer() })
		.padding()
}
