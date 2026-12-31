import AppUI
import ComposableArchitecture
import DiffModelMapping
import Foundation
import GitCore
import Testing
@testable import StagingFeature

// A note about selected diff lines ends up in Claude's prompt as one line of text. The line numbers
// are the part Claude acts on, so what each kind of selection turns into is pinned down here.
@Suite("Diff note text")
struct DiffNoteTextTests {
	/// Old lines 10-12, new lines 10-13: context, removed, two added, context; then a second hunk.
	private let diff = AppUI.FileDiff(
		fileChange: AppUI.FileChange(id: "App.swift", path: "Sources/App.swift", status: .modified),
		hunks: [
			AppUI.DiffHunk(id: "a", header: "a", lines: [
				line("a:0", .context, old: 10, new: 10),
				line("a:1", .deletion, old: 11, new: nil),
				line("a:2", .addition, old: nil, new: 11),
				line("a:3", .addition, old: nil, new: 12),
				line("a:4", .context, old: 12, new: 13),
			]),
			AppUI.DiffHunk(id: "b", header: "b", lines: [
				line("b:0", .addition, old: nil, new: 40),
			]),
		],
		isBinary: false
	)

	private static func line(_ id: String, _ type: AppUI.DiffLine.LineType, old: Int?, new: Int?) -> AppUI.DiffLine {
		AppUI.DiffLine(id: id, rawLine: "", type: type, content: "", oldLineNumber: old, newLineNumber: new)
	}

	private func message(_ ids: Set<String>, isStaged: Bool = false, text: String = "handle the nil case here") -> String? {
		DiffNote.Location(diff: diff, selectedLineIds: ids, isStaged: isStaged)
			.map { DiffNote(id: UUID(), location: $0, text: text).message }
	}

	@Test("a note names the file and the lines, as one range when they touch", arguments: [
		(["a:2"], "11"),
		(["a:2", "a:3", "a:4"], "11-13"),
		(["a:0", "a:3", "b:0"], "10,12,40"),
		// A removed line among kept ones has no number in the file as it is now.
		(["a:0", "a:1", "a:2"], "10-11"),
	] as [(Set<String>, String)])
	func namesFileAndLines(ids: Set<String>, lines: String) {
		#expect(message(ids) == "- Sources/App.swift:\(lines): handle the nil case here")
	}

	@Test("removed lines alone are numbered as before the change, and say so")
	func removedLinesUseOldNumbers() {
		#expect(message(["a:1"], text: "why?") == "- Sources/App.swift:11 (removed, numbered as before the change): why?")
	}

	@Test("a note on the staged version says so")
	func stagedIsMarked() {
		#expect(message(["a:2"], isStaged: true, text: "why?") == "- Sources/App.swift:11 (staged): why?")
	}

	@Test("a selection that is not in the diff has no location")
	func unknownLines() {
		#expect(message([]) == nil)
		#expect(message(["gone:3"]) == nil)
	}

	/// The message about the lines of a hunk of `(type, code)`, all of them selected.
	private func message(about lines: [(AppUI.DiffLine.LineType, String)]) -> String? {
		let lines = lines.enumerated().map { index, line in
			AppUI.DiffLine(
				id: "q:\(index)",
				rawLine: line.1,
				type: line.0,
				content: line.1,
				oldLineNumber: line.0 == .addition ? nil : index + 1,
				newLineNumber: line.0 == .deletion ? nil : index + 1
			)
		}
		let diff = AppUI.FileDiff(
			fileChange: AppUI.FileChange(id: "A.swift", path: "A.swift", status: .modified),
			hunks: [AppUI.DiffHunk(id: "q", header: "q", lines: lines)],
			isBinary: false
		)
		return DiffNote.Location(diff: diff, selectedLineIds: Set(lines.map(\.id)), isStaged: false)
			.map { DiffNote(id: UUID(), location: $0, text: "why?").message }
	}

