import ActionButtons
import ActivityLog
import AppKit
import CloneRepositoryFeature
import ComposableArchitecture
import CreateWorktreeFeature
import Foundation
import GitActionsMenu
import GitCore
import GitGraphFeature
internal import OrderedCollections
import AppSettings
import PullRequestMenu
import SimulatorFeature
import StagingFeature
import SwiftUI
import TerminalFeature
import ToolsIntegration
import WorktreeRemovalFeature

enum SortMode: String, Equatable {
	case state = "State"
	case ticket = "Ticket"
	case branch = "Branch"
}

@Reducer
struct RepositoryListReducer {
	@ObservableState
	struct State: Equatable {
		/// Not `fileprivate(set)`: `RepositoryListView` scopes it into a store collection, and TCA
		/// deprecates scoping through a read-only key path.
		var repositoryGroups: IdentifiedArrayOf<RepoGroupReducer.State> = []
		fileprivate(set) var isScanning = false
		fileprivate(set) var sortMode: SortMode = .state

		/// Hides rows without a live terminal session. Deliberately not persisted — like `sortMode`,
		/// it resets to off on every launch.
		fileprivate(set) var showsActiveTerminalsOnly = false

		/// What the wand does with the tabs automatic runs opened. Resets like
		/// `showsActiveTerminalsOnly`.
		fileprivate(set) var automaticRunFilter = AutomaticRunFilter.all

		var searchText: String = ""

		var terminalSessions: IdentifiedArrayOf<TerminalSession> = []
		var terminalLayout: TerminalLayoutReducer.State?
		/// The panel's tab memory while the panel is hidden (`terminalLayout` is nil then), so
		/// reopening it lands on the terminal the user was in, not on the first one in the list.
		var hiddenTerminalTabMemory: TerminalLayoutReducer.State.TabMemory?
		/// Which tabs want the user, and in what order ⇧⌘U visits them.
		var terminalAttention = TerminalAttention()
		/// Whether the app is frontmost with its window out of the Dock: a tab shown behind another
		/// app, or in a minimized window, has not been seen.
		fileprivate(set) var isAppActive = false
		/// Set once the tabs saved by the previous launch have been reopened, so an `onAppear` that
		/// fires again does not reopen them a second time.
		fileprivate var hasRestoredTerminalTabs = false

		/// Worktrees just created with a terminal follow-up, keyed by their symlink-resolved path.
		/// The row does not exist until a scan finds the worktree, so the terminal opens from
		/// `didScanGroup` — whichever scan gets there first — rather than from the creation.
		fileprivate(set) var pendingWorktreeLaunches: [String: WorktreeTerminalLaunch] = [:]

		/// The number of the scan most recently started for each group, by root path. Scans of a
		/// group overlap (the full scan, a rescan from the watcher, one from a created worktree)
		/// and their answers can land out of order; only the answer to the latest one is applied.
		/// An older listing lacks whatever was added since, and a scan that drops a worktree's
		/// row hangs up its terminals.
		fileprivate(set) var latestScanRequests: [String: Int] = [:]

		/// The rows the file system watch covers, sorted. A rescan that finds the same rows leaves
		/// the running watch alone instead of restarting it.
		fileprivate(set) var watchedRepositoryPaths: [String] = []

		@Shared(.trackedRepoPaths)
		fileprivate(set) var trackedRepoPaths: [String] = []

		@Shared(.collapsedRepoPaths)
		fileprivate(set) var collapsedRepoPaths: [String] = []

		@Shared(.periodicRefreshInterval)
		fileprivate(set) var periodicRefreshInterval = PeriodicRefreshInterval.fiveMinutes

		@Shared(.groupSettings)
		fileprivate(set) var groupSettings: [String: RepoGroupSettings] = [:]

		@Shared(.terminalStartupCommand)
		fileprivate(set) var terminalStartupCommand = ""

		@Shared(.terminalStartupCommandInNewTabs)
		fileprivate(set) var terminalStartupCommandInNewTabs = false

		@Shared(.terminalNotifications)
		fileprivate(set) var terminalNotifications = true

		@Shared(.terminalNotificationSource)
		fileprivate(set) var terminalNotificationSource = TerminalNotificationSource.default

		@Shared(.automaticTabCloseDelay)
		fileprivate(set) var automaticTabCloseDelay = AutomaticTabCloseDelay.default

		/// Changed by the rows; here so that every change is saved at once.
		@Shared(.automaticFixes)
		fileprivate(set) var automaticFixes: [String: AutomaticFixes] = [:]

		@Presents
		var alert: AlertState<Action.Alert>?

		/// The cleanup sheet of one group. Not the group's own state: a group's header can leave the
		/// screen while worktrees are removed (the Active terminals filter, once their tabs close),
		/// which would take the summary with it.
		@Presents
		var mergedCleanup: MergedWorktreeCleanupReducer.State?

		@Presents
		var cloneRepository: CloneRepositoryReducer.State?

		fileprivate var isSystemEventsPermissionGranted: Bool?
		fileprivate var isPermissionWarningDismissed = false
		/// Guards against a second osascript probe while one is still running: launch triggers
		/// both `onAppear` and `didBecomeActive`, and the probe is far too expensive to run twice.
		fileprivate var isSystemEventsProbeInFlight = false

		fileprivate var isAccessibilityPermissionGranted: Bool?
		fileprivate var isAccessibilityPermissionWarningDismissed = false

		/// Worktrees with a Claude in the middle of a turn, by path.
		var workingTerminalPaths: Set<String> {
			Set(terminalSessions.filter { $0.status == .working }.map(\.repositoryPath))
		}

		var showPermissionDialog: Bool {
			isSystemEventsPermissionGranted == false && !isPermissionWarningDismissed
		}

		var showAccessibilityPermissionDialog: Bool {
			isAccessibilityPermissionGranted == false && !isAccessibilityPermissionWarningDismissed
		}
	}

	/// What started a refresh of every row; the activity log says which.
	enum RefreshTrigger: Equatable {
		/// The refresh button or ⌘R.
		case user
		/// The periodic refresh, at the interval Settings sets.
		case periodic(PeriodicRefreshInterval)

		var activityLogDescription: String {
			switch self {
			case .user:
				"requested by the user"
			case let .periodic(interval):
				"automatic, every \(interval.displayName)"
			}
		}
	}

	enum Action: ViewAction {
		case view(ViewAction)
		case addRepository(String)
		case addRepositoryFailed(String)
		case addRepositorySucceeded(rootPath: String, scanned: [ScannedRepository])
		case alert(PresentationAction<Alert>)
		case cloneRepository(PresentationAction<CloneRepositoryReducer.Action>)
		case checkAccessibilityPermission
		case checkPermissions
		case checkSystemEventsPermission
		case mergedCleanup(PresentationAction<MergedWorktreeCleanupReducer.Action>)
		/// A file ⌘-clicked in a terminal could not be opened.
		case terminalFileOpenFailed(String)
		/// A terminal tab's notification was clicked.
		case terminalNotificationTapped(sessionId: UUID)
		/// Notes from a staging panel are now at the prompt of this tab.
		case diffNotesPasted(sessionId: UUID)
		/// No pane of the folder has a dialog up, so Claude can be started on the fix.
		case automaticFixPanesChecked(path: String, DueFix)
		/// Nothing has happened in a finished automatic fix's tab for as long as the setting says.
		case automaticTabIdle(sessionId: UUID)
		/// A simulator MCP tool call touched a device.
		case simulatorActivityReported(SimulatorActivity)
		case didReceiveSystemEventsPermission(Bool)
		/// `request` is the number `beginScan` gave the scan this answers; an answer to any but the
		/// group's latest scan is dropped. Nil for rows that answer no numbered scan.
		case didScanGroup(rootPath: String, rows: [ScannedRepository], request: Int? = nil)
		case refreshRepositories(RefreshTrigger)
		/// Rows' repositories changed on disk; see `GitRepositoryWatcherClient`.
		case repositoriesChangedOnDisk([GitRepositoryChange])
		/// Reopens the tabs saved when the window last closed. Once per launch.
		case restoreTerminalTabs
		case repositoryGroups(IdentifiedActionOf<RepoGroupReducer>)
		case scanCompleted
		case scanFailed
		case performDebouncedSort
		case startPeriodicRefresh
		case startScan
		case stopPeriodicRefresh
		case terminalLayout(TerminalLayoutReducer.Action)

		enum ViewAction {
			case activeTerminalFilterChanged(Bool)
			/// The app came to the front or left it, its window went into the Dock or came out, or the
			/// window opened with the app in either state.
			case appActivityChanged(isActive: Bool)
			case automaticRunFilterTapped
			case automaticTabCloseDelayChanged
			case clearButtonTapped
			case cloneRepositoryButtonTapped
			case addRepository(String)
			case didBecomeActive
			case dismissAccessibilityPermissionWarningButtonTapped
			case dismissPermissionWarningButtonTapped
			case groupSettingsChanged
			/// ⇧⌘U, or a click on the count of waiting tabs.
			case nextWaitingTerminalRequested
			case onAppear
			case onDisappear
			case openAccessibilitySettingsButtonTapped
			case openAutomationSettingsButtonTapped
			case openHomeTerminalButtonTapped
			case periodicRefreshIntervalChanged
			case refreshButtonTapped
			case repositoryGroupDropped(draggedPath: String, ontoPath: String)
			/// The window is closing or the app is quitting: the tabs open now are the ones the next
			/// launch reopens. `panes` is what each pane is doing: its shell's directory, and the
			/// Claude conversation in it.
			case saveTerminalTabsRequested(panes: [UUID: TerminalPaneSnapshot])
			case searchTextChanged(String)
			case showTerminalsRequested
			case sortModeButtonTapped
			/// `report` is what the program said about itself (OSC 7501), sent along with
			/// `.waitingForInput`. Comes again with that status when only the reason for waiting
			/// changed.
			case terminalSessionStatusChanged(
				sessionId: UUID,
				status: TerminalSessionStatus,
				report: TerminalProgramReport? = nil
			)
			/// A ⌘-clicked link in a pane named a file.
			case terminalFileLinkClicked(sessionId: UUID, link: TerminalFileLink)
			/// The program in a pane asked for a notification (OSC 9 / OSC 777).
			case terminalNotificationReceived(sessionId: UUID, notification: TerminalNotification)
			/// The program in a pane set the terminal title (OSC 0/2), already cleaned for display;
			/// `nil` for an empty one.
			case terminalSessionTitleChanged(sessionId: UUID, title: String?)
		}

		enum Alert: Equatable {
			case dismiss
			case removeAllRepositoriesConfirmed
			case closeLastTabConfirmed(sessionId: UUID)
			case quitAppConfirmed
			case forcePushConfirmed(repositoryPath: String, rejected: GitRejectedPush)
		}
	}

	/// The terminal toolbar's "Push Failed". A push git refused as non-fast-forward (the branch
	/// was rebased or amended) offers a force push with lease, as the Git Actions menu's does
	/// (`GitActionsMenuReducer.pushFailedAlert`).
	static func pushFailedAlert(error: GitError, repositoryPath: String) -> AlertState<Action.Alert> {
		guard let rejected = error.nonFastForwardRejection else {
			return AlertState {
				TextState("Push Failed")
			} message: {
				TextState(error.localizedDescription)
			}
		}

		return AlertState {
			TextState("Push Failed")
		} actions: {
			ButtonState(role: .destructive, action: .forcePushConfirmed(repositoryPath: repositoryPath, rejected: rejected)) {
				TextState("Force Push")
			}
			ButtonState(role: .cancel, action: .dismiss) {
				TextState("Cancel")
			}
		} message: {
			TextState(error.localizedDescription + "\n\n" + PushButtonReducer.forcePushExplanation(for: rejected))
		}
	}

