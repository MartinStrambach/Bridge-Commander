import AppUI
import ComposableArchitecture
import HomerFeature
import HomerUI
import RepositoryFeature
import SwiftUI

extension SharedReaderKey where Self == AppStorageKey<AppSection> {
	/// The main window's section on screen, remembered across launches.
	static var selectedAppSection: Self {
		appStorage("selectedAppSection")
	}
}

/// The main window's content. Self-initialises the stores.
///
/// The stores live as long as the window, like the terminal panes beside them: closing the
/// window saves the tabs and hangs up their shells, and the window opened next starts afresh and
/// restores them. They are `@State`, so a re-created view keeps its window's stores; the app
/// allows one main window at a time, since each one's stores would scan and write the same files.
///
/// Hosts the window's two sections, switched by the `AppSectionSwitcher` that heads each one.
/// The repository list stays mounted while the Homer console is shown — like it does under the
/// terminal overlay — so switching back costs no rescan and its terminals keep running; it is
/// disabled meanwhile so its keyboard shortcuts (⌘R, ⌘T, ⌘F, ⌘A) do not fire from under the
/// console. The switcher is only reachable with the terminal panel closed (the overlay covers
/// the list's header), and the panel opening for any other reason (a notification click, tabs
/// restored at launch) brings the repositories back, so the console never sits over a terminal
/// that still has keyboard focus.
struct MainView: View {
	@State
	private var repositories = RepositoriesWindow()
	@State
	private var homerStore = Store(
		initialState: HomerConsoleReducer.State(),
		reducer: { HomerConsoleReducer() }
	)

	@Shared(.selectedAppSection)
	private var section = AppSection.repositories

	/// Handed to the console, which reads a scale of its own (`homerUIFontScale`).
	@Environment(\.uiFontScale)
	private var uiFontScale

	var body: some View {
		ZStack {
			RepositoriesView(window: repositories, sectionSwitcher: sectionSwitcher)
				.opacity(section == .repositories ? 1 : 0)
				.disabled(section != .repositories)

			if section == .homer {
				HomerConsoleView(store: homerStore) {
					sectionSwitcher
				}
				.homerUIFontScale(uiFontScale)
			}
		}
		.respectsReduceMotion()
		// Not tied to the Homer section being shown: the open-question badge on the switcher
		// needs the session from launch.
		.task { homerStore.send(.start) }
		.onChange(of: repositories.isTerminalOpen) { _, isTerminalOpen in
			if isTerminalOpen, section != .repositories {
				$section.withLock { $0 = .repositories }
			}
		}
	}

	private var sectionSwitcher: AppSectionSwitcher {
		AppSectionSwitcher(
			selection: Binding($section),
			badges: [.homer: homerStore.openQuestionCount]
		)
	}
}
