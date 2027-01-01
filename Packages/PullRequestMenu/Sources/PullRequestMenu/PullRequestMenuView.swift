import AppSettings
import AppUI
import ComposableArchitecture
import GitHosting
import SwiftUI

/// What can be done about the branch's open PR/MR: have Claude fix what keeps it from merging, now
/// or whenever it comes up, and have the host merge it once it is ready.
///
/// Drawn like the icon buttons it stands beside, coloured and with a count while something in it
/// is switched on; callers hide it unless `State.isAvailable`. Every entry that sets something
/// going names it before the click, or asks first. What it asks is presented by the view around
/// it (`pullRequestMenuPresentations`).
public struct PullRequestMenuView: View {
	public static let title = "Pull Request Actions"
	public static let systemImage = "wand.and.sparkles"

	private let store: StoreOf<PullRequestMenuReducer>

	public init(store: StoreOf<PullRequestMenuReducer>) {
		self.store = store
	}

	public var body: some View {
		ActionMenuButton(
			icon: .systemImage(Self.systemImage),
			tooltip: store.tooltip,
			activeCount: store.enabledCount,
			isProcessing: store.isChangingAutoMerge
		) {
			Self.entries(store: store)
		}
	}

	/// The menu's entries, shared with the submenu in a "⋯" menu.
	@PopUpMenuBuilder
	public static func entries(store: StoreOf<PullRequestMenuReducer>) -> [PopUpMenuEntry] {
		let problems = store.offeredProblems
		let automaticFixes = store.offeredAutomaticFixes
		let commands = store.menuItems.completeCommands
		if !problems.isEmpty || !automaticFixes.isEmpty {
			PopUpMenuEntry.section("Fix with Claude") {
				for problem in problems {
					PopUpMenuAction(problem.menuTitle, systemImage: problem.systemImage) {
						store.send(.fixWithClaudeTapped([problem.kind]))
					}
				}
				if problems.count > 1, !store.menuItems.hiddenEntries.contains(.fixAll) {
					PopUpMenuAction(PullRequestMenuItems.DefaultEntry.fixAll.title, systemImage: systemImage) {
						store.send(.fixWithClaudeTapped(problems.map(\.kind)))
					}
				}
				for kind in automaticFixes {
					let status = store.state.automaticFix(.fix(kind))
					PopUpMenuAction(
						kind.menuTitle,
						subtitle: status.explanation,
						systemImage: "arrow.trianglehead.2.clockwise.rotate.90",
						isOn: status != .off
					) {
						store.send(.automaticFixToggled(.fix(kind), status == .off))
					}
				}
			}
		}
		if !commands.isEmpty {
			PopUpMenuEntry.section("Your Commands") {
				for command in commands {
					PopUpMenuAction(command.menuTitle, systemImage: "sparkles") {
						store.send(.commandTapped(command.id))
					}
				}
				for command in store.state.automaticCommands {
					let status = store.state.automaticFix(.command(command.id))
					PopUpMenuAction(
						"Run “\(command.title)” Automatically",
						subtitle: status.explanation ?? "When \(command.triggers.condition)",
						systemImage: "arrow.trianglehead.2.clockwise.rotate.90",
						isOn: status != .off
					) {
						store.send(.automaticFixToggled(.command(command.id), status == .off))
					}
				}
			}
		}
		if let autoMerge = store.offeredAutoMerge {
			PopUpMenuEntry.section("Merge") {
				PopUpMenuAction(
					PullRequestMenuItems.DefaultEntry.mergeWhenReady.title,
					subtitle: autoMerge.unavailableReason,
					systemImage: "checkmark.arrow.trianglehead.counterclockwise",
					isEnabled: autoMerge.unavailableReason == nil && !store.isChangingAutoMerge,
					isOn: autoMerge.isOn
				) {
					store.send(.mergeWhenReadyToggled(!autoMerge.isOn))
				}
			}
		}
	}
}

extension View {
	/// Presents the menu's alerts. For a view that stays: the menu goes with the open PR, and an
	/// answer given after that still has to say that nothing was changed.
	public func pullRequestMenuPresentations(store: StoreOf<PullRequestMenuReducer>) -> some View {
		modifier(PullRequestMenuPresentations(store: store))
	}
}

private struct PullRequestMenuPresentations: ViewModifier {
	@Bindable
	var store: StoreOf<PullRequestMenuReducer>

	@Environment(\.presentsButtonAlerts)
	private var presentsAlerts

	func body(content: Content) -> some View {
		content
			.alert(
				presentsAlerts
					? $store.scope(\.$alert, action: \.alert)
					: .constant(nil)
			)
	}
}

#Preview {
	var state = PullRequestMenuReducer.State(path: "/repo", repositoryPath: "/repo", checkout: .init(branch: "fix"))
	state.show(
		PullRequestDetails(
			url: "https://github.com/owner/repo/pull/7",
			state: .ready,
			provider: .github,
			hasConflicts: true
		),
		of: "fix"
	)
	return PullRequestMenuView(store: Store(initialState: state) { PullRequestMenuReducer() })
		.padding()
}
