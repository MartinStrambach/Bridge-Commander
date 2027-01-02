import AppUI
import ComposableArchitecture
import SwiftUI

/// Under the diff: the field for a note about the selected lines, and the notes and review
/// discussions waiting to be sent to the worktree's Claude. Empty while there is none of them.
///
/// It decides that itself: a parent reading the notes would rebuild the whole diff beside the bar
/// on every character typed.
struct DiffNotesBar: View {
	let store: StoreOf<FileDiffViewer>

	var body: some View {
		VStack(spacing: 0) {
			if store.showsNotesBar {
				Divider()
				bar
			}
		}
		// Not on the visible button: a shortcut that comes and goes with its view can stop firing
		// on macOS 27. The reducer decides whether there is anything to send.
		.background {
			Button("") { store.send(.sendNotesTapped) }
				.keyboardShortcut(.return, modifiers: .command)
				.hidden()
		}
	}

	private var bar: some View {
		VStack(alignment: .leading, spacing: 8) {
			if !store.notes.notes.isEmpty || !store.notes.discussions.isEmpty {
				ScrollView { noteRows }
					.scrollBounceBehavior(.basedOnSize)
					.frame(maxHeight: 120)
					// As tall as its notes, up to the limit; a scroll view alone takes all it can.
					.fixedSize(horizontal: false, vertical: true)
			}

			HStack(spacing: 8) {
				if store.noteLocation != nil || store.isDraftWithoutLines {
					if let location = store.noteLocation {
						Text("\(location.isOneLine ? "Line" : "Lines") \(location.lineDescription)")
							.scaledFont(.caption, design: .monospaced)
							.foregroundStyle(.secondary)
							.lineLimit(1)
							.truncationMode(.tail)
							.frame(maxWidth: 160, alignment: .leading)
							.fixedSize(horizontal: true, vertical: false)
							.help(location.description)
					}
					else {
						Text("Select this note's lines")
							.scaledFont(.caption)
							.foregroundStyle(Color.statusWarning)
							.help("The note is not about any lines. Select them in the diff, or clear the note.")
					}

					TextField(
						"Note for Claude about the selected lines",
						text: Binding(
							get: { store.notes.draft },
							set: { store.send(.noteDraftChanged($0)) }
						)
					)
					.textFieldStyle(.roundedBorder)
					.onSubmit { store.send(.addNoteTapped) }

					Button("Add Note") { store.send(.addNoteTapped) }
						.buttonStyle(.scaledBordered)
						.disabled(store.draftNoteText == nil)
						.help("Keep this note and send it together with others")
				}
				else {
					Text(store.notes.notes.isEmpty
						? "Select lines in the diff to add a note"
						: "Select lines in the diff to add another note")
						.scaledFont(.caption)
						.foregroundStyle(.secondary)
					Spacer()
				}

				Button(sendTitle) {
					store.send(.sendNotesTapped)
				}
				.buttonStyle(.scaledBorderedProminent)
				.disabled(!store.canSendNotes)
				.help("Paste into this worktree's Claude tab, without pressing Return (⌘↩)")
			}
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 8)
		.background(Color(nsColor: .windowBackgroundColor))
	}

	private var sendTitle: String {
		let notes = store.sendableNoteCount
		let discussions = store.notes.discussions.count
		return switch (notes, discussions) {
		case (...1, 0), (0, 1): "Send to Claude"
		case (_, 0): "Send \(notes) Notes to Claude"
		case (0, _): "Send \(discussions) Discussions to Claude"
		default: "Send \(notes + discussions) Items to Claude"
		}
	}

	private var noteRows: some View {
		VStack(alignment: .leading, spacing: 4) {
			ForEach(store.notes.notes) { note in
				row(
					place: "\((note.location.path as NSString).lastPathComponent):\(note.location.lineDescription)",
					placeHelp: note.location.description,
					text: note.text,
					removeTitle: "Remove note",
					onRemove: { store.send(.removeNoteTapped(note.id)) }
				)
			}
			ForEach(store.notes.discussions) { discussion in
				row(
					place: (discussion.reference as NSString).lastPathComponent,
					placeHelp: discussion.reference,
					text: "\(discussion.author): \(discussion.beginning)",
					removeTitle: "Do not send this discussion",
					onRemove: { store.send(.discussionChosen(discussion.id, false)) }
				)
			}
		}
	}

	private func row(
		place: String,
		placeHelp: String,
		text: String,
		removeTitle: String,
		onRemove: @escaping () -> Void
	) -> some View {
		HStack(spacing: 6) {
			Text(place)
				.scaledFont(.caption, design: .monospaced)
				.foregroundStyle(.secondary)
				.lineLimit(1)
				.help(placeHelp)
			Text(text)
				.scaledFont(.caption)
				.lineLimit(1)
				.help(text)
			Spacer()
			Button(action: onRemove) {
				Image(systemName: "xmark")
					.scaledFont(size: 9)
					.padding(3)
					.contentShape(Rectangle())
			}
			.buttonStyle(.borderless)
			.help(removeTitle)
			.accessibilityLabel(removeTitle)
		}
	}
}
