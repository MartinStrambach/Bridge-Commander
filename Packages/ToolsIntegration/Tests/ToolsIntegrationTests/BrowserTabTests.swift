import Foundation
import Testing
@testable import ToolsIntegration

@Suite("Browser tab matching")
struct BrowserTabMatcherTests {
	private static let ticket = "https://youtrack.example.com/issue/MOB-644"
	private static let mergeRequest = "https://gitlab.com/group/app/-/merge_requests/12"

	private func match(_ url: String, in tabURLs: [String]) throws -> String? {
		let tabs = tabURLs.enumerated().map { BrowserTab(windowId: "1", index: $0.offset + 1, url: $0.element) }
		return try BrowserTabMatcher.bestMatch(for: #require(URL(string: url)), in: tabs)?.url
	}

	@Test(arguments: [
		(ticket, ticket),
		(ticket, ticket + "/"),
		(ticket, ticket + "/Fix-the-login-screen"),
		(ticket, ticket + "?query=x"),
		(ticket, ticket + "#focus=Comments-4-1.0-0"),
		(ticket, "http://YouTrack.example.com/issue/MOB-644"),
		(mergeRequest, mergeRequest + "/diffs?view=inline"),
		(mergeRequest, mergeRequest + "#note_1"),
	])
	func findsTheSamePage(url: String, tab: String) throws {
		#expect(try match(url, in: ["https://example.com", tab]) == tab)
	}

	@Test(arguments: [
		(ticket, ticket + "3"),
		(ticket, "https://other.example.com/issue/MOB-644"),
		(ticket, "https://youtrack.example.com:8080/issue/MOB-644"),
		(ticket, "https://youtrack.example.com/issue"),
		(ticket, "https://example.com/?url=" + ticket),
		(mergeRequest, mergeRequest + "3"),
		(mergeRequest, "https://gitlab.com/group/other/-/merge_requests/12"),
		("https://gitlab.com", mergeRequest),
		("https://example.com/list?page=1", "https://example.com/list?page=2"),
		(ticket, "missing value"),
		(ticket, ""),
	])
	func ignoresOtherPages(url: String, tab: String) throws {
		#expect(try match(url, in: [tab]) == nil)
	}

	@Test func prefersTheClosestPage() throws {
		let below = Self.mergeRequest + "/diffs"
		let sameWithFragment = Self.mergeRequest + "#note_1"

		#expect(try match(Self.mergeRequest, in: [below, sameWithFragment, Self.mergeRequest]) == Self.mergeRequest)
		#expect(try match(Self.mergeRequest, in: [below, sameWithFragment]) == sameWithFragment)
	}
}

@Suite("Scriptable browser")
struct ScriptableBrowserTests {
	@Test func parsesListedTabs() {
		let output = "12\t1\thttps://example.com/a\n12\t2\tmissing value\n7\t1\t\nnonsense\n"

		#expect(ScriptableBrowser.parseTabs(output) == [
			BrowserTab(windowId: "12", index: 1, url: "https://example.com/a"),
			BrowserTab(windowId: "12", index: 2, url: "missing value"),
			BrowserTab(windowId: "7", index: 1, url: ""),
		])
	}

	@Test(arguments: ScriptableBrowser.allCases, [
		(#"https://example.com/"quoted"#, #""https://example.com/\"quoted""#),
		(#"https://example.com/\"quoted"#, #""https://example.com/\\\"quoted""#),
		("https://example.com/$(command)", #""https://example.com/$(command)""#),
		("https://example.com/`command`", #""https://example.com/`command`""#),
		("https://example.com/?a=1&b='2'", #""https://example.com/?a=1&b='2'""#),
	])
	func escapesTheTabURL(browser: ScriptableBrowser, url: (raw: String, literal: String)) {
		let tab = BrowserTab(windowId: "12", index: 3, url: url.raw)

		#expect(browser.activateScript(for: tab).contains("is not \(url.literal) then return false"))
	}
}
