import CoreGraphics
import Foundation
import os
import Testing
@testable import SimulatorFeature

struct SimulatorTypingTests {
	private static let us = SimulatorHardwareLayout(strokes: [
		"y": [SimulatorKeyStroke(usage: 0x1C)],
		"z": [SimulatorKeyStroke(usage: 0x1D)],
		"a": [SimulatorKeyStroke(usage: 0x04)],
		"+": [SimulatorKeyStroke(usage: 0x2E, modifiers: [SimulatorKeyboardMap.leftShift])],
	])
	private static let czech = SimulatorHardwareLayout(strokes: [
		"y": [SimulatorKeyStroke(usage: 0x1D)],
		"z": [SimulatorKeyStroke(usage: 0x1C)],
		"a": [SimulatorKeyStroke(usage: 0x04)],
		"+": [SimulatorKeyStroke(usage: 0x1E)],
		"ž": [SimulatorKeyStroke(usage: 0x23)],
		"ň": [SimulatorKeyStroke(usage: 0x2E, modifiers: [SimulatorKeyboardMap.leftShift]), SimulatorKeyStroke(usage: 0x11)],
	])

	// MARK: - Layouts

	@Test
	func textIsTypedWithTheKeysOfTheAppsLayout() {
		let strokes = SimulatorKeyboardMap.keyStrokes(for: "zňž\n", on: [Self.czech])
		#expect(strokes?.map(\.usage) == [0x1C, 0x2E, 0x11, 0x23, 0x28])
		// Decomposed, as text from a file name is.
		#expect(SimulatorKeyboardMap.keyStrokes(for: "z\u{30C}", on: [Self.czech])?.map(\.usage) == [0x23])
		#expect(SimulatorKeyboardMap.keyStrokes(for: "ž", on: [Self.us]) == nil)
	}

	@Test
	func aCharacterTheCandidateLayoutsDisagreeOnIsNotTyped() {
		#expect(SimulatorKeyboardMap.keyStrokes(for: "a", on: [Self.us, Self.czech])?.map(\.usage) == [0x04])
		#expect(SimulatorKeyboardMap.keyStrokes(for: "az", on: [Self.us, Self.czech]) == nil)
		#expect(SimulatorKeyboardMap.keyStrokes(for: "ž", on: [Self.czech, Self.us]) == nil)
	}

	@Test
	func withNoLayoutKnownTheKeysAreThoseOfAUSKeyboard() {
		#expect(SimulatorKeyboardMap.keyStrokes(for: "zy", on: [])?.map(\.usage) == [0x1D, 0x1C])
		#expect(SimulatorKeyboardMap.keyStrokes(for: "ž", on: []) == nil)
	}

	@Test
	func aShortcutGoesToTheKeyThatHasItsCharacter() throws {
		let undo = try #require(SimulatorKeyboardMap.keyStroke(named: "cmd+z"))
		let command = undo.modifiers
		#expect(SimulatorKeyboardMap.keyStroke(undo, on: [Self.czech]) == SimulatorKeyStroke(usage: 0x1C, modifiers: command))
		#expect(SimulatorKeyboardMap.keyStroke(undo, on: [Self.us]) == undo)
		// Uncertain, so as on a US keyboard.
		#expect(SimulatorKeyboardMap.keyStroke(undo, on: [Self.us, Self.czech]) == undo)

		// "+" needs shift on a US keyboard only.
		let zoom = try #require(SimulatorKeyboardMap.keyStroke(named: "cmd++"))
		#expect(SimulatorKeyboardMap.keyStroke(zoom, on: [Self.czech]) == SimulatorKeyStroke(usage: 0x1E, modifiers: command))

		let enter = try #require(SimulatorKeyboardMap.keyStroke(named: "return"))
		#expect(SimulatorKeyboardMap.keyStroke(enter, on: [Self.czech]) == enter)
	}

	@Test
	func dataThatIsNoLayoutIsRefused() {
		#expect(SimulatorHardwareLayout(uchr: Data()) == nil)
		#expect(SimulatorHardwareLayout(uchr: Data(repeating: 0xFF, count: 4096)) == nil)
	}

	// MARK: - Input modes

	private static let english = "en_US@sw=QWERTY;hw=Automatic"
	private static let czechMode = "cs_CZ@sw=Czech-Slovak;hw=Automatic"

