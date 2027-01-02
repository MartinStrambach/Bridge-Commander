import AppKit
import AppUI
import ComposableArchitecture
import DiffModelMapping
import GitCore
import SwiftUI

struct FileChangeListView: View {
	@Bindable
	var store: StoreOf<FileChangeList>

	@FocusState
	private var isListFocused: Bool

	var body: some View {
		VStack(spacing: 0) {
			SectionHeader(
				title: store.listType.title,
				count: store.files.count,
				actionTitle: store.listType.toggleAllTitle,
				action: { store.send(.toggleAllTapped) }
			)
			Divider()

			if store.isLoading {
				ProgressView()
					.frame(maxWidth: .infinity, maxHeight: .infinity)
			}
			else if store.files.isEmpty {
				store.listType.emptyState
			}
			else {
				ScrollViewReader { proxy in
					List(
						selection: Binding(
							get: { store.selectedFileIds },
							set: { store.send(.updateSelection($0)) }
						)
					) {
						ForEach(store.files) { file in
							row(for: file)
								.tag(file.id)
								.background(
									ClickCatcher(
										onClick: { isListFocused = true },
										onDoubleClick: {
											store.send(.updateSelection([file.id]))
											store.send(.openInIDE(file))
										}
									)
								)
						}
					}
					// A single list-level context menu driven by the current selection.
					// Per-row `.contextMenu` is intentionally avoided: ⌘A is dispatched through
					// `NSMenu performKeyEquivalent:`, which forces AppKit to build every row's
					// menu, turning select-all into O(rows^2) work and freezing the app.
					.contextMenu(forSelectionType: FileChange.ID.self) { ids in
						contextMenu(forSelection: ids)
					}
					.listStyle(.plain)
					.focused($isListFocused)
					// Clicking a row does not make the list first responder on macOS 27, so focus is
					// claimed explicitly: on a click (see `ClickCatcher`), when the list opens with a
					// file already auto-selected, and whenever the selection changes — which also
					// carries focus across when staging a file moves the selection into the other list.
					.onAppear {
						if !store.selectedFileIds.isEmpty {
							isListFocused = true
						}
					}
					.onChange(of: store.selectedFileIds) { _, ids in
						if !ids.isEmpty {
							isListFocused = true
						}
						// ↑/↓ move the selection in the reducer, not in the table, so the table never
						// scrolls it into view by itself. A single selected file is scrolled to with no
						// anchor, which moves the list only when the row is out of view (a click or a
						// file already on screen does not scroll). Multi-selections are left alone: the
						// table already follows ⇧-extension, and ⌘A should not jump anywhere.
						if ids.count == 1, let id = ids.first {
							proxy.scrollTo(id)
						}
					}
					// ↑/↓ are handled here rather than left to the native table: on macOS 27 they
					// neither moved the selection nor wrote it back through `selection`. ⇧ is left
					// to the table so extending the selection keeps working.
					.onKeyPress(keys: [.upArrow, .downArrow]) { press in
						guard press.modifiers.isDisjoint(with: [.shift, .command, .option]) else {
							return .ignored
						}

						store.send(.moveSelection(by: press.key == .upArrow ? -1 : 1))
						return .handled
					}
					.onKeyPress(.space) {
						// Left to beep, as there is nothing to stage here.
						guard !store.isReadOnly else {
							return .ignored
						}

						store.send(.spaceKeyPressed)
						return .handled
					}
					.onReturnPress {
						if let file = store.files.first(where: { store.selectedFileIds.contains($0.id) }) {
							store.send(.openInIDE(file))
						}
					}
					.alert($store.scope(\.$alert, action: \.alert))
				}
			}
		}
	}

	@ViewBuilder
	private func row(for file: FileChange) -> some View {
		if store.isReadOnly {
			FileChangeRow(file: file.toAppUI(), discussionCount: store.discussionCounts[file.id] ?? 0)
		}
		else {
			FileChangeRow(
				file: file.toAppUI(),
				isStaged: store.listType == .staged,
				onToggle: { store.send(.toggleTapped(file)) }
			)
		}
	}