	/// Asked before the list is emptied: its order is the user's own, and only an
	/// exported settings file could bring it back.
	static func removeAllRepositoriesAlert(count: Int) -> AlertState<Action.Alert> {
		AlertState {
			TextState("Remove All Repositories?")
		} actions: {
			ButtonState(role: .destructive, action: .removeAllRepositoriesConfirmed) {
				TextState("Remove All")
			}
			ButtonState(role: .cancel, action: .dismiss) {
				TextState("Cancel")
			}
		} message: {
			TextState(
				"""
				This takes \(count == 1 ? "1 repository" : "\(count) repositories") off the list, and its order \
				is lost. Nothing is deleted from disk.
				"""
			)
		}
	}

	/// The ⌘W-on-the-last-tab question. Built here rather than inline so the test that pins it
	/// asserts against the same value the reducer stores.
	static func lastTabAlert(sessionId: UUID, otherRepoCount: Int) -> AlertState<Action.Alert> {
		AlertState {
			TextState("Close Bridge Commander?")
		} actions: {
			ButtonState(role: .destructive, action: .quitAppConfirmed) {
				TextState("Quit Bridge Commander")
			}
			ButtonState(action: .closeLastTabConfirmed(sessionId: sessionId)) {
				TextState("Close Tab Only")
			}
			ButtonState(role: .cancel, action: .dismiss) {
				TextState("Cancel")
			}
		} message: {
			TextState(
				"""
				This is the last terminal tab for this repository, but \
				\(otherRepoCount) other \
				\(otherRepoCount == 1 ? "repository has" : "repositories have") terminals running.
				"""
			)
		}
	}

	private nonisolated enum CancellableId: Hashable {
		case terminalNotificationTaps
		case simulatorActivity
		case periodicRefresh
		case repositoryWatch
		case scan
		case sortAfterFetch
		case idleAutomaticTab(UUID)
	}

	@Dependency(LastOpenedDirectoryClient.self)
	private var lastOpenedDirectoryClient

	@Dependency(TerminalNotificationClient.self)
	private var terminalNotificationClient

	@Dependency(TerminalTabArchiveClient.self)
	private var terminalTabArchiveClient

	@Dependency(GitRepositoryWatcherClient.self)
	private var gitRepositoryWatcherClient

	@Dependency(SimulatorClient.self)
	private var simulatorClient

	@Dependency(\.date)
	private var date

	@Dependency(ClaudePaneClient.self)
	private var claudePaneClient

	@Dependency(ClaudeWakeUpClient.self)
	private var claudeWakeUpClient

	@Dependency(\.continuousClock)
	private var continuousClock

	@Dependency(RemovedWorktreeLeftoversClient.self)
	private var removedWorktreeLeftoversClient

