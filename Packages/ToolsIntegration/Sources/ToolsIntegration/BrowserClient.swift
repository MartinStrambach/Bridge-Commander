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

			if switchesToOpenTab, await switchToOpenTab(showing: url) {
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
			let output = await runAppleScript(browser.listTabsScript),
			let tab = BrowserTabMatcher.bestMatch(for: url, in: ScriptableBrowser.parseTabs(output))
		else {
			return false
		}

		return await runAppleScript(browser.activateScript(for: tab)) == "true"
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

	private static func runAppleScript(_ script: String) async -> String? {
		let result = await ProcessRunner.run(
			executableURL: URL(filePath: "/usr/bin/osascript"),
			arguments: ["-e", script]
		)
		return result.success ? result.trimmedOutput : nil
	}
}

extension BrowserClient: TestDependencyKey {
	public static let testValue = BrowserClient()
}