	@Test
	func anAppKeepsTheKeyboardInUseWhenItStarted() {
		let switchedAt = Date(timeIntervalSince1970: 1000)
		let modes = SimulatorInputModes(preferences: [
			"KeyboardLastUsed": Self.czechMode,
			"KeyboardInputModeUpdateDate": switchedAt,
			"KeyboardsCurrentAndNext": [Self.czechMode, Self.english],
			"KeyboardLastUsedForLanguage": ["en_US": Self.english, "cs_CZ": Self.czechMode],
		], isCurrent: true)
		#expect(modes.certainMode(appStart: switchedAt + 1) == Self.czechMode)
		#expect(modes.certainMode(appStart: switchedAt - 1) == nil)
		#expect(modes.certainMode(appStart: nil) == nil)
		#expect(modes.all == [Self.czechMode, Self.english])
	}

	@Test
	func onlyWhatTheGuestExportedIsCertain() throws {
		let switchedAt = Date(timeIntervalSince1970: 1000)
		func preferences(_ mode: String) -> [String: Any] {
			["KeyboardLastUsed": mode, "KeyboardInputModeUpdateDate": switchedAt]
		}
		let data = try PropertyListSerialization.data(fromPropertyList: preferences(Self.czechMode), format: .xml, options: 0)

		let exported = SimulatorInputModes(exported: String(decoding: data, as: UTF8.self), file: preferences(Self.english))
		#expect(exported.certainMode(appStart: switchedAt + 1) == Self.czechMode)
		#expect(exported.all == [Self.czechMode])

		// The file may not know of the last switch yet: its keyboard is only a candidate.
		for missing in [nil, "", "Domain does not exist"] {
			let read = SimulatorInputModes(exported: missing, file: preferences(Self.english))
			#expect(read.certainMode(appStart: switchedAt + 1) == nil)
			#expect(read.all == [Self.english])
		}
	}

	@Test
	func aDeviceThatShowedNoKeyboardYetFallsBack() {
		let modes = SimulatorInputModes(preferences: [:], isCurrent: true, fallback: [Self.english])
		#expect(modes.certainMode(appStart: .now) == nil)
		#expect(modes.all == [Self.english])
	}

	@Test
	func theRuntimeSaysWhichLayoutAModeHas() throws {
		let root = FileManager.default.temporaryDirectory.appending(path: "layouts-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: root) }
		func write(_ plist: [String: Any], to path: String) throws {
			let file = root.appending(path: path)
			try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
			try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file)
		}
		try write(
			[
				"UIKeyboardSupportedInputModes": ["cs_CZ": ["HWLayouts": ["Czech", "Czech - QWERTY"]]],
				"UIKeyboardDefaultLanguageInputModes": ["cs": ["cs_CZ@sw=Czech-Slovak;hw=Automatic"]],
			],
			to: "System/Library/TextInput/TextInput_mul.bundle/InputMode_cs.plist"
		)
		try write(["Paste": "Vložit"], to: "System/Library/PrivateFrameworks/UIKitCore.framework/cs.lproj/Localizable.strings")

		let table = SimulatorLayoutTable(runtimeRoot: root)
		#expect(table.layoutName(forInputMode: Self.czechMode) == "Czech")
		#expect(table.layoutName(forInputMode: "cs_CZ@sw=Czech-Slovak;hw=French") == "French")
		#expect(table.layoutName(forInputMode: "emoji@sw=Emoji") == nil)
		#expect(table.layoutName(forInputMode: "../x@hw=Automatic") == nil)
		#expect(table.defaultInputModes(forLanguage: "cs-CZ") == [Self.czechMode])
		#expect(table.defaultInputModes(forLanguage: "xx") == [])
		#expect(table.pasteMenuTitles() == ["Paste", "Vložit"])
	}

	// MARK: - Pasting

	@Test
	func textIsCutIntoWhatIsPastedAndWhatIsAKey() {
		#expect(SimulatorHost.pieces(of: "ž\tb\n\nc", cutAt: { $0 == "\t" || $0.isNewline }) == ["ž", "\t", "b", "\n", "\n", "c"])
		#expect(SimulatorHost.pieces(of: "", cutAt: \.isNewline) == [])
		let (body, newlines) = SimulatorHost.trailingNewlines(of: "ž\nš\n\n")
		#expect(body == "ž\nš")
		#expect(newlines == ["\n", "\n"])
	}

