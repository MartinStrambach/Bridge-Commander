import AppUI
import ComposableArchitecture
import DiffModelMapping
import Foundation
import GitCore
import GitHosting

@Reducer
public struct FileDiffViewer: Sendable {
	@ObservableState
	public struct State: Equatable {
		struct LoadFailure: Equatable {
			let path: String
			let message: String
		}

		let repositoryPath: String
		/// The git model, kept so hunk actions can be resolved back to a patchable hunk.
		var fileDiff: GitCore.FileDiff?
		/// The same diff in AppUI's models, converted once here rather than on every render.
		var displayDiff: AppUI.FileDiff?
		/// Which version `displayDiff` shows. `fileVersion` is already the other one's while that loads.
		var displayVersion = DiffVersion.unstaged
		/// Why there is no diff of the selected file, although it has changes.
		var loadFailure: LoadFailure?
		var fileId: String?
		var fileVersion: DiffVersion?
		/// The diff's selected lines. Kept here rather than in the view, so a note is always about
		/// the lines shown as selected, also after the diff was loaded again.
		var selectedLineIds: Set<AppUI.DiffLine.ID> = []
		/// What a note about the selected lines is about; `nil` while none are selected.
		var noteLocation: DiffNote.Location?
		/// The PR's/MR's unresolved discussions, of every file.
		private(set) var discussions: [PlacedDiscussion] = []
		/// The ones about the file on screen. Only a whole branch's diff shows them.
		private(set) var displayDiscussions = DiffDiscussions()
		/// Kept beside the notes, not read from them: the view with the diff needs these, and would be
		/// rebuilt on every character typed if it read the notes.
		private(set) var chosenDiscussionIds: Set<ReviewDiscussion.ID> = []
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

		/// Notes and discussions.
		var sendableCount: Int {
			sendableNoteCount + notes.discussions.count
		}

		/// Text was typed, but the lines it was about are not selected (any more).
		var isDraftWithoutLines: Bool {
			noteLocation == nil && !notes.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		}

		var canSendNotes: Bool {
			sendableCount > 0 && !isDraftWithoutLines
		}

		var showsNotesBar: Bool {
			noteLocation != nil || !notes.notes.isEmpty || !notes.discussions.isEmpty || isDraftWithoutLines
		}

		init(repositoryPath: String) {
			self.repositoryPath = repositoryPath
			self.chosenDiscussionIds = Set(notes.discussions.map(\.id))
		}

		func hunk(id: String) -> GitCore.DiffHunk? {
			fileDiff?.hunks.first { $0.id == id }
		}

		mutating func updateNotes(_ update: (inout DiffNotes) -> Void) {
			var updated = notes
			update(&updated)
			$notesByRepository.withLock { $0[repositoryPath] = updated == DiffNotes() ? nil : updated }
			let chosen = Set(updated.discussions.map(\.id))
			if chosen != chosenDiscussionIds {
				chosenDiscussionIds = chosen
			}
		}

		mutating func showDiscussions(_ discussions: [PlacedDiscussion]) {
			self.discussions = discussions
			updateDisplayDiscussions()
			// One that is resolved by now needs no sending, and the lines of the others may have moved.
			let chosen = notes.discussions.compactMap { chosen in
				discussions.first { $0.id == chosen.id }.map(ChosenDiscussion.init)
			}
			if chosen != notes.discussions {
				updateNotes { $0.discussions = chosen }
			}
		}

		private mutating func updateDisplayDiscussions() {
			guard displayVersion.isBranch, let displayDiff, let file = fileDiff?.fileChange else {
				displayDiscussions = DiffDiscussions()
				return
			}
			displayDiscussions = discussions.display(in: displayDiff, of: file)
		}

		mutating func selectLines(_ ids: Set<AppUI.DiffLine.ID>) {
			selectedLineIds = ids
			noteLocation = displayDiff.flatMap {
				DiffNote.Location(diff: $0, selectedLineIds: ids, isStaged: displayVersion == .staged)
			}
		}