	@Test("a note quotes the first selected line that says something")
	func quotesFirstTellingLine() {
		#expect(message(about: [(.context, ""), (.context, "\t}"), (.addition, "\t\tlet a =\t1\r"), (.addition, "let b = 2")])
			== "- A.swift:1-4, at \"let a = 1\": why?")
		#expect(message(about: [(.addition, "}"), (.addition, "")]) == "- A.swift:1-2: why?")
	}

	@Test("a removed line is quoted only when the numbers are its own")
	func quotesRemovedLineOnlyAlone() {
		#expect(message(about: [(.deletion, "old()"), (.addition, "new()")]) == "- A.swift:2, at \"new()\": why?")
		#expect(message(about: [(.deletion, "old()")])
			== "- A.swift:1 (removed, numbered as before the change), at \"old()\": why?")
	}

	@Test("a long line is cut, so the note can still be checked in the prompt")
	func shortensQuote() {
		let fits = String(repeating: "x", count: 60)
		#expect(message(about: [(.addition, fits)]) == "- A.swift:1, at \"\(fits)\": why?")
		#expect(message(about: [(.addition, fits + "y")]) == "- A.swift:1, at \"\(fits)…\": why?")
	}

	@Test("a quote reads as what is sent: invisible characters are left out")
	func quoteHasNoInvisibleCharacters() {
		#expect(message(about: [(.addition, "let\u{200B} a\u{202E} = 1")]) == "- A.swift:1, at \"let a = 1\": why?")
	}

	@Test("control characters cannot break the line or reach the terminal")
	func controlCharactersBecomeSpaces() {
		#expect(message(["a:2"], text: "one\ntwo\r\u{1B}[31m\tred\u{2028}end")
			== "- Sources/App.swift:11: one two  [31m red end")
	}
}

@Suite("Diff notes in the staging panel")
@MainActor
struct DiffNotesReducerTests {
	private static let header = "@@ -1,2 +1,2 @@"
	private let file = GitCore.FileChange(path: "Sources/App.swift", status: .modified)

	private func diff(for file: GitCore.FileChange, lineCount: Int = 3) -> GitCore.FileDiff {
		GitCore.FileDiff(
			fileChange: file,
			hunks: [
				GitCore.DiffHunk(
					header: Self.header,
					oldStart: 1,
					oldCount: 0,
					newStart: 1,
					newCount: lineCount,
					lines: (0 ..< lineCount).map {
						GitCore.DiffLine(
							rawLine: "+line \($0)",
							id: "\(Self.header):\($0)",
							oldLineNumber: nil,
							newLineNumber: $0 + 1
						)
					}
				),
			],
			isBinary: false
		)
	}

	private func ids(_ indices: Int...) -> Set<String> {
		Set(indices.map { "\(Self.header):\($0)" })
	}

	private func loadedState(repositoryPath: String = "/repo") -> FileDiffViewer.State {
		var state = FileDiffViewer.State(repositoryPath: repositoryPath)
		state.fileId = file.id
		state.fileIsStaged = false
		state.fileDiff = diff(for: file)
		state.displayDiff = diff(for: file).toAppUI()
		return state
	}

	private func makeStore(
		_ state: FileDiffViewer.State? = nil,
		reloading reloaded: GitCore.FileDiff? = nil
	) -> TestStoreOf<FileDiffViewer> {
		let store = TestStore(initialState: state ?? loadedState()) {
			FileDiffViewer()
		} withDependencies: {
			$0.uuid = .incrementing
			$0[GitStagingClient.self].fetchFileDiff = { _, _, _ in reloaded }
		}
		store.exhaustivity = .off
		return store
	}

