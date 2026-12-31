import ApplicationServices
import Foundation
import ProcessExecution

public nonisolated enum PermissionChecker {
	/// Returns `true` if the app has been granted Accessibility permission.
	public static func isAccessibilityPermitted() -> Bool {
		AXIsProcessTrusted()
	}

	/// Returns whether this app may control the given running app, asking the user the first time
	/// and waiting for the answer however long it takes.
	///
	/// Ask with this before running a script that has a timeout: the timeout covers the wait for
	/// the user too, and macOS takes its dialog down when the script gives up.
	public static func requestAutomationPermission(bundleIdentifier: String) async -> Bool {
		await withCheckedContinuation { continuation in
			// The call blocks its thread until the user answers, so it must not run on the main
			// thread or occupy one of Swift concurrency's.
			DispatchQueue.global(qos: .userInitiated).async {
				let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
				let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
				continuation.resume(returning: status == noErr)
			}
		}
	}

	/// Checks whether Automation permission for System Events is granted by running
	/// a harmless osascript probe. Returns `true` if permitted, `false` if denied.
	public static func isSystemEventsAutomationPermitted() async -> Bool {
		let script = """
		tell application "System Events"
		    get name of processes
		end tell
		"""

		let result = await ProcessRunner.run(
			executableURL: URL(filePath: "/usr/bin/osascript"),
			arguments: ["-e", script]
		)
		return result.success
	}
}
