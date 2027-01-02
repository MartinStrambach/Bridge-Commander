import AppSettings
import CloneRepositoryFeature
import ComposableArchitecture
import SwiftUI
import UniformTypeIdentifiers
import AppUI
import HomerFeature
import HomerUI
import SimulatorFeature
import TerminalFeature
import WorktreeRemovalFeature

// MARK: - Public entry point

public extension SharedReaderKey where Self == AppStorageKey<AppSection> {
	/// The main window's section on screen, remembered across launches.
	static var selectedAppSection: Self {
		appStorage("selectedAppSection")
	}
}

/// Public wrapper that self-initialises the stores. Used by BridgeCommanderApp.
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
public struct RootRepositoryView: View {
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

	private var store: StoreOf<RepositoryListReducer> {
		repositories.store
	}

	public init() {}

	public var body: some View {
		ZStack {
			RepositoryListView(
				store: store,
				sectionSwitcher: sectionSwitcher,
				terminalViewStore: repositories.terminalViewStore
			)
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
		.onChange(of: store.terminalLayout != nil) { _, isTerminalOpen in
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

/// A window's repository store and the terminal panes it pastes into, made together so the store's
/// `ClaudePaneClient` reaches this window's panes.
@MainActor
private struct RepositoriesWindow {
	/// Every pane's shell is told where the simulator MCP server listens and which session it is,
	/// so a `claude` started in it reaches the pane beside it (`ClaudeCodeRegistration`) and acts on
	/// its repository's device. It is also given the settings an automatic fix's Claude starts with
	/// (`ClaudeWakeUpClient`).
	let terminalViewStore: TerminalViewStore
	let store: StoreOf<RepositoryListReducer>

	init() {
		let terminalViewStore = TerminalViewStore(additionalEnvironment: { session in
			SimulatorMCPServer.shared.terminalEnvironment(sessionId: session.id, repositoryPath: session.repositoryPath)
				+ [ClaudeWakeUpClient.terminalEnvironment(sessionId: session.id)]
		})
		self.terminalViewStore = terminalViewStore
		self.store = Store(initialState: RepositoryListReducer.State()) {
			RepositoryListReducer()
		} withDependencies: {
			$0[ClaudePaneClient.self] = .live(terminalViewStore)
		}
	}
}

// MARK: - Internal view

@ViewAction(for: RepositoryListReducer.self)
struct RepositoryListView: View {
	@Bindable
	var store: StoreOf<RepositoryListReducer>
	/// Stands where the window title used to; see `RootRepositoryView`.
	let sectionSwitcher: AppSectionSwitcher

	let terminalViewStore: TerminalViewStore

	@FocusState
	private var isSearchFocused: Bool

	private var sortModeIcon: String {
		switch store.sortMode {
		case .state:
			"chart.bar.fill"
		case .ticket:
			"ticket.fill"
		case .branch:
			"line.horizontal.3"
		}
	}

	private var sortModeTooltip: String {
		switch store.sortMode {
		case .state:
			"Sorted by state (click to sort by ticket)"
		case .ticket:
			"Sorted by ticket (click to sort by branch)"
		case .branch:
			"Sorted by branch (click to sort by state)"
		}
	}

	var body: some View {
		ZStack {
			// Repository list — always in hierarchy so there's no cold-start layout cost
			// when the terminal panel is hidden. Fades out while the terminal is visible.
			repositoryContentView
				.opacity(store.terminalLayout != nil ? 0 : 1)
				// The terminal toolbar binds the same Xcode/Tuist/XcodeGen button stores as these rows.
				.environment(\.presentsButtonAlerts, store.terminalLayout == nil)

			// Terminal overlay — fades in/out on top with opacity only.
			// Avoids per-frame NSView frame repositioning that .move would cause on
			// the Metal-backed SwiftTerm views inside TerminalContainerRepresentable.
			terminalOverlayView
		}
		.windowMinSize(width: store.terminalLayout != nil ? 800 : 600, height: 400)
		.animation(.spring(duration: 0.3), value: store.terminalLayout != nil)
		.background {
			focusSearchShortcut
			NextWaitingTerminalShortcut(perform: showNextWaitingTerminal)
			// ⌘A hands off to the terminal panel (select-all) while it's open, and is
			// meaningless with no repositories — matches the toggle's own visibility.
			if store.terminalLayout == nil, !store.repositoryGroups.isEmpty {
				toggleActiveTerminalsShortcut
			}
			// ⌘⇧§ reopens the terminal panel on an existing session — the counterpart
			// to ⌘§ inside TerminalLayoutView, which closes it.
			if store.terminalLayout == nil {
				showTerminalsShortcut
				BackgroundTerminalStarter(
					sessions: BackgroundTerminalStarter.waiting(in: store.terminalSessions),
					terminalViewStore: terminalViewStore,
					events: paneEvents
				)
			}
		}
		.onAppear { send(.onAppear) }
		// Saved on both: quitting with the window open never takes it off screen, and closing the
		// window releases the panes — which hangs up their shells — long before any quit.
		.onDisappear {
			saveTerminalTabs()
			send(.onDisappear)
		}
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
			saveTerminalTabs()
		}
		// Returning to the app is when a permission granted in System Settings should take
		// effect. Nothing re-probes on refresh any more, so this is what clears the banners.
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
			send(.didBecomeActive)
		}
		.onAppActivityChange { send(.appActivityChanged(isActive: $0)) }
		.onChange(of: store.automaticTabCloseDelay) { _, _ in
			send(.automaticTabCloseDelayChanged)
		}
		.onChange(of: store.periodicRefreshInterval) { _, _ in
			send(.periodicRefreshIntervalChanged)
		}
		.onChange(of: store.groupSettings) { _, _ in
			send(.groupSettingsChanged)
		}
		// The reducer can drop a session without going through the buttons that kill panes
		// directly, as it does when a worktree is deleted. Whatever the reason, a session that
		// has left the state must hang up its shell rather than run on unseen.
		.onChange(of: store.terminalSessions.ids) { _, ids in
			terminalViewStore.killSessions(notIn: Set(ids))
		}
		.alert($store.scope(\.$alert, action: \.alert))
		.sheet(item: $store.scope(\.$mergedCleanup, action: \.mergedCleanup)) { cleanupStore in
			MergedWorktreeCleanupView(store: cleanupStore)
		}
		.sheet(item: $store.scope(\.$cloneRepository, action: \.cloneRepository)) { cloneStore in
			CloneRepositoryView(store: cloneStore)
		}
	}

	@ViewBuilder
	private var repositoryContentView: some View {
		VStack(spacing: 0) {
			headerView
			if store.showPermissionDialog {
				permissionWarningBanner
			}
			if store.showAccessibilityPermissionDialog {
				accessibilityPermissionWarningBanner
			}
			if store.repositoryGroups.isEmpty {
				emptyStateView
			}
			else {
				searchBarView
				repositoryListView
			}
		}
	}

	/// The row of the repository opened in the terminal panel, as a store so the panel's toolbar
	/// tracks its refreshes. Only the *identity* of the containing group is read out of the
	/// array here — which is all that TCA's `IdentifiedArray` observation reports, and all this
	/// lookup needs; the row's own fields are observed through the returned scope.
	private var activeRowStore: StoreOf<RepositoryRowReducer>? {
		guard let path = store.terminalLayout?.activeRepositoryPath else {
			return nil
		}

		for group in store.repositoryGroups {
			let isHeader = group.header.path == path
			guard isHeader || group.worktrees[id: path] != nil else {
				continue
			}

			guard
				let groupStore = store.scope(
					\.repositoryGroups[id: group.id],
					action: \.repositoryGroups[id: group.id]
				)
			else {
				return nil
			}

			if isHeader {
				return groupStore.scope(\.header, action: \.header)
			}
			return groupStore.scope(\.worktrees[id: path], action: \.worktrees[id: path])
		}
		// No row behind the path: the home-directory session is the one such case.
		return nil
	}

	/// What a pane reports, whether the panel shows it or it runs behind the list.
	private var paneEvents: TerminalPaneEvents {
		TerminalPaneEvents(
			onStatusChange: { sessionId, status, report in
				MainActor.assumeIsolated {
					_ = send(.terminalSessionStatusChanged(sessionId: sessionId, status: status, report: report))
				}
			},
			onNotification: { sessionId, notification in
				MainActor.assumeIsolated {
					_ = send(.terminalNotificationReceived(sessionId: sessionId, notification: notification))
				}
			},
			onTitleChange: { sessionId, title in
				MainActor.assumeIsolated {
					_ = send(.terminalSessionTitleChanged(sessionId: sessionId, title: title))
				}
			},
			onOpenFile: { sessionId, link in
				MainActor.assumeIsolated {
					_ = send(.terminalFileLinkClicked(sessionId: sessionId, link: link))
				}
			}
		)
	}

	@ViewBuilder
	private var terminalOverlayView: some View {
		if let terminalLayoutStore = store.scope(\.terminalLayout, action: \.terminalLayout) {
			TerminalLayoutView(
				store: terminalLayoutStore,
				// Eagerly materialised: the sidebar puts these in a LazyVStack, and a scoped
				// store collection must not be indexed from a lazy view's own render pass.
				repositoryGroups: Array(store.scope(\.repositoryGroups, action: \.repositoryGroups)),
				activeRowStore: activeRowStore,
				sessions: store.terminalSessions,
				terminalViewStore: terminalViewStore,
				paneEvents: paneEvents,
				waitingTerminalCount: store.waitingTerminalCount,
				onShowNextWaiting: { showNextWaitingTerminal() }
			)
			.transition(.opacity)
		}
	}

	/// False when no tab is waiting, or only the one on screen.
	@discardableResult
	private func showNextWaitingTerminal() -> Bool {
		guard store.nextWaitingTerminalId != nil else {
			return false
		}

		send(.nextWaitingTerminalRequested)
		return true
	}

	// MARK: - Header View

	private var headerView: some View {
		HStack(spacing: 12) {
			// Title and the list filter read as one unit, set apart from the action buttons.
			HStack(spacing: 12) {
				sectionSwitcher

				if !store.repositoryGroups.isEmpty {
					// Bound manually rather than with @Bindable: the flag is fileprivate(set) and
					// all mutation goes through the reducer, same as the search field below.
					Toggle(
						"Active terminals",
						isOn: Binding(
							get: { store.showsActiveTerminalsOnly },
							set: { send(.activeTerminalFilterChanged($0)) }
						)
					)
					.toggleStyle(.switch)
					.controlSize(.small)
					.padding(.horizontal, 12)
					.padding(.vertical, 6)
					.glassEffect(.regular, in: .capsule)
					.help("Show only repositories with an open terminal (⌘A)")
				}
			}

			HStack(spacing: 2) {
				HeaderButton(
					icon: "terminal",
					tooltip: "Open terminal in home directory (⌘T)",
					action: { send(.openHomeTerminalButtonTapped) }
				)
				// Only own ⌘T while the terminal panel is closed. When it's open, the
				// new-tab button in TerminalPanelView claims ⌘T instead. Both views stay
				// in the hierarchy (this one is just opacity-0), and an invisible view
				// keeps its keyboard shortcut — so without this gate both would register
				// ⌘T and SwiftUI would dispatch to either one non-deterministically.
				.commandShortcut("t", enabled: store.terminalLayout == nil)

				if !store.repositoryGroups.isEmpty {
					HeaderButton(
						icon: sortModeIcon,
						tooltip: sortModeTooltip,
						action: { send(.sortModeButtonTapped) }
					)

					// Only while there is something to filter on, and an icon rather than a switch like
					// the filter beside it: in a narrow window the header has little room to spare.
					let filter = store.automaticRunFilter.effective(activeTerminalsOnly: store.showsActiveTerminalsOnly)
					if filter != .all || !store.terminalSessions.automaticRunPaths.isEmpty {
						HeaderButton(
							icon: AutomaticRunStyle.systemImage,
							tooltip: filter.tooltip(activeTerminalsOnly: store.showsActiveTerminalsOnly),
							color: filter == .all ? .secondary : AutomaticRunStyle.color,
							action: { send(.automaticRunFilterTapped) }
						)
						.automaticRunSlash(filter == .hidden)
						.accessibilityAddTraits(filter == .all ? [] : .isSelected)
					}
				}
			}
			.headerButtonCapsule()

			Spacer()

			WaitingTerminalsButton(count: store.waitingTerminalCount) { showNextWaitingTerminal() }

			if !store.repositoryGroups.isEmpty {
				let repoCount = store.repositoryGroups.count
				Text("\(repoCount) \(repoCount == 1 ? "repository" : "repositories")")
					.scaledFont(.subheadline)
					.foregroundStyle(.secondary)
					.monospacedDigit()

				HStack(spacing: 2) {
					HeaderButton(
						icon: "arrow.clockwise",
						tooltip: "Refresh repository status (⌘R)",
						color: .blue,
						action: { send(.refreshButtonTapped) }
					)
					// Same handoff as ⌘T above: while the terminal panel is open,
					// ⌘R belongs to TerminalLayoutView and refreshes only the opened repo.
					.commandShortcut("r", enabled: store.terminalLayout == nil)
					.opacity(store.isScanning ? 0 : 1)
					.overlay {
						if store.isScanning {
							ProgressView()
								.scaleEffect(0.55)
						}
					}
					.disabled(store.isScanning)

					HeaderMenuButton(icon: "plus", tooltip: "Add or clone a repository") {
						PopUpMenuAction("Add Existing Repository…", systemImage: "folder.badge.plus", action: addRepository)
						PopUpMenuAction("Clone Repository…", systemImage: "square.and.arrow.down") {
							send(.cloneRepositoryButtonTapped)
						}
					}

					HeaderButton(
						icon: "xmark.circle.fill",
						tooltip: "Remove all repositories from the list",
						action: { send(.clearButtonTapped) }
					)
				}
				.headerButtonCapsule()
			}
		}
		.padding()
		.windowTitleBarArea()
	}

	// MARK: - Permission Warning Banner

	private var permissionWarningBanner: some View {
		BannerView(
			icon: "exclamationmark.triangle.fill",
			title: "Automation permission required",
			subtitle: "Some features may not work correctly.",
			actionLabel: "Open System Settings",
			onAction: { send(.openAutomationSettingsButtonTapped) },
			onDismiss: { send(.dismissPermissionWarningButtonTapped) }
		)
	}

	private var accessibilityPermissionWarningBanner: some View {
		BannerView(
			icon: "exclamationmark.triangle.fill",
			title: "Accessibility permission required",
			subtitle: "Opening terminal tabs requires accessibility access.",
			actionLabel: "Open System Settings",
			onAction: { send(.openAccessibilitySettingsButtonTapped) },
			onDismiss: { send(.dismissAccessibilityPermissionWarningButtonTapped) }
		)
	}

	// MARK: - Empty State View

	private var emptyStateView: some View {
		VStack(spacing: 20) {
			Image(systemName: "folder.badge.gearshape")
				.scaledFont(size: 44)
				.symbolRenderingMode(.hierarchical)
				.foregroundStyle(.secondary)

			VStack(spacing: 8) {
				Text("No Repositories")
					.scaledFont(.title3)
					.fontWeight(.medium)

				Text("Add or clone a Git repository to see its branch, worktrees and changes here")
					.scaledFont(.body)
					.foregroundColor(.secondary)
					.multilineTextAlignment(.center)
			}

			HStack(spacing: 12) {
				Button(action: addRepository) {
					Label("Add Repository", systemImage: "folder.badge.plus")
						.padding(.horizontal, 8)
				}
				.buttonStyle(.scaledBorderedProminent)

				Button {
					send(.cloneRepositoryButtonTapped)
				} label: {
					Label("Clone Repository…", systemImage: "square.and.arrow.down")
						.padding(.horizontal, 8)
				}
				.buttonStyle(.scaledBordered)
			}
			.controlSize(.large)
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.padding()
	}

	// MARK: - Search Bar

	/// ⌘F finds in the active terminal pane while the terminal panel is open, and focuses the
	/// filter field otherwise. One always-registered button decides at press time, rather than
	/// handing the shortcut to `TerminalPanelView` the way ⌘T and ⌘R are, so its registration never
	/// changes: on macOS 27 a shortcut that is inserted conditionally can stop being delivered (see
	/// `TerminalPanelView.refreshShortcut`), and this one is the list's only way into its filter.
	/// Before this, ⌘F with the panel open focused this opacity-0 list's field and swallowed the
	/// typing. The panel's other find shortcuts (⌘G, ⇧⌘G, ⌘E) live in `TerminalPanelView`.
	private var focusSearchShortcut: some View {
		Button("") {
			if let layout = store.terminalLayout {
				// Yielded while a sheet is up, like the panel's own shortcuts: the find bar
				// would open behind it.
				if layout.stagingDetail == nil, layout.gitGraph == nil, let sessionId = layout.activeSessionId {
					terminalViewStore.performFind(.show, sessionId: sessionId)
				}
			}
			else {
				isSearchFocused = true
			}
		}
		.keyboardShortcut("f", modifiers: .command)
		.hidden()
	}

	private var toggleActiveTerminalsShortcut: some View {
		Button("") { send(.activeTerminalFilterChanged(!store.showsActiveTerminalsOnly)) }
			.keyboardShortcut("a", modifiers: .command)
			.hidden()
	}

	private var showTerminalsShortcut: some View {
		Button("") { send(.showTerminalsRequested) }
			.keyboardShortcut("§", modifiers: [.command, .shift])
			.hidden()
	}

	private var searchBarView: some View {
		HStack(spacing: 6) {
			Image(systemName: "magnifyingglass")
				.foregroundStyle(.secondary)
			TextField(
				"Filter by branch name…",
				text: Binding(get: { store.searchText }, set: { send(.searchTextChanged($0)) })
			)
			.textFieldStyle(.plain)
			.focused($isSearchFocused)
			if !store.searchText.isEmpty {
				Button {
					send(.searchTextChanged(""))
				} label: {
					Image(systemName: "xmark.circle.fill")
						.foregroundStyle(.secondary)
						.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
			}
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 6)
		.background(Color.insetFill, in: RoundedRectangle(cornerRadius: CornerRadius.panel, style: .continuous))
		.overlay {
			RoundedRectangle(cornerRadius: CornerRadius.panel, style: .continuous)
				.strokeBorder(
					isSearchFocused ? Color.accentColor.opacity(0.7) : Color.hairline,
					lineWidth: isSearchFocused ? 1.5 : 1
				)
		}
		.animation(.easeOut(duration: 0.15), value: isSearchFocused)
		.padding(.horizontal, 16)
		.padding(.bottom, 6)
	}

	// MARK: - Repository List View

	@ViewBuilder
	private var repositoryListView: some View {
		// Build a path → status map once so each row does an O(1) lookup instead of
		// scanning the whole sessions array.
		let statusByPath = Dictionary(
			store.terminalSessions.map { ($0.repositoryPath, $0.status) },
			uniquingKeysWith: { first, _ in first }
		)
		let livePaths = store.state.filteredTerminalPaths

		// Checked per group rather than as `livePaths.isEmpty` so a live session that maps to no
		// row (e.g. the home-directory terminal) still counts as "nothing to show".
		if let livePaths,
			store.repositoryGroups.allSatisfy({
				$0.rowVisibility(query: store.searchText, livePaths: livePaths).isHidden
			})
		{
			let filter = store.automaticRunFilter.effective(activeTerminalsOnly: store.showsActiveTerminalsOnly)
			if filter == .only {
				EmptyStateView(
					title: "No Automatic Runs",
					systemImage: AutomaticRunStyle.systemImage,
					description: "No open tab was opened by an automatic run. Turn off the filter to see all repositories."
				)
			}
			else {
				EmptyStateView(
					title: "No Active Terminals",
					systemImage: "terminal",
					description: filter == .hidden
						? "Tabs opened by automatic runs are hidden. Show them with the wand, or turn off the Active terminals filter."
						: "Open a terminal in a repository, or turn off the Active terminals filter."
				)
			}
		}
		else {
			// Scope into the stored groups, not a filtered copy of them: each group resolves the filters
			// against its own rows (see RowVisibility), so a keystroke neither rebuilds group state nor
			// re-filters the whole list once per child-store read.
			List {
				ForEach(store.scope(\.repositoryGroups, action: \.repositoryGroups)) { groupStore in
					RepoGroupView(
						store: groupStore,
						statusByPath: statusByPath,
						searchText: store.searchText,
						livePaths: livePaths,
						sortMode: store.sortMode,
						// Repositories only: the header row is the repo, so a drag moves the
						// whole group with its worktrees. Worktrees stay under `sortMode`.
						onRepositoryDropped: { draggedPath in
							send(.repositoryGroupDropped(draggedPath: draggedPath, ontoPath: groupStore.id))
						}
					)
				}
			}
			.listStyle(.plain)
			// The rows are cards (`RowCard`) on the window background, not cells on a white table.
			.scrollContentBackground(.hidden)
			.onDrop(of: [UTType.folder], isTargeted: nil, perform: handleDrop)
		}
	}

	// MARK: - Terminal Tabs

	/// Records the open tabs for the next launch. The shells' directories and Claude conversations
	/// are read here because only the panes know them; the reducer writes the file before `send`
	/// returns — while Claude is still running, before quitting hangs it up.
	private func saveTerminalTabs() {
		send(.saveTerminalTabsRequested(panes: terminalViewStore.paneSnapshots()))
	}

	// MARK: - Repository Selection

	private func addRepository() {
		// The "+" menu runs its items inside a main actor task, and a modal panel run there holds up
		// all other main actor work (reducer effects, terminal callbacks) until it closes. A run loop
		// block does not; another `Task` or `DispatchQueue.main.async` would.
		RunLoop.main.perform {
			MainActor.assumeIsolated {
				chooseRepository()
			}
		}
	}

	private func chooseRepository() {
		let panel = NSOpenPanel()
		panel.canChooseFiles = false
		panel.canChooseDirectories = true
		panel.allowsMultipleSelection = false
		panel.message = "Select a Git repository"

		if panel.runModal() == .OK, let url = panel.url {
			send(.addRepository(url.path))
		}
	}

	// MARK: - Drag & Drop

	@discardableResult
	private func handleDrop(providers: [NSItemProvider]) -> Bool {
		for provider in providers {
			_ = provider.loadObject(ofClass: URL.self) { url, _ in
				if let url {
					Task { @MainActor in
						send(.addRepository(url.path))
					}
				}
			}
		}
		return true
	}

}

private extension View {
	/// Groups a run of `HeaderButton`s into one glass capsule.
	func headerButtonCapsule() -> some View {
		padding(3)
			.glassEffect(.regular, in: .capsule)
	}

	/// Applies a ⌘-modified keyboard shortcut only when `enabled`. Used to hand
	/// shortcuts off to the terminal panel while it's open, since an opacity-0
	/// view in the hierarchy would otherwise keep claiming the shortcut.
	@ViewBuilder
	func commandShortcut(_ key: KeyEquivalent, enabled: Bool) -> some View {
		if enabled {
			keyboardShortcut(key, modifiers: .command)
		}
		else {
			self
		}
	}
}

#Preview {
	RepositoryListView(
		store: Store(
			initialState: RepositoryListReducer.State(),
			reducer: {
				RepositoryListReducer()
			}
		),
		sectionSwitcher: AppSectionSwitcher(selection: .constant(.repositories)),
		terminalViewStore: TerminalViewStore()
	)
}