	@Test
	func theEndOfAFieldIsTouchedClearOfItsButtons() {
		let field = CGRect(x: 20, y: 320, width: 361, height: 20)
		#expect(SimulatorAccessibility.endPoints(of: field, avoiding: []).first == CGPoint(x: 367, y: 330))
		let clear = CGRect(x: 361, y: 320, width: 20, height: 20)
		#expect(SimulatorAccessibility.endPoints(of: field, avoiding: [clear]).first == CGPoint(x: 307, y: 330))
		// A button elsewhere on the screen is no matter.
		#expect(SimulatorAccessibility.endPoints(of: field, avoiding: [clear.offsetBy(dx: 0, dy: 100)]).first == CGPoint(x: 367, y: 330))

		let area = CGRect(x: 0, y: 100, width: 300, height: 100)
		let points = SimulatorAccessibility.endPoints(of: area, avoiding: [])
		#expect(points.first == CGPoint(x: 286, y: 188))
		#expect(points.contains { $0.y < 120 })
		#expect(SimulatorAccessibility.endPoints(of: .null, avoiding: []).isEmpty)
	}

	private static func field(_ value: String, _ location: Int, _ length: Int = 0) -> SimulatorFieldText {
		SimulatorFieldText(value: value, length: value.utf16.count, selection: NSRange(location: location, length: length))
	}

	@Test
	func pastedTextIsExpectedWhereTheCaretWas() {
		#expect(Self.field("ab ž", 4).matches(Self.field("ab ", 3), plus: "ž"))
		#expect(Self.field("ažb", 2).matches(Self.field("ab", 1), plus: "ž"))
		#expect(Self.field("ž", 1).matches(Self.field("ab", 0, 2), plus: "ž"))
		// The space iOS puts between two words.
		#expect(!Self.field("ab ž", 4).matches(Self.field("ab", 2), plus: "ž"))
		#expect(!Self.field("a", 1).matches(Self.field("", 0), plus: "ž"))
		// A web page's text area.
		#expect(Self.field("ž\nš\n", 3).matches(Self.field("", 0), plus: "ž\nš"))
	}

	@Test
	func aPasswordIsTakenByItsLength() {
		#expect(Self.field("•••", 3).matches(Self.field("•", 1), plus: "žš"))
		#expect(!Self.field("••", 2).matches(Self.field("•", 1), plus: "žš"))
	}

	@Test
	func theEditMenuIsOpenedOnlyAtTheEndOfAFieldWithNothingSelected() throws {
		let point = CGPoint(x: 10, y: 20)
		func focused(_ text: SimulatorFieldText, endPoint: CGPoint? = point) -> SimulatorFocusedField {
			SimulatorFocusedField(endPoint: endPoint, isMultiline: false, text: text)
		}
		#expect(try SimulatorHost.pointForEditMenu(in: focused(Self.field("ab", 2))) == point)
		#expect(try SimulatorHost.pointForEditMenu(in: focused(Self.field("", 0))) == point)
		// A field that does not say where its caret is.
		#expect(try SimulatorHost.pointForEditMenu(in: focused(SimulatorFieldText(value: "ab", length: 2))) == point)

		func refusal(_ field: SimulatorFocusedField?) -> String {
			let error = #expect(throws: SimulatorError.self) { try SimulatorHost.pointForEditMenu(in: field) }
			return error?.localizedDescription ?? ""
		}
		#expect(refusal(nil).contains("no text field has the keyboard's focus"))
		#expect(refusal(focused(Self.field("ab", 2), endPoint: nil)).contains("is covered"))
		#expect(refusal(focused(Self.field("ab", 1))).contains("the caret is elsewhere"))
		// Also when the selection ends where the text does.
		#expect(refusal(focused(Self.field("ab", 0, 2))).contains("text is selected"))
		#expect(refusal(focused(Self.field("ab", 0, 1))).contains("text is selected"))
	}

	// MARK: - Entering

	/// Enters `text` on a US keyboard, noting what is pressed and pasted, in order.
	private static func enter(
		_ text: String,
		isTextView: () throws -> Bool = { false },
		press: () throws -> Void = {},
		paste: (String) throws -> SimulatorHost.PasteResult = { _ in .init() }
	) async -> (steps: [String], result: Result<SimulatorTypingOutcome, Error>) {
		var steps: [String] = []
		do {
			let outcome = try await SimulatorHost.enter(
				text,
				layouts: [],
				isTextViewFocused: { try isTextView() },
				press: { strokes in
					try press()
					steps.append("press \(strokes.count)")
				},
				paste: { piece in
					let result = try paste(piece)
					steps.append("paste \(piece)")
					return result
				}
			)
			return (steps, .success(outcome))
		}
		catch {
			return (steps, .failure(error))
		}
	}

	@Test
	func onlyLinesWithoutKeysArePasted() async throws {
		let typed = await Self.enter("ab\ncd")
		#expect(typed.steps == ["press 5"])
		#expect(try typed.result.get() == SimulatorTypingOutcome())

		let mixed = await Self.enter("ab\nž c\td\n")
		#expect(mixed.steps == ["press 2", "press 1", "paste ž c", "press 1", "press 1", "press 1"])
		#expect(try mixed.result.get() == SimulatorTypingOutcome(pasted: true))
	}

