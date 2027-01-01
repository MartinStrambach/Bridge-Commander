import ClaudeCode
import Foundation
import Testing

@testable import Settings

/// A Claude Code config directory of its own, so that no test goes near the real one.
private final class TemporaryConfig {
	static let app = "test.app"

	let directory: URL
	let connection: ClaudeUsageConnection

	/// - Parameter name: A space and a quote, which the command has to survive.
	init(settings: String? = nil, name: String = "it's a config") throws {
		let root = FileManager.default.temporaryDirectory.appending(component: "ClaudeUsage-\(UUID().uuidString)")
		directory = root.appending(component: name)
		connection = ClaudeUsageConnection(configDirectory: directory, appIdentifier: Self.app)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		if let settings {
			try write(settings)
		}
	}

	deinit {
		try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: usage.path)
		try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
	}

	var settingsFile: URL { directory.appending(component: "settings.json") }
	var ownDirectory: URL { directory.appending(component: "bridge-commander") }
	var usage: URL { ownDirectory.appending(component: "usage") }

	var settings: String? {
		try? String(contentsOf: settingsFile, encoding: .utf8)
	}

	var exists: Bool {
		FileManager.default.fileExists(atPath: ownDirectory.path)
	}

	func write(_ settings: String) throws {
		try Data(settings.utf8).write(to: settingsFile)
	}

	func otherApp(installed: Bool = true) -> ClaudeUsageConnection {
		ClaudeUsageConnection(configDirectory: directory, appIdentifier: "other.app", isAppInstalled: { _ in installed })
	}

	/// The settings of someone whose status line runs `command`.
	static func settings(running command: String) throws -> String {
		let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["type": "command", "command": command]])
		return String(decoding: data, as: UTF8.self)
	}

	struct Output: Equatable {
		var text: String
		var status: Int32
	}

	/// Runs the status line from the settings file the way Claude Code does.
	func runStatusLine(
		_ input: String = session(),
		environment: [String: String] = [:]
	) throws -> Output {
		let statusLineCommand = try ClaudeSettingsText(data: Data(contentsOf: settingsFile)).statusLineCommand()
		let command = try #require(statusLineCommand)
		let inputFile = directory.appending(component: "input-\(UUID().uuidString)")
		try Data(input.utf8).write(to: inputFile)

		let process = Process()
		process.executableURL = URL(filePath: "/bin/sh")
		process.arguments = ["-c", command]
		process.currentDirectoryURL = directory
		process.environment = ["PATH": "/usr/bin:/bin", "HOME": directory.path, "CLAUDE_CONFIG_DIR": directory.path]
			.merging(environment) { $1 }
		process.standardInput = try FileHandle(forReadingFrom: inputFile)
		let output = Pipe()
		process.standardOutput = output
		process.standardError = output
		try process.run()
		let data = output.fileHandleForReading.readDataToEndOfFile()
		process.waitUntilExit()
		return Output(text: String(decoding: data, as: UTF8.self), status: process.terminationStatus)
	}

	/// What Claude Code hands to a status line, with names and prose that look like the limits.
	static func session(
		_ id: String = "3f1c-a",
		rateLimits: String? = #"{"five_hour":{"used_percentage":37.5,"resets_at":4102444800},"seven_day":{"used_percentage":12,"resets_at":4102444900}}"#
	) -> String {
		#"{"session_id":"\#(id)","cwd":"/tmp/it's \"rate_limits\":{\"five_hour\":{}}","model":{"id":"x","display_name":"Opus"},"secret":"do not save""#
			+ (rateLimits.map { #","rate_limits":\#($0)"# } ?? "") + #","vim":{"mode":"NORMAL"}}"#
	}

	func savedFiles() throws -> [String] {
		try FileManager.default.contentsOfDirectory(atPath: usage.path).sorted()
	}
}

private let now = Date(timeIntervalSince1970: 4_000_000_000)

struct ClaudeUsageConnectionTests {
	private static let existing = #"""
	{
	  "model": "opus",
	  "statusLine": {
	    "type": "command",
	    "command": "jq -r '\"[\\(.model.display_name)]\"'",
	    "padding": 0,
	    "refreshInterval": 5
	  },
	  "env": {"A":   "b"}
	}
	"""#

	// MARK: - Settings file

	@Test(arguments: [existing, "{}", "{\n  \"model\": \"opus\"\n}\n"])
	func disconnectingPutsTheFileBackAsItWas(settings: String) throws {
		let config = try TemporaryConfig(settings: settings)
		#expect(try config.connection.status() == .notConnected)
		try config.connection.connect()
		#expect(try config.connection.status() == .connected)
		#expect(config.settings != settings)

		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == settings)
		#expect(!config.exists)
		#expect(try config.connection.status() == .notConnected)
	}

	/// The exact text, because disconnecting recognises the command by it: a change here leaves
	/// those already connected unable to disconnect.
	@Test func connectingChangesOnlyTheCommand() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		#expect(
			config.settings == #"""
			{
			  "model": "opus",
			  "statusLine": {
			    "type": "command",
			    "command": "/bin/sh -c '[ -f \"$0\" ] && [ -r \"$0\" ] && [ -x \"$0\" ] && exec /bin/bash -p \"$0\" \"$@\"; [ $# = 0 ] || exec /bin/sh -c \"$1\"' \"${CLAUDE_CONFIG_DIR:-$HOME/.claude}/bridge-commander/statusline.sh\" 'jq -r '\\''\"[\\(.model.display_name)]\"'\\'''",
			    "padding": 0,
			    "refreshInterval": 5
			  },
			  "env": {"A":   "b"}
			}
			"""#
		)
	}

	@Test func connectingTwiceDoesNotWrapTheWrapper() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		let connected = config.settings
		try config.connection.connect()
		#expect(config.settings == connected)
		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == Self.existing)
	}

	@Test func aMissingSettingsFileIsCreated() throws {
		let config = try TemporaryConfig()
		try config.connection.connect()
		#expect(try config.connection.status() == .connected)
		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == "{\n}\n")
	}

	@Test func aStatusLineChangedSinceIsLeftAlone() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		let changed = try TemporaryConfig.settings(running: "echo mine")
		try config.write(changed)
		#expect(try config.connection.status() == .replaced)
		#expect(try config.connection.disconnect() == .leftChanged)
		#expect(config.settings == changed)
		#expect(!config.exists)
	}

	@Test func aStatusLineTakenOutSinceStaysOut() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		try config.write("{}")
		#expect(try config.connection.status() == .replaced)
		#expect(try config.connection.disconnect() == .leftChanged)
		#expect(config.settings == "{}")
	}

	@Test func connectingAgainTakesTheNewStatusLineAsTheOriginal() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		let changed = try TemporaryConfig.settings(running: "echo mine")
		try config.write(changed)
		try config.connection.connect()
		#expect(try config.runStatusLine().text == "mine\n")
		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == changed)
	}

	/// The user's command is an argument in the settings, and can be edited there.
	@Test func anEditedOriginalIsTheOnePutBack() throws {
		let original = try TemporaryConfig.settings(running: "echo old")
		let config = try TemporaryConfig(settings: original)
		try config.connection.connect()
		try config.write(#require(config.settings).replacingOccurrences(of: "echo old", with: "echo new"))
		#expect(try config.connection.status() == .connected)
		#expect(try config.runStatusLine().text == "new\n")
		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == original.replacingOccurrences(of: "echo old", with: "echo new"))
	}

	/// Guessing what is the user's there could lose some of it.
	@Test(arguments: ["2>/dev/null", "| cat", "'second'", "'"])
	func aCommandThatCannotBeTakenApartStays(addition: String) throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "echo mine"))
		try config.connection.connect()
		let changed = try TemporaryConfig.settings(running: ClaudeUsageConnection.command + " 'echo mine' " + addition)
		try config.write(changed)
		#expect(try config.connection.status() == .altered)
		#expect(throws: ClaudeUsageConnection.Failure.self) { try config.connection.disconnect() }
		#expect(throws: ClaudeUsageConnection.Failure.self) { try config.connection.connect() }
		#expect(config.settings == changed)
		#expect(config.exists)

		// Neither works without this build's marker either.
		try FileManager.default.removeItem(at: config.ownDirectory)
		#expect(try config.connection.status() == .altered)
		// What the page tells the user to do.
		try config.write(TemporaryConfig.settings(running: "echo mine"))
		#expect(try config.connection.status() == .notConnected)
	}

	/// Another Mac gets the connected file, connects, disconnects, and its file comes back.
	@Test func settingsSyncedBetweenTwoMacsKeepTheCommand() throws {
		let original = try TemporaryConfig.settings(running: "echo mine")
		let first = try TemporaryConfig(settings: original)
		try first.connection.connect()

		let second = try TemporaryConfig(settings: first.settings, name: "another home")
		#expect(try second.connection.status() == .inSettingsOnly(usedByOtherApp: false))
		#expect(try second.runStatusLine() == .init(text: "mine\n", status: 0))
		try second.connection.connect()
		#expect(second.settings == first.settings)
		#expect(try second.runStatusLine().text == "mine\n")
		#expect(try !second.savedFiles().isEmpty)
		#expect(try second.connection.disconnect() == .restored)
		#expect(second.settings == original)

		try first.write(#require(second.settings))
		#expect(try first.connection.status() == .replaced)
		#expect(try first.connection.disconnect() == .leftChanged)
		#expect(first.settings == original)
	}

	@Test func settingsSyncedBackAfterDisconnectingCanBeDisconnectedAgain() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		let connected = try #require(config.settings)
		_ = try config.connection.disconnect()
		try config.write(connected)
		#expect(try config.connection.status() == .inSettingsOnly(usedByOtherApp: false))
		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == Self.existing)
		#expect(try config.connection.status() == .notConnected)
	}

	@Test func aBrokenFileIsNoProblemBeforeConnecting() throws {
		let config = try TemporaryConfig(settings: "{ not json")
		#expect(try config.connection.status() == .notConnected)
	}

	@Test func theFolderIsNotNeededToPutTheCommandBack() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		try FileManager.default.removeItem(at: config.ownDirectory)
		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == Self.existing)
	}

	@Test func aFolderThatCannotBeReadChangesNothing() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		let connected = config.settings
		try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: config.ownDirectory.path)
		defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: config.ownDirectory.path) }
		#expect(throws: (any Error).self) { try config.connection.disconnect() }
		#expect(config.settings == connected)
	}

	@Test func aReadOnlyFileIsRefused() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: config.settingsFile.path)
		#expect(throws: ClaudeUsageConnection.Failure.self) { try config.connection.connect() }
		#expect(config.settings == Self.existing)
		#expect(!config.exists)

		try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: config.settingsFile.path)
		try config.connection.connect()
		let connected = config.settings
		try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: config.settingsFile.path)
		#expect(throws: ClaudeUsageConnection.Failure.self) { try config.connection.disconnect() }
		#expect(config.settings == connected)
		#expect(try config.connection.status() == .connected)
		#expect(try FileManager.default.contentsOfDirectory(atPath: config.directory.path).sorted() == ["bridge-commander", "settings.json"])
	}

	@Test(arguments: ["{ not json", #"{"statusLine": "text"}"#, #"{"a": 1,}"#])
	func refusesSettingsItCannotEdit(settings: String) throws {
		let config = try TemporaryConfig(settings: settings)
		#expect(throws: ClaudeSettingsError.self) { try config.connection.connect() }
		#expect(config.settings == settings)
		#expect(!config.exists)
	}

	@Test func settingsBrokenSinceStayAndSoDoesTheScript() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		try config.connection.connect()
		try config.write("{ not json")
		#expect(throws: ClaudeSettingsError.self) { try config.connection.connect() }
		#expect(throws: ClaudeSettingsError.self) { try config.connection.disconnect() }
		#expect(config.settings == "{ not json")
		#expect(config.exists)
		// Still connected once the file is right again.
		#expect(throws: ClaudeSettingsError.self) { try config.connection.status() }
	}

	@Test func aLinkStaysALink() throws {
		let config = try TemporaryConfig()
		let dotfiles = config.directory.appending(component: "dotfiles")
		try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
		let target = dotfiles.appending(component: "claude.json")
		try Data(Self.existing.utf8).write(to: target)
		try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
		try FileManager.default.createSymbolicLink(atPath: config.settingsFile.path, withDestinationPath: "dotfiles/claude.json")

		try config.connection.connect()
		#expect(try config.connection.status() == .connected)
		#expect(try String(contentsOf: target, encoding: .utf8) != Self.existing)
		_ = try config.connection.disconnect()

		#expect(try FileManager.default.destinationOfSymbolicLink(atPath: config.settingsFile.path) == "dotfiles/claude.json")
		#expect(try String(contentsOf: target, encoding: .utf8) == Self.existing)
		#expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o640)
		#expect(try FileManager.default.contentsOfDirectory(atPath: dotfiles.path) == ["claude.json"])
	}

	@Test func aLinkToNothingIsRefused() throws {
		let config = try TemporaryConfig()
		try FileManager.default.createSymbolicLink(atPath: config.settingsFile.path, withDestinationPath: "gone.json")
		#expect(throws: ClaudeUsageConnection.Failure.self) { try config.connection.connect() }
		#expect(try FileManager.default.contentsOfDirectory(atPath: config.directory.path) == ["settings.json"])
	}

	@Test func withoutAConfigDirectoryNothingIsCreated() throws {
		let config = try TemporaryConfig()
		try FileManager.default.removeItem(at: config.directory)
		#expect(throws: ClaudeUsageConnection.Failure.self) { try config.connection.connect() }
		#expect(!FileManager.default.fileExists(atPath: config.directory.path))
	}

	// MARK: - Two builds of the app

	@Test func theLastBuildToDisconnectRestoresTheStatusLine() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		let other = config.otherApp()
		try config.connection.connect()
		try other.connect()
		#expect(try config.connection.disconnect() == .keptForOtherApp)
		#expect(try config.connection.status() == .inSettingsOnly(usedByOtherApp: true))
		// Asked again, it still does not cut the other build off.
		#expect(try config.connection.disconnect() == .keptForOtherApp)
		#expect(try other.status() == .connected)
		#expect(try other.disconnect() == .restored)
		#expect(config.settings == Self.existing)
	}

	/// Nothing is kept for the other build once the script is no longer in the settings.
	@Test func aStatusLineChangedSinceIsNotReportedAsKept() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		let other = config.otherApp()
		try config.connection.connect()
		try other.connect()
		try config.write("{}")
		#expect(try config.connection.disconnect() == .leftChanged)
		#expect(try other.status() == .replaced)
		try other.connect()
		#expect(try other.status() == .connected)
		#expect(try other.disconnect() == .restored)
		#expect(config.settings == "{}")
	}

	@Test func aDeletedBuildDoesNotKeepTheScript() throws {
		let config = try TemporaryConfig(settings: Self.existing)
		let other = config.otherApp(installed: false)
		try config.connection.connect()
		try other.connect()
		#expect(try other.disconnect() == .restored)
		#expect(config.settings == Self.existing)
	}

	@Test func anOlderScriptIsReplacedAndANewerOneKept() throws {
		let config = try TemporaryConfig()
		try config.connection.connect()
		let script = config.ownDirectory.appending(component: "statusline.sh")

		try Data("#!/bin/bash\n# Version 0\n".utf8).write(to: script)
		try config.connection.connect()
		#expect(try String(contentsOf: script, encoding: .utf8) == ClaudeStatusLineScript.text)

		let newer = "#!/bin/bash\n# Version \(ClaudeStatusLineScript.version + 1)\n"
		try Data(newer.utf8).write(to: script)
		try config.connection.connect()
		#expect(try String(contentsOf: script, encoding: .utf8) == newer)
	}

	@Test func theScriptCarriesItsVersion() {
		#expect(ClaudeStatusLineScript.version(of: ClaudeStatusLineScript.text) == ClaudeStatusLineScript.version)
	}

	// MARK: - Running the script

	/// What a shell would act on, in the command and in the path to the script.
	private static let awkward = "$(touch $HOME/ran) `touch $HOME/ran` 'single' \"double\" & new\nline \\ $0 %s é;"

	@Test(arguments: [awkward, "plain"], [
		awkward,
		"printf '%s|' \"$(echo 'in $(x)')\" `echo tick` \"it's\" & wait\nprintf '<%s>' '\"' \"\\\\\" '$HOME' \"$#\"; cat",
		"",
	])
	func awkwardCharactersChangeNothing(name: String, command: String) throws {
		// A path cannot hold a slash.
		let config = try TemporaryConfig(
			settings: TemporaryConfig.settings(running: command),
			name: name.replacingOccurrences(of: "/", with: ":")
		)
		let original = config.settings
		let plain = try config.runStatusLine()
		try config.connection.connect()
		#expect(try config.runStatusLine() == plain)
		#expect(try config.savedFiles().count == 2)

		try FileManager.default.removeItem(at: config.ownDirectory)
		#expect(try config.runStatusLine() == plain)
		try config.connection.connect()
		#expect(try config.connection.disconnect() == .restored)
		#expect(config.settings == original)
	}

	@Test(arguments: [nil, "", "1"])
	func posixModeInTheEnvironmentChangesNothing(value: String?) throws {
		let config = try TemporaryConfig(
			settings: TemporaryConfig.settings(running: #"env | grep POSIXLY_CORRECT; wc -c; exit 4"#)
		)
		let environment = value.map { ["POSIXLY_CORRECT": $0] } ?? [:]
		let plain = try config.runStatusLine(environment: environment)
		try config.connection.connect()
		#expect(try config.runStatusLine(environment: environment) == plain)
		#expect(plain.status == 4)
		#expect(try config.savedFiles().count == 2)
	}

	/// Claude Code looks there when nothing names another directory.
	@Test func findsTheScriptInTheHomeFolder() throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "echo mine"), name: ".claude")
		try config.connection.connect()
		let output = try config.runStatusLine(
			environment: ["CLAUDE_CONFIG_DIR": "", "HOME": config.directory.deletingLastPathComponent().path]
		)
		#expect(output.text == "mine\n")
		#expect(try config.savedFiles().count == 2)
	}

	@Test func aScriptThatCannotBeRunIsDoneWithout() throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "echo mine; exit 3"))
		try config.connection.connect()
		for permissions in [0o600, 0o100] {
			let script = config.ownDirectory.appending(component: "statusline.sh")
			try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: script.path)
			#expect(try config.runStatusLine() == .init(text: "mine\n", status: 3))
		}
	}

	@Test func withNeitherScriptNorOriginalItPrintsNothing() throws {
		let config = try TemporaryConfig(settings: "{}")
		try config.connection.connect()
		try FileManager.default.removeItem(at: config.ownDirectory)
		#expect(try config.runStatusLine() == .init(text: "", status: 0))
	}

	/// It took minutes at a fifth of this when the time grew with the square of the length. The limit
	/// leaves room for a busy machine: it is a tenth of a second on an idle one.
	@Test(arguments: [",", ",\n"])
	func aLongInputIsQuick(separator: String) throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "wc -c | tr -d ' '"))
		try config.connection.connect()
		let words = Array(repeating: #""it's \"rate\" é""#, count: 55000).joined(separator: separator)
		let input = TemporaryConfig.session().replacingOccurrences(of: #""vim""#, with: #""words":[\#(words)],"vim""#)
			.replacingOccurrences(of: #""cwd""#, with: #""more":[\#(words)],"cwd""#)
		#expect(input.utf8.count > 1_000_000)
		let clock = ContinuousClock()
		let start = clock.now
		let output = try config.runStatusLine(input)
		#expect(clock.now - start < .seconds(5))
		#expect(output.text == "\(input.utf8.count)\n")
		#expect(try config.savedFiles().count == 2)
	}

	/// Quotes of both kinds, a `$`, a `%` and a backslash, like a jq pipeline has. `sed` stands in
	/// for jq, which not every Mac has.
	@Test func runsTheOriginalWithTheSameInput() throws {
		let config = try TemporaryConfig(
			settings: TemporaryConfig.settings(
				running: #"sed -E 's/.*"display_name":"([^"]*)".*"used_percentage":([0-9.]*).*/["\1"] $5h: \2%/' | tr -d "\"" ; printf '%s' "$EXTRA""#
			)
		)
		let plain = try config.runStatusLine(environment: ["EXTRA": "it's $HOME"])
		#expect(plain.text == "[Opus] $5h: 12%it's $HOME")

		try config.connection.connect()
		#expect(try config.runStatusLine(environment: ["EXTRA": "it's $HOME"]) == plain)
		#expect(config.connection.limits(at: now).usages[.fiveHour]?.usedPercentage == 37.5)
	}

	@Test func runsARealJqCommand() throws {
		let jq = ["/usr/bin/jq", "/opt/homebrew/bin/jq", "/usr/local/bin/jq"]
			.first { FileManager.default.isExecutableFile(atPath: $0) }
		guard let jq else {
			return
		}

		let config = try TemporaryConfig(
			settings: TemporaryConfig.settings(
				running: jq + #" -r '["[\(.model.display_name)]", (.rate_limits.five_hour.used_percentage // empty | "5h: \(floor)%")] | join(" ")'"#
			)
		)
		try config.connection.connect()
		#expect(try config.runStatusLine() == .init(text: "[Opus] 5h: 37%\n", status: 0))
	}

	@Test func theInputArrivesByteForByte() throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "cat"))
		try config.connection.connect()
		let input = TemporaryConfig.session() + "\n\n % \\n \u{1F600}\n"
		#expect(try config.runStatusLine(input).text == input)
	}

	@Test func passesOnTheExitStatusAndErrors() throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "echo no >&2; exit 7"))
		try config.connection.connect()
		#expect(try config.runStatusLine() == .init(text: "no\n", status: 7))
	}

	@Test func printsNothingWithoutAnOriginal() throws {
		let config = try TemporaryConfig(settings: "{}")
		try config.connection.connect()
		#expect(try config.runStatusLine() == .init(text: "", status: 0))
		let limits = config.connection.limits(at: now)
		#expect(limits.usages[.fiveHour]?.resetsAt == Date(timeIntervalSince1970: 4_102_444_800))
		#expect(limits.usages[.sevenDay]?.usedPercentage == 12)
		#expect(limits.usages[.spend] == nil)
	}

	@Test func runsTheOriginalWhenSavingFails() throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "echo fine; exit 3"))
		try config.connection.connect()
		try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: config.usage.path)
		#expect(try config.runStatusLine() == .init(text: "fine\n", status: 3))
		try FileManager.default.removeItem(at: config.usage)
		#expect(try config.runStatusLine() == .init(text: "fine\n", status: 3))
		#expect(config.connection.limits(at: now) == ClaudeRateLimits())
	}

	@Test func savesNothingButTheLimits() throws {
		let config = try TemporaryConfig(settings: "{}")
		try config.connection.connect()
		_ = try config.runStatusLine()
		#expect(try config.savedFiles() == ["3f1c-a.five_hour.json", "3f1c-a.seven_day.json"])
		let saved = try config.savedFiles().map {
			try String(contentsOf: config.usage.appending(component: $0), encoding: .utf8)
		}
		#expect(
			saved == [
				"{\"used_percentage\":37.5,\"resets_at\":4102444800}\n",
				"{\"used_percentage\":12,\"resets_at\":4102444900}\n",
			]
		)
	}

	@Test(arguments: [nil, "null", "{}", #"{"five_hour":null}"#])
	func savesNothingWithoutLimits(rateLimits: String?) throws {
		let config = try TemporaryConfig(settings: "{}")
		try config.connection.connect()
		#expect(try config.runStatusLine(TemporaryConfig.session(rateLimits: rateLimits)).status == 0)
		#expect(try config.savedFiles() == [])
	}

	/// The id names a file, so one with a slash must not get to choose where.
	@Test func anUnexpectedSessionIDSavesNothing() throws {
		let config = try TemporaryConfig(settings: TemporaryConfig.settings(running: "echo fine"))
		try config.connection.connect()
		#expect(try config.runStatusLine(TemporaryConfig.session("../x")).text == "fine\n")
		#expect(try config.runStatusLine("not json at all").text == "fine\n")
		#expect(try config.savedFiles() == [])
	}

	/// An idle session keeps reporting its old numbers, which must not pass for new ones.
	@Test func unchangedNumbersKeepTheirDate() throws {
		let config = try TemporaryConfig(settings: "{}")
		try config.connection.connect()
		_ = try config.runStatusLine()
		let file = config.usage.appending(component: "3f1c-a.five_hour.json")
		let old = Date(timeIntervalSinceNow: -3600)
		try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)

		_ = try config.runStatusLine(
			TemporaryConfig.session("b", rateLimits: #"{"five_hour":{"used_percentage":50,"resets_at":4102444800}}"#)
		)
		_ = try config.runStatusLine()
		#expect(config.connection.limits(at: now).usages[.fiveHour]?.usedPercentage == 50)
	}

	@Test func aNewSessionClearsOutOldFiles() throws {
		let config = try TemporaryConfig(settings: "{}")
		try config.connection.connect()
		for (name, days) in [("old.five_hour.json", 40.0), (".old.five_hour.123", 40), ("recent.five_hour.json", 20)] {
			let file = config.usage.appending(component: name)
			try Data("{}".utf8).write(to: file)
			let date = Date(timeIntervalSinceNow: -days * 86400)
			try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
		}
		_ = try config.runStatusLine()
		#expect(
			try config.savedFiles() == ["3f1c-a.five_hour.json", "3f1c-a.seven_day.json", "recent.five_hour.json"]
		)
	}

	@Test func limitsAreReadOnlyWhileConnected() throws {
		let config = try TemporaryConfig(settings: "{}")
		let other = config.otherApp()
		try config.connection.connect()
		_ = try config.runStatusLine()
		#expect(!config.connection.limits(at: now).usages.isEmpty)
		#expect(other.limits(at: now).usages.isEmpty)
		#expect(config.connection.limits(at: Date(timeIntervalSince1970: 4_102_444_850)).usages.keys.map(\.self) == [.sevenDay])
	}
}
