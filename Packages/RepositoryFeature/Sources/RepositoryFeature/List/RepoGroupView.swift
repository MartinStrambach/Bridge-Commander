import AppSettings
import ComposableArchitecture
import SwiftUI
import TerminalFeature

struct RepoGroupView: View {
	@Bindable var store: StoreOf<RepoGroupReducer>

	/// Terminal session status keyed by repository path. O(1) lookup per row, built once by the parent.
	let statusByPath: [String: TerminalSessionStatus]

	/// Active branch-name query. Empty shows every row.
	var searchText: String = ""

	/// Repository paths with a live terminal session, or `nil` when the active-terminal filter is
	/// off. Built once by the parent.
	var livePaths: Set<String>?

	/// The list's active sort. Decides what the worktree rows are split under: state headers, ticket
	/// headers, or nothing.
	var sortMode: SortMode = .state

	/// Another repository was dropped on this group's header — it takes this group's place.
	/// The dragged repository's path is passed through; `nil` makes the header undraggable.
	var onRepositoryDropped: ((String) -> Void)?

	/// Whether a dragged repository is currently over this group's header, which draws the
	/// insertion line. Local to the view: nothing outside it reads a hover.
	@State
	private var isDropTargeted = false

	// Every row is a card (`RowCardBackground`) inset from the list's edges; worktrees sit indented
	// under their repository's card, and groups are spaced apart by the header's top inset.
	private static let headerInsets = EdgeInsets(top: 10, leading: 12, bottom: 3, trailing: 12)
	private static let sectionHeaderInsets = EdgeInsets(top: 6, leading: 34, bottom: 2, trailing: 12)
	private static let worktreeInsets = EdgeInsets(top: 3, leading: 32, bottom: 3, trailing: 12)

	var body: some View {
		let isExpanded = Binding(
			get: { !store.isCollapsed },
			set: { newValue in
				if newValue != !store.isCollapsed {
					store.send(.toggleCollapse)
				}
			}
		)
		// Resolved here rather than by the parent so a keystroke invalidates each group's own body
		// instead of the whole list's.
		let visibility = store.state.rowVisibility(query: searchText, livePaths: livePaths)
		let hasVisibleWorktrees = store.worktrees.contains { visibility.includesWorktree(id: $0.id) }
		// Resolved alongside `visibility` for the same reason: only this group's rows are read, so a
		// header appearing or moving invalidates one group's body rather than the whole list's.
		let sectionHeaders = store.state.sectionHeaders(sortMode: sortMode, visibility: visibility)

		if !visibility.isHidden {
			Section(isExpanded: isExpanded) {
				ForEach(store.scope(\.worktrees, action: \.worktrees)) { rowStore in
					if visibility.includesWorktree(id: rowStore.id) {
						if let sectionHeader = sectionHeaders[rowStore.id] {
							RowSectionHeaderView(header: sectionHeader)
								.listRowInsets(Self.sectionHeaderInsets)
								.listRowSeparator(.hidden)
						}
						RepositoryRowView(
							store: rowStore,
							terminalSessionStatus: statusByPath[rowStore.path]
						)
						.listRowInsets(Self.worktreeInsets)
						.listRowSeparator(.hidden)
					}
				}
			} header: {
				RepositoryRowView(
					store: store.scope(\.header, action: \.header),
					terminalSessionStatus: statusByPath[store.header.path],
					isGroupCollapsed: store.isCollapsed,
					onToggleCollapse: hasVisibleWorktrees
						? { isExpanded.wrappedValue = !isExpanded.wrappedValue } : nil,
					onRemove: { store.send(.remove) },
					worktreeCount: store.worktrees.count,
					mergedWorktreeCount: store.state.mergedWorktreeCount,
					onCleanUpMerged: { store.send(.cleanUpMergedTapped) }
				)
				.reorderable(
					payload: store.id,
					isEnabled: onRepositoryDropped != nil,
					isTargeted: $isDropTargeted,
					insertionEdge: .top,
					onDrop: { onRepositoryDropped?($0) }
				)
				.listRowInsets(Self.headerInsets)
			}
			.listSectionSeparator(.hidden)
		}
	}
}

#Preview {
	let mainRow = RepositoryRowReducer.State(
		path: "/projects/myapp",
		name: "myapp",
		branchName: "main",
		isWorktree: false
	)
	let worktreeRow = RepositoryRowReducer.State(
		path: "/worktrees/myapp-feature",
		name: "myapp-feature",
		branchName: "MOB-123_feature",
		isWorktree: true
	)
	List {
		RepoGroupView(
			store: Store(
				initialState: RepoGroupReducer.State(
					id: "/projects/myapp",
					isCollapsed: false,
					header: mainRow,
					worktrees: IdentifiedArrayOf(uniqueElements: [worktreeRow]),
					settings: RepoGroupSettings()
				),
				reducer: { RepoGroupReducer() }
			),
			statusByPath: [:]
		)
	}
	.listStyle(.plain)
}
