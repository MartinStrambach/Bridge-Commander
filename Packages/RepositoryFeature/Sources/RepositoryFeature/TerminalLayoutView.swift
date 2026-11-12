import ActionButtons
import AppSettings
import AppUI
import ComposableArchitecture
import SwiftUI
import TerminalFeature

struct TerminalLayoutView: View {
	@Bindable var store: StoreOf<TerminalLayoutReducer>

	/// Group stores rather than group values so every sidebar row observes its own state. Handing
	/// the rows down as values froze their counts: TCA's `IdentifiedArray` observation compares
	/// element ids, so a row's changed badge never invalidated this view. Materialised into an
	/// array by the parent, as a scoped store collection requires inside a lazy container.
	let repositoryGroups: [StoreOf<RepoGroupReducer>]
	/// The row opened in the panel, resolved by the parent — see `RepositoryListView.activeRowStore`.
	let activeRowStore: StoreOf<RepositoryRowReducer>?
	let sessions: IdentifiedArrayOf<TerminalSession>
	let terminalViewStore: TerminalViewStore
	let paneEvents: TerminalPaneEvents

	@Environment(\.uiFontScale) private var uiFontScale

	@AppStorage("terminalSidebar.showOnlyWithTerminals") private var showOnlyWithTerminals = false
	@AppStorage("terminalSidebar.automaticRuns") private var automaticRuns = AutomaticRunFilter.all
	/// Set by dragging the sidebar's trailing edge. Clamped where it is read as well as where it is
	/// written, since it comes back from user defaults.
	@AppStorage("terminalSidebar.width") private var sidebarWidth = Self.defaultSidebarWidth
	/// The width when the current drag began: the drag's translation is measured from its start,
	/// so it applies to that width rather than accumulating onto every intermediate one.
	@State private var sidebarDragStartWidth: Double?

	private static let defaultSidebarWidth: Double = 200
	/// The upper bound leaves the terminal 320 pt in the narrowest window the panel allows (800 pt,
	/// `RepositoryListView`'s `windowMinSize`).
	private static let sidebarWidthRange: ClosedRange<Double> = 160 ... 480

	/// Read off the group stores, so the caller observes the row it names.
	private func xcodeProjectPath(for repositoryPath: String) -> String? {
		for group in repositoryGroups {
			if group.header.path == repositoryPath {
				return group.header.xcodeButton.projectPath
			}
			if let row = group.worktrees[id: repositoryPath] {
				return row.xcodeButton.projectPath
			}
		}
		return nil
	}

	private func isMacOnly(_ repositoryPath: String) -> Bool {
		for group in repositoryGroups {
			if group.header.path == repositoryPath {
				return group.header.isMacOnly
			}
			if let row = group.worktrees[id: repositoryPath] {
				return row.isMacOnly
			}
		}
		return false
	}

	var body: some View {
		// Build a path → status map once so each sidebar row, the home row and the terminal
		// filter all do an O(1) lookup instead of scanning the whole sessions array.
		// Same reasoning as RepositoryListView.repositoryListView.
		let statusByPath = Dictionary(
			sessions.map { ($0.repositoryPath, $0.status) },
			uniquingKeysWith: { first, _ in first }
		)
		return HStack(spacing: 0) {
			sidebar(statusByPath: statusByPath)
				.frame(width: Self.clampedSidebarWidth(sidebarWidth))

			Divider()

			TerminalPanelView(
				store: store,
				activeRowStore: activeRowStore,
				xcodeProjectPath: xcodeProjectPath(for:),
				isMacOnly: isMacOnly,
				terminalViewStore: terminalViewStore,
				sessions: sessions,
				paneEvents: paneEvents,
				onRetry: { sessionId in
					terminalViewStore.killSession(sessionId: sessionId)
					store.send(.retryTab(sessionId: sessionId))
				},
				onNewTab: {
					store.send(.newTabRequested)
				},
				onSelectTab: { sessionId in
					store.send(.selectTab(sessionId: sessionId))
				},
				onKillTab: { sessionId in
					terminalViewStore.killSession(sessionId: sessionId)
					store.send(.killTab(sessionId: sessionId))
				}
			)
		}
		// Over the whole row rather than on the divider, so the panel beside it cannot cover the
		// part of the handle that reaches past the divider.
		.overlay(alignment: .leading) {
			sidebarResizeHandle
				.offset(x: Self.clampedSidebarWidth(sidebarWidth) - Self.sidebarResizeHandleWidth / 2)
		}
	}

	// MARK: - Sidebar Resizing

	/// Wider than the 1 pt divider it sits on, so the edge is easy to grab.
	private static let sidebarResizeHandleWidth: Double = 8

	private static func clampedSidebarWidth(_ width: Double) -> Double {
		min(max(width, sidebarWidthRange.lowerBound), sidebarWidthRange.upperBound)
	}

