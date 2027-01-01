import ClaudeCode
import Foundation

/// Whether the app gets Claude Code's usage limits.
public enum ClaudeUsageConnectionStatus: Equatable, Sendable {
	case notConnected
	case connected
	/// This app was connected, but the status line in Claude Code's settings has been changed since,
	/// so no more numbers arrive.
	case replaced
	/// The status line runs the script, but in a form the app did not write, whether or not this app
	/// was connected. Numbers may still arrive; connecting and disconnecting both refuse.
	case altered
	/// The status line runs the script, but this app is not connected: another build is, or the
	/// settings came from another Mac or a backup. Disconnecting only works when no other build
	/// uses it.
	case inSettingsOnly(usedByOtherApp: Bool)
}

/// What disconnecting did to the status line in Claude Code's settings.
public enum ClaudeUsageDisconnection: Equatable, Sendable {
	case restored
	/// The status line had been changed since connecting, and was left as it is.
	case leftChanged
	/// The other build of this app on this Mac (release or Debug) still uses it.
	case keptForOtherApp
}

/// Puts `ClaudeStatusLineScript` in front of the user's own status line command in Claude Code's
/// user settings, takes it out again, and reads what it saved.
///
/// The user's command stays in the settings file, as an argument of the one that runs the script, and
/// nowhere else: a copy beside it could be lost, or be another Mac's when the settings are synced.
///
/// The rest is in `bridge-commander` in the config directory, shared by the release and the Debug
/// build, since they share Claude Code's settings. None of it is needed to put the command back:
///
/// - `statusline.sh`: the script
/// - `usage/`: the saved numbers, a file per session and limit
/// - `apps/`: an empty file per connected build, named after its bundle identifier
struct ClaudeUsageConnection: Sendable {
	struct Failure: LocalizedError, Equatable {
		let errorDescription: String?
	}

	let configDirectory: URL
	let appIdentifier: String
	/// Whether an app with this bundle identifier is still on this Mac.
	var isAppInstalled: @Sendable (String) -> Bool = { _ in true }

	private var directory: URL {
		configDirectory.appending(component: Self.directoryName)
	}

	private var script: URL { directory.appending(component: Self.scriptName) }
	private var usageDirectory: URL { directory.appending(component: "usage") }
	private var appsDirectory: URL { directory.appending(component: "apps") }
	private var appMarker: URL { appsDirectory.appending(component: appIdentifier) }
	private var settingsFile: URL { ClaudeConfig.userSettingsFile(in: configDirectory) }

	private static let directoryName = "bridge-commander"
	private static let scriptName = "statusline.sh"