	/// Apart from `body`: together with the modifiers there, it is one expression too long for the
	/// compiler to type-check.
	private var core: Reduce<State, Action> {
		Reduce { state, action in
			switch action {
			// MARK: - View Actions

			case let .view(.terminalSessionStatusChanged(sessionId, status, report)):
				// Reported by the pane itself, and kept on the session list rather than on the
				// terminal panel: the panel can be closed while a session keeps running, and the
				// dots in the repository list still have to move. A late report from a session
				// that has already been killed finds no entry and changes nothing.
				guard let session = state.terminalSessions[id: sessionId] else {
					return .none
				}

				state.terminalAttention.statusChanged(of: session, to: status, report: report)
				state.terminalSessions[id: sessionId]?.changeStatus(to: status, report: report)
				if status != .active, status != .launching {
					state.terminalSessions[id: sessionId]?.firstReportDeadline = nil
				}
				// Claude at work before it ever waited was given a prompt (by Create Worktree, or by a
				// user quicker than its start), so the wait that follows is it done, not it ready.
				if status == .working {
					state.terminalSessions[id: sessionId]?.awaitsStartupPrompt = false
				}
				if state.mergedCleanup != nil {
					let workingPaths = state.workingTerminalPaths
					state.mergedCleanup?.setWorkingPaths(workingPaths)
				}
				// A new repository's tab usually starts Claude itself, and Claude reaching its prompt
				// a few seconds later is the tab being ready, not waiting on an answer — by then the
				// user has often moved on to open the next one.
				if session.awaitsStartupPrompt, status == .waitingForInput {
					state.terminalSessions[id: sessionId]?.awaitsStartupPrompt = false
					return .none
				}
				return waitingNotificationEffect(for: session, changingTo: status, report: report, in: state)

			case let .view(.terminalNotificationReceived(sessionId, notification)):
				// Only posted: the session's status is the program's reports to set. Whether it is
				// posted at all depends on the program: one that reports its status has already said
				// what this says, and the setting picks which of the two to show.
				guard
					let session = state.terminalSessions[id: sessionId],
					state.terminalNotificationSource.postsProgramNotification(
						fromStatusReportingProgram: notification.isFromStatusReportingProgram
					)
				else {
					return .none
				}

				let location = notificationLocation(for: session, in: state)
				let title = notification.title ?? location
				return postNotification(
					TerminalNotificationContent(
						sessionId: sessionId,
						title: title,
						subtitle: title == location ? nil : location,
						body: notification.body
					),
					for: session,
					in: state
				)

			case let .view(.terminalSessionTitleChanged(sessionId, title)):
				// Programs set the same title over and over (a shell theme sets it before every
				// prompt); writing only a change keeps that from invalidating the views that observe
				// the session list.
				if state.terminalSessions[id: sessionId]?.title != title {
					state.terminalSessions[id: sessionId]?.title = title
				}
				return .none

			case let .view(.terminalFileLinkClicked(sessionId, link)):
				// Opened the way the staging panel's "Open in IDE" opens a file, with the tab's own
				// repository's Xcode project, even for a file outside it.
				guard let repositoryPath = state.terminalSessions[id: sessionId]?.repositoryPath else {
					return .none
				}

				let iosSubfolderPath = findRowState(for: repositoryPath, in: state)?.iosSubfolderPath ?? ""
				return .run { send in
					do {
						let xcodeProjectPath = XcodeProjectDetector.findXcodeProject(
							in: repositoryPath,
							iosSubfolderPath: iosSubfolderPath
						)
						try await FileOpener.openFileInIDE(
							atPath: link.path,
							line: link.line,
							repositoryPath: repositoryPath,
							xcodeProjectPath: xcodeProjectPath
						)
					}
					catch {
						await send(.terminalFileOpenFailed(error.localizedDescription))
					}
				}

			case let .terminalFileOpenFailed(message):
				state.alert = AlertState {
					TextState("Failed to Open File")
				} message: {
					TextState(message)
				}
				return .none

			case .view(.onAppear):
				return .merge(
					.send(.restoreTerminalTabs),
					.send(.startScan),
					.send(.startPeriodicRefresh),
					.send(.checkPermissions),
					.run { [terminalNotificationClient] send in
						for await sessionId in terminalNotificationClient.taps() {
							await send(.terminalNotificationTapped(sessionId: sessionId))
						}
					}
					.cancellable(id: CancellableId.terminalNotificationTaps, cancelInFlight: true),
					.run { [simulatorClient] send in
						for await activity in simulatorClient.activity() {
							await send(.simulatorActivityReported(activity))
						}
					}
					.cancellable(id: CancellableId.simulatorActivity, cancelInFlight: true)
				)

			case let .simulatorActivityReported(activity):
				// The pane comes up beside the terminal Claude is working in — the repository of the
				// calling session, or the one on screen for a `claude` outside the app. A call from a
				// repository the user is not looking at opens that repository's pane without pulling
				// the panel over to it; it is there when the user switches.
				guard let layout = state.terminalLayout else {
					return .none
				}
				let repositoryPath: String?
				if let sessionId = activity.terminalSessionId {
					repositoryPath = state.terminalSessions[id: sessionId]?.repositoryPath
				}
				else {
					repositoryPath = layout.activeRepositoryPath
				}
				guard let repositoryPath else {
					return .none
				}
				return .send(.terminalLayout(.simulatorPane(.activityReported(
					deviceId: activity.deviceId,
					repositoryPath: repositoryPath
				))))

			case let .terminalNotificationTapped(sessionId):
				// The tab may have been closed since the notification went out; the app still
				// comes forward, it just opens on nothing new.
				if let session = state.terminalSessions[id: sessionId] {
					openTerminal(for: session.repositoryPath, in: &state)
					state.terminalLayout?.activate(session)
				}
				return .run { [terminalNotificationClient] _ in
					await terminalNotificationClient.activateApp()
				}

			case let .diffNotesPasted(sessionId):
				if let session = state.terminalSessions[id: sessionId] {
					openTerminal(for: session.repositoryPath, in: &state)
					state.terminalLayout?.activate(session)
				}
				return .none

			case .restoreTerminalTabs:
				guard !state.hasRestoredTerminalTabs else {
					return .none
				}

				state.hasRestoredTerminalTabs = true
				if let saved = terminalTabArchiveClient.load() {
					restoreTerminalTabs(saved, in: &state)
				}
				return .none

			case .view(.didBecomeActive):
				return .send(.checkPermissions)

			case let .view(.appActivityChanged(isActive)):
				state.isAppActive = isActive
				return .none

			case .view(.nextWaitingTerminalRequested):
				if let id = state.nextWaitingTerminalId, let session = state.terminalSessions[id: id] {
					openTerminal(for: session.repositoryPath, in: &state)
					state.terminalLayout?.activate(session)
				}
				return .none

			case let .view(.saveTerminalTabsRequested(panes)):
				// Written here and now, not from an effect: this arrives as the app quits, and an
				// effect's task would not get to run before the process exits.
				terminalTabArchiveClient.save(
					SavedTerminalTabs(
						sessions: state.terminalSessions,
						layout: state.terminalLayout,
						panes: panes,
						hasWakeUp: claudeWakeUpClient.isPending
					)
				)
				return .none

			case .stopPeriodicRefresh:
				return .cancel(id: CancellableId.periodicRefresh)

			case .view(.onDisappear):
				// Forgotten too, so the scan after the next `onAppear` starts the watch again.
				state.watchedRepositoryPaths = []
				return .merge(
					.cancel(id: CancellableId.periodicRefresh),
					.cancel(id: CancellableId.repositoryWatch)
				)

			case .view(.automaticTabCloseDelayChanged):
				// The setting changes outside the reducer, so its `onChange` never sees the old one.
				// Without a delay, all the tabs are stopped, and those due are started again.
				return countDown(
					from: IdleAutomaticTabs(sessionIds: Set(state.terminalSessions.ids)),
					to: state.idleAutomaticTabs
				)

			case .view(.periodicRefreshIntervalChanged):
				return .run { send in
					await send(.stopPeriodicRefresh)
					await send(.startPeriodicRefresh)
				}

			case .view(.groupSettingsChanged):
				for (groupId, settings) in state.groupSettings {
					guard state.repositoryGroups[id: groupId] != nil else {
						continue
					}

					state.repositoryGroups[id: groupId]?.settings = settings
					if var header = state.repositoryGroups[id: groupId]?.header {
						applySettings(settings, to: &header)
						state.repositoryGroups[id: groupId]?.header = header
					}
					let worktreeIds = state.repositoryGroups[id: groupId]?.worktrees.ids ?? []
					for wtId in worktreeIds {
						if var worktree = state.repositoryGroups[id: groupId]?.worktrees[id: wtId] {
							applySettings(settings, to: &worktree)
							state.repositoryGroups[id: groupId]?.worktrees[id: wtId] = worktree
						}
					}
				}
				return .none

			case .view(.sortModeButtonTapped):
				withAnimation {
					switch state.sortMode {
					case .state: state.sortMode = .ticket
					case .ticket: state.sortMode = .branch
					case .branch: state.sortMode = .state
					}
					sortGroupsInState(in: &state)
				}
				return .none

			case let .view(.activeTerminalFilterChanged(isOn)):
				withAnimation {
					state.showsActiveTerminalsOnly = isOn
				}
				return .none

			case .view(.automaticRunFilterTapped):
				withAnimation {
					state.automaticRunFilter = state.automaticRunFilter
						.next(activeTerminalsOnly: state.showsActiveTerminalsOnly)
				}
				return .none

			case let .view(.repositoryGroupDropped(draggedPath, ontoPath)):
				// Only whole repositories move; worktrees inside a group stay under `sortMode`.
				// The dragged repo takes the target's place, pushing the target out of the way —
				// dropping on the row above moves up, on the row below moves down.
				guard
					draggedPath != ontoPath,
					let from = state.repositoryGroups.index(id: draggedPath),
					let to = state.repositoryGroups.index(id: ontoPath)
				else {
					return .none
				}

				var groups = Array(state.repositoryGroups)
				let moved = groups.remove(at: from)
				groups.insert(moved, at: to)
				withAnimation {
					state.repositoryGroups = IdentifiedArrayOf(uniqueElements: groups)
				}
				persistGroupOrder(in: &state)
				return .none

			case let .view(.searchTextChanged(text)):
				state.searchText = text
				return .none

			case .view(.clearButtonTapped):
				// The tracked paths rather than the groups: a repository whose folder is gone has no
				// group, and goes with the rest.
				state.alert = Self.removeAllRepositoriesAlert(count: state.trackedRepoPaths.count)
				return .none

			case let .view(.addRepository(path)):
				return .send(.addRepository(path))

			case .view(.cloneRepositoryButtonTapped):
				state.cloneRepository = CloneRepositoryReducer.State(trackedRepoPaths: state.trackedRepoPaths)
				return .none

			case .view(.openAutomationSettingsButtonTapped):
				return .run { _ in
					if
						let url = URL(
							string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
						)
					{
						NSWorkspace.shared.open(url)
					}
				}

			case .view(.openAccessibilitySettingsButtonTapped):
				return .run { _ in
					if
						let url = URL(
							string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
						)
					{
						NSWorkspace.shared.open(url)
					}
				}

			case .view(.dismissPermissionWarningButtonTapped):
				state.isPermissionWarningDismissed = true
				return .none

			case .view(.dismissAccessibilityPermissionWarningButtonTapped):
				state.isAccessibilityPermissionWarningDismissed = true
				return .none

			case .view(.refreshButtonTapped):
				return .send(.refreshRepositories(.user))

			case .view(.openHomeTerminalButtonTapped):
				return openTerminal(for: NSHomeDirectory(), in: &state)

			case .view(.showTerminalsRequested):
				guard state.terminalLayout == nil else {
					return .none
				}
				let layout = reopenedTerminalLayout(in: &state)
				// The terminal the user was in most recently, preferring a live one so the panel
				// opens on a working terminal rather than a lingering failed tab.
				let live = state.terminalSessions.filter(\.status.isLive)
				guard
					let session = layout.mostRecent(among: live)
						?? live.first
						?? layout.mostRecent(among: state.terminalSessions)
						?? state.terminalSessions.first
				else {
					return .none
				}
				state.terminalLayout = layout
				state.terminalLayout?.activate(session)
				syncTerminalButtons(for: session.repositoryPath, in: &state)
				return .none

			// MARK: - Add Repository

			case let .addRepository(path):
				let normalized = normalizePath(path)
				guard !state.trackedRepoPaths.contains(normalized) else {
					return .none
				}

				state.isScanning = true
				return .run { [normalized] send in
					let rows = await GitWorktreeScanner.listWorktrees(forRepo: normalized)
					if rows.isEmpty {
						await send(.addRepositoryFailed(normalized))
					}
					else {
						await send(.addRepositorySucceeded(rootPath: normalized, scanned: rows))
					}
				}
				.cancellable(id: CancellableId.scan)

			case let .addRepositoryFailed(path):
				state.isScanning = false
				let name = URL(fileURLWithPath: path).lastPathComponent
				state.alert = AlertState {
					TextState("Not a Valid Git Repository")
				} message: {
					TextState("'\(name)' does not appear to be a Git repository.")
				}
				return .none

			case let .addRepositorySucceeded(rootPath, scanned):
				state.isScanning = false
				forgetAutomaticFixes(ofRepository: rootPath, keeping: [], state: state)
				state.$trackedRepoPaths.withLock { $0.append(rootPath) }
				if
					let group = buildGroup(
						rootPath: rootPath,
						scanned: scanned,
						collapsedPaths: Set(state.collapsedRepoPaths),
						sortMode: state.sortMode,
						groupSettings: state.groupSettings
					)
				{
					state.repositoryGroups.append(group)
					sortGroupsByTrackedOrder(in: &state)
				}
				return watchRepositories(in: &state)

			// MARK: - Clone Repository

			case let .cloneRepository(.presented(.delegate(.cloned(path)))):
				state.cloneRepository = nil
				let normalized = normalizePath(path)
				forgetAutomaticFixes(ofRepository: normalized, keeping: [], state: state)
				// Still tracked from before its folder was deleted: adding it again would do nothing,
				// while a scan finds what is there now.
				return state.trackedRepoPaths.contains(normalized)
					? rescanGroup(normalized, in: &state)
					: .send(.addRepository(normalized))

			case .cloneRepository:
				return .none

			// MARK: - Full Scan (all tracked repos)

			case .startScan:
				// Don't interrupt an in-flight scan — let it complete.
				// A concurrent second scan would cancel the first mid-flight via cancelInFlight:true,
				// leaving some repos' groups never added. The cancelled scan also orphans git processes
				// (withCheckedContinuation can't be cancelled), which compete with the new scan.
				guard !state.isScanning else {
					return .none
				}

				// Migration: on first launch, import the legacy single-repo path.
				if state.trackedRepoPaths.isEmpty {
					let legacy = lastOpenedDirectoryClient.load() ?? ""
					if !legacy.isEmpty {
						state.$trackedRepoPaths.withLock { $0 = [normalizePath(legacy)] }
					}
				}
				guard !state.trackedRepoPaths.isEmpty else {
					return .none
				}

				state.isScanning = true
				let paths = Array(state.trackedRepoPaths)
				let scans = paths.map { (path: $0, request: beginScan(of: $0, in: &state)) }
				// Permission checks deliberately don't hang off the scan: refreshRepositories
				// routes through here, so every ⌘R used to re-run them (see .checkPermissions).
				return .merge(
					.run { [removedWorktreeLeftoversClient] send in
						await withTaskGroup(of: (String, Int, [ScannedRepository]).self) { group in
							for scan in scans {
								group.addTask {
									let rows = await GitWorktreeScanner.listWorktrees(forRepo: scan.path)
									return (scan.path, scan.request, rows)
								}
							}
							for await (rootPath, request, rows) in group {
								await send(.didScanGroup(rootPath: rootPath, rows: rows, request: request))
							}
						}
						await send(.scanCompleted)
						await removedWorktreeLeftoversClient.delete(paths)
					}
					.cancellable(id: CancellableId.scan, cancelInFlight: true)
				)

			// MARK: - Per-group scan (worktree added/removed)

			case let .repositoryGroups(.element(id: groupId, action: .header(.worktreeCreated(path, launch)))),
			     let .repositoryGroups(.element(id: groupId, action: .worktrees(.element(_, .worktreeCreated(path, launch))))):
				if let launch {
					state.pendingWorktreeLaunches[resolvedPath(path)] = launch
				}
				return rescanGroup(groupId, in: &state)

			// The header's own path, not the group's id: that is the folder the user added, which can
			// be a linked worktree or a symlink.
			case let .repositoryGroups(.element(id: groupId, action: .header(.runInNewTerminalTab(command)))):
				guard let path = state.repositoryGroups[id: groupId]?.header.path else {
					return .none
				}

				openOneTimeTab(for: path, command: command, in: &state)
				return .none

			case let .repositoryGroups(.element(_, .worktrees(.element(id: path, .runInNewTerminalTab(command))))):
				openOneTimeTab(for: path, command: command, in: &state)
				return .none

			case let .repositoryGroups(.element(id: groupId, action: .header(.automaticFixDue(fix)))):
				guard let path = state.repositoryGroups[id: groupId]?.header.path else {
					return .none
				}

				return checkPanesBefore(fix, for: path, in: state)

			case let .repositoryGroups(.element(_, .worktrees(.element(id: path, .automaticFixDue(fix))))):
				return checkPanesBefore(fix, for: path, in: state)

			case let .repositoryGroups(.element(_, .header(.pullRequestMenu(.delegate(.changeFailed(title, message)))))),
			     let .repositoryGroups(.element(_, .worktrees(.element(_, .pullRequestMenu(.delegate(.changeFailed(title, message))))))):
				state.alert = AlertState {
					TextState(title)
				} message: {
					TextState(message)
				}
				return .none

			case let .automaticFixPanesChecked(path, fix):
				let before = state.terminalSessions.ids
				startAutomaticFix(fix, for: path, now: date.now, in: &state)
				// A replaced tab's notification would lead nowhere.
				let replaced = before.filter { state.terminalSessions[id: $0] == nil }
				guard !replaced.isEmpty else {
					return .none
				}
				return .run { [terminalNotificationClient, replaced = Array(replaced)] _ in
					for id in replaced {
						await terminalNotificationClient.remove(id)
					}
				}

			case let .automaticTabIdle(sessionId):
				// The effect is cancelled as the tab stops being idle, but may have sent this already.
				guard
					state.idleAutomaticTabs.sessionIds.contains(sessionId),
					let session = state.terminalSessions.remove(id: sessionId)
				else {
					return .none
				}

				state.terminalLayout?.forget(sessionId: sessionId, repositoryPath: session.repositoryPath)
				// It would lead nowhere.
				return .run { [terminalNotificationClient] _ in
					await terminalNotificationClient.remove(sessionId)
				}

			case let .repositoryGroups(.element(id: groupId, action: .worktrees(.element(id: worktreePath, .worktreeDeleted)))):
				closeTerminalSessions(ofRemovedWorktree: worktreePath, in: &state)
				return rescanGroup(groupId, in: &state)

			// The worktree is gone, but its row reports `worktreeDeleted` only once the warning
			// is dismissed. Its shells do not wait for that.
			case let .repositoryGroups(.element(
				id: _,
				action: .worktrees(.element(id: worktreePath, .deleteWorktreeButton(.didRemoveSuccessfullyWithWarning)))
			)):
				closeTerminalSessions(ofRemovedWorktree: worktreePath, in: &state)
				return .none

			// MARK: - Scan Results

			case let .didScanGroup(rootPath, scanned, request):
				// A newer scan of this group is on its way; this listing may predate a worktree
				// that has a row by now.
				if let request, request != state.latestScanRequests[rootPath] {
					return .none
				}

				if state.repositoryGroups[id: rootPath] != nil {
					// Existing group: merge rows, preserving cached PR/ticket data
					let removedWorktrees = mergeGroupRows(into: &state, rootPath: rootPath, scanned: scanned)
					// A row's own `worktreeDeleted` is not the only way out, and not a sure one: a
					// worktree removed in a terminal never sends it, and one deleted from the app
					// loses its row to the watcher's rescan while the delete is still clearing the
					// branch and DerivedData — the report then has no row left to come from.
					for worktreePath in removedWorktrees {
						closeTerminalSessions(ofRemovedWorktree: worktreePath, in: &state)
					}
					openPendingWorktreeTerminals(inGroup: rootPath, state: &state)
				}
				else if !scanned.isEmpty {
					// New group (e.g., from migration path on first launch)
					if
						let group = buildGroup(
							rootPath: rootPath,
							scanned: scanned,
							collapsedPaths: Set(state.collapsedRepoPaths),
							sortMode: state.sortMode,
							groupSettings: state.groupSettings
						)
					{
						state.repositoryGroups.append(group)
						sortGroupsByTrackedOrder(in: &state)
					}
				}
				// A scan that does not even find the repository says nothing about its worktrees.
				if scanned.contains(where: { !$0.isWorktree }) {
					forgetAutomaticFixes(ofRepository: rootPath, keeping: Set(scanned.map(\.path)), state: state)
				}
				// Tabs restored at launch open the panel before the scan has found their rows, so
				// the toolbar's button copies start out empty. Fill them in once the row is there —
				// only then, so a rescan never overwrites a copy that may have an operation running.
				if
					let path = state.terminalLayout?.activeRepositoryPath,
					state.terminalLayout?.gitActionsMenu == nil,
					findRowState(for: path, in: state) != nil
				{
					syncTerminalButtons(for: path, in: &state)
				}
				return .none

			case .scanCompleted,
			     .scanFailed:
				state.isScanning = false
				return watchRepositories(in: &state)

			case let .repositoriesChangedOnDisk(changes):
				var effects: [EffectOf<RepositoryListReducer>] = []
				var rescannedGroupIds: Set<String> = []
				for change in changes {
					guard let groupId = groupId(containing: change.repositoryPath, in: state) else {
						continue
					}

					// A worktree made or removed outside the app (`git worktree add` in a terminal)
					// gets or loses its row the same way one made from the dialog does.
					if change.kinds.contains(.worktreeList), rescannedGroupIds.insert(groupId).inserted {
						effects.append(rescanGroup(groupId, in: &state))
					}
					let rowKinds = change.kinds.subtracting(.worktreeList)
					if !rowKinds.isEmpty {
						effects.append(sendToRow(.changedOnDisk(rowKinds), for: change.repositoryPath, in: state))
					}
					// The toolbar's copy of the git menu re-checks its stash whenever a status read
					// syncs it (`syncTerminalGitMenu`). A stash that moved alone (`git stash drop`
					// in that very terminal) brings no status read, so it is told directly.
					if
						rowKinds == .stash,
						state.terminalLayout?.activeRepositoryPath == change.repositoryPath,
						state.terminalLayout?.gitActionsMenu != nil
					{
						effects.append(.send(.terminalLayout(.gitActionsMenu(.refresh))))
					}
				}
				return .merge(effects)

			// MARK: - Refresh

			case let .refreshRepositories(trigger):
				guard !state.repositoryGroups.isEmpty else {
					return .none
				}

				// Capture only the ids (Sendable) and rebuild the actions inside the effect.
				let refreshTargets = state.repositoryGroups.map { group in
					(groupId: group.id, worktreeIds: group.worktrees.map(\.id))
				}
				let rowCount = refreshTargets.reduce(0) { $0 + 1 + $1.worktreeIds.count }
				// Send the refreshes sequentially instead of merging to stagger row refreshes.
				// Merging all effects at once spawns 7×N git processes simultaneously (thundering herd).
				// Sequencing them means git load ramps up gradually.
				return .run { send in
					ActivityLog.shared.record(
						.refresh,
						"Refresh of \(rowCount) \(rowCount == 1 ? "repository" : "repositories") (\(trigger.activityLogDescription))"
					)
					await send(.startScan)
					for target in refreshTargets {
						await send(.repositoryGroups(.element(id: target.groupId, action: .header(.refresh))))
						for worktreeId in target.worktreeIds {
							await send(.repositoryGroups(.element(
								id: target.groupId,
								action: .worktrees(.element(id: worktreeId, action: .refresh))
							)))
						}
					}
				}

			case .startPeriodicRefresh:
				let interval = state.periodicRefreshInterval
				return .run { send in
					while true {
						try await Task.sleep(nanoseconds: UInt64(interval.timeInterval * 1_000_000_000))
						await send(.refreshRepositories(.periodic(interval)))
					}
				}
				.cancellable(id: CancellableId.periodicRefresh, cancelInFlight: true)

			// MARK: - Terminal

			case let .repositoryGroups(.element(id: groupId, action: .header(.openTerminalForRepo))):
				guard let repositoryPath = state.repositoryGroups[id: groupId]?.header.path else {
					return .none
				}

				return openTerminal(for: repositoryPath, in: &state)

			case let .repositoryGroups(.element(
				id: _,
				action: .worktrees(.element(id: repositoryPath, action: .openTerminalForRepo))
			)):
				return openTerminal(for: repositoryPath, in: &state)

			// MARK: - Diff Notes

			// The staging panel is the same sheet from the terminal panel and from a row.
			case let .terminalLayout(.stagingDetail(.presented(.delegate(.sendNotesToClaude(path, messages))))):
				return pasteDiffNotes(messages, for: path, in: state) {
					.terminalLayout(.stagingDetail(.presented($0)))
				}

			case let .repositoryGroups(.element(
				id: groupId,
				action: .header(.repositoryDetail(.presented(.delegate(.sendNotesToClaude(path, messages)))))
			)):
				return pasteDiffNotes(messages, for: path, in: state) {
					.repositoryGroups(.element(id: groupId, action: .header(.repositoryDetail(.presented($0)))))
				}

			case let .repositoryGroups(.element(
				id: groupId,
				action: .worktrees(.element(
					id: rowId,
					action: .repositoryDetail(.presented(.delegate(.sendNotesToClaude(path, messages))))
				))
			)):
				return pasteDiffNotes(messages, for: path, in: state) {
					.repositoryGroups(.element(
						id: groupId,
						action: .worktrees(.element(id: rowId, action: .repositoryDetail(.presented($0))))
					))
				}

			// MARK: - Collapse Persistence

			case let .repositoryGroups(.element(id: groupId, action: .toggleCollapse)):
				// RepoGroupReducer has already mutated isCollapsed; sync to persisted list.
				if let group = state.repositoryGroups[id: groupId] {
					var collapsed = Set(state.collapsedRepoPaths)
					if group.isCollapsed {
						collapsed.insert(groupId)
					}
					else {
						collapsed.remove(groupId)
					}
					state.$collapsedRepoPaths.withLock { $0 = collapsed.sorted() }
				}
				return .none

			// MARK: - Remove Group

			case let .repositoryGroups(.element(id: groupId, action: .remove)):
				state.repositoryGroups.remove(id: groupId)
				state.$trackedRepoPaths.withLock { $0.removeAll { $0 == groupId } }
				state.$collapsedRepoPaths.withLock { $0.removeAll { $0 == groupId } }
				return watchRepositories(in: &state)

			// MARK: - Merged Worktree Cleanup

			case let .repositoryGroups(.element(id: groupId, action: .cleanUpMergedTapped)):
				guard let group = state.repositoryGroups[id: groupId] else {
					return .none
				}

				state.mergedCleanup = MergedWorktreeCleanupReducer.State(
					group: group,
					workingPaths: state.workingTerminalPaths
				)
				return .none

			case let .mergedCleanup(.presented(.removalEnded(id: worktreePath, outcome))):
				if case .removed = outcome {
					closeTerminalSessions(ofRemovedWorktree: worktreePath, in: &state)
				}
				// Once, after the last one; the sheet's reducer has run already. The watcher rescans
				// too, but only when it can watch the repository.
				guard let cleanup = state.mergedCleanup, cleanup.phase == .finished, cleanup.removedCount > 0 else {
					return .none
				}

				return rescanGroup(cleanup.groupId, in: &state)

			case .mergedCleanup:
				return .none

			// MARK: - Re-sort on YouTrack fetch

			case .repositoryGroups(.element(_, .header(.didFetchYouTrack))),
			     .repositoryGroups(.element(_, .worktrees(.element(_, .didFetchYouTrack)))):
				guard state.sortMode == .state else {
					return .none
				}

				@Dependency(\.continuousClock)
				var clock

				// Debounce: many rows fetch in parallel — sort once after the burst settles
				return .run { send in
					try await clock.sleep(for: .milliseconds(300))
					await send(.performDebouncedSort)
				}
				.cancellable(id: CancellableId.sortAfterFetch, cancelInFlight: true)

			case .performDebouncedSort:
				sortGroupsInState(in: &state)
				return .none

			// MARK: - Terminal git menu sync

			// Fired once per row status fetch (see RepositoryRowReducer.didFetchStatus), by which
			// point the row's own menu state is already updated — copy it into the terminal header's
			// menu when that row is the one opened in the terminal.
			case let .repositoryGroups(.element(id: groupId, action: .header(.gitActionsMenu(.didCheckGitStatus)))):
				guard let path = state.repositoryGroups[id: groupId]?.header.path else {
					return .none
				}
				return syncTerminalGitMenu(for: path, in: &state)

			case let .repositoryGroups(.element(_, .worktrees(.element(id: path, .gitActionsMenu(.didCheckGitStatus))))):
				return syncTerminalGitMenu(for: path, in: &state)

			// MARK: - Terminal Layout

			case let .terminalLayout(.selectRepo(repositoryPath)):
				if let existing = lastActiveSession(for: repositoryPath, in: state) {
					state.terminalLayout?.activate(existing)
				}
				else {
					let repoSettings = groupSettings(for: repositoryPath, in: state)
					let subfolder: String =
						if repoSettings.supportsIOS, repoSettings.supportsAndroid {
							repoSettings.mobileSubfolderPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
						}
						else {
							""
						}
					let startingDirectory = (repositoryPath as NSString).appendingPathComponent(subfolder)
					let session = TerminalSession(
						repositoryPath: repositoryPath,
						startingDirectory: startingDirectory,
						startupCommand: startupCommand(for: repoSettings, in: state)
					)
					state.terminalSessions.append(session)
					state.terminalLayout?.activate(session)
				}
				syncTerminalButtons(for: repositoryPath, in: &state)
				return .none

			case .terminalLayout(.hideTerminalMode):
				state.hiddenTerminalTabMemory = state.terminalLayout?.tabMemory
				state.terminalLayout = nil
				return .none

			case .terminalLayout(.newTabRequested):
				guard let path = state.terminalLayout?.activeRepositoryPath else {
					return .none
				}

				let maxIndex = state.terminalSessions
					.filter { $0.repositoryPath == path }
					.map(\.tabIndex)
					.max() ?? 0
				// Only the repository's first tab runs the startup command by default; extra tabs
				// are usually wanted as a plain shell beside it.
				let session = TerminalSession(
					repositoryPath: path,
					startupCommand: state.terminalStartupCommandInNewTabs
						? startupCommand(for: groupSettings(for: path, in: state), in: state)
						: nil,
					tabIndex: maxIndex + 1
				)
				state.terminalSessions.append(session)
				state.terminalLayout?.activate(session)
				return .none

			case let .terminalLayout(.selectTab(sessionId)):
				if let session = state.terminalSessions[id: sessionId] {
					state.terminalLayout?.activate(session)
				}
				return .none

			// ⌃Tab / ⌃⇧Tab, as in Terminal.app: step through the tabs the bar shows — the active
			// repository's, in their bar order (`terminalSessions` filtered, so a dragged tab is
			// stepped through where it now sits) — wrapping at either end. Like ⌘W it names no
			// session and resolves the active tab when it fires, so a stale closure cannot misfire.
			case let .terminalLayout(.cycleTabRequested(forward)):
				guard
					let layout = state.terminalLayout,
					let path = layout.activeRepositoryPath
				else {
					return .none
				}
				let repoSessions = Array(state.terminalSessions.filter { $0.repositoryPath == path })
				guard repoSessions.count > 1 else {
					return .none
				}
				let current = repoSessions.firstIndex { $0.id == layout.activeSessionId } ?? 0
				let step = forward ? 1 : repoSessions.count - 1
				state.terminalLayout?.activate(repoSessions[(current + step) % repoSessions.count])
				return .none

			// The dragged tab takes the target's place, pushing the target out of the way — the
			// same rule as reordering repositories. Only a tab of the same repository can be a
			// target: the bar shows one repository's tabs, and the payload is plain text that any
			// app could have dropped, so anything that names no tab, or one of another repository,
			// is ignored. `terminalSessions` interleaves every repository's tabs in insertion
			// order and the bar filters it, so moving within the shared array reorders just this
			// repository's tabs relative to each other. The tab keeps its number: "Terminal 2" is
			// the shell the user started second, wherever it now sits.
			case let .terminalLayout(.moveTab(sessionId, ontoSessionId)):
				guard
					sessionId != ontoSessionId,
					let dragged = state.terminalSessions[id: sessionId],
					let target = state.terminalSessions[id: ontoSessionId],
					dragged.repositoryPath == target.repositoryPath,
					let from = state.terminalSessions.index(id: sessionId),
					let to = state.terminalSessions.index(id: ontoSessionId)
				else {
					return .none
				}
				var sessions = Array(state.terminalSessions)
				let moved = sessions.remove(at: from)
				sessions.insert(moved, at: to)
				// Inside an animation so the pills slide into their new places rather than jump;
				// the `ForEach` in the tab bar is keyed by session id, which is what makes the
				// move animatable at all.
				withAnimation(.snappy) {
					state.terminalSessions = IdentifiedArray(uniqueElements: sessions)
				}
				return .none

			case let .terminalLayout(.killTab(sessionId)):
				guard let session = state.terminalSessions[id: sessionId] else {
					return .none
				}

				let repoPath = session.repositoryPath
				// Where the closed tab sat among the repo's tabs, in the order the tab bar lays
				// them out — `terminalSessions` is in insertion order and the bar filters it.
				let closedIndex = state.terminalSessions
					.filter { $0.repositoryPath == repoPath }
					.firstIndex { $0.id == sessionId }
				state.terminalSessions.remove(id: sessionId)
				state.terminalLayout?.forget(sessionId: sessionId, repositoryPath: repoPath)
				if state.terminalLayout?.activeSessionId == sessionId {
					// Move to the tab that took the closed one's place — the one to its right —
					// or to the new last tab when the closed one was rightmost. Activating the
					// repo's first tab instead threw the user back to tab 1 on every close.
					let remaining = Array(state.terminalSessions.filter { $0.repositoryPath == repoPath })
					let neighbour: TerminalSession? = if remaining.isEmpty {
						nil
					} else if let closedIndex {
						remaining[min(closedIndex, remaining.count - 1)]
					} else {
						remaining.first
					}

					if let neighbour {
						// Through `activate`, so the repo remembers the tab that took over and
						// restores it when the user switches back.
						state.terminalLayout?.activate(neighbour)
					}
					else if let next = mostRecentRemainingSession(in: state) {
						activateOtherRepository(next, in: &state)
					}
					else {
						state.terminalLayout = nil
					}
				}
				return .none

			// ⌘W names no session: it closes whichever tab is active at the moment it fires.
			// The shortcut used to hand `killTab` the id captured when its hidden button was
			// laid out, and SwiftUI kept firing that first closure — so the second press asked
			// to kill a session that had already left the state, hit the guard above and did
			// nothing, for good. Resolving the target here cannot go stale.
			// While the repo has a second tab to fall back to this just closes the active one.
			// On the repo's *last* tab it asks first, because the two things the user could mean
			// are far apart: leave this repo (other repos still have terminals running, and the
			// panel would switch to one of them) or quit the app outright, which is what ⌘W does
			// on the last tab when nothing else is running — the shortcut is left unregistered
			// there so it falls through to File ▸ Close.
			case .terminalLayout(.closeActiveTabRequested):
				guard let sessionId = state.terminalLayout?.activeSessionId,
					  let session = state.terminalSessions[id: sessionId]
				else {
					return .none
				}
				let repoPath = session.repositoryPath
				if state.terminalSessions.count(where: { $0.repositoryPath == repoPath }) > 1 {
					return .send(.terminalLayout(.killTab(sessionId: sessionId)))
				}
				let otherRepoCount = Set(
					state.terminalSessions
						.map(\.repositoryPath)
						.filter { $0 != repoPath }
				).count
				guard otherRepoCount > 0 else {
					// No other terminals to keep the app open for — leave it to File ▸ Close.
					return .none
				}
				state.alert = Self.lastTabAlert(sessionId: sessionId, otherRepoCount: otherRepoCount)
				return .none

			case let .terminalLayout(.killRepo(repositoryPath)):
				let toRemove = state.terminalSessions
					.filter { $0.repositoryPath == repositoryPath }
					.map(\.id)
				for id in toRemove {
					state.terminalSessions.remove(id: id)
					state.terminalLayout?.forget(sessionId: id, repositoryPath: repositoryPath)
				}
				state.terminalLayout?.lastActiveSessionByRepo[repositoryPath] = nil
				if state.terminalLayout?.activeRepositoryPath == repositoryPath {
					if let next = mostRecentRemainingSession(in: state) {
						activateOtherRepository(next, in: &state)
					}
					else {
						state.terminalLayout = nil
					}
				}
				return .none

			case let .terminalLayout(.simulatorPane(.delegate(.runRequested(command, title)))):
				// The simulator pane's Run: into the repository's run tab, replacing what ran there
				// (its shell is hung up with it), so running again is a fresh build and launch with
				// a clean log, as in Xcode.
				guard let path = state.terminalLayout?.activeRepositoryPath else {
					return .none
				}

				let existing = state.terminalSessions.first { $0.repositoryPath == path && $0.isRunTab }
				let tabIndex = existing?.tabIndex
					?? (state.terminalSessions.filter { $0.repositoryPath == path }.map(\.tabIndex).max() ?? 0) + 1
				let session = TerminalSession(
					repositoryPath: path,
					startupCommand: command,
					runTitle: title,
					tabIndex: tabIndex
				)
				// The tab on screen stays on screen: the run is followed in the simulator pane or the app itself, and
				// switching tabs took the user away from the Claude or shell they were typing in. Only
				// a run tab being replaced while on screen hands the screen to its successor.
				let replacesTabOnScreen = existing != nil && existing?.id == state.terminalLayout?.activeSessionId
				if let existing, let position = state.terminalSessions.index(id: existing.id) {
					state.terminalSessions.remove(id: existing.id)
					state.terminalSessions.insert(session, at: position)
					state.terminalLayout?.forget(sessionId: existing.id, repositoryPath: path)
				}
				else {
					state.terminalSessions.append(session)
				}
				if replacesTabOnScreen || state.terminalLayout?.activeSessionId == nil {
					state.terminalLayout?.activate(session)
				}
				return .none

			case let .terminalLayout(.retryTab(sessionId)):
				guard
					let old = state.terminalSessions[id: sessionId],
					let position = state.terminalSessions.index(id: sessionId)
				else {
					return .none
				}

				let repoPath = old.repositoryPath
				let tabIndex = old.tabIndex
				// A retried tab runs the command only if the tab it replaces did, so retrying a
				// plain-shell tab does not suddenly start the command in it. A run tab, and one opened
				// for a one-time command, runs its own command again, not the group's.
				var newSession = if old.isRunTab || old.runsCommandOnce {
					TerminalSession(
						repositoryPath: repoPath,
						startupCommand: old.startupCommand,
						runsCommandOnce: old.runsCommandOnce,
						runTitle: old.runTitle,
						tabIndex: tabIndex
					)
				}
				else {
					TerminalSession(
						repositoryPath: repoPath,
						startupCommand: old.startupCommand == nil
							? nil
							: startupCommand(for: groupSettings(for: repoPath, in: state), in: state),
						tabIndex: tabIndex
					)
				}
				if old.runsCommandOnce, old.automaticRun != nil {
					newSession.automaticRun = .running
					newSession.automaticRunKind = old.automaticRunKind
				}
				// In the old one's place, not appended: the tab bar lays tabs out in array order,
				// so appending moved the retried tab to the end of the bar.
				state.terminalSessions.remove(id: sessionId)
				state.terminalSessions.insert(newSession, at: position)
				state.terminalLayout?.forget(sessionId: sessionId, repositoryPath: repoPath)
				state.terminalLayout?.activate(newSession)
				return .none

			case let .terminalLayout(.finishMergeCompleted(repositoryPath, error)):
				if let error {
					state.alert = AlertState {
						TextState("Finish Merge Failed")
					} message: {
						TextState(error.localizedDescription)
					}
					return .none
				}
				return refreshRow(for: repositoryPath, in: state)

			case let .terminalLayout(.pushCompleted(path, _, error)):
				// The toolbar's Push button is the one git operation in the panel that doesn't go
				// through the header's actions menu, so it needs the same completion routing: the
				// unpushed count it renders comes from the row, and nothing else re-reads it.
				if let error {
					state.alert = Self.pushFailedAlert(error: error, repositoryPath: path)
					return .none
				}
				return refreshRow(for: path, in: state)

			case .terminalLayout(.stagingDetail(.dismiss)):
				// Parity with RepositoryRowReducer.repositoryDetail(.dismiss), which covers the
				// same sheet opened from a row: a commit or push made inside it changes the row's
				// counts, so re-run its status fetch once the sheet closes.
				guard let path = state.terminalLayout?.activeRepositoryPath else {
					return .none
				}
				return refreshRow(for: path, in: state)

			case .terminalLayout(.gitGraph(.presented(.delegate(.repositoryChanged)))):
				// The graph's commit menu checked something out or added a commit: same row
				// refresh as the graph opened from a row gets (RepositoryRowReducer.gitGraph).
				guard let path = state.terminalLayout?.gitGraph?.repositoryPath else {
					return .none
				}
				return refreshRow(for: path, in: state)

			case let .terminalLayout(.gitGraph(.presented(.delegate(.worktreeCreated(worktreePath))))):
				// Rescan the graph's group, as a worktree created from its rows would.
				guard
					let path = state.terminalLayout?.gitGraph?.repositoryPath,
					let group = state.repositoryGroups.first(where: { $0.header.path == path || $0.worktrees[id: path] != nil })
				else {
					return .none
				}
				return .send(.repositoryGroups(.element(id: group.id, action: .header(.worktreeCreated(path: worktreePath, launch: nil)))))

			case .terminalLayout(.refreshActiveRepoRequested):
				// ⌘R in terminal mode refreshes just the opened repo. The home-directory
				// session has no repo row, so refreshRow falls through to .none there.
				guard
					let path = state.terminalLayout?.activeRepositoryPath,
					findRowState(for: path, in: state) != nil
				else {
					return .none
				}
				return .merge(
					.run { _ in
						ActivityLog.shared.record(.refresh, "Refresh of \(path) (requested by the user)")
					},
					refreshRow(for: path, in: state)
				)

			case let .terminalLayout(.gitActionsMenu(menuAction)):
				// Same completion routing as RepositoryRowReducer.gitActionsMenu: a finished
				// operation re-runs the row's status fetch, which then syncs back into this copy.
				switch menuAction {
				case .abortButton(.abortCompleted),
				     .checkoutDefaultBranchButton(.checkoutAndPullCompleted),
				     .checkoutDefaultBranchButton(.checkoutCompleted),
				     .discardButton(.discardCompleted),
				     .fetchButton(.fetchCompleted),
				     .mergeMasterButton(.mergeMasterCompleted),
				     .pullButton(.pullCompleted),
				     .pushButton(.pushCompleted),
				     .stashButton(.stashApplyCompleted),
				     .stashButton(.stashClearCompleted),
				     .stashButton(.stashCompleted),
				     .stashButton(.stashPopCompleted):
					guard let path = state.terminalLayout?.activeRepositoryPath else {
						return .none
					}
					return refreshRow(for: path, in: state)

				default:
					return .none
				}

			case .terminalLayout:
				return .none

			// MARK: - Permissions

			case .checkPermissions:
				// Both permissions can only be changed outside the app, so launch and
				// re-activation are the only moments worth checking — and then only for what
				// isn't already granted.
				//
				// This used to hang off .startScan with the manual refresh clearing both flags
				// first, which meant every ⌘R re-ran the System Events probe: an osascript
				// process that asks System Events to enumerate every running process, measured at
				// 110-290ms, and which hid the warning banner for as long as it took to answer.
				//
				// A granted permission being revoked mid-session is rare and self-announcing —
				// the terminal action fails while the user is looking right at it — so a granted
				// result is never re-probed.
				return .merge(
					state.isAccessibilityPermissionGranted == true ? .none : .send(.checkAccessibilityPermission),
					state.isSystemEventsPermissionGranted == true ? .none : .send(.checkSystemEventsPermission)
				)

			case .checkAccessibilityPermission:
				// In-process and free, unlike the System Events probe below.
				state.isAccessibilityPermissionGranted = PermissionChecker.isAccessibilityPermitted()
				return .none

			case .checkSystemEventsPermission:
				guard !state.isSystemEventsProbeInFlight else {
					return .none
				}

				state.isSystemEventsProbeInFlight = true
				return .run { send in
					let granted = await PermissionChecker.isSystemEventsAutomationPermitted()
					await send(.didReceiveSystemEventsPermission(granted))
				}

			case let .didReceiveSystemEventsPermission(granted):
				state.isSystemEventsProbeInFlight = false
				state.isSystemEventsPermissionGranted = granted
				return .none

			// MARK: - Alert

			case .alert(.presented(.removeAllRepositoriesConfirmed)):
				state.repositoryGroups.removeAll()
				state.$trackedRepoPaths.withLock { $0.removeAll() }
				state.$collapsedRepoPaths.withLock { $0.removeAll() }
				state.isScanning = false
				state.watchedRepositoryPaths = []
				return .merge(
					// A scan started before the answer, also one while the alert was up, would put its
					// repositories back on screen without tracking them.
					.cancel(id: CancellableId.scan),
					.cancel(id: CancellableId.periodicRefresh),
					.cancel(id: CancellableId.repositoryWatch)
				)

			case let .alert(.presented(.closeLastTabConfirmed(sessionId))):
				return .send(.terminalLayout(.killTab(sessionId: sessionId)))

			case let .alert(.presented(.forcePushConfirmed(repositoryPath, rejected))):
				return .send(.terminalLayout(.forcePushRequested(repositoryPath: repositoryPath, rejected: rejected)))

			case .alert(.presented(.quitAppConfirmed)):
				// The sessions are hung up by `killSessions(notIn:)` on the way out; terminate
				// runs on the main actor because it drives AppKit's own shutdown sequence.
				return .run { _ in
					await MainActor.run {
						NSApplication.shared.terminate(nil)
					}
				}

			case .alert:
				return .none

			// MARK: - Catch-all

			case .repositoryGroups:
				return .none
			}
		}
	}

