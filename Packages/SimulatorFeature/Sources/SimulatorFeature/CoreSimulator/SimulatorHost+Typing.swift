import CoreGraphics
import Darwin
import Foundation
import SQLite3

/// What typing did.
public struct SimulatorTypingOutcome: Equatable, Sendable {
	/// Whether some of the text was pasted because the keyboard has no keys for it.
	public var pasted: Bool
	/// What each field that text was pasted into reads now, if that is not what it read before with
	/// the text at its end: an app may format or refuse text, and iOS adds a space to text pasted
	/// after a word.
	public var unexpectedValues: [String]
	/// Whether text was pasted where the field could not be read to see that it took it.
	public var isUnverified: Bool

	public init(pasted: Bool = false, unexpectedValues: [String] = [], isUnverified: Bool = false) {
		self.pasted = pasted
		self.unexpectedValues = unexpectedValues
		self.isUnverified = isUnverified
	}
}

/// Typing text. The input service takes keys, not characters, and the app reads them with a
/// hardware keyboard layout of its own, so the keys pressed are those that have the characters on
/// that layout. Text it has no keys for ("ž" on a US keyboard) is pasted.
extension SimulatorHost {
	/// Enters `text` where the caret is, line by line: each is typed if the app's keyboard can, and
	/// pasted whole if not. Tabs, which leave the field, and line breaks, which may submit it, are
	/// keys; but a text view takes its lines in one paste, since each takes seconds.
	public func type(device: SimulatorDevice, text: String) async throws -> SimulatorTypingOutcome {
		try await inTypingOrder(udid: device.id) { [self] in
			try await typeNow(device: device, text: text)
		}
	}

	private func typeNow(device: SimulatorDevice, text: String) async throws -> SimulatorTypingOutcome {
		let app = await frontmostApp(device: device)
		let layouts = await keyboardLayouts(device: device, app: app)
		if let strokes = SimulatorKeyboardMap.keyStrokes(for: text, on: layouts) {
			try await pressKeys(strokes, udid: device.id)
			return SimulatorTypingOutcome()
		}

		var outcome = SimulatorTypingOutcome()
		var entered = ""
		for cell in Self.pieces(of: text, cutAt: { $0 == "\t" }) {
			let isSeveralLines = cell.trimmingCharacters(in: .newlines).contains(where: \.isNewline)
			let isTextView = isSeveralLines
				? try await focusedField(device: device)?.isMultiline ?? false
				: false
			let (body, end) = Self.trailingNewlines(of: cell)
			var unexpectedValue: String?
			let pieces = isTextView ? [body] + end : Self.pieces(of: cell, cutAt: \.isNewline)
			for piece in pieces {
				if let strokes = SimulatorKeyboardMap.keyStrokes(for: piece, on: layouts) {
					try await pressKeys(strokes, udid: device.id)
					unexpectedValue? += piece
				}
				else {
					let result: PasteResult
					do {
						result = try await paste(piece, device: device, app: app, layouts: layouts)
					}
					catch where !entered.isEmpty {
						throw SimulatorError.typedPartly(entered: entered, reason: error.localizedDescription)
					}
					unexpectedValue = result.unexpectedValue ?? unexpectedValue.map { $0 + piece }
					outcome.pasted = true
					outcome.isUnverified = outcome.isUnverified || result.isUnverified
				}
				entered += piece
			}
			outcome.unexpectedValues += unexpectedValue.map { [$0] } ?? []
		}
		return outcome
	}

	/// Presses `keys`, named as on a US keyboard, where the app's keyboard has them: cmd+z is
	/// another key on a Czech one.
	public func press(device: SimulatorDevice, keys: [SimulatorKeyStroke]) async throws {
		try await inTypingOrder(udid: device.id) { [self] in
			var keys = keys
			if keys.contains(where: { SimulatorKeyboardMap.isCharacterKey($0.usage) }) {
				let layouts = await keyboardLayouts(device: device, app: frontmostApp(device: device))
				keys = keys.map { SimulatorKeyboardMap.keyStroke($0, on: layouts) }
			}
			try await pressKeys(keys, udid: device.id)
		}
	}

	/// `text` cut at the characters `isSeparator` picks, which are pieces of their own.
	static func pieces(of text: String, cutAt isSeparator: (Character) -> Bool) -> [String] {
		var pieces: [String] = []
		var piece = ""
		for character in text {
			if isSeparator(character) {
				pieces += piece.isEmpty ? [] : [piece]
				pieces.append(String(character))
				piece = ""
			}
			else {
				piece.append(character)
			}
		}
		return pieces + (piece.isEmpty ? [] : [piece])
	}