	@Test("notes added one by one and the one still being typed go out together, in order")
	func sendsAllNotes() async {
		let store = makeStore()

		await store.send(.lineSelectionChanged(ids(0)))
		await store.send(.noteDraftChanged("  first "))
		await store.send(.addNoteTapped)
		#expect(store.state.selectedLineIds.isEmpty)
		#expect(store.state.notes.draft.isEmpty)

		await store.send(.lineSelectionChanged(ids(1, 2)))
		await store.send(.noteDraftChanged("second"))
		#expect(store.state.sendableNoteCount == 2)
		await store.send(.sendNotesTapped)

		await store.receive(\.delegate.sendNotes, [
			"- Sources/App.swift:1, at \"line 0\": first",
			"- Sources/App.swift:2-3, at \"line 1\": second",
		])
		// Kept until the panel hears that Claude has them.
		#expect(store.state.notes.notes.map(\.text) == ["first", "second"])
	}

	@Test("a blank note is neither added nor sent, nor is one about no lines")
	func incompleteNoteIsIgnored() async {
		let store = makeStore()
		await store.send(.lineSelectionChanged(ids(0)))
		await store.send(.noteDraftChanged("  "))
		await store.send(.addNoteTapped)
		#expect(store.state.notes.notes.isEmpty)

		await store.send(.lineSelectionChanged([]))
		await store.send(.noteDraftChanged("about nothing"))
		store.exhaustivity = .on
		await store.send(.sendNotesTapped)
		#expect(store.state.notes.draft == "about nothing", "the text waits for lines to be selected")
	}

	@Test("a removed note is not sent")
	func removesNote() async throws {
		let store = makeStore()
		for (line, text) in [(0, "first"), (1, "second")] {
			await store.send(.lineSelectionChanged(ids(line)))
			await store.send(.noteDraftChanged(text))
			await store.send(.addNoteTapped)
		}
		let first = try #require(store.state.notes.notes.first)
		await store.send(.removeNoteTapped(first.id))

		await store.send(.sendNotesTapped)
		await store.receive(\.delegate.sendNotes, ["- Sources/App.swift:2, at \"line 1\": second"])
	}

	/// Hunks as git numbers them: (first new line, the lines), all additions.
	private func diff(hunks: [(Int, [String])]) -> GitCore.FileDiff {
		GitCore.FileDiff(
			fileChange: file,
			hunks: hunks.map { start, lines in
				let header = "@@ -\(start),0 +\(start),\(lines.count) @@"
				return GitCore.DiffHunk(
					header: header,
					oldStart: start,
					oldCount: 0,
					newStart: start,
					newCount: lines.count,
					lines: lines.enumerated().map { index, text in
						GitCore.DiffLine(rawLine: "+\(text)", id: "\(header):\(index)", oldLineNumber: nil, newLineNumber: start + index)
					}
				)
			},
			isBinary: false
		)
	}

	private func reload(
		_ before: GitCore.FileDiff,
		as after: GitCore.FileDiff,
		selecting ids: Set<String>
	) async -> TestStoreOf<FileDiffViewer> {
		var state = loadedState()
		state.fileDiff = before
		state.displayDiff = before.toAppUI()
		let store = makeStore(state, reloading: after)
		// One note added, and a second being typed about the same lines.
		await store.send(.lineSelectionChanged(ids))
		await store.send(.noteDraftChanged("added"))
		await store.send(.addNoteTapped)
		await store.send(.lineSelectionChanged(ids))
		await store.send(.noteDraftChanged("typed"))

		await store.send(.load(file, isStaged: false))
		await store.receive(\.loadResponse)
		return store
	}

	@Test("discarding an earlier hunk moves the selection and the notes with their lines")
	func reloadFollowsMovedHunk() async {
		let store = await reload(
			diff(hunks: [(3, ["x", "y"]), (42, ["a", "b", "c"])]),
			as: diff(hunks: [(40, ["a", "b", "c"])]),
			selecting: ["@@ -42,0 +42,3 @@:1", "@@ -42,0 +42,3 @@:2"]
		)

		#expect(store.state.selectedLineIds == ["@@ -40,0 +40,3 @@:1", "@@ -40,0 +40,3 @@:2"])
		await store.send(.sendNotesTapped)
		await store.receive(\.delegate.sendNotes, [
			"- Sources/App.swift:41-42, at \"b\": added",
			"- Sources/App.swift:41-42, at \"b\": typed",
		])
	}