	var body: some Reducer<State, Action> {
		core
			.forEach(\.repositoryGroups, action: \.repositoryGroups) {
				RepoGroupReducer()
			}
			.ifLet(\.$alert, action: \.alert)
			.ifLet(\.$mergedCleanup, action: \.mergedCleanup) {
				MergedWorktreeCleanupReducer()
			}
			.ifLet(\.$cloneRepository, action: \.cloneRepository) {
				CloneRepositoryReducer()
			}
			.ifLet(\.terminalLayout, action: \.terminalLayout) {
				TerminalLayoutReducer()
			}
			// File storage holds back a write made within a second of the last one, on a timer that
			// does not fire at quit. Claude would then be started on the same problem again.
			.onChange(of: \.automaticFixes) { _, state in
				.run { [fixes = state.$automaticFixes] _ in
					try await fixes.save()
				} catch: { error, _ in
					ActivityLog.shared.record(error, context: "Saving the automatic pull request fixes")
				}
			}
			// Watched here rather than where it changes: a tab becomes idle, or stops being, by its
			// program's status and by what is on screen. The setting has an action of its own.
			.onChange(of: \.idleAutomaticTabs) { old, state in
				countDown(from: old, to: state.idleAutomaticTabs)
			}

		// Last, so it sees the tabs and the screen as the action left them.
		TerminalAttentionReducer()
	}

