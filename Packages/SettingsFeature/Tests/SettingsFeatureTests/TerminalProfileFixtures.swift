import Settings

// The same fixtures as SettingsTests' (in `TerminalThemeSelectionTests.swift`): a test target
// cannot use another package's test helpers.
extension TerminalProfile {
	static func fixture(name: String, ansi: [TerminalRGB]? = nil) -> TerminalProfile {
		TerminalProfile(
			name: name,
			foreground: TerminalRGB(red: 0.8, green: 0.8, blue: 0.8),
			background: TerminalRGB(red: 0.1, green: 0.1, blue: 0.2),
			ansi: ansi
		)
	}

	static func fixtureAnsi(count: Int = TerminalProfile.ansiColorCount) -> [TerminalRGB] {
		(0 ..< count).map { index in
			TerminalRGB(red: Double(index) / 16, green: 0.5, blue: 0.25)
		}
	}
}