	@Test("when one of two identical hunks is staged, its note does not jump to the other")
	func reloadDoesNotJumpToTwin() async {
		let store = await reload(
			diff(hunks: [(10, ["a", "b"]), (60, ["a", "b"])]),
			as: diff(hunks: [(58, ["a", "b"])]),
			selecting: ["@@ -10,0 +10,2 @@:0"]
		)

		#expect(store.state.selectedLineIds.isEmpty)
		#expect(store.state.notes.notes.map(\.location.lineDescription) == ["10"])
	}

	@Test("nor does it on a look at the staged version, where its hunk is the only one")
	func versionSwitchDoesNotJumpToTwin() async {
		let twinLeft = diff(hunks: [(58, ["a", "b"])])
		let store = await reload(
			diff(hunks: [(10, ["a", "b"]), (60, ["a", "b"])]),
			as: twinLeft,
			selecting: ["@@ -10,0 +10,2 @@:0"]
		)
		for (isStaged, shown) in [(true, diff(hunks: [(10, ["a", "b"])])), (false, twinLeft)] {
			store.dependencies[GitStagingClient.self].fetchFileDiff = { _, _, _ in shown }
			await store.send(.load(file, isStaged: isStaged))
			await store.receive(\.loadResponse)
			#expect(store.state.notes.notes.map(\.location.lineDescription) == ["10"])
		}
	}

	@Test("lines clicked in one version while the other loads are about the one on screen, and not carried over")
	func clickDuringVersionSwitch() async {
		let gate = AsyncStream.makeStream(of: Void.self)
		let answer = diff(for: file)
		let store = makeStore()
		store.dependencies[GitStagingClient.self].fetchFileDiff = { _, _, _ in
			for await _ in gate.stream {}
			return answer
		}
		await store.send(.load(file, isStaged: true))
		await store.send(.lineSelectionChanged(ids(0)))
		#expect(store.state.noteLocation?.isStaged == false)
		gate.continuation.finish()
		await store.receive(\.loadResponse)

		#expect(store.state.selectedLineIds.isEmpty)
	}

	@Test("when some of the selected lines leave the diff, the typed note does not go out about the rest")
	func partlyLostSelectionIsDropped() async {
		let store = await reload(
			diff(hunks: [(3, ["x"]), (42, ["a"])]),
			as: diff(hunks: [(42, ["a"])]),
			selecting: ["@@ -3,0 +3,1 @@:0", "@@ -42,0 +42,1 @@:0"]
		)

		#expect(store.state.selectedLineIds.isEmpty)
		#expect(!store.state.canSendNotes)
	}

	@Test("a line clicked in the previous file while the next one loads is not selected in it")
	func clickDuringFileSwitchIsDropped() async {
		let other = GitCore.FileChange(path: "Other.swift", status: .modified)
		let answer = diff(for: other)
		let gate = AsyncStream.makeStream(of: Void.self)
		let store = makeStore()
		store.dependencies[GitStagingClient.self].fetchFileDiff = { _, _, _ in
			for await _ in gate.stream {}
			return answer
		}
		await store.send(.load(other, isStaged: false))
		await store.send(.lineSelectionChanged(ids(0)))
		#expect(store.state.noteLocation?.path == file.path)
		gate.continuation.finish()
		await store.receive(\.loadResponse)

		#expect(store.state.selectedLineIds.isEmpty)
		#expect(store.state.noteLocation == nil)
	}