	/// Starts the time of the tabs that have become idle, and stops that of those no longer so.
	/// With another delay, all of them start again.
	private func countDown(from old: IdleAutomaticTabs, to new: IdleAutomaticTabs) -> EffectOf<Self> {
		let stopped = old.sessionIds.subtracting(new.sessionIds)
			.map { Effect<Action>.cancel(id: CancellableId.idleAutomaticTab($0)) }
		guard let delay = new.delay else {
			return .merge(stopped)
		}

		let started = new.sessionIds.subtracting(old.delay == delay ? old.sessionIds : []).map { sessionId in
			Effect<Action>.run { [continuousClock, claudePaneClient, claudeWakeUpClient] send in
				while true {
					try await continuousClock.sleep(for: delay)
					// The status of both is a finished turn's: Claude asking something without having
					// worked again, and one that will carry on by itself.
					let isBlocked = await claudePaneClient.isBlockedOnDialog([sessionId])
					let hasWakeUp = claudeWakeUpClient.isPending(sessionId)
					if !isBlocked, !hasWakeUp {
						break
					}
				}
				await send(.automaticTabIdle(sessionId: sessionId))
			}
			.cancellable(id: CancellableId.idleAutomaticTab(sessionId), cancelInFlight: true)
		}
		return .merge(stopped + started)
	}

