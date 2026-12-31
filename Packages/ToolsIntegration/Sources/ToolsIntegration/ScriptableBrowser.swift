import Foundation

/// A browser whose tabs can be listed and selected with AppleScript. Browsers share no common
/// dictionary, so each one needs its own scripts; any other browser just gets the URL to open.
nonisolated enum ScriptableBrowser: String, CaseIterable {
	case chrome = "com.google.Chrome"
	case safari = "com.apple.Safari"

	/// Seconds to wait for the browser's reply to each event. AppleScript's default is two
	/// minutes, far too long for a click to do nothing when the browser hangs.
	private static let replyTimeout = 3

	/// AppleScript's error number for a reply that did not come in time.
	private static let timeoutError = -1712

	/// Prints a line per tab, frontmost window first: window id, tab index and URL, tab-separated.
	///
	/// Chrome's incognito windows are skipped. Safari's dictionary does not tell a private window
	/// from any other. The `try` passes over windows without tabs, such as Safari's settings,
	/// but not over a timeout: a browser that hangs would cost one more for every window left.
	var listTabsScript: String {
		let skipCondition = switch self {
		case .chrome: "mode of window id windowId is \"incognito\""
		case .safari: "false"
		}

		return """
		set output to ""
		with timeout of \(Self.replyTimeout) seconds
			tell application id "\(rawValue)"
				set windowIds to id of every window
				repeat with windowIdRef in windowIds
					set windowId to contents of windowIdRef
					try
						if not (\(skipCondition)) then
							set tabURLs to URL of every tab of window id windowId
							repeat with i from 1 to count of tabURLs
								set output to output & windowId & (character id 9) & i & (character id 9) & (item i of tabURLs) & linefeed
							end repeat
						end if
					on error message number errorNumber
						if errorNumber is \(Self.timeoutError) then error message number errorNumber
					end try
				end repeat
			end tell
		end timeout
		return output
		"""
	}

	/// Selects the tab, raises its window and prints `true`, or prints `false` when the tab is no
	/// longer where it was listed.
	func activateScript(for tab: BrowserTab) -> String {
		// Chrome's window ids are text, Safari's are integers.
		let windowId = switch self {
		case .chrome: TerminalLauncher.appleScriptLiteral(tab.windowId)
		case .safari: String(Int(tab.windowId) ?? 0)
		}
		let selectTab = switch self {
		case .chrome: "set active tab index of window id \(windowId) to \(tab.index)"
		case .safari: "set current tab of window id \(windowId) to tab \(tab.index) of window id \(windowId)"
		}
		let minimized = switch self {
		case .chrome: "minimized"
		case .safari: "miniaturized"
		}

		return """
		with timeout of \(Self.replyTimeout) seconds
			tell application id "\(rawValue)"
				considering case
					if URL of tab \(tab.index) of window id \(windowId) is not \(TerminalLauncher.appleScriptLiteral(tab.url)) then return false
				end considering
				\(selectTab)
				if \(minimized) of window id \(windowId) then set \(minimized) of window id \(windowId) to false
				set index of window id \(windowId) to 1
				activate
			end tell
		end timeout
		return true
		"""
	}

	static func parseTabs(_ output: String) -> [BrowserTab] {
		output.split(whereSeparator: \.isNewline).compactMap { line in
			let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
			guard fields.count == 3, let index = Int(fields[1]) else {
				return nil
			}

			return BrowserTab(windowId: String(fields[0]), index: index, url: String(fields[2]))
		}
	}
}
