import Dependencies
import Foundation

/// Shows `url` in the default browser, in the tab that already has it open if there is one.
///
/// For plain link buttons, which have no reducer. A function rather than a `@Dependency` in each
/// view, so a repository row pays nothing for it while scrolling.
@MainActor
public func openInBrowser(_ url: URL) {
	@Dependency(BrowserClient.self)
	var browserClient

	Task {
		await browserClient.open(url)
	}
}