	/// Asks the panes whether a program in the folder waits on a dialog, such as a Claude in the
	/// middle of its work asking for a permission. A session's status says only that it waits, as
	/// after a finished turn.
	private func checkPanesBefore(
		_ fix: DueFix,
		for path: String,
		in state: State
	) -> EffectOf<RepositoryListReducer> {
		let sessionIds = state.terminalSessions.filter { $0.repositoryPath == path }.map(\.id)
		return .run { [claudePaneClient] send in
			guard await !claudePaneClient.isBlockedOnDialog(sessionIds) else {
				return
			}

			await send(.automaticFixPanesChecked(path: path, fix))
		}
	}

	/// Pastes the notes into the repository's Claude, then brings that tab up. `reply` wraps the
	/// answer for the staging panel that sent them, which keeps the notes when nothing took them.
	private func pasteDiffNotes(
		_ messages: [String],
		for repositoryPath: String,
		in state: State,
		reply: @escaping @Sendable (RepositoryDetail.Action) -> Action
	) -> EffectOf<RepositoryListReducer> {
		let sessionIds = sessionIdsByLastUse(for: repositoryPath, in: state)
		return .run { [claudePaneClient] send in
			switch await claudePaneClient.paste(messages, sessionIds) {
			case let .pasted(sessionId):
				await send(reply(.notesDelivered(.sent)))
				await send(.diffNotesPasted(sessionId: sessionId))
			case .blocked:
				await send(reply(.notesDelivered(.claudeBlocked)))
			case .notRunning:
				await send(reply(.notesDelivered(.claudeNotRunning)))
			}
		}
	}

	/// Points the file system watch at the rows the list has now. Rows update the moment their
	/// repository changes on disk — a checkout in the built-in terminal, an edit, a fetch — so the
	/// periodic refresh is only a fallback. Called after every scan; leaves a running watch alone
	/// when the rows are the same, since restarting it drops events in between — and the changes
	/// the watch was still holding until their repository went quiet, up to
	/// `GitChangeSettler.maxDelay` (2 s) of them. Such a row catches up on its next change, or
	/// at the periodic refresh.
	private func watchRepositories(in state: inout State) -> EffectOf<RepositoryListReducer> {
		let paths = state.repositoryGroups
			.flatMap { [$0.header.path] + $0.worktrees.map(\.path) }
			.sorted()
		guard paths != state.watchedRepositoryPaths else {
			return .none
		}

		state.watchedRepositoryPaths = paths
		guard !paths.isEmpty else {
			return .cancel(id: CancellableId.repositoryWatch)
		}

		return .run { [gitRepositoryWatcherClient] send in
			for await changes in gitRepositoryWatcherClient.changes(paths) {
				await send(.repositoriesChangedOnDisk(changes))
			}
		}
		.cancellable(id: CancellableId.repositoryWatch, cancelInFlight: true)
	}

	/// Re-lists one group's worktrees, for a worktree added or removed. The rows are merged, so
	/// their loaded state survives.
	private func rescanGroup(_ groupId: String, in state: inout State) -> EffectOf<RepositoryListReducer> {
		state.isScanning = true
		let request = beginScan(of: groupId, in: &state)
		return .run { send in
			let rows = await GitWorktreeScanner.listWorktrees(forRepo: groupId)
			await send(.didScanGroup(rootPath: groupId, rows: rows, request: request))
			await send(.scanCompleted)
		}
		.cancellable(id: CancellableId.scan)
	}

	/// Numbers a scan of a group that is about to start, making it the one whose answer counts.
	/// Not `cancelInFlight`: the full scan covers every group in one effect and must not be cut
	/// short by a rescan of one of them.
	private func beginScan(of rootPath: String, in state: inout State) -> Int {
		let request = (state.latestScanRequests[rootPath] ?? 0) + 1
		state.latestScanRequests[rootPath] = request
		return request
	}

	/// Posts a notification when the program in a session starts waiting for the user, and withdraws
	/// it once the session is back at work — by then the user has answered it, whichever channel
	/// posted it. The program is named as it reports itself, with what it says it is waiting for
	/// when it says.
	private func waitingNotificationEffect(
		for session: TerminalSession,
		changingTo status: TerminalSessionStatus,
		report: TerminalProgramReport?,
		in state: State
	) -> Effect<Action> {
		let wasWaiting = session.status == .waitingForInput
		let isWaiting = status == .waitingForInput
		guard wasWaiting != isWaiting else {
			return .none
		}

		let client = terminalNotificationClient
		let sessionId = session.id
		guard isWaiting else {
			return .run { _ in await client.remove(sessionId) }
		}

		guard state.terminalNotificationSource.postsStatusReports else {
			return .none
		}

		return postNotification(
			TerminalNotificationContent(
				sessionId: sessionId,
				title: notificationLocation(for: session, in: state),
				body: report?.notificationBody ?? "A program is waiting for your input."
			),
			for: session,
			in: state
		)
	}

	/// Nothing is posted for the tab on screen while the app is frontmost: the user is already
	/// looking at it.
	private func postNotification(
		_ content: TerminalNotificationContent,
		for session: TerminalSession,
		in state: State
	) -> Effect<Action> {
		guard state.terminalNotifications else {
			return .none
		}

		let client = terminalNotificationClient
		let isOnScreen = state.terminalLayout?.activeSessionId == session.id
		return .run { _ in
			if isOnScreen, await client.isAppActive() {
				return
			}
			await client.post(content)
		}
	}

	/// Names the tab: the repository, and the tab's own name when it has a title or the repository
	/// has more than one tab.
	private func notificationLocation(for session: TerminalSession, in state: State) -> String {
		let name = findRowState(for: session.repositoryPath, in: state)?.name
			?? URL(fileURLWithPath: session.repositoryPath).lastPathComponent
		let tabCount = state.terminalSessions.filter { $0.repositoryPath == session.repositoryPath }.count
		return tabCount > 1 || session.title != nil ? "\(name) · \(session.tabTitle)" : name
	}
}

// MARK: - Private Free Functions

/// Puts the top-level repository groups in the user's manual order, which is `trackedRepoPaths`
/// itself: a repo lands at the end when added and moves only when dragged. Called once whenever a
/// group is added so the list never re-sorts while rendering — a parallel scan reports groups in
/// completion order, which is otherwise arbitrary. A group whose path isn't tracked (it cannot
/// normally happen) sorts last, alphabetically, rather than silently jumping to the front.
private func sortGroupsByTrackedOrder(in state: inout RepositoryListReducer.State) {
	let rank = Dictionary(
		uniqueKeysWithValues: state.trackedRepoPaths.enumerated().map { ($0.element, $0.offset) }
	)
	state.repositoryGroups.sort { lhs, rhs in
		let lhsRank = rank[lhs.id] ?? .max
		let rhsRank = rank[rhs.id] ?? .max
		if lhsRank != rhsRank {
			return lhsRank < rhsRank
		}
		return lhs.header.name.localizedCaseInsensitiveCompare(rhs.header.name) == .orderedAscending
	}
}

/// Writes the on-screen group order back to `trackedRepoPaths`, which is what a relaunch restores
/// from. Tracked paths with no group — one that failed to scan this launch — keep their relative
/// order at the end instead of being dropped from the file.
private func persistGroupOrder(in state: inout RepositoryListReducer.State) {
	let order = state.repositoryGroups.map(\.id)
	let placed = Set(order)
	state.$trackedRepoPaths.withLock { paths in
		paths = order + paths.filter { !placed.contains($0) }
	}
}

private func sortGroupsInState(in state: inout RepositoryListReducer.State) {
	for groupId in state.repositoryGroups.ids {
		guard let group = state.repositoryGroups[id: groupId] else {
			continue
		}

		let sorted = sortRepositories(Array(group.worktrees), sortMode: state.sortMode)
		state.repositoryGroups[id: groupId]?.worktrees = IdentifiedArrayOf(uniqueElements: sorted)
	}
}