	private var sidebarResizeHandle: some View {
		Color.clear
			.frame(width: Self.sidebarResizeHandleWidth)
			.contentShape(Rectangle())
			.pointerStyle(.frameResize(position: .trailing))
			.gesture(
				// Global space: the handle moves with the width, so a translation measured in its
				// own space would shift under the pointer as it is dragged.
				DragGesture(minimumDistance: 1, coordinateSpace: .global)
					.onChanged { value in
						let start = sidebarDragStartWidth ?? Self.clampedSidebarWidth(sidebarWidth)
						sidebarDragStartWidth = start
						sidebarWidth = Self.clampedSidebarWidth(start + value.translation.width)
					}
					.onEnded { _ in
						sidebarDragStartWidth = nil
					}
			)
	}

	// MARK: - Sidebar

	private func filterButton(
		isOn: Bool,
		systemImage: String,
		color: Color,
		tooltip: String,
		action: @escaping () -> Void
	) -> some View {
		Button(action: action) {
			Image(systemName: systemImage)
				.scaledFont(.caption)
				.foregroundColor(isOn ? color : .secondary)
				.padding(8)
				.background(isOn ? Color.secondary.badgeFill : Color.secondary.softFill, in: RoundedRectangle(cornerRadius: CornerRadius.control))
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.help(tooltip)
		.accessibilityLabel(tooltip)
		.accessibilityAddTraits(isOn ? .isSelected : [])
	}

	private var automaticRunFilter: AutomaticRunFilter {
		automaticRuns.effective(activeTerminalsOnly: showOnlyWithTerminals)
	}

	private var isFiltered: Bool {
		showOnlyWithTerminals || automaticRunFilter != .all
	}

	/// The repositories the sidebar's filters let through, or nil when both are off. Counts a failed
	/// tab as a terminal, unlike the list's filter: the panel is where it is retried or closed.
	private func filteredPaths(statusByPath: [String: TerminalSessionStatus]) -> Set<String>? {
		switch automaticRunFilter {
		case .only:
			Set(sessions.filter { $0.automaticRun != nil }.map(\.repositoryPath))
		case .hidden:
			Set(sessions.withoutAutomaticRuns.map(\.repositoryPath))
		case .all:
			showOnlyWithTerminals ? Set(statusByPath.keys) : nil
		}
	}

	private func sidebar(statusByPath: [String: TerminalSessionStatus]) -> some View {
		let visiblePaths = filteredPaths(statusByPath: statusByPath)
		return VStack(spacing: 0) {
			HStack {
				Text("REPOSITORIES")
					.scaledFont(.caption2)
					.fontWeight(.semibold)
					.foregroundColor(.secondary)
				Spacer()
				filterButton(
					isOn: automaticRunFilter != .all,
					systemImage: AutomaticRunStyle.systemImage,
					color: AutomaticRunStyle.color,
					tooltip: automaticRunFilter.tooltip(activeTerminalsOnly: showOnlyWithTerminals),
					action: { automaticRuns = automaticRuns.next(activeTerminalsOnly: showOnlyWithTerminals) }
				)
				.automaticRunSlash(automaticRunFilter == .hidden, scale: uiFontScale)
				filterButton(
					isOn: showOnlyWithTerminals,
					systemImage: showOnlyWithTerminals ? "terminal.fill" : "terminal",
					color: .statusSuccess,
					tooltip: showOnlyWithTerminals ? "Showing only repos with active terminals" : "Show only repos with active terminals",
					action: { showOnlyWithTerminals.toggle() }
				)
			}
			.padding(.horizontal, 8)
			.padding(.top, 12)
			.padding(.bottom, 4)
			.windowTitleBarArea()

			ScrollView {
				LazyVStack(alignment: .leading, spacing: 2) {
					if automaticRunFilter != .all, visiblePaths?.isEmpty == true {
						Text(automaticRunFilter == .only ? "No tab was opened by an automatic run." : "Every tab was opened by an automatic run.")
							.scaledFont(.caption)
							.foregroundColor(.secondary)
							.padding(8)
					}
					if let status = statusByPath[NSHomeDirectory()], visiblePaths?.contains(NSHomeDirectory()) != false {
						homeSessionRow(status: status)
					}
					// Every group is walked and resolves the terminal filter against its own rows,
					// rather than the sidebar pre-building a filtered copy of the groups: that
					// copy was plain values, which is what went stale. Same shape as RepoGroupView.
					ForEach(repositoryGroups) { groupStore in
						sidebarGroup(groupStore, statusByPath: statusByPath, visiblePaths: visiblePaths)
					}
				}
				.padding(.vertical, 4)
			}

			Spacer()

			Divider()

			Button("← Show full list") {
				store.send(.hideTerminalMode)
			}
			.buttonStyle(.plain)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
			.padding(12)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.background(Color(NSColor.controlBackgroundColor))
		.background {
			Button("") { store.send(.hideTerminalMode) }
				.keyboardShortcut("§", modifiers: .command)
				.hidden()
		}
	}

	/// One group's label, header row and worktree rows, or nothing at all when the filters leave
	/// none of its rows.
	@ViewBuilder
	private func sidebarGroup(
		_ groupStore: StoreOf<RepoGroupReducer>,
		statusByPath: [String: TerminalSessionStatus],
		visiblePaths: Set<String>?
	) -> some View {
		let showsHeader = visiblePaths?.contains(groupStore.header.path) != false
		// Row ids are repository paths, so whether a worktree passes the filters is answerable from
		// the group's ids alone — no need to read any row's state to lay the group out.
		let hasVisibleWorktrees = groupStore.worktrees.ids.contains { visiblePaths?.contains($0) != false }

		if showsHeader || hasVisibleWorktrees {
			sidebarGroupLabel(rootPath: groupStore.id)
			if showsHeader {
				sidebarRow(for: groupStore.scope(\.header, action: \.header), statusByPath: statusByPath)
			}
			ForEach(Array(groupStore.scope(\.worktrees, action: \.worktrees))) { rowStore in
				if visiblePaths?.contains(rowStore.id) != false {
					sidebarRow(for: rowStore, statusByPath: statusByPath)
				}
			}
		}
	}

	private func sidebarGroupLabel(rootPath: String) -> some View {
		Text(URL(fileURLWithPath: rootPath).lastPathComponent)
			.scaledFont(.caption)
			.fontWeight(.medium)
			.foregroundColor(.secondary)
			.frame(maxWidth: .infinity, alignment: .leading)
			.padding(.horizontal, 8)
			.padding(.top, 12)
			.padding(.bottom, 4)
	}

	private func homeSessionRow(status: TerminalSessionStatus) -> some View {
		let isActive = store.activeRepositoryPath == NSHomeDirectory()
		let isInSplit = !isActive && isOnScreen(NSHomeDirectory())
		return Button {
			store.send(.selectRepo(repositoryPath: NSHomeDirectory()))
		} label: {
			HStack(spacing: 8) {
				TerminalStatusDotView(status: status, size: 12, showsActive: !isFiltered)
				VStack(alignment: .leading, spacing: 2) {
					Text("Home Directory")
						.scaledFont(.caption)
						.fontWeight(isActive ? .semibold : .regular)
						.foregroundColor(isActive || isInSplit ? .primary : .secondary)
						.lineLimit(1)
					Text("~")
						.scaledFont(.caption2)
						.foregroundColor(.secondary)
						.lineLimit(1)
				}
				Spacer()
			}
			.padding(.horizontal, 8)
			.padding(.vertical, 6)
			.background(isActive ? Color.selectionFill : isInSplit ? Color.accentColor.opacity(0.07) : Color.clear)
			.cornerRadius(CornerRadius.control)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.padding(.horizontal, 4)
		.contextMenu {
			Button("Open in Split", systemImage: "rectangle.split.2x1") {
				store.send(.openRepoInSplit(repositoryPath: NSHomeDirectory()))
			}
			.disabled(!canOpenInSplit(NSHomeDirectory()))
			.labelStyle(.titleAndIcon)
			Button("Kill Terminal", role: .destructive) {
				terminalViewStore.killAllSessions(for: NSHomeDirectory())
				store.send(.killRepo(repositoryPath: NSHomeDirectory()))
			}
		}
	}

	/// Whether one of the repository's terminals is in a pane on screen. Every such repository
	/// is highlighted in the sidebar, the one with the keyboard more strongly.
	private func isOnScreen(_ path: String) -> Bool {
		store.paneSessionIds.contains { sessions[id: $0]?.repositoryPath == path }
	}

	/// Whether a repository can go in a pane beside the ones on screen: there is one to go
	/// beside, room for another pane, and the repository is not on screen already — its tabs
	/// belong to the pane that shows it.
	private func canOpenInSplit(_ path: String) -> Bool {
		store.activeSessionId != nil
			&& store.paneSessionIds.count < TerminalTabs.maxPanes
			&& !isOnScreen(path)
	}

	private func sidebarRow(
		for rowStore: StoreOf<RepositoryRowReducer>,
		statusByPath: [String: TerminalSessionStatus]
	) -> some View {
		let path = rowStore.path
		return SidebarRepositoryRowView(
			store: rowStore,
			isActive: store.activeRepositoryPath == path,
			isInSplit: store.activeRepositoryPath != path && isOnScreen(path),
			sessionStatus: statusByPath[path],
			showsActiveDot: !isFiltered,
			onTap: {
				store.send(.selectRepo(repositoryPath: path))
			},
			onKill: {
				terminalViewStore.killAllSessions(for: path)
				store.send(.killRepo(repositoryPath: path))
			},
			onOpenInSplit: canOpenInSplit(path) ? { store.send(.openRepoInSplit(repositoryPath: path)) } : nil
		)
		.padding(.horizontal, 4)
	}

}