	/// The status line command that runs the script, followed by the user's own command in single
	/// quotes when there is one.
	///
	/// Without the script, as on another Mac the settings are synced to, it runs the user's command
	/// itself, and with neither it prints nothing. The directory is looked up when it runs, so that
	/// the same file works for another home folder. Claude Code runs it with `/bin/sh -c`, and so is
	/// the user's command run here. `-p` keeps bash from running the file `BASH_ENV` names first, as `sh` would not either.
	static let command = #"""
	/bin/sh -c '[ -f "$0" ] && [ -r "$0" ] && [ -x "$0" ] && exec /bin/bash -p "$0" "$@"; \#
	[ $# = 0 ] || exec /bin/sh -c "$1"' \#
	"${CLAUDE_CONFIG_DIR:-$HOME/.claude}/\#(directoryName)/\#(scriptName)"
	"""#

	/// The settings as they were without the script, or `nil` when their status line has nothing to
	/// do with it.
	/// - Throws: When the script is there in another form than the app wrote. What was the user's in
	///   that could only be guessed.
	private func withoutScript(_ settings: ClaudeSettingsText) throws -> ClaudeSettingsText? {
		// A slash may be written as an escape.
		let statusLine = settings.statusLine?.replacingOccurrences(of: #"\/"#, with: "/")
		guard statusLine?.contains("\(Self.directoryName)/\(Self.scriptName)") == true else {
			return nil
		}

		guard let original = try? settings.unwrappingStatusLineCommand(from: Self.command) else {
			throw Failure(errorDescription: "The status line command in \(Self.displayPath(settingsFile)) runs this app's script, but not in the form the app wrote, so nothing was changed. Put your own command back under statusLine there, then try again.")
		}

		return original
	}

	// MARK: - Status

	func status() throws -> ClaudeUsageConnectionStatus {
		let isConnected = FileManager.default.fileExists(atPath: appMarker.path)
		let settings: ClaudeSettingsText?
		do {
			settings = try readSettings()
		}
		catch {
			// To someone who never connected, a broken file is no business of this app's yet.
			guard isConnected else {
				return .notConnected
			}

			throw error
		}

		let isInSettings: Bool
		do {
			isInSettings = try settings.flatMap(withoutScript) != nil
		}
		catch {
			return .altered
		}

		switch (isConnected, isInSettings) {
		case (true, true): return .connected
		case (true, false): return .replaced
		case (false, true): return try .inSettingsOnly(usedByOtherApp: !otherApps().isEmpty)
		case (false, false): return .notConnected
		}
	}

	// MARK: - Connecting

	func connect() throws {
		var isDirectory: ObjCBool = false
		guard
			FileManager.default.fileExists(atPath: configDirectory.path, isDirectory: &isDirectory),
			isDirectory.boolValue
		else {
			throw Failure(errorDescription: "There is no \(Self.displayPath(configDirectory)). Start Claude Code once, then try again.")
		}

		let hadDirectory = FileManager.default.fileExists(atPath: directory.path)
		let hadMarker = FileManager.default.fileExists(atPath: appMarker.path)
		do {
			for folder in [usageDirectory, appsDirectory] {
				try FileManager.default.createDirectory(
					at: folder,
					withIntermediateDirectories: true,
					attributes: [.posixPermissions: 0o700]
				)
			}
			try installScript()
			try Data().write(to: appMarker)
			// Last, so that the command never names a script that is not there yet.
			try updateSettings { settings in
				// Already there when the other build is connected, or another Mac the file comes from.
				try withoutScript(settings) == nil
					? settings.wrappingStatusLineCommand(in: Self.command)
					: settings
			}
		}
		catch {
			if !hadMarker {
				try? FileManager.default.removeItem(at: hadDirectory ? appMarker : directory)
			}
			throw error
		}
	}

	private func installScript() throws {
		let installed = (try? String(contentsOf: script, encoding: .utf8)).flatMap(ClaudeStatusLineScript.version(of:))
		guard installed ?? 0 <= ClaudeStatusLineScript.version else {
			return
		}

		try Data(ClaudeStatusLineScript.text.utf8).write(to: script, options: .atomic)
		// Until then the status line command does without it.
		try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
	}

	// MARK: - Disconnecting

	func disconnect() throws -> ClaudeUsageDisconnection {
		let others = try otherApps()
		var outcome = ClaudeUsageDisconnection.leftChanged
		try updateSettings { settings in
			guard let original = try withoutScript(settings) else {
				outcome = .leftChanged
				return settings
			}

			outcome = others.isEmpty ? .restored : .keptForOtherApp
			return others.isEmpty ? original : settings
		}

		if FileManager.default.fileExists(atPath: appMarker.path) {
			try FileManager.default.removeItem(at: appMarker)
		}
		if others.isEmpty {
			try? FileManager.default.removeItem(at: directory)
		}
		return outcome
	}

	/// The other builds of this app that are connected and still on this Mac.
	private func otherApps() throws -> [String] {
		do {
			return try FileManager.default.contentsOfDirectory(atPath: appsDirectory.path)
				.filter { $0 != appIdentifier && !$0.hasPrefix(".") && isAppInstalled($0) }
		}
		catch let error as CocoaError where error.code == .fileReadNoSuchFile {
			// Foundation says the same of what is in a folder that may not be opened (macOS 27.3).
			guard
				!FileManager.default.fileExists(atPath: directory.path)
				|| FileManager.default.isExecutableFile(atPath: directory.path)
			else {
				throw Failure(errorDescription: "\(Self.displayPath(directory)) cannot be read, so nothing was changed.")
			}

			return []
		}
	}

	// MARK: - Usage limits

	/// The numbers that hold at `now`; none when this app is not connected.
	func limits(at now: Date) -> ClaudeRateLimits {
		guard
			FileManager.default.fileExists(atPath: appMarker.path),
			let files = try? FileManager.default.contentsOfDirectory(
				at: usageDirectory,
				includingPropertiesForKeys: [.contentModificationDateKey],
				options: .skipsHiddenFiles
			)
		else {
			return ClaudeRateLimits()
		}

		let newestFirst = files
			.compactMap { file in
				(try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
					.map { (file: file, date: $0) }
			}
			.sorted { $0.date > $1.date }

		var limits = ClaudeRateLimits()
		for limit in ClaudeRateLimits.Limit.allCases {
			let usages = newestFirst.lazy
				.filter { $0.file.lastPathComponent.hasSuffix(".\(limit.rawValue).json") }
				.compactMap { entry in
					(try? Data(contentsOf: entry.file)).flatMap {
						ClaudeRateLimits.Usage(data: $0, capturedAt: entry.date)
					}
				}
			limits.usages[limit] = ClaudeRateLimits.current(of: usages, at: now)
		}
		return limits
	}

	// MARK: - Claude Code's settings file

	/// - Returns: `nil` when there is no file yet.
	private func readSettings() throws -> ClaudeSettingsText? {
		try readSettingsData().map { try ClaudeSettingsText(data: $0) }
	}

	private func readSettingsData() throws -> Data? {
		do {
			return try Data(contentsOf: settingsFile)
		}
		catch let error as CocoaError where error.code == .fileReadNoSuchFile {
			// A link whose target is missing would otherwise be replaced by a file.
			guard (try? FileManager.default.destinationOfSymbolicLink(atPath: settingsFile.path)) == nil else {
				throw Failure(errorDescription: "\(Self.displayPath(settingsFile)) is a link to a file that is not there.")
			}

			return nil
		}
	}

	/// Changes the file in one step, and only if it still is what the change was made from: Claude
	/// Code and the user write it too.
	private func updateSettings(_ change: (ClaudeSettingsText) throws -> ClaudeSettingsText) throws {
		for _ in 1 ... 5 {
			let data = try readSettingsData()
			let settings = try data.map { try ClaudeSettingsText(data: $0) } ?? .empty
			let changed = try change(settings)
			guard changed != settings else {
				return
			}

			if try replaceSettings(with: changed.data, ifStill: data) {
				return
			}
		}
		throw Failure(errorDescription: "\(Self.displayPath(settingsFile)) kept changing. Try again.")
	}

	/// The new file is written next to the real one, which a link may keep elsewhere, and renamed
	/// over it, so a reader never sees half of it and the link stays a link.
	private func replaceSettings(with data: Data, ifStill previous: Data?) throws -> Bool {
		let target = settingsFile.resolvingSymlinksInPath()
		// Renaming would replace a file its owner has locked against changes.
		guard previous == nil || FileManager.default.isWritableFile(atPath: target.path) else {
			throw Failure(errorDescription: "\(Self.displayPath(settingsFile)) is read-only, so it was left as it is.")
		}

		let temporary = target.deletingLastPathComponent()
			.appending(component: ".settings.json.\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: temporary) }

		// Readable by nobody else from the start: the settings can hold keys in `env`.
		let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
		guard descriptor >= 0 else {
			throw unwritable()
		}

		let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
		try handle.write(contentsOf: data)
		// On disk before it takes the old file's place, or a power cut could leave an empty one.
		try handle.synchronize()
		try handle.close()
		if previous != nil {
			let permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
			try FileManager.default.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: temporary.path)
			// Best effort: tags and access lists are nothing Claude Code needs.
			_ = copyfile(target.path, temporary.path, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
		}

		guard try readSettingsData() == previous else {
			return false
		}

		// A file that was not there must still not be.
		guard renamex_np(temporary.path, target.path, previous == nil ? UInt32(RENAME_EXCL) : 0) == 0 else {
			guard errno != EEXIST else {
				return false
			}

			throw unwritable()
		}

		return true
	}

	/// Call it right after the failed call, while `errno` is its own.
	private func unwritable() -> Failure {
		let reason = String(cString: strerror(errno))
		return Failure(errorDescription: "\(Self.displayPath(settingsFile)) could not be written: \(reason).")
	}

	private static func displayPath(_ url: URL) -> String {
		(url.path as NSString).abbreviatingWithTildeInPath
	}
}