private func normalizePath(_ path: String) -> String {
	URL(fileURLWithPath: path).standardizedFileURL.path
}

/// The tab to show when a repository becomes active again: the one the user last
/// looked at, falling back to its first tab (and to nothing when it has none).
private func lastActiveSession(
	for repositoryPath: String,
	in state: RepositoryListReducer.State
) -> TerminalSession? {
	if
		let rememberedId = state.terminalLayout?.lastActiveSessionByRepo[repositoryPath],
		let remembered = state.terminalSessions[id: rememberedId],
		remembered.repositoryPath == repositoryPath
	{
		return remembered
	}
	return state.terminalSessions.first(where: { $0.repositoryPath == repositoryPath })
}

/// The repository's tabs, the one the user was in last first.
private func sessionIdsByLastUse(
	for repositoryPath: String,
	in state: RepositoryListReducer.State
) -> [UUID] {
	let memory = state.terminalLayout?.tabMemory ?? state.hiddenTerminalTabMemory
	let all = state.terminalSessions.filter { $0.repositoryPath == repositoryPath }.map(\.id)
	let byLastUse = [memory?.lastActiveSessionByRepo[repositoryPath]].compactMap(\.self)
		+ (memory?.recentSessionIds.reversed() ?? [])
		+ all
	var seen: Set<UUID> = []
	return byLastUse.filter { all.contains($0) && seen.insert($0).inserted }
}

/// Reopens the tabs saved by the previous launch, each in the directory its shell was in and
/// resuming the Claude conversation it had, and the panel on the tab that was on screen. When the
/// panel was closed it stays closed, and the tabs' shells start the first time it opens — panes
/// are created by the panel.
private func restoreTerminalTabs(
	_ saved: SavedTerminalTabs,
	in state: inout RepositoryListReducer.State
) {
	guard state.terminalSessions.isEmpty else {
		return
	}

	var onScreen: TerminalSession?
	var currentTabByRepo: [String: UUID] = [:]
	for tab in saved.tabs {
		var session = TerminalSession(
			repositoryPath: tab.repositoryPath,
			startingDirectory: tab.directory,
			startupCommand: tab.startupCommand,
			resumingClaudeSession: tab.claudeSessionId,
			title: tab.title,
			tabIndex: tab.tabIndex
		)
		// Without the conversation it is a plain shell, for the user to do as they like in.
		session.automaticRun = tab.automaticRun == nil || session.resumedClaudeSessionId != nil
			? tab.automaticRun
			: .takenOver
		session.automaticRunKind = tab.automaticRunKind
		session.hasUnfinishedWork = tab.hasUnfinishedWork == true || tab.automaticRun == .running
		state.terminalSessions.append(session)
		if tab.isRepositoryCurrentTab {
			currentTabByRepo[tab.repositoryPath] = session.id
		}
		if tab.isOnScreen {
			onScreen = session
		}
	}

	guard let onScreen else {
		return
	}

	var layout = TerminalLayoutReducer.State()
	layout.lastActiveSessionByRepo = currentTabByRepo
	state.terminalLayout = layout
	state.terminalLayout?.activate(onScreen)
	syncTerminalButtons(for: onScreen.repositoryPath, in: &state)
}

/// Opens the built-in terminal on every worktree of the group that was created with a terminal
/// follow-up and that the latest scan has now turned into a row.
private func openPendingWorktreeTerminals(
	inGroup groupId: String,
	state: inout RepositoryListReducer.State
) {
	guard !state.pendingWorktreeLaunches.isEmpty, let group = state.repositoryGroups[id: groupId] else {
		return
	}
	for row in group.worktrees {
		guard let launch = state.pendingWorktreeLaunches.removeValue(forKey: resolvedPath(row.path)) else {
			continue
		}
		openTerminal(for: row.path, startupCommandOverride: launch.startupCommandOverride, in: &state)
	}
}

/// The creator builds the worktree path itself, while rows carry the one `git worktree list`
/// reports, which git has run through realpath. Resolving both lets them meet.
private func resolvedPath(_ path: String) -> String {
	URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
}

/// `startupCommandOverride` replaces the group's startup command in a newly created first tab;
/// a repository that already has a tab just gets it shown.
@discardableResult
private func openTerminal(
	for repositoryPath: String,
	startupCommandOverride: String? = nil,
	in state: inout RepositoryListReducer.State
) -> EffectOf<RepositoryListReducer> {
	// First, so a repository reopened from the list lands on the tab it was left on.
	if state.terminalLayout == nil {
		state.terminalLayout = reopenedTerminalLayout(in: &state)
	}
	let session: TerminalSession
	if let existing = lastActiveSession(for: repositoryPath, in: state) {
		session = existing
	}
	else {
		let repoSettings = groupSettings(for: repositoryPath, in: state)
		let subfolder: String =
			if repoSettings.supportsIOS, repoSettings.supportsAndroid {
				repoSettings.mobileSubfolderPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
			}
			else {
				""
			}
		let startingDirectory = (repositoryPath as NSString).appendingPathComponent(subfolder)
		session = TerminalSession(
			repositoryPath: repositoryPath,
			startingDirectory: startingDirectory,
			startupCommand: startupCommandOverride ?? startupCommand(for: repoSettings, in: state)
		)
		state.terminalSessions.append(session)
	}
	state.terminalLayout?.activate(session)
	syncTerminalButtons(for: repositoryPath, in: &state)
	return .none
}

/// Opens a new tab that types `command` once, and shows it. Always a new one: the tabs the
/// repository has may be in the middle of something.
///
/// For an automatic run the panel and the tab on screen stay as they are, since the user did not
/// just ask for it; `BackgroundTerminalStarter` starts its shell while the panel is hidden. Its tab
/// takes the place of the earlier ones of its kind that are finished, or they would pile up.
private func openOneTimeTab(
	for repositoryPath: String,
	command: String,
	automaticRunKind: String? = nil,
	in state: inout RepositoryListReducer.State
) {
	let maxIndex = state.terminalSessions
		.filter { $0.repositoryPath == repositoryPath }
		.map(\.tabIndex)
		.max() ?? 0
	// Not the one on screen: the user may be reading it, or typing the next message in it.
	let replaced = automaticRunKind == nil ? [] : state.terminalSessions.filter {
		$0.repositoryPath == repositoryPath
			&& $0.isReplaceable
			&& $0.automaticRunKind == automaticRunKind
			&& $0.id != state.terminalLayout?.activeSessionId
	}
	var session = TerminalSession(
		repositoryPath: repositoryPath,
		startupCommand: command,
		runsCommandOnce: true,
		tabIndex: replaced.first?.tabIndex ?? maxIndex + 1
	)
	session.automaticRun = automaticRunKind == nil ? nil : .running
	session.automaticRunKind = automaticRunKind
	let position = replaced.first.flatMap { state.terminalSessions.index(id: $0.id) } ?? state.terminalSessions.endIndex
	state.terminalSessions.insert(session, at: position)
	// Dropping a session from state is what hangs its shell up.
	for old in replaced {
		state.terminalSessions.remove(id: old.id)
		state.terminalLayout?.forget(sessionId: old.id, repositoryPath: repositoryPath)
	}
	guard automaticRunKind == nil else {
		return
	}

	if state.terminalLayout == nil {
		state.terminalLayout = reopenedTerminalLayout(in: &state)
	}
	state.terminalLayout?.activate(session)
	syncTerminalButtons(for: repositoryPath, in: &state)
}

/// Forgets the automatic fixes turned on in worktrees that are gone, also ones removed while the app
/// was closed: one made again for the same PR must not push to it unasked. A repository added or
/// cloned again keeps none.
private func forgetAutomaticFixes(
	ofRepository rootPath: String,
	keeping paths: Set<String>,
	state: RepositoryListReducer.State
) {
	guard state.automaticFixes.values.contains(where: { $0.isGone(from: rootPath, with: paths) }) else {
		return
	}

	state.$automaticFixes.withLock {
		$0 = $0.filter { !$0.value.isGone(from: rootPath, with: paths) }
	}
}

/// Starts Claude on the row's conflicts, failed pipeline or a command of the user's, if that is still
/// due and no Claude is at work in the folder, where two would undo each other's changes. The next
/// refresh asks again.
private func startAutomaticFix(_ fix: DueFix, for path: String, now: Date, in state: inout RepositoryListReducer.State) {
	let isBusy = state.terminalSessions.contains { session in
		session.repositoryPath == path && (
			session.status == .working
				|| session.runsCommandOnce && session.status == .launching
				|| session.firstReportDeadline.map { now < $0 } == true
		)
	}
	guard
		!isBusy,
		let command = findRowState(for: path, in: state)?.pullRequestMenu.startAutomaticFix(fix)
	else {
		return
	}

	openOneTimeTab(for: path, command: command, automaticRunKind: fix.tabKind, in: &state)
}

private func buildGroup(
	rootPath: String,
	scanned: [ScannedRepository],
	collapsedPaths: Set<String>,
	sortMode: SortMode,
	groupSettings: [String: RepoGroupSettings]
) -> RepoGroupReducer.State? {
	let isCollapsed = collapsedPaths.contains(rootPath)
	let settings = groupSettings[rootPath] ?? RepoGroupSettings()
	let effectiveMobileSubfolder = (settings.supportsIOS && settings.supportsAndroid)
		? settings.mobileSubfolderPath
		: ""
	let allRows = scanned.map { repo in
		RepositoryRowReducer.State(
			path: repo.path,
			name: repo.name,
			branchName: repo.branchName,
			isWorktree: repo.isWorktree,
			repositoryPath: rootPath,
			isFolderMissing: repo.isFolderMissing,
			supportsIOS: settings.supportsIOS,
			supportsMacOS: settings.supportsMacOS,
			supportsAndroid: settings.supportsAndroid,
			mobileSubfolderPath: effectiveMobileSubfolder,
			iosSubfolderPath: settings.iosSubfolderPath,
			supportsTuist: settings.supportsTuist,
			supportsXcodeGen: settings.supportsXcodeGen,
			ticketIdRegex: settings.ticketIdRegex,
			xcodeFilePreference: XcodeFilePreference(settings.xcodeFilePreference),
			supportsWeb: settings.supportsWeb,
			webIndexPath: settings.webIndexPath,
			defaultBranch: settings.defaultBranch,
			youtrackBaseURL: settings.youtrackBaseURL
		)
	}
	guard let header = allRows.first(where: { !$0.isWorktree }) else {
		return nil
	}

	let worktrees = sortRepositories(allRows.filter(\.isWorktree), sortMode: sortMode)
	return RepoGroupReducer.State(
		id: rootPath,
		isCollapsed: isCollapsed,
		header: header,
		worktrees: IdentifiedArrayOf(uniqueElements: worktrees),
		settings: settings
	)
}

