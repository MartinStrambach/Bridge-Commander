import Foundation
import os

/// The keyboards a device was used with, from the guest's preferences.
struct SimulatorInputModes: Equatable, Sendable {
	/// The keyboard in use, e.g. `cs_CZ@sw=Czech-Slovak;hw=Automatic`. Nil on a device that has
	/// not shown a keyboard yet.
	var lastUsed: String?
	/// Every keyboard the preferences name, `lastUsed` first.
	var all: [String]
	/// When the keyboard was last switched.
	var switchedAt: Date?
	/// Whether the preferences are those of now. The file they are written to lags a switch by up
	/// to 10 s, so it may not know of the last one yet.
	var isCurrent: Bool

	/// From what the guest's preferences daemon `exported`, or if that is missing or no property
	/// list, from the `file`.
	init(exported: String?, file: @autoclosure () -> [String: Any], fallback: @autoclosure () -> [String] = []) {
		let current = exported.flatMap {
			try? PropertyListSerialization.propertyList(from: Data($0.utf8), format: nil) as? [String: Any]
		}
		self.init(preferences: current ?? file(), isCurrent: current != nil, fallback: fallback())
	}

	/// From `com.apple.keyboard.preferences`, and for a device that has not shown a keyboard yet,
	/// `fallback`.
	init(preferences: [String: Any], isCurrent: Bool, fallback: @autoclosure () -> [String] = []) {
		self.lastUsed = preferences["KeyboardLastUsed"] as? String
		self.isCurrent = isCurrent
		self.switchedAt = preferences["KeyboardInputModeUpdateDate"] as? Date
		let byLanguage = preferences["KeyboardLastUsedForLanguage"] as? [String: String] ?? [:]
		let recent = preferences["KeyboardsCurrentAndNext"] as? [String] ?? []
		var all: [String] = []
		for mode in [lastUsed].compactMap(\.self) + recent + byLanguage.values.sorted() where !all.contains(mode) {
			all.append(mode)
		}
		self.all = all.isEmpty ? fallback() : all
	}

	/// The keyboard an app started at `appStart` reads keys with, or nil when it may be any of them.
	/// An app keeps the hardware layout of the keyboard in use when it started, whatever is
	/// switched to later (checked live, 2026-12-28). So it is the last one used, if that was chosen
	/// before the app started, and the preferences know of every switch.
	func certainMode(appStart: Date?) -> String? {
		guard isCurrent, let lastUsed, let appStart, let switchedAt, switchedAt < appStart else {
			return nil
		}
		return lastUsed
	}
}

/// The hardware keyboard layouts of a simulator runtime. Each is read once.
final class SimulatorLayoutTable: Sendable {
	private let runtimeRoot: URL
	private let layouts = OSAllocatedUnfairLock<[String: SimulatorHardwareLayout]>(initialState: [:])
	private let pasteTitles = OSAllocatedUnfairLock<Set<String>?>(initialState: nil)

	init(runtimeRoot: URL) {
		self.runtimeRoot = runtimeRoot
	}

	/// The layout an input mode has its hardware keys read with: the one it names (`hw=French`),
	/// or for `hw=Automatic` the first the runtime lists for the mode. Nil for a mode with none,
	/// such as the emoji keyboard.
	func layout(forInputMode identifier: String) -> SimulatorHardwareLayout? {
		guard let name = layoutName(forInputMode: identifier) else {
			return nil
		}
		if let known = layouts.withLock({ $0[name] }) {
			return known
		}
		let bundle = runtimeRoot.appending(path: "System/Library/KeyboardLayouts/USBKeyboardLayouts.bundle")
		guard
			let entry = Self.propertyList(at: bundle.appending(path: "USBKeyboardLayouts.plist"))?[name] as? [String: Any],
			let file = entry["KeyLayoutFileName"] as? String,
			let uchr = try? Data(contentsOf: bundle.appending(path: "uchrs").appending(path: file)),
			let layout = SimulatorHardwareLayout(uchr: uchr)
		else {
			return nil
		}
		layouts.withLock { $0[name] = layout }
		return layout
	}

	func layoutName(forInputMode identifier: String) -> String? {
		let parts = identifier.split(separator: "@", maxSplits: 1).map(String.init)
		guard let mode = parts.first else {
			return nil
		}
		let hardware = parts.dropFirst().first?
			.split(separator: ";")
			.first { $0.hasPrefix("hw=") }
			.map { String($0.dropFirst(3)) }
		if let hardware, hardware != "Automatic" {
			return hardware
		}
		let language = String(mode.prefix { $0 != "_" && $0 != "-" })
		let modes = inputModes(language: language)?["UIKeyboardSupportedInputModes"] as? [String: [String: Any]]
		return (modes?[mode]?["HWLayouts"] as? [String])?.first
	}

	/// What the runtime says of a language's keyboards.
	private func inputModes(language: String) -> [String: Any]? {
		// The language goes into a path, and comes from the guest.
		guard !language.isEmpty, language.allSatisfy({ $0.isASCII && $0.isLetter }) else {
			return nil
		}
		// A language with few modes has no bundle of its own and is described in the `mul` one.
		return [language, "mul"].lazy.compactMap { [runtimeRoot] bundle in
			Self.propertyList(at: runtimeRoot.appending(path: "System/Library/TextInput/TextInput_\(bundle).bundle/InputMode_\(language).plist"))
		}
		.first
	}

	/// The keyboards a language such as `cs-CZ` or `en` starts with.
	func defaultInputModes(forLanguage language: String) -> [String] {
		let parts = language.split { $0 == "-" || $0 == "_" }.map(String.init)
		guard let base = parts.first, let modes = inputModes(language: base)?["UIKeyboardDefaultLanguageInputModes"] as? [String: [String]] else {
			return []
		}
		// `cs_CZ`, else `cs`.
		return (1...parts.count).reversed().lazy.compactMap { modes[parts.prefix($0).joined(separator: "_")] }.first ?? []
	}

	/// What the edit menu's Paste is called, in every language of the runtime.
	func pasteMenuTitles() -> Set<String> {
		if let known = pasteTitles.withLock(\.self) {
			return known
		}
		let framework = runtimeRoot.appending(path: "System/Library/PrivateFrameworks/UIKitCore.framework")
		let folders = (try? FileManager.default.contentsOfDirectory(at: framework, includingPropertiesForKeys: nil)) ?? []
		var titles: Set<String> = ["Paste"]
		for folder in folders where folder.pathExtension == "lproj" {
			if let title = Self.propertyList(at: folder.appending(path: "Localizable.strings"))?["Paste"] as? String, !title.isEmpty {
				titles.insert(title)
			}
		}
		pasteTitles.withLock { [titles] in $0 = titles }
		return titles
	}

	private static func propertyList(at url: URL) -> [String: Any]? {
		guard let data = try? Data(contentsOf: url) else {
			return nil
		}
		return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
	}
}
