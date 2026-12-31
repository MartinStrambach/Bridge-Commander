import Dependencies
import Foundation
import ToolsIntegration

/// Shows `url` in the default browser, in the tab that already has it open if there is one.
///
/// For the row's and the terminal toolbar's plain link buttons, which have no reducer. A function
/// rather than a `@Dependency` in each view, so a row pays nothing for it while scrolling.
@MainActor
func openInBrowser(_ url: URL) {
	@Dependency(BrowserClient.self)
	var browserClient

	Task {
		await browserClient.open(url)
	}
}
