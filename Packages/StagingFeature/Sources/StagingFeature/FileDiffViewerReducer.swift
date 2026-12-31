import AppUI
import ComposableArchitecture
import DiffModelMapping
import Foundation
import GitCore

@Reducer
public struct FileDiffViewer: Sendable {
	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		/// The git model, kept so hunk actions can be resolved back to a patchable hunk.
		var fileDiff: GitCore.FileDiff?
		/// The same diff in AppUI's models, converted once here rather than on every render.
		var displayDiff: AppUI.FileDiff?
		/// Which version `displayDiff` shows. `fileIsStaged` is already the other one's while that loads.
		var displayIsStaged = false
		var fileId: String?
		var fileIsStaged: Bool?
		/// The diff's selected lines. Kept here rather than in the view, so a note is always about
		/// the lines shown as selected, also after the diff was loaded again.
		var selectedLineIds: Set<AppUI.DiffLine.ID> = []
		/// What a note about the selected lines is about; `nil` while none are selected.
		var noteLocation: DiffNote.Location?
		@Shared(.diffNotes)
		var notesByRepository: [String: DiffNotes]

		/// This repository's unsent notes.
		var notes: DiffNotes {
			notesByRepository[repositoryPath] ?? DiffNotes()
		}

		/// The typed note, `nil` when it is blank or there are no lines for it to be about.
		var draftNoteText: String? {
			let text = notes.draft.trimmingCharacters(in: .whitespacesAndNewlines)
			return noteLocation == nil || text.isEmpty ? nil : text
		}

		var sendableNoteCount: Int {
			notes.notes.count + (draftNoteText == nil ? 0 : 1)
		}

		/// Text was typed, but the lines it was about are not selected (any more).
		var isDraftWithoutLines: Bool {
			noteLocation == nil && !notes.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		}

		var canSendNotes: Bool {
			sendableNoteCount > 0 && !isDraftWithoutLines
		}

		var showsNotesBar: Bool {
			noteLocation != nil || !notes.notes.isEmpty || isDraftWithoutLines
		}

		init(repositoryPath: String) {
			self.repositoryPath = repositoryPath
		}

		func hunk(id: String) -> GitCore.DiffHunk? {
			fileDiff?.hunks.first { $0.id == id }
		}

		mutating func updateNotes(_ update: (inout DiffNotes) -> Void) {
			var updated = notes
			update(&updated)
			$notesByRepository.withLock { $0[repositoryPath] = updated == DiffNotes() ? nil : updated }
		}

		mutating func selectLines(_ ids: Set<AppUI.DiffLine.ID>) {
			selectedLineIds = ids
			noteLocation = displayDiff.flatMap {
				DiffNote.Location(diff: $0, selectedLineIds: ids, isStaged: displayIsStaged)
			}
		}

		/// Shows a newly loaded diff. When it is the same version of the same file again (a refresh, a
		/// staged or discarded hunk), the selection and the notes follow their lines to where they are now.
		mutating func show(_ diff: GitCore.FileDiff) {
			let earlier = displayDiff
			let new = diff.toAppUI()
			let isStaged = fileIsStaged ?? false
			let isSameVersion = displayIsStaged == isStaged
			fileDiff = diff
			displayDiff = new
			displayIsStaged = isStaged
			guard let earlier, isSameVersion, earlier.fileChange.id == new.fileChange.id else {
				// Lines clicked while the previous diff was still on screen.
				selectLines([])
				return
			}

			if !selectedLineIds.isEmpty {
				// All or none: what is typed may be about the very lines that are gone.
				let newIds = new.lineIds(selectedLineIds, from: earlier)
				selectLines(newIds.count == selectedLineIds.count ? newIds : [])
			}

			for note in notes.notes {
				let ids = note.location.lineIds
				// Only a note whose numbers were right until now can be followed; and one whose
				// lines are no longer in the diff (staged, say) keeps the numbers it had.
				guard DiffNote.Location(diff: earlier, selectedLineIds: ids, isStaged: isStaged) == note.location else {
					continue
				}

				let newIds = new.lineIds(ids, from: earlier)
				guard
					newIds.count == ids.count,
					let location = DiffNote.Location(diff: new, selectedLineIds: newIds, isStaged: isStaged),
					location != note.location
				else {
					continue
				}

				updateNotes { notes in
					if let index = notes.notes.firstIndex(where: { $0.id == note.id }) {
						notes.notes[index].location = location
					}
				}
			}
		}