	@Test("a hunk that changed, or has a twin elsewhere, loses its selection rather than guess", arguments: [
		[(42, ["a", "other"])],
		[(10, ["a", "b"]), (60, ["a", "b"])],
	] as [[(Int, [String])]])
	func reloadDropsUncertainLines(after: [(Int, [String])]) async {
		let store = await reload(diff(hunks: [(42, ["a", "b"])]), as: diff(hunks: after), selecting: ["@@ -42,0 +42,2 @@:1"])

		#expect(store.state.selectedLineIds.isEmpty)
		#expect(store.state.notes.notes.map(\.location.lineDescription) == ["43"], "an added note keeps its numbers")

		// The typed note is still in view and is not left out of what is sent.
		#expect(store.state.isDraftWithoutLines)
		#expect(!store.state.canSendNotes)
		await store.finish()
		store.exhaustivity = .on
		await store.send(.sendNotesTapped)
	}

	@Test("the other version of the file, or another file, starts with nothing selected")
	func otherDiffClearsSelection() async {
		let other = GitCore.FileChange(path: "Other.swift", status: .modified)
		for (next, isStaged) in [(file, true), (other, false)] {
			let store = makeStore(reloading: diff(for: next))
			await store.send(.lineSelectionChanged(ids(0)))

			await store.send(.load(next, isStaged: isStaged))
			#expect(store.state.selectedLineIds.isEmpty)
			#expect(store.state.noteLocation == nil)
			await store.finish()
		}
	}

	@Test("unsent notes outlive the panel, each repository having its own")
	func notesOutliveThePanel() async {
		let store = makeStore()
		await store.send(.lineSelectionChanged(ids(0)))
		await store.send(.noteDraftChanged("keep me"))
		await store.send(.addNoteTapped)
		await store.send(.noteDraftChanged("half a no"))

		let reopened = FileDiffViewer.State(repositoryPath: "/repo")
		#expect(reopened.notes.notes.map(\.text) == ["keep me"])
		#expect(reopened.notes.draft == "half a no")
		#expect(FileDiffViewer.State(repositoryPath: "/other").notes == DiffNotes())
	}

	// MARK: - The panel's answer

	private func makePanel(isDismissed: LockIsolated<Bool>) -> TestStoreOf<RepositoryDetail> {
		var state = RepositoryDetail.State(repositoryPath: "/repo", iosSubfolderPath: "")
		state.diffViewer = loadedState()
		state.diffViewer.selectLines(ids(0))
		state.diffViewer.updateNotes { $0.draft = "handle nil" }
		let store = TestStore(initialState: state) {
			RepositoryDetail()
		} withDependencies: {
			$0.uuid = .incrementing
			$0.dismiss = DismissEffect { isDismissed.setValue(true) }
		}
		store.exhaustivity = .off
		return store
	}

	@Test("the panel passes notes on with its repository, and closes once they are in the prompt")
	func sentNotesAreClearedAndPanelCloses() async {
		let isDismissed = LockIsolated(false)
		let store = makePanel(isDismissed: isDismissed)

		await store.send(.diffViewer(.sendNotesTapped))
		await store.receive(\.delegate.sendNotesToClaude)
		await store.send(.notesDelivered(.sent))
		await store.finish()

		#expect(store.state.diffViewer.notes == DiffNotes())
		#expect(isDismissed.value)
	}

	@Test("notes Claude could not take stay, with the reason shown over the open panel", arguments: [
		DiffNotesDelivery.claudeBlocked, .claudeNotRunning,
	])
	func undeliveredNotesStay(delivery: DiffNotesDelivery) async {
		let isDismissed = LockIsolated(false)
		let store = makePanel(isDismissed: isDismissed)

		await store.send(.diffViewer(.sendNotesTapped))
		await store.send(.notesDelivered(delivery))
		await store.finish()

		#expect(store.state.diffViewer.notes.notes.map(\.text) == ["handle nil"])
		#expect(store.state.alert?.isError == true)
		#expect(!isDismissed.value)
	}
}
