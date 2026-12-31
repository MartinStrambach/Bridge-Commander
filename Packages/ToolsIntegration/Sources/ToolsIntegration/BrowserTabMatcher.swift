import Foundation

/// A tab open in a browser, addressed the way its AppleScript dictionary can find it again.
public nonisolated struct BrowserTab: Equatable, Sendable {
	public let windowId: String
	/// 1-based position in the window.
	public let index: Int
	public let url: String

	public init(windowId: String, index: Int, url: String) {
		self.windowId = windowId
		self.index = index
		self.url = url
	}
}

/// Decides which open tab, if any, already shows a page.
nonisolated enum BrowserTabMatcher {
	/// The tab showing exactly `url`, else one on the same page with another query or fragment,
	/// else one on a page below it: YouTrack appends the ticket's summary (`/issue/MOB-1/summary`)
	/// and a merge request has tabs of its own (`/merge_requests/1/diffs`).
	///
	/// Paths are compared by whole components, so `MOB-644` never finds `MOB-6443`.
	static func bestMatch(for url: URL, in tabs: [BrowserTab]) -> BrowserTab? {
		guard let target = Page(url.absoluteString) else {
			return nil
		}

		if let exact = tabs.first(where: { $0.url == url.absoluteString }) {
			return exact
		}

		let candidates = tabs.compactMap { tab in
			Page(tab.url).map { (tab: tab, page: $0) }
		}
		.filter { $0.page.origin == target.origin && (target.query == nil || $0.page.query == target.query) }

		if let samePage = candidates.first(where: { $0.page.path == target.path }) {
			return samePage.tab
		}
		// Every page of a site is below its root, which says nothing about being the same page.
		guard !target.path.isEmpty else {
			return nil
		}

		return candidates.first { $0.page.path.starts(with: target.path) }?.tab
	}

	private struct Page {
		/// Host and port. The scheme is left out: a server redirects http to https.
		let origin: String
		let path: [Substring]
		let query: String?

		init?(_ string: String) {
			guard
				let components = URLComponents(string: string),
				let scheme = components.scheme?.lowercased(),
				scheme == "http" || scheme == "https",
				let host = components.host?.lowercased()
			else {
				return nil
			}

			origin = components.port.map { "\(host):\($0)" } ?? host
			path = components.percentEncodedPath.split(separator: "/")
			query = components.percentEncodedQuery
		}
	}
}