	// Built lazily by AppKit only when a context menu is actually requested
	// (right-click), so the O(n) filtering here runs once per interaction — never
	// per row and never during ⌘A select-all.
	@ViewBuilder
	private func contextMenu(forSelection ids: Set<FileChange.ID>) -> some View {
		if ids.count > 1 {
			let selectedFiles = store.files.filter { ids.contains($0.id) }

			switch store.listType {
			case .branch:
				EmptyView()

			case .staged:
				Button("Unstage All Selected (\(ids.count) files)") {
					store.send(.toggleSelectedTapped)
				}

			case .unstaged:
				let allTracked = selectedFiles.allSatisfy { $0.status != .untracked }
				let allUntracked = selectedFiles.allSatisfy { $0.status == .untracked }

				Button("Stage All Selected (\(ids.count) files)") {
					store.send(.toggleSelectedTapped)
				}
				if allTracked {
					Button("Discard All Selected Changes", role: .destructive) {
						store.send(.delegate(.discardChanges(selectedFiles)))
					}
				}
				if allUntracked {
					Button("Delete All Selected Files", role: .destructive) {
						store.send(.delegate(.deleteUntracked(selectedFiles)))
					}
				}
			}
			Button("Reveal in Finder (\(ids.count) files)") {
				openInFinder(selectedFiles)
			}
		}
		else if
			let id = ids.first,
			let file = store.files.first(where: { $0.id == id }) {
			Button("Open in IDE") { store.send(.openInIDE(file)) }
			Button("Reveal in Finder") { openInFinder([file]) }
			Button("Copy File Name") {
				NSPasteboard.general.clearContents()
				NSPasteboard.general.setString(file.fileName, forType: .string)
			}

			switch store.listType {
			case .branch:
				EmptyView()

			case .staged:
				Button("Unstage") { store.send(.delegate(.toggleAll([file]))) }

			case .unstaged:
				Button("Stage") { store.send(.delegate(.toggleAll([file]))) }

				if file.status == .untracked {
					Button("Delete File", role: .destructive) {
						store.send(.delegate(.deleteUntracked([file])))
					}
				}
				else if file.status == .conflicted {
					Button("Delete File", role: .destructive) {
						store.send(.delegate(.deleteConflicted([file])))
					}
				}
				else {
					Button("Discard Changes", role: .destructive) {
						store.send(.delegate(.discardChanges([file])))
					}
				}
			}
		}
	}

	private func openInFinder(_ files: [FileChange]) {
		let urls = files.map { file in
			URL(fileURLWithPath: store.repositoryPath).appendingPathComponent(file.path)
		}
		NSWorkspace.shared.activateFileViewerSelecting(urls)
	}
}

private extension FileChangeList.ListType {
	var title: String {
		switch self {
		case .staged: "Staged Changes"
		case .unstaged: "Unstaged Changes"
		case .branch: "Changed Files"
		}
	}

	/// `nil` for a list whose files cannot be staged or unstaged.
	var toggleAllTitle: String? {
		switch self {
		case .staged: "Unstage All"
		case .unstaged: "Stage All"
		case .branch: nil
		}
	}

	@MainActor
	var emptyState: EmptyStateView {
		switch self {
		case .staged:
			EmptyStateView(
				title: "No Staged Changes",
				systemImage: "tray",
				description: "Files you stage will appear here"
			)
		case .unstaged:
			EmptyStateView(
				title: "No Unstaged Changes",
				systemImage: "checkmark.circle",
				description: "Your working directory is clean"
			)
		case .branch:
			EmptyStateView(
				title: "No Changes",
				systemImage: "checkmark.circle",
				description: "The files are as they were where this branch left its base branch"
			)
		}
	}
}

private struct ClickCatcher: NSViewRepresentable {
	let onClick: () -> Void
	let onDoubleClick: () -> Void

	func makeNSView(context: Context) -> ClickCatcherView {
		ClickCatcherView(onClick: onClick, onDoubleClick: onDoubleClick)
	}

	func updateNSView(_ nsView: ClickCatcherView, context: Context) {
		nsView.onClick = onClick
		nsView.onDoubleClick = onDoubleClick
	}
}

private final class ClickCatcherView: NSView {
	var onClick: (() -> Void)?
	var onDoubleClick: (() -> Void)?

	private var monitor: Any?

	init(onClick: @escaping () -> Void, onDoubleClick: @escaping () -> Void) {
		self.onClick = onClick
		self.onDoubleClick = onDoubleClick
		super.init(frame: .zero)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError()
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if let monitor {
			NSEvent.removeMonitor(monitor)
			self.monitor = nil
		}
		guard window != nil else {
			return
		}

		monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
			guard
				let self,
				event.window === self.window,
				bounds.contains(convert(event.locationInWindow, from: nil))
			else {
				return event
			}

			onClick?()
			if event.clickCount == 2 {
				onDoubleClick?()
			}
			return event
		}
	}

}