		/// Shows a newly loaded diff. When it is the same version of the same file again (a refresh, a
		/// staged or discarded hunk), the selection and the notes follow their lines to where they are now.
		mutating func show(_ diff: GitCore.FileDiff) {
			let earlier = displayDiff
			let new = diff.toAppUI()
			let version = fileVersion ?? .unstaged
			let isStaged = version == .staged
			let isSameVersion = displayVersion.isSameKind(as: version)
			fileDiff = diff
			displayDiff = new
			displayVersion = version
			loadFailure = nil
			updateDisplayDiscussions()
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

		/// Keeps the file selected, so the next refresh tries again, but leaves no older diff on screen.
		mutating func showFailure(_ failure: GitFileDiffFailure, path: String) {
			fileDiff = nil
			displayDiff = nil
			loadFailure = LoadFailure(path: path, message: failure.message)
			updateDisplayDiscussions()
			selectLines([])
		}

		/// Drops the current file. Every caller must clear all these properties together, so the
		/// display diff cannot outlive the selection it belongs to.
		mutating func clearSelection() {
			fileId = nil
			fileVersion = nil
			fileDiff = nil
			displayDiff = nil
			displayVersion = .unstaged
			loadFailure = nil
			updateDisplayDiscussions()
			selectLines([])
		}
	}

	public enum Action {
		case load(FileChange, DiffVersion)
		/// Names the file and version that were asked for.
		case loadResponse(Result<GitCore.FileDiff?, GitFileDiffFailure>, file: FileChange, version: DiffVersion)
		case stageHunk(hunkId: String)
		case unstageHunk(hunkId: String)
		case discardHunk(hunkId: String)
		case lineSelectionChanged(Set<AppUI.DiffLine.ID>)
		case noteDraftChanged(String)
		case addNoteTapped
		case removeNoteTapped(UUID)
		case discussionChosen(ReviewDiscussion.ID, Bool)
		case sendNotesTapped
		case delegate(Delegate)

		@CasePathable
		public enum Delegate {
			case fileHasNoChanges(fileId: String, version: DiffVersion)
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

	@Dependency(GitBranchReviewClient.self)
	private var gitBranchReviewClient

	@Dependency(\.uuid)
	private var uuid

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case let .load(file, version):
				if file.id != state.fileId || state.fileVersion?.isSameKind(as: version) != true {
					state.selectLines([])
				}
				state.fileId = file.id
				state.fileVersion = version
				return .run { [path = state.repositoryPath] send in
					let result: Result<GitCore.FileDiff?, GitFileDiffFailure> = switch version {
					case .staged,
					     .unstaged:
						await .success(gitStagingClient.fetchFileDiff(path, file, version == .staged))
					case let .branch(mergeBase):
						await gitBranchReviewClient.fetchFileDiff(path, file, mergeBase)
					}
					await send(.loadResponse(result, file: file, version: version))
				}
				.cancellable(id: CancellableId.loadDiff, cancelInFlight: true)

			case let .loadResponse(result, file, version):
				// Nothing waits for it any more when the selection was cleared meanwhile.
				guard file.id == state.fileId, version == state.fileVersion else {
					return .none
				}

				switch result {
				case let .success(diff?):
					state.show(diff)
					return .none

				case .success(nil):
					state.clearSelection()
					return .send(.delegate(.fileHasNoChanges(fileId: file.id, version: version)))

				case let .failure(failure):
					state.showFailure(failure, path: file.path)
					return .none
				}

			// A branch's diff holds commits too, so none of its hunks can be staged or discarded.
			case .stageHunk where state.displayVersion.isBranch,
			     .unstageHunk where state.displayVersion.isBranch,
			     .discardHunk where state.displayVersion.isBranch:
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

			case let .discussionChosen(id, isChosen):
				let discussion = isChosen ? state.discussions.first { $0.id == id } : nil
				state.updateNotes {
					$0.discussions.removeAll { $0.id == id }
					$0.discussions += discussion.map { [ChosenDiscussion($0)] } ?? []
				}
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
				let messages = state.notes.messages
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