	@Test
	func aTextViewTakesItsLinesInOnePaste() async {
		#expect(await Self.enter("a\nž\n", isTextView: { true }).steps == ["paste a\nž", "press 1"])
		#expect(await Self.enter("a\nž\n", isTextView: { false }).steps == ["press 1", "press 1", "paste ž", "press 1"])
	}

	@Test
	func whatAFieldReadsInsteadIncludesWhatWasTypedAfter() async throws {
		let entered = await Self.enter("ž\nb\tš", paste: { piece in
			SimulatorHost.PasteResult(unexpectedValue: piece == "ž" ? "x ž" : nil, isUnverified: piece == "ž")
		})
		#expect(try entered.result.get() == SimulatorTypingOutcome(pasted: true, unexpectedValues: ["x ž\nb"], isUnverified: true))
	}

	private struct Refusal: Error {}

	private static func entered(before error: Error?) -> String? {
		guard case let .typedPartly(entered, _) = error as? SimulatorError else {
			return nil
		}
		return entered
	}

	@Test
	func aFailureOnceTextIsEnteredSaysHowMuch() async {
		// The second line's paste, and the key press after a paste.
		let paste = await Self.enter("ab\nž", paste: { _ in throw Refusal() })
		#expect(Self.entered(before: paste.result.failure) == "ab\n")
		let press = await Self.enter("ž\nb", press: { throw Refusal() })
		#expect(Self.entered(before: press.result.failure) == "ž")
		// Reading, after a tab, whether the next field is a text view.
		let read = await Self.enter("ž\ta\nš", isTextView: { throw Refusal() })
		#expect(Self.entered(before: read.result.failure) == "ž\t")
	}

	@Test
	func aFailureBeforeAnyTextIsEnteredIsPassedOn() async {
		let paste = await Self.enter("ž\nb", paste: { _ in throw Refusal() })
		#expect(paste.result.failure is Refusal)
		let press = await Self.enter("ab", press: { throw Refusal() })
		#expect(press.result.failure is Refusal)
	}

	@Test
	func aFailurePartwaySaysWhatWasEntered() {
		let error = SimulatorError.typedPartly(entered: "Hello\n", reason: "It stopped.")
		#expect(error.localizedDescription == "Only \"Hello\n\" was entered, so do not type that again. It stopped.")
	}

	// MARK: - Order

	@Test
	func typingOnADeviceWaitsForTheTypingBeforeIt() async throws {
		let log = OSAllocatedUnfairLock<[String]>(initialState: [])
		@Sendable func work(_ name: String) async throws {
			log.withLock { $0.append("\(name) began") }
			try await Task.sleep(for: .milliseconds(20))
			log.withLock { $0.append("\(name) ended") }
		}
		let udid = UUID().uuidString
		await #expect(throws: SimulatorError.noBootedDevice) {
			// One that fails does not hold up the next.
			try await SimulatorHost.shared.inTypingOrder(udid: udid) { throw SimulatorError.noBootedDevice }
		}
		async let first: Void = SimulatorHost.shared.inTypingOrder(udid: udid) { try await work("one") }
		async let second: Void = SimulatorHost.shared.inTypingOrder(udid: udid) { try await work("two") }
		_ = try await (first, second)
		let entries = log.withLock { $0 }
		#expect(entries.count == 4)
		#expect(entries[0].hasSuffix("began") && entries[1] == entries[0].replacing("began", with: "ended"))
	}

	@Test
	func typingCancelledBeforeItsTurnDoesNotHappen() async throws {
		let udid = UUID().uuidString
		let (gate, open) = AsyncStream.makeStream(of: Void.self)
		let first = Task {
			try await SimulatorHost.shared.inTypingOrder(udid: udid) {
				for await _ in gate {}
			}
		}
		let hasTyped = OSAllocatedUnfairLock(initialState: false)
		// Give the first its turn before the second asks.
		try await Task.sleep(for: .milliseconds(50))
		let second = Task {
			try await SimulatorHost.shared.inTypingOrder(udid: udid) { hasTyped.withLock { $0 = true } }
		}
		second.cancel()
		open.finish()
		try await first.value
		await #expect(throws: CancellationError.self) { try await second.value }
		#expect(hasTyped.withLock { $0 } == false)
	}
}

private extension Result {
	var failure: Failure? {
		guard case let .failure(error) = self else {
			return nil
		}
		return error
	}
}
