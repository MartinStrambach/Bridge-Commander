import ActivityLog
import AppKit
import Dependencies
import DependenciesMacros
import Foundation
import ProcessExecution
import Sharing

/// Opens web pages in the default browser.
@DependencyClient
public struct BrowserClient: Sendable {
	/// Switches to the tab that already shows `url`, or opens a new one when there is none.
	///
	/// Finding the tab works only in browsers `ScriptableBrowser` knows and needs the user's
	/// Automation permission for that browser. Whatever goes wrong, or with the setting
	/// (`switchesToOpenBrowserTab`) off, the page is opened.
	public var open: @Sendable (_ url: URL) async -> Void
}

extension BrowserClient: DependencyKey {
	public static let liveValue = BrowserClient(
		open: { url in
			@Shared(.switchesToOpenBrowserTab)
			var switchesToOpenTab = true

			// In a task of its own, so it finishes when the caller's effect is cancelled (the
			// terminal toolbar's ticket button goes with its panel). A script stopped halfway
			// would read as "no such tab" and open the page a second time.
			if switchesToOpenTab, await Task(operation: { await switchToOpenTab(showing: url) }).value {
				return
			}

			_ = await MainActor.run {
				NSWorkspace.shared.open(url)
			}
		}
	)

	private static func switchToOpenTab(showing url: URL) async -> Bool {
		guard
			let browser = await runningDefaultBrowser(for: url),
			await PermissionChecker.requestAutomationPermission(bundleIdentifier: browser.rawValue),
			let output = await runAppleScript(browser.listTabsScript, in: browser),
			let tab = BrowserTabMatcher.bestMatch(for: url, in: ScriptableBrowser.parseTabs(output))
		else {
			return false
		}

		return await runAppleScript(browser.activateScript(for: tab), in: browser) == "true"
	}

	/// Only a running browser is asked for its tabs, because a script would launch it.
	@MainActor
	private static func runningDefaultBrowser(for url: URL) -> ScriptableBrowser? {
		guard
			let appURL = NSWorkspace.shared.urlForApplication(toOpen: url),
			let bundleIdentifier = Bundle(url: appURL)?.bundleIdentifier,
			let browser = ScriptableBrowser(rawValue: bundleIdentifier),
			!NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
		else {
			return nil
		}

		return browser
	}

	private static func runAppleScript(_ script: String, in browser: ScriptableBrowser) async -> String? {
		let result = await ProcessRunner.run(
			executableURL: URL(filePath: "/usr/bin/osascript"),
			arguments: ["-e", script]
		)
		guard result.success else {
			// Only the error's number, which osascript prints last: its text can quote a tab's URL.
			let errorNumber = result.trimmedError.split(separator: " ").last ?? "no error given"
			ActivityLog.shared.record(
				.error,
				"Switching to an open tab in \(browser.rawValue) failed, opening the page instead: \(errorNumber)"
			)
			return nil
		}

		return result.trimmedOutput
	}
}

extension BrowserClient: TestDependencyKey {
	public static let testValue = BrowserClient()
}
