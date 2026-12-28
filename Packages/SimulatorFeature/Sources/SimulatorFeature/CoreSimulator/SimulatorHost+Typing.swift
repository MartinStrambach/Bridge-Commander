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

	public init(pasted: Bool = false, unexpectedValues: [String] = []) {
		self.pasted = pasted
		self.unexpectedValues = unexpectedValues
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
		let app = await frontmostApp(device: device)
		let layouts = keyboardLayouts(device: device, app: app)
		if let strokes = SimulatorKeyboardMap.keyStrokes(for: text, on: layouts) {
			try await pressKeys(strokes, udid: device.id)
			return SimulatorTypingOutcome()
		}

		var outcome = SimulatorTypingOutcome()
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
					let value = try await paste(piece, device: device, app: app)
					unexpectedValue = value ?? unexpectedValue.map { $0 + piece }
					outcome.pasted = true
				}
			}
			outcome.unexpectedValues += unexpectedValue.map { [$0] } ?? []
		}
		return outcome
	}

	/// Presses `keys`, named as on a US keyboard, where the app's keyboard has them: cmd+z is
	/// another key on a Czech one.
	public func press(device: SimulatorDevice, keys: [SimulatorKeyStroke]) async throws {
		var keys = keys
		if keys.contains(where: { SimulatorKeyboardMap.isCharacterKey($0.usage) }) {
			let layouts = await keyboardLayouts(device: device, app: frontmostApp(device: device))
			keys = keys.map { SimulatorKeyboardMap.keyStroke($0, on: layouts) }
		}
		try await pressKeys(keys, udid: device.id)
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
		return FrontmostApp(bundleId: Self.bundleId(ofProcess: process), startedAt: Self.startDate(ofProcess: process))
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

	/// The layouts the app may read keys with (`SimulatorInputModes.candidates`): one when that is
	/// certain. None when nothing is known, which counts as a US keyboard.
	private func keyboardLayouts(device: SimulatorDevice, app: FrontmostApp?) -> [SimulatorHardwareLayout] {
		guard let (table, dataPath) = keyboardData(device: device) else {
			return []
		}
		let preferences = URL(filePath: dataPath).appending(path: "Library/Preferences")
		func read(_ domain: String) -> [String: Any] {
			NSDictionary(contentsOf: preferences.appending(path: "\(domain).plist")) as? [String: Any] ?? [:]
		}
		let modes = SimulatorInputModes(
			preferences: read("com.apple.keyboard.preferences"),
			fallback: {
				let global = read(".GlobalPreferences")
				return global["AppleKeyboards"] as? [String]
					?? (global["AppleLanguages"] as? [String])?.first.map(table.defaultInputModes(forLanguage:))
					?? []
			}()
		)
		return modes.candidates(appStart: app?.startedAt).compactMap(table.layout(forInputMode:))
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

	/// Pastes `text` where the caret is and returns what the field reads if that is unexpected.
	/// What was on the simulator's pasteboard as text is put back.
	private func paste(_ text: String, device: SimulatorDevice, app: FrontmostApp?) async throws -> String? {
		let previous = try? await simctl(["pbpaste", device.id])
		try await copyToPasteboard(text, udid: device.id)
		let result: Result<String?, Error>
		do {
			result = try await .success(pasteCopied(text, device: device, app: app))
		}
		catch {
			result = .failure(error)
		}
		if let previous {
			try? await copyToPasteboard(previous, udid: device.id)
		}
		return try result.get()
	}

	private func copyToPasteboard(_ text: String, udid: String) async throws {
		// simctl reads its input in the locale's encoding.
		try await simctl(["pbcopy", udid], extraEnvironment: ["LANG": "en_US.UTF-8"], input: Data(text.utf8))
	}

	/// ⌘V in an app allowed to read the pasteboard. iOS refuses it silently in any other, as the
	/// text comes from outside the app, but takes a tap on the edit menu's Paste as consent.
	private func pasteCopied(_ text: String, device: SimulatorDevice, app: FrontmostApp?) async throws -> String? {
		let field = try await focusedField(device: device)
		if let bundleId = app?.bundleId, mayReadPasteboard(bundleId: bundleId, device: device) {
			try await pressKeys([SimulatorKeyboardMap.commandV], udid: device.id)
			guard let field, let point = field.endPoint else {
				try await Task.sleep(for: .milliseconds(700))
				return nil
			}
			let unexpected = try await unexpectedValue(afterPasting: text, over: field.text, at: point, device: device)
			try await waitForKeysToWork(at: point, device: device)
			return unexpected
		}

		guard var field else {
			throw SimulatorError.cannotPaste("no text field has the keyboard's focus. Tap the field first. \(Self.permissionHint)")
		}
		guard let point = field.endPoint else {
			throw SimulatorError.cannotPaste("the end of the field is covered. Scroll it into view first. \(Self.permissionHint)")
		}
		if let selection = field.text.selection, selection.length > 0, field.text.isCaretAtEnd {
			// Typing replaces the selection; the tap that brings up the menu would only undo it.
			try await pressKeys([SimulatorKeyboardMap.deleteBackward], udid: device.id)
			field.text = try await fieldText(at: point, device: device) ?? field.text
		}
		guard field.text.isCaretAtEnd else {
			throw SimulatorError.cannotPaste("only at the end of a field's text, and the caret is elsewhere. Press cmd+down to move it there. \(Self.permissionHint)")
		}
		let menu = try await openEditMenu(at: point, device: device)
		try await tap(device: device, x: menu.paste.midX, y: menu.paste.midY)
		let unexpected = try await unexpectedValue(afterPasting: text, over: menu.text, at: point, device: device)
		try await waitForKeysToWork(at: point, device: device)
		// Touching the field accepts a pending autocorrection, which the caller should hear of.
		return unexpected ?? (menu.text.value == field.text.value ? nil : menu.text.value + text)
	}

	/// After a paste an app drops the keys pressed for a while: from not at all to almost 3 s in
	/// the same field (measured live, 2026-12-28). The caret is moved a step left and back until
	/// it follows, which neither changes the text nor submits it.
	private func waitForKeysToWork(at point: CGPoint, device: SimulatorDevice) async throws {
		let clock = ContinuousClock()
		let deadline = clock.now + .seconds(6)
		guard let pasted = try await fieldText(at: point, device: device), pasted.length > 0 else {
			return
		}
		guard let caret = pasted.selection?.location, caret > 0 else {
			// Nothing to go by but time.
			try await Task.sleep(for: .seconds(3))
			return
		}
		for (key, hasMoved) in [
			(SimulatorKeyboardMap.leftArrow, { (location: Int) in location < caret }),
			(SimulatorKeyboardMap.rightArrow, { (location: Int) in location >= caret }),
		] {
			while clock.now < deadline {
				try await pressKeys([key], udid: device.id)
				try await Task.sleep(for: .milliseconds(150))
				guard let location = try await fieldText(at: point, device: device)?.selection?.location else {
					return
				}
				if hasMoved(location) {
					break
				}
			}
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
		let titles = keyboardData(device: device)?.table.pasteMenuTitles() ?? ["Paste"]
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
	private func unexpectedValue(
		afterPasting text: String,
		over before: SimulatorFieldText,
		at point: CGPoint,
		device: SimulatorDevice
	) async throws -> String? {
		let clock = ContinuousClock()
		let deadline = clock.now + .seconds(3)
		var current: SimulatorFieldText?
		var wrongSince: ContinuousClock.Instant?
		repeat {
			try await Task.sleep(for: .milliseconds(150))
			guard let read = try await fieldText(at: point, device: device) else {
				continue
			}
			current = read
			if read.matches(before, plus: text) {
				return nil
			}
			if read != before {
				wrongSince = wrongSince ?? clock.now
				if let wrongSince, clock.now - wrongSince > .seconds(1) {
					return read.value
				}
			}
		}
		while clock.now < deadline
		guard current != nil else {
			// The field went, as when the text completed a form.
			return nil
		}
		throw SimulatorError.cannotPaste("the field did not take it.")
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
	private func mayReadPasteboard(bundleId: String, device: SimulatorDevice) -> Bool {
		guard let dataPath = keyboardData(device: device)?.dataPath else {
			return false
		}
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
