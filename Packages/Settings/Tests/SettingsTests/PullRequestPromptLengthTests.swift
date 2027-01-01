import AppSettings
import Foundation
import Testing
@testable import Settings

@Suite("Pull request prompt length")
struct PullRequestPromptLengthTests {
	private let long = String(repeating: "word ", count: 250)

	@Test("no default is too long by itself", arguments: PullRequestPrompts.Kind.allCases)
	func defaults(kind: PullRequestPrompts.Kind) {
		#expect(!PullRequestPrompts().canBeTooLong(for: [kind]))
	}

	@Test("the defaults are not too long together")
	func defaultsTogether() {
		#expect(!PullRequestPrompts().canBeTooLong(for: PullRequestPrompts.Kind.manual))
	}

	@Test("a long prompt is known to be one")
	func longPrompt() {
		var prompts = PullRequestPrompts()
		prompts.setText(long, for: .conflicts)
		#expect(prompts.canBeTooLong(for: [.conflicts]))
		#expect(!prompts.canBeTooLong(for: [.failedPipeline]))
	}

	@Test("a long command is known to be one")
	func longCommand() {
		#expect(!PullRequestCommand(id: UUID(), title: "x", prompt: "look at {url} {pipeline} with {tool}").canBeTooLong)
		#expect(PullRequestCommand(id: UUID(), title: "x", prompt: long).canBeTooLong)
	}
}
