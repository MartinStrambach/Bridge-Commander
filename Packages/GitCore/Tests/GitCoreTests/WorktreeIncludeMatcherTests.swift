import Testing

@testable import GitCore

@Suite("WorktreeIncludeMatcher")
struct WorktreeIncludeMatcherTests {

	@Test("reads a line as .gitignore does", arguments: [
		(".env", ".env"),
		("  .env  ", ".env"),
		("!.env", "!.env"),
		("\\#notes", "\\#notes"),
		("name\\ ", "name\\ "),
		("name\\\\ ", "name\\\\"),
		("", nil),
		(" \t", nil),
		("# comment", nil),
	] as [(String, String?)])
	func readsLine(line: String, expected: String?) {
		#expect(WorktreeIncludeMatcher.pattern(fromLine: line) == expected)
	}

	@Test("looks into an ignored folder the pattern leads to", arguments: [
		("vendor", "vendor/"),
		("vendor/", "packages/vendor/"),
		("/vendor", "vendor/"),
		("vendor/**/config.json", "vendor/"),
		("vendor/**/config.json", "vendor/a/b/"),
		("config/local/secrets.json", "config/"),
		("config", "config/local/"),
		("*/config.json", "vendor/"),
		("**/.claude/skills/*.md", ".claude/"),
		("**/.claude/skills/*.md", "packages/app/.claude/"),
		("**", "vendor/"),
		("Vendor/a", "vendor/"),
	])
	func reaches(pattern: String, directory: String) {
		#expect(WorktreeIncludeMatcher.reaches(pattern, into: directory))
	}

	@Test("leaves other ignored folders alone", arguments: [
		(".env", "node_modules/"),
		("**/config.json", "vendor/"),
		("/vendor", "packages/vendor/"),
		("config/local", "config/other/"),
		("vendor/a/config.json", "node_modules/"),
		("!vendor", "vendor/"),
	])
	func doesNotReach(pattern: String, directory: String) {
		#expect(!WorktreeIncludeMatcher.reaches(pattern, into: directory))
	}
}