		/// Drops the current file. Every caller must clear all these properties together, so the
		/// display diff cannot outlive the selection it belongs to.
		mutating func clearSelection() {
			fileId = nil
			fileIsStaged = nil
			fileDiff = nil
			displayDiff = nil
			displayIsStaged = false
			selectLines([])
		}
	}

	public enum Action {
		case load(FileChange, isStaged: Bool)
		case loadResponse(GitCore.FileDiff?)
		case stageHunk(hunkId: String)
		case unstageHunk(hunkId: String)
		case discardHunk(hunkId: String)
		case lineSelectionChanged(Set<AppUI.DiffLine.ID>)
		case noteDraftChanged(String)
		case addNoteTapped
		case removeNoteTapped(UUID)
		case sendNotesTapped
		case delegate(Delegate)

		@CasePathable
		public enum Delegate {
			case fileHasNoChanges(fileId: String, isStaged: Bool)
			case stageHunk(FileChange, GitCore.DiffHunk)
			case unstageHunk(FileChange, GitCore.DiffHunk)
			case discardHunk(FileChange, GitCore.DiffHunk)
			/// One line of text per note.
			case sendNotes([String])
		}
	}

	private nonisolated enum CancellableId: Hashable {
		case loadDiff
	}

	@Dependency(GitStagingClient.self)
	private var gitStagingClient

	@Dependency(\.uuid)
	private var uuid

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case let .load(file, isStaged):
				if file.id != state.fileId || isStaged != state.fileIsStaged {
					state.selectLines([])
				}
				state.fileId = file.id
				state.fileIsStaged = isStaged
				return .run { [path = state.repositoryPath] send in
					let diff = await gitStagingClient.fetchFileDiff(path, file, isStaged)
					await send(.loadResponse(diff))
				}
				.cancellable(id: CancellableId.loadDiff, cancelInFlight: true)

			case let .loadResponse(diff):
				guard let diff else {
					guard let fileId = state.fileId, let isStaged = state.fileIsStaged else {
						state.clearSelection()
						return .none
					}

					state.clearSelection()
					return .send(.delegate(.fileHasNoChanges(fileId: fileId, isStaged: isStaged)))
				}

				state.show(diff)
				return .none

			case let .stageHunk(hunkId):
				guard let file = state.fileDiff?.fileChange, let hunk = state.hunk(id: hunkId) else {
					return .none
				}

				return .send(.delegate(.stageHunk(file, hunk)))

			case let .unstageHunk(hunkId):
				guard let file = state.fileDiff?.fileChange, let hunk = state.hunk(id: hunkId) else {
					return .none
				}

				return .send(.delegate(.unstageHunk(file, hunk)))

			case let .discardHunk(hunkId):
				guard let file = state.fileDiff?.fileChange, let hunk = state.hunk(id: hunkId) else {
					return .none
				}

				return .send(.delegate(.discardHunk(file, hunk)))

			case let .lineSelectionChanged(ids):
				state.selectLines(ids)
				return .none

			case let .noteDraftChanged(draft):
				state.updateNotes { $0.draft = draft }
				return .none

			case .addNoteTapped:
				addDraftNote(to: &state)
				return .none

			case let .removeNoteTapped(id):
				state.updateNotes { $0.notes.removeAll { $0.id == id } }
				return .none

			case .sendNotesTapped:
				// ⌘↩ arrives whatever the button shows. A typed note without lines holds the others
				// back, or it would be left behind unseen; the bar says what it is waiting for.
				guard state.canSendNotes else {
					return .none
				}

				// The typed note joins the others first, so it is kept with them if Claude cannot
				// take them now. They are cleared once they are in its prompt.
				addDraftNote(to: &state)
				let messages = state.notes.notes.map(\.message)
				return messages.isEmpty ? .none : .send(.delegate(.sendNotes(messages)))

			case .delegate:
				return .none
			}
		}
	}

	private func addDraftNote(to state: inout State) {
		guard let location = state.noteLocation, let text = state.draftNoteText else {
			return
		}

		let note = DiffNote(id: uuid(), location: location, text: text)
		state.updateNotes {
			$0.notes.append(note)
			$0.draft = ""
		}
		state.selectLines([])
	}
}
