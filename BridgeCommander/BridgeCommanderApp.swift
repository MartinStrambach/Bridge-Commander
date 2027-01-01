import ActivityLog
import AppSettings
import ComposableArchitecture
import RepositoryFeature
import Settings
import Sparkle
import SwiftUI

@main
struct BridgeCommanderApp: App {
	private let settingsStore: StoreOf<SettingsReducer> = .init(
		initialState: .init(),
		reducer: { SettingsReducer() }
	)

	/// The repositories and terminals, shared by the main window and the menu bar extra, and
	/// outliving the window: closing it leaves the shells running and the menu bar current.
	private let model = RepositoryAppModel()

	@Shared(.showsMenuBarExtra)
	private var showsMenuBarExtra = true

	/// Created with the app, as Sparkle expects: a started updater schedules its background
	/// checks from here.
	private let updaterController = SPUStandardUpdaterController(
		startingUpdater: startsUpdater,
		updaterDelegate: nil,
		userDriverDelegate: nil
	)

	init() {
		ActivityLog.installUncaughtExceptionHandler()
		let info = Bundle.main.infoDictionary ?? [:]
		ActivityLog.shared.record(
			.app,
			"Launched \(info["CFBundleShortVersionString"] as? String ?? "?") on \(ProcessInfo.processInfo.operatingSystemVersionString)"
		)
		// Entries are written on a background queue; quitting would drop what is still queued.
		NotificationCenter.default.addObserver(
			forName: NSApplication.willTerminateNotification,
			object: nil,
			queue: nil
		) { _ in
			ActivityLog.shared.flush()
		}
	}

	var body: some Scene {
		WindowGroup(id: "main") {
			RootRepositoryView(model: model)
				.appUIFontSize()
				.tracksMainWindow()
		}
		.windowStyle(.hiddenTitleBar)
		.windowResizability(.contentSize)
		// Opens filling the visible area of the screen it lands on, every launch.
		.defaultWindowPlacement { _, context in
			let screen = context.defaultDisplay.visibleRect
			return WindowPlacement(.center, size: screen.size)
		}
		.restorationBehavior(.disabled)
		.commands {
			// One main window at most: a second would share the terminal panes, and a pane can only
			// be in one window.
			CommandGroup(replacing: .newItem) {
				NewMainWindowCommand()
			}
			CommandGroup(after: .appInfo) {
				CheckForUpdatesView(updater: updaterController.updater)
			}
		}

		MenuBarExtra(isInserted: menuBarExtraInserted) {
			MenuBarStatusView(model: model)
				.appUIFontSize()
		} label: {
			MenuBarStatusLabel(model: model, showMainWindow: MainWindowTracker.shared.showWindow)
		}
		.menuBarExtraStyle(.window)

		Settings {
			SettingsView(store: settingsStore) {
				UpdateSettingsView(updater: updaterController.updater)
			}
			.appUIFontSize()
		}
	}

	/// Writes only a real change. `MenuBarExtra` sets `isInserted` back on every scene update, even
	/// to the value it already has, and a `@Shared` write always counts as a mutation: it
	/// invalidated this body, the rebuilt scene set the binding again, and the app recursed in
	/// SwiftUI's scene update until the stack overflowed at launch (2026-10-06).
	private var menuBarExtraInserted: Binding<Bool> {
		Binding(
			get: { showsMenuBarExtra },
			set: { isInserted in
				guard isInserted != showsMenuBarExtra else { return }
				$showsMenuBarExtra.withLock { $0 = isInserted }
			}
		)
	}
}
