import CoreServices
import Foundation

/// The keys that type each character of one hardware keyboard layout, dead-key pairs included.
///
/// Read from the layout file the guest itself types with: a `uchr` resource like macOS's, except
/// that its tables are indexed by USB HID usage. What every key types, alone and after every dead
/// key, is asked of `UCKeyTranslate` and turned round. After idb's `KeyboardLayoutMap` (MIT).
struct SimulatorHardwareLayout: Sendable {
	private let strokes: [Character: [SimulatorKeyStroke]]

	/// For tests.
	init(strokes: [Character: [SimulatorKeyStroke]]) {
		self.strokes = strokes
	}

	/// `uchr` has to come from a simulator runtime: `UCKeyTranslate` follows the offsets it finds
	/// in it, unchecked. Nil when it is not layout data at all.
	init?(uchr: Data) {
		let isLayout = uchr.count > 1024 && uchr.withUnsafeBytes {
			$0.loadUnaligned(as: UInt16.self) == UInt16(kUCKeyLayoutHeaderFormat)
		}
		guard isLayout else {
			return nil
		}
		self.strokes = Self.strokes(uchr: uchr)
	}

	/// The strokes that type `character`, or nil when the layout cannot.
	func keyStrokes(for character: Character) -> [SimulatorKeyStroke]? {
		strokes[character]
	}

	// MARK: - Inverting a layout

	/// The printing keys: letters and digits, space to backslash, semicolon to slash, the ISO key
	/// beside left shift and the two extra JIS keys.
	private static let keys: [UInt64] = Array(0x04...0x27) + Array(0x2C...0x31) + Array(0x33...0x38) + [0x64, 0x87, 0x89]

	/// Cheapest first, so the first key found for a character is the one to keep.
	private static let modifiers: [[UInt64]] = [
		[],
		[SimulatorKeyboardMap.leftShift],
		[SimulatorKeyboardMap.leftOption],
		[SimulatorKeyboardMap.leftShift, SimulatorKeyboardMap.leftOption],
	]

	private static func strokes(uchr: Data) -> [Character: [SimulatorKeyStroke]] {
		let keys = modifiers.flatMap { modifiers in Self.keys.map { SimulatorKeyStroke(usage: $0, modifiers: modifiers) } }
		let alone = keys.map { translate($0, uchr: uchr, deadKeyState: 0) }

		// A finished composition can leave a state behind. Most change nothing for the next key;
		// one that does would garble what is typed after it.
		var harmless: [UInt32: Bool] = [0: true]
		func isHarmless(_ state: UInt32) -> Bool {
			if let known = harmless[state] {
				return known
			}
			let result = zip(keys, alone).allSatisfy { translate($0, uchr: uchr, deadKeyState: state).text == $1.text }
			harmless[state] = result
			return result
		}

		var strokes: [Character: [SimulatorKeyStroke]] = [:]
		var deadKeys: [(stroke: SimulatorKeyStroke, state: UInt32)] = []
		for (key, typed) in zip(keys, alone) {
			if typed.text.isEmpty, typed.state != 0 {
				deadKeys.append((key, typed.state))
			}
			else if typed.text.count == 1, let character = typed.text.first, strokes[character] == nil, isHarmless(typed.state) {
				strokes[character] = [key]
			}
		}
		for dead in deadKeys {
			// A key that types nothing alone ends the dead key differently in the guest than here.
			for (key, typed) in zip(keys, alone) where !typed.text.isEmpty {
				// One character is a composition; two are the dead key's and the key's own.
				let composed = translate(key, uchr: uchr, deadKeyState: dead.state)
				if composed.text.count == 1, let character = composed.text.first, strokes[character] == nil, isHarmless(composed.state) {
					strokes[character] = [dead.stroke, key]
				}
			}
		}
		return strokes
	}

	private static func translate(_ stroke: SimulatorKeyStroke, uchr: Data, deadKeyState: UInt32) -> (text: String, state: UInt32) {
		// Carbon's `shiftKey` and `optionKey` event modifiers, shifted down a byte.
		let modifiers: UInt32 = (stroke.modifiers.contains(SimulatorKeyboardMap.leftShift) ? 0x02 : 0)
			| (stroke.modifiers.contains(SimulatorKeyboardMap.leftOption) ? 0x08 : 0)
		var state = deadKeyState
		var length = 0
		var characters = [UniChar](repeating: 0, count: 8)
		let status = uchr.withUnsafeBytes { bytes in
			UCKeyTranslate(
				bytes.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self),
				UInt16(stroke.usage),
				UInt16(kUCKeyActionDown),
				modifiers,
				0,
				0,
				&state,
				characters.count,
				&length,
				&characters
			)
		}
		guard status == noErr else {
			return ("", 0)
		}
		return (String(utf16CodeUnits: characters, count: min(length, characters.count)), state)
	}
}

extension SimulatorKeyboardMap {
	/// The strokes that type `text` whichever of `layouts` the guest reads them with, or nil when
	/// one of them lacks a character or types it with another key. With no layouts, those of a US
	/// keyboard.
	static func keyStrokes(for text: String, on layouts: [SimulatorHardwareLayout]) -> [SimulatorKeyStroke]? {
		guard let first = layouts.first else {
			return try? keyStrokes(for: text).get()
		}
		var strokes: [SimulatorKeyStroke] = []
		for character in text.precomposedStringWithCanonicalMapping {
			if ["\n", "\r", "\r\n", "\t"].contains(character), let stroke = keyStroke(for: character) {
				strokes.append(stroke)
				continue
			}
			guard
				let typed = first.keyStrokes(for: character),
				layouts.dropFirst().allSatisfy({ $0.keyStrokes(for: character) == typed })
			else {
				return nil
			}
			strokes += typed
		}
		return strokes
	}

	/// `stroke`, given as on a US keyboard ("cmd+z"), as the key that has the same character on
	/// all of `layouts`. Itself when it is not a character's key or they do not agree on one.
	static func keyStroke(_ stroke: SimulatorKeyStroke, on layouts: [SimulatorHardwareLayout]) -> SimulatorKeyStroke {
		let isShifted = stroke.modifiers.contains(leftShift)
		guard
			let character = usCharacter(usage: stroke.usage, isShifted: isShifted),
			let strokes = keyStrokes(for: String(character), on: layouts),
			strokes.count == 1
		else {
			return stroke
		}
		let others = stroke.modifiers.filter { $0 != leftShift && !strokes[0].modifiers.contains($0) }
		return SimulatorKeyStroke(usage: strokes[0].usage, modifiers: strokes[0].modifiers + others)
	}

	private static func usCharacter(usage: UInt64, isShifted: Bool) -> Character? {
		usCharacters[SimulatorKeyStroke(usage: usage, modifiers: isShifted ? [leftShift] : [])]
	}

	private static let usCharacters: [SimulatorKeyStroke: Character] = {
		// Not space, which every layout has where it is, nor the control characters.
		let printing = (UInt8(ascii: "!")...UInt8(ascii: "~")).map { Character(UnicodeScalar($0)) }
		return Dictionary(uniqueKeysWithValues: printing.compactMap { character in keyStroke(for: character).map { ($0, character) } })
	}()
}