	/// `text` without the line breaks it ends with, and those.
	static func trailingNewlines(of text: String) -> (body: String, newlines: [String]) {
		let newlines = text.reversed().prefix(while: \.isNewline)
		return (String(text.dropLast(newlines.count)), newlines.map { String($0) })
	}

	// MARK: - The app and its keyboard

	struct FrontmostApp: Equatable, Sendable {
		var bundleId: String?
		var startedAt: Date?
	}

	/// The app keys go to; nil when it cannot be read.
	private func frontmostApp(device: SimulatorDevice) async -> FrontmostApp? {
		guard
			let simDevice = try? simDevice(udid: device.id),
			let process = try? await SimulatorAccessibility.shared.frontmostProcess(
				device: ObjectBox(object: simDevice),
				display: accessibilityDisplay(device)
			)
		else {
			return nil
		}
		return try? await Self.onDisk {
			FrontmostApp(bundleId: Self.bundleId(ofProcess: process), startedAt: Self.startDate(ofProcess: process))
		}
	}

	private static func startDate(ofProcess process: pid_t) -> Date? {
		var info = proc_bsdinfo()
		let size = Int32(MemoryLayout<proc_bsdinfo>.size)
		guard proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &info, size) == size else {
			return nil
		}
		return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
	}

	private static func bundleId(ofProcess process: pid_t) -> String? {
		var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
		let length = proc_pidpath(process, &buffer, UInt32(buffer.count))
		guard length > 0 else {
			return nil
		}
		let path = String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
		let info = URL(filePath: path).deletingLastPathComponent().appending(path: "Info.plist")
		return NSDictionary(contentsOf: info)?["CFBundleIdentifier"] as? String
	}

	/// The layouts the app may read keys with (`SimulatorInputModes.certainMode`): one when that is
	/// certain. None when nothing is known, which counts as a US keyboard.
	private func keyboardLayouts(device: SimulatorDevice, app: FrontmostApp?) async -> [SimulatorHardwareLayout] {
		guard let (table, dataPath) = keyboardData(device: device) else {
			return []
		}
		// It does not change while the app runs.
		if let app, let known = keyboard(ofApp: app, udid: device.id) {
			return [known]
		}
		// From the guest's preferences daemon: the file is written up to 10 s after a switch
		// (measured live, 2026-12-28).
		let exported = try? await simctl(["spawn", device.id, "defaults", "export", Self.keyboardDomain, "-"])
		let layouts = try? await Self.onDisk {
			Self.keyboardLayouts(table: table, dataPath: dataPath, exported: exported, app: app)
		}
		guard let layouts else {
			return []
		}
		if let app, layouts.isCertain, let layout = layouts.all.first {
			remember(keyboard: layout, ofApp: app, udid: device.id)
		}
		return layouts.all
	}

	private static let keyboardDomain = "com.apple.keyboard.preferences"

	private static func keyboardLayouts(
		table: SimulatorLayoutTable,
		dataPath: String,
		exported: String?,
		app: FrontmostApp?
	) -> (all: [SimulatorHardwareLayout], isCertain: Bool) {
		let preferences = URL(filePath: dataPath).appending(path: "Library/Preferences")
		func read(_ domain: String) -> [String: Any] {
			NSDictionary(contentsOf: preferences.appending(path: "\(domain).plist")) as? [String: Any] ?? [:]
		}
		let current = exported.flatMap {
			try? PropertyListSerialization.propertyList(from: Data($0.utf8), format: nil) as? [String: Any]
		}
		let modes = SimulatorInputModes(
			preferences: current ?? read(keyboardDomain),
			fallback: {
				let global = read(".GlobalPreferences")
				return global["AppleKeyboards"] as? [String]
					?? (global["AppleLanguages"] as? [String])?.first.map(table.defaultInputModes(forLanguage:))
					?? []
			}()
		)
		if let mode = modes.certainMode(appStart: app?.startedAt), let layout = table.layout(forInputMode: mode) {
			return ([layout], true)
		}
		// A keyboard with no layout of its own, such as emoji, leaves another's in use.
		return (modes.all.compactMap(table.layout(forInputMode:)), false)
	}

	private func keyboardData(device: SimulatorDevice) -> (table: SimulatorLayoutTable, dataPath: String)? {
		guard
			let simDevice = try? simDevice(udid: device.id),
			let runtime = ObjCRuntime.object(simDevice, "runtime"),
			ObjCRuntime.responds(runtime, to: "root"),
			ObjCRuntime.responds(simDevice, to: "dataPath"),
			let root = ObjCRuntime.object(runtime, "root") as? String,
			let dataPath = ObjCRuntime.object(simDevice, "dataPath") as? String
		else {
			return nil
		}
		return (layoutTable(runtimeRoot: root), dataPath)
	}

	// MARK: - Pasting

	private static let permissionHint = """
	Alternatively, set_permission grants the app "pasteboard" (it ends the app; launch it again), after which \
	text can be pasted anywhere.
	"""

	private struct PasteResult {
		/// What the field reads, if that is not what was expected.
		var unexpectedValue: String?
		/// Whether the field could not be read.
		var isUnverified = false
	}

	/// Pastes `text` where the caret is. What was on the simulator's pasteboard as text is put
	/// back; anything else, such as an image, is lost.
	private func paste(
		_ text: String,
		device: SimulatorDevice,
		app: FrontmostApp?,
		layouts: [SimulatorHardwareLayout]
	) async throws -> PasteResult {
		let previous = try? await simctl(["pbpaste", device.id])
		try await copyToPasteboard(text, udid: device.id)
		let result: Result<PasteResult, Error>
		do {
			result = try await .success(pasteCopied(text, device: device, app: app, layouts: layouts))
		}
		catch {
			result = .failure(error)
		}
		// What was not text is lost; the text typed, which may be a password, is not left there.
		try? await copyToPasteboard(previous ?? "", udid: device.id)
		return try result.get()
	}

	private func copyToPasteboard(_ text: String, udid: String) async throws {
		// simctl reads its input in the locale's encoding.
		try await simctl(["pbcopy", udid], extraEnvironment: ["LANG": "en_US.UTF-8"], input: Data(text.utf8))
	}

	/// ⌘V in an app allowed to read the pasteboard. iOS refuses it silently in any other, as the
	/// text comes from outside the app, but takes a tap on the edit menu's Paste as consent.
	private func pasteCopied(
		_ text: String,
		device: SimulatorDevice,
		app: FrontmostApp?,
		layouts: [SimulatorHardwareLayout]
	) async throws -> PasteResult {
		let field = try await focusedField(device: device)
		if let bundleId = app?.bundleId, await mayReadPasteboard(bundleId: bundleId, device: device) {
			try await pressKeys([SimulatorKeyboardMap.keyStroke(SimulatorKeyboardMap.commandV, on: layouts)], udid: device.id)
			guard let field, let point = field.endPoint else {
				// Until the app has surely read the pasteboard, and takes keys again.
				try await Task.sleep(for: .seconds(3))
				return PasteResult(isUnverified: true)
			}
			let result = try await result(ofPasting: text, over: field.text, at: point, device: device)
			await waitForKeysToWork(at: point, device: device)
			return result
		}

		guard var field else {
			throw SimulatorError.cannotPaste("no text field has the keyboard's focus. Tap the field first. \(Self.permissionHint)")
		}
		guard let point = field.endPoint else {
			throw SimulatorError.cannotPaste("the end of the field is covered. Scroll it into view first. \(Self.permissionHint)")
		}
		let original = field.text
		if let selection = original.selection, selection.length > 0, original.isCaretAtEnd {
			// Typing replaces the selection; the touch that brings up the menu would only undo it.
			field.text = try await deleteSelection(of: original, at: point, device: device)
		}
		guard field.text.isCaretAtEnd else {
			throw SimulatorError.cannotPaste("only at the end of a field's text, and the caret is elsewhere. Press cmd+down to move it there. \(Self.permissionHint)")
		}
		let menu: (paste: CGRect, text: SimulatorFieldText)
		do {
			menu = try await openEditMenu(at: point, device: device)
		}
		catch where field.text != original {
			guard await undoDeletion(of: original, at: point, device: device, layouts: layouts) else {
				throw SimulatorError.cannotPaste("the field's edit menu did not offer Paste. The selected text was deleted for it, and could not be brought back.")
			}
			throw error
		}
		try await tap(device: device, x: menu.paste.midX, y: menu.paste.midY)
		var result = try await result(ofPasting: text, over: menu.text, at: point, device: device)
		await waitForKeysToWork(at: point, device: device)
		if result.unexpectedValue == nil, menu.text.value != field.text.value {
			// Touching the field accepts a pending autocorrection, which the caller should hear of.
			result.unexpectedValue = menu.text.value + text
		}
		return result
	}

	/// Deletes the selection of the field at `point`, which holds `text`, and returns what is left.
	private func deleteSelection(
		of text: SimulatorFieldText,
		at point: CGPoint,
		device: SimulatorDevice
	) async throws -> SimulatorFieldText {
		try await pressKeys([SimulatorKeyboardMap.deleteBackward], udid: device.id)
		for _ in 1...15 {
			try await Task.sleep(for: .milliseconds(100))
			if let current = try await fieldText(at: point, device: device), current.length < text.length {
				return current
			}
		}
		throw SimulatorError.cannotPaste("the text selected in the field, which it would replace, could not be deleted.")
	}

	/// Undoes `deleteSelection` in the field that held `text`, and returns whether it does again.
	private func undoDeletion(
		of text: SimulatorFieldText,
		at point: CGPoint,
		device: SimulatorDevice,
		layouts: [SimulatorHardwareLayout]
	) async -> Bool {
		try? await pressKeys([SimulatorKeyboardMap.keyStroke(SimulatorKeyboardMap.commandZ, on: layouts)], udid: device.id)
		for _ in 1...10 {
			try? await Task.sleep(for: .milliseconds(150))
			let current = try? await fieldText(at: point, device: device)
			if current?.value == text.value, current?.length == text.length {
				return true
			}
		}
		return false
	}

	/// After a paste an app drops the keys pressed for a while: from not at all to almost 3 s in
	/// the same field (measured live, 2026-12-28). The caret is moved a step away and back, which
	/// neither changes the text nor submits it, until it follows. At the end of right-to-left text
	/// only the right arrow moves it, so both are tried.
	private func waitForKeysToWork(at point: CGPoint, device: SimulatorDevice) async {
		func caret() async -> Int? {
			let text = try? await fieldText(at: point, device: device)
			return text?.selection?.location
		}
		func press(_ key: SimulatorKeyStroke) async {
			try? await pressKeys([key], udid: device.id)
			try? await Task.sleep(for: .milliseconds(150))
		}
		guard let start = await caret() else {
			// Nothing to go by but time.
			try? await Task.sleep(for: .seconds(3))
			return
		}
		guard start > 0 else {
			return
		}
		let arrows = [SimulatorKeyboardMap.leftArrow, SimulatorKeyboardMap.rightArrow]
		let clock = ContinuousClock()
		let deadline = clock.now + .seconds(6)
		var attempt = 0
		while clock.now < deadline {
			let away = arrows[attempt % 2]
			let back = arrows[(attempt + 1) % 2]
			attempt += 1
			await press(away)
			guard let moved = await caret(), moved != start else {
				continue
			}
			// Keys work now; the caret must not be left where it is.
			for _ in 1...10 {
				guard let location = await caret(), location != start else {
					return
				}
				await press((location < start) == (moved < start) ? back : away)
			}
			return
		}
	}

	/// Holds a finger at the end of the field's text until the edit menu offers Paste, and returns
	/// where, and what the field holds then.
	///
	/// A tap would do only sometimes: it closes a menu that is up, and on a word taken for
	/// misspelled it selects the word and offers corrections instead (checked live, 2026-12-28).
	/// The caret is looked at before Paste is tapped, since Paste replaces what is selected.
	private func openEditMenu(
		at point: CGPoint,
		device: SimulatorDevice
	) async throws -> (paste: CGRect, text: SimulatorFieldText) {
		let table = keyboardData(device: device)?.table
		let titles = try await Self.onDisk { table?.pasteMenuTitles() ?? ["Paste"] }
		func items() async throws -> [CGRect] {
			try await readField(device: device) {
				try await SimulatorAccessibility.shared.frames(labelled: titles, device: $0, display: $1)
			}
		}
		// The app may have a Paste button of its own on the screen. A tap tells it from a menu that
		// is up already, which it closes.
		var others = try await items()
		if !others.isEmpty {
			try await tap(device: device, x: point.x, y: point.y)
			try await Task.sleep(for: .milliseconds(700))
			let remaining = try await items()
			others.removeAll { !remaining.contains($0) }
		}
		for _ in 1...3 {
			try await tap(device: device, x: point.x, y: point.y, holdFor: .milliseconds(800))
			try await Task.sleep(for: .milliseconds(700))
			guard let item = try await items().first(where: { !others.contains($0) }) else {
				continue
			}
			if let text = try await fieldText(at: point, device: device), text.isCaretAtEnd, text.selection?.length ?? 0 == 0 {
				return (item, text)
			}
		}
		throw SimulatorError.cannotPaste("the field's edit menu did not offer Paste at the end of its text. \(Self.permissionHint)")
	}

	/// Waits for the field to take the pasted text. An app may take it in steps, so a wrong value
	/// counts only once it has stayed.
	private func result(
		ofPasting text: String,
		over before: SimulatorFieldText,
		at point: CGPoint,
		device: SimulatorDevice
	) async throws -> PasteResult {
		let clock = ContinuousClock()
		let deadline = clock.now + .seconds(3)
		var current: SimulatorFieldText?
		var wrongSince: ContinuousClock.Instant?
		repeat {
			try await Task.sleep(for: .milliseconds(150))
			// Failing to read it is not failing to paste.
			guard let read = try? await fieldText(at: point, device: device) else {
				continue
			}
			current = read
			if read.matches(before, plus: text) {
				return PasteResult()
			}
			if read != before {
				wrongSince = wrongSince ?? clock.now
				if let wrongSince, clock.now - wrongSince > .seconds(1) {
					return PasteResult(unexpectedValue: read.value)
				}
			}
		}
		while clock.now < deadline
		guard current != nil else {
			// The field went, as when the text completed a form.
			return PasteResult(isUnverified: true)
		}
		throw SimulatorError.cannotPaste("the field did not show it within 3 s. Look at it before trying again.")
	}

	private func focusedField(device: SimulatorDevice) async throws -> SimulatorFocusedField? {
		try await readField(device: device) {
			try await SimulatorAccessibility.shared.focusedField(device: $0, display: $1)
		}
	}

	/// What the focused field at `point` holds. Where only a part of it is there, which has no
	/// selection (a web page's text area over its text), the field is looked for, which is slower.
	private func fieldText(at point: CGPoint, device: SimulatorDevice) async throws -> SimulatorFieldText? {
		let text = try await readField(device: device) {
			try await SimulatorAccessibility.shared.focusedText(at: point, device: $0, display: $1)
		}
		guard let text, text.selection == nil else {
			return text
		}
		return try await focusedField(device: device)?.text ?? text
	}

	private func readField<T>(
		device: SimulatorDevice,
		_ read: (ObjectBox, SimulatorAccessibilityDisplay) async throws -> T
	) async throws -> T {
		try await read(ObjectBox(object: simDevice(udid: device.id)), accessibilityDisplay(device))
	}

	/// Whether the app was granted `pasteboard`, from the device's own permission database.
	private func mayReadPasteboard(bundleId: String, device: SimulatorDevice) async -> Bool {
		guard let dataPath = keyboardData(device: device)?.dataPath else {
			return false
		}
		return await (try? Self.onDisk { Self.mayReadPasteboard(bundleId: bundleId, dataPath: dataPath) }) ?? false
	}

	private static func mayReadPasteboard(bundleId: String, dataPath: String) -> Bool {
		var database: OpaquePointer?
		defer { sqlite3_close(database) }
		var statement: OpaquePointer?
		defer { sqlite3_finalize(statement) }
		let query = "SELECT auth_value FROM access WHERE service = 'kTCCServicePasteboard' AND client = ?"
		let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
		guard
			sqlite3_open_v2("\(dataPath)/Library/TCC/TCC.db", &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
			sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
			sqlite3_bind_text(statement, 1, bundleId, -1, transient) == SQLITE_OK,
			sqlite3_step(statement) == SQLITE_ROW
		else {
			return false
		}
		return sqlite3_column_int(statement, 0) == 2
	}
}

extension SimulatorFieldText {
	private var isConcealed: Bool {
		!value.isEmpty && value.allSatisfy { $0 == "•" }
	}

	/// Whether this is what `before` read, its selection replaced by `text`. Of a password field
	/// only the length can be told.
	func matches(_ before: SimulatorFieldText, plus text: String) -> Bool {
		let selected = before.selection?.length ?? 0
		if isConcealed {
			return length == before.length - selected + text.count || length == before.length - selected + text.utf16.count
		}
		let old = before.value as NSString
		let selection = before.selection ?? NSRange(location: old.length, length: 0)
		guard NSMaxRange(selection) <= old.length else {
			return value.contains(text)
		}
		let expected = old.replacingCharacters(in: selection, with: text)
		// A web page's text area reads with an extra line break after several lines are pasted.
		return value == expected || value == expected + "\n"
	}
}