/// Brings a group's rows in line with a scan, and returns the worktrees that lost their row to it.
/// A scan with no main repository in it (git failed) changes nothing.
private func mergeGroupRows(
	into state: inout RepositoryListReducer.State,
	rootPath: String,
	scanned: [ScannedRepository]
) -> [String] {
	guard let group = state.repositoryGroups[id: rootPath] else {
		return []
	}

	var currentByPath: [String: RepositoryRowReducer.State] = [group.header.path: group.header]
	for row in group.worktrees {
		currentByPath[row.path] = row
	}

	let rowSettings = state.groupSettings[rootPath] ?? RepoGroupSettings()
	let effectiveMobileSubfolder = (rowSettings.supportsIOS && rowSettings.supportsAndroid)
		? rowSettings.mobileSubfolderPath
		: ""

	var updated: [RepositoryRowReducer.State] = []
	for repo in scanned {
		if var existing = currentByPath[repo.path] {
			// Preserve cached data; update only git-derived fields
			existing.name = repo.name
			existing.isWorktree = repo.isWorktree
			existing.branchName = repo.branchName
			existing.isFolderMissing = repo.isFolderMissing
			existing.updatePullRequestMenu()
			updated.append(existing)
		}
		else {
			updated.append(RepositoryRowReducer.State(
				path: repo.path,
				name: repo.name,
				branchName: repo.branchName,
				isWorktree: repo.isWorktree,
				repositoryPath: rootPath,
				isFolderMissing: repo.isFolderMissing,
				supportsIOS: rowSettings.supportsIOS,
				supportsMacOS: rowSettings.supportsMacOS,
				supportsAndroid: rowSettings.supportsAndroid,
				mobileSubfolderPath: effectiveMobileSubfolder,
				iosSubfolderPath: rowSettings.iosSubfolderPath,
				supportsTuist: rowSettings.supportsTuist,
				supportsXcodeGen: rowSettings.supportsXcodeGen,
				ticketIdRegex: rowSettings.ticketIdRegex,
				xcodeFilePreference: XcodeFilePreference(rowSettings.xcodeFilePreference),
				supportsWeb: rowSettings.supportsWeb,
				webIndexPath: rowSettings.webIndexPath,
				defaultBranch: rowSettings.defaultBranch,
				youtrackBaseURL: rowSettings.youtrackBaseURL
			))
		}
	}

	guard let newHeader = updated.first(where: { !$0.isWorktree }) else {
		return []
	}

	// A worktree the app is deleting stays until its delete is done with it.
	let foundPaths = Set(updated.map(\.path))
	updated += group.worktrees.filter {
		!foundPaths.contains($0.path) && $0.deleteWorktreeButton.holdsRowAfterRemoval
	}

	let worktrees = sortRepositories(updated.filter(\.isWorktree), sortMode: state.sortMode)
	state.repositoryGroups[id: rootPath]?.header = newHeader
	state.repositoryGroups[id: rootPath]?.worktrees = IdentifiedArrayOf(uniqueElements: worktrees)

	let scannedPaths = Set(updated.map(\.path))
	return group.worktrees.map(\.path).filter { !scannedPaths.contains($0) }
}

// MARK: - Sorting

private func sortRepositories(
	_ repositories: [RepositoryRowReducer.State],
	sortMode: SortMode
) -> [RepositoryRowReducer.State] {
	repositories.sorted { r1, r2 in
		switch sortMode {
		case .state: sortByState(r1, r2)

		case .ticket:
			(r1.ticketId ?? "")
				.localizedCaseInsensitiveCompare(r2.ticketId ?? "") == .orderedDescending

		case .branch:
			(r1.branchName ?? "")
				.localizedCaseInsensitiveCompare(r2.branchName ?? "") == .orderedAscending
		}
	}
}

/// Orders rows by ``TicketStateSection`` — the same buckets the list draws headers for — then by
/// ticket id within a bucket.
private func sortByState(
	_ r1: RepositoryRowReducer.State,
	_ r2: RepositoryRowReducer.State
) -> Bool {
	let s1 = TicketStateSection(row: r1)
	let s2 = TicketStateSection(row: r2)
	if s1 != s2 {
		return s1 < s2
	}
	return (r1.ticketId ?? "").localizedCaseInsensitiveCompare(r2.ticketId ?? "") == .orderedDescending
}

private func applySettings(
	_ settings: RepoGroupSettings,
	to row: inout RepositoryRowReducer.State
) {
	let effectiveMobileSubfolder = (settings.supportsIOS && settings.supportsAndroid)
		? settings.mobileSubfolderPath
		: ""
	row.supportsIOS = settings.supportsIOS
	row.supportsMacOS = settings.supportsMacOS
	row.supportsAndroid = settings.supportsAndroid
	row.mobileSubfolderPath = effectiveMobileSubfolder
	row.iosSubfolderPath = settings.iosSubfolderPath
	row.supportsTuist = settings.supportsTuist
	row.supportsXcodeGen = settings.supportsXcodeGen
	row.ticketIdRegex = settings.ticketIdRegex
	row.youtrackBaseURL = settings.youtrackBaseURL
	let newTicketId = settings.ticketIdRegex.isEmpty
		? nil
		: GitBranchDetector.extractTicketId(from: row.branchName ?? row.name, pattern: settings.ticketIdRegex)
	row.ticketId = newTicketId
	row.ticketButton = newTicketId.flatMap { id in
		YouTrackURLBuilder.issueURL(baseURL: settings.youtrackBaseURL, ticketId: id)
			.map { TicketButtonReducer.State(ticketId: id, ticketURL: $0) }
	}
	row.shareButton.updateTicketURL(row.ticketButton?.ticketURL ?? "")
	row.tuistButton.iosSubfolderPath = settings.iosSubfolderPath
	row.xcodeGenButton.iosSubfolderPath = settings.iosSubfolderPath
	row.xcodeGenButton.xcodeFilePreference = XcodeFilePreference(settings.xcodeFilePreference)
	row.xcodeButton.iosSubfolderPath = settings.iosSubfolderPath
	row.xcodeButton.xcodeFilePreference = XcodeFilePreference(settings.xcodeFilePreference)
	row.androidStudioButton.mobileSubfolderPath = effectiveMobileSubfolder
	row.terminalButton.mobileSubfolderPath = effectiveMobileSubfolder
	row.claudeCodeButton.mobileSubfolderPath = effectiveMobileSubfolder
	if settings.supportsWeb, !settings.webIndexPath.isEmpty {
		row.webButton = .init(
			repositoryPath: row.path,
			webIndexPath: settings.webIndexPath
		)
	}
	else {
		row.webButton = nil
	}
	row.defaultBranch = settings.defaultBranch
	row.gitActionsMenu.setDefaultBranch(settings.defaultBranch)
}

/// A panel being shown again, with the tab memory the hidden one left behind.
private func reopenedTerminalLayout(in state: inout RepositoryListReducer.State) -> TerminalLayoutReducer.State {
	var layout = TerminalLayoutReducer.State()
	if let memory = state.hiddenTerminalTabMemory {
		layout.tabMemory = memory
		state.hiddenTerminalTabMemory = nil
	}
	return layout
}

/// Closes every tab of a worktree that is gone, and takes the panel to another repository's tab,
/// or shuts it when none is left. Dropping the sessions from state is what hangs their shells up
/// (`killSessions(notIn:)` in `RepositoryListView`).
private func closeTerminalSessions(
	ofRemovedWorktree worktreePath: String,
	in state: inout RepositoryListReducer.State
) {
	let toRemove = state.terminalSessions
		.filter { $0.repositoryPath == worktreePath }
		.map(\.id)
	for sessionId in toRemove {
		state.terminalSessions.remove(id: sessionId)
		state.terminalLayout?.forget(sessionId: sessionId, repositoryPath: worktreePath)
	}
	state.terminalLayout?.lastActiveSessionByRepo[worktreePath] = nil
	if state.terminalLayout?.activeRepositoryPath == worktreePath {
		if let next = mostRecentRemainingSession(in: state) {
			activateOtherRepository(next, in: &state)
		}
		else {
			state.terminalLayout = nil
		}
	}
}

/// The tab to show once the repository on screen has none left: the one the user was in most
/// recently, or the first one when none of the remaining tabs has been on screen yet.
private func mostRecentRemainingSession(in state: RepositoryListReducer.State) -> TerminalSession? {
	state.terminalLayout?.mostRecent(among: state.terminalSessions) ?? state.terminalSessions.first
}

/// Switch the panel to a session of a different repository after the active repository's last
/// tab went away. The toolbar buttons are copies of the row's state, so they have to be re-synced
/// too — `activate` alone left them pointing at the closed repository (the Xcode button kept
/// opening the old repository's project).
private func activateOtherRepository(
	_ session: TerminalSession,
	in state: inout RepositoryListReducer.State
) {
	state.terminalLayout?.activate(session)
	syncTerminalButtons(for: session.repositoryPath, in: &state)
}

private func syncTerminalButtons(for path: String, in state: inout RepositoryListReducer.State) {
	guard let rowState = findRowState(for: path, in: state) else {
		state.terminalLayout?.androidStudioButton = nil
		state.terminalLayout?.webButton = nil
		state.terminalLayout?.ticketButton = nil
		state.terminalLayout?.gitActionsMenu = nil
		return
	}
	state.terminalLayout?.androidStudioButton = rowState.supportsAndroid ? rowState.androidStudioButton : nil
	state.terminalLayout?.webButton = rowState.webButton
	state.terminalLayout?.ticketButton = rowState.ticketButton
	state.terminalLayout?.gitActionsMenu = rowState.gitActionsMenu
}

/// The terminal header's git menu is a copy of the row's state (see `syncTerminalButtons`),
/// synced only when a repo is opened or selected. The fields gating which menu items show
/// (remote branch, unpushed count, stash/discard flags, merge status) must be re-copied
/// whenever the row's status fetch lands, or the copy drifts from reality.
private func syncTerminalGitMenu(
	for path: String,
	in state: inout RepositoryListReducer.State
) -> EffectOf<RepositoryListReducer> {
	guard
		state.terminalLayout?.activeRepositoryPath == path,
		state.terminalLayout?.gitActionsMenu != nil,
		let rowState = findRowState(for: path, in: state)
	else {
		return .none
	}

	let rowMenu = rowState.gitActionsMenu
	state.terminalLayout?.gitActionsMenu?.setCurrentBranch(rowMenu.currentBranch)
	state.terminalLayout?.gitActionsMenu?.setOngoingOperation(rowMenu.ongoingOperation)
	state.terminalLayout?.gitActionsMenu?.hasRemoteBranch = rowMenu.hasRemoteBranch
	state.terminalLayout?.gitActionsMenu?.unpushedCommitsCount = rowMenu.unpushedCommitsCount
	state.terminalLayout?.gitActionsMenu?.stashButton.hasChanges = rowMenu.stashButton.hasChanges
	state.terminalLayout?.gitActionsMenu?.discardButton.hasTrackedChanges = rowMenu.discardButton.hasTrackedChanges
	state.terminalLayout?.gitActionsMenu?.discardButton.hasUntrackedFiles = rowMenu.discardButton.hasUntrackedFiles
	state.terminalLayout?.gitActionsMenu?.setDefaultBranch(rowMenu.defaultBranch)
	// The stash-list state is internal to the menu, so the copy re-checks it itself.
	return .send(.terminalLayout(.gitActionsMenu(.refresh)))
}

private func findRowState(
	for path: String,
	in state: RepositoryListReducer.State
) -> RepositoryRowReducer.State? {
	for group in state.repositoryGroups {
		if group.header.path == path { return group.header }
		if let wt = group.worktrees[id: path] { return wt }
	}
	return nil
}

private func refreshRow(
	for path: String,
	in state: RepositoryListReducer.State
) -> EffectOf<RepositoryListReducer> {
	sendToRow(.refresh, for: path, in: state)
}

private func sendToRow(
	_ action: RepositoryRowReducer.Action,
	for path: String,
	in state: RepositoryListReducer.State
) -> EffectOf<RepositoryListReducer> {
	for group in state.repositoryGroups {
		if group.header.path == path {
			return .send(.repositoryGroups(.element(id: group.id, action: .header(action))))
		}
		if group.worktrees[id: path] != nil {
			return .send(.repositoryGroups(.element(
				id: group.id,
				action: .worktrees(.element(id: path, action: action))
			)))
		}
	}
	return .none
}

private func groupId(
	containing path: String,
	in state: RepositoryListReducer.State
) -> String? {
	state.repositoryGroups.first { group in
		group.header.path == path || group.worktrees[id: path] != nil
	}?.id
}

private func groupSettings(
	for repositoryPath: String,
	in state: RepositoryListReducer.State
) -> RepoGroupSettings {
	for group in state.repositoryGroups {
		if group.header.path == repositoryPath || group.worktrees[id: repositoryPath] != nil {
			return state.groupSettings[group.id] ?? RepoGroupSettings()
		}
	}
	return RepoGroupSettings()
}

/// The group's own command when it has one, otherwise the global one — unless the group opted
/// out of the global command, in which case its tabs start idle.
private func startupCommand(
	for repoSettings: RepoGroupSettings,
	in state: RepositoryListReducer.State
) -> String {
	let own = repoSettings.terminalStartupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
	if !own.isEmpty { return own }
	return repoSettings.skipGlobalTerminalStartupCommand ? "" : state.terminalStartupCommand
}
