import Dependencies
import Foundation
import IdentifiedCollections
import Testing
@testable import AppSettings

@Suite("Pull request menu items")
struct PullRequestMenuItemsTests {
	private let review = PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review {url}")

	@Test("hidden entries and commands read back; what this version does not know is dropped")
	func storage() {
		var items = PullRequestMenuItems()
		items.hiddenEntries = [.fixAll, .conflicts]
		items.commands = [review]
		#expect(PullRequestMenuItems(rawValue: items.rawValue) == items)
		#expect(items.hiddenEntryNames == ["conflicts", "fixAll"])

		let newer = PullRequestMenuItems(rawValue: #"{"hidden": ["someFutureEntry", "fixAll"], "more": 1}"#)
		#expect(newer?.hiddenEntries == [.fixAll])
		#expect(newer?.commands.isEmpty == true)
		#expect(PullRequestMenuItems(rawValue: "not json") == nil)
	}

	@Test("a repeated id keeps the first command")
	func repeatedId() {
		let items = PullRequestMenuItems(
			hiddenEntryNames: [],
			commands: [review, PullRequestCommand(id: review.id, title: "Other", prompt: "x")]
		)
		#expect(items.commands == [review])
	}

	@Test("a command needs a name and a prompt, and its name is one line")
	func completeness() {
		#expect(review.isComplete)
		#expect(!PullRequestCommand(id: UUID(1), title: " ", prompt: "x").isComplete)
		#expect(!PullRequestCommand(id: UUID(1), title: "x", prompt: "\n").isComplete)
		#expect(PullRequestCommand(id: UUID(1), title: " Two\nlines ", prompt: "x").menuTitle == "Two lines")
	}

	@Test("a command's placeholders are filled in, and a long one is known to be one")
	func prompt() {
		let command = PullRequestCommand(id: UUID(1), title: "x", prompt: " look at {url} {pipeline} with {tool}\n")
		#expect(command.prompt { $0 == .pipeline ? nil : "<\($0.rawValue)>" } == "look at <url> with <tool>")
		#expect(!command.canBeTooLong)
		#expect(PullRequestCommand(id: UUID(1), title: "x", prompt: String(repeating: "word ", count: 250)).canBeTooLong)
	}

	@Test("a command stored without one of its texts does not take the rest with it")
	func missingText() {
		let items = PullRequestMenuItems(
			rawValue: #"{"hidden": ["fixAll"], "commands": [{"id": "00000000-0000-0000-0000-000000000000", "title": "Review"}]}"#
		)
		#expect(items?.hiddenEntries == [.fixAll])
		#expect(items?.commands == [PullRequestCommand(id: UUID(0), title: "Review")])
	}

	@Test("a command's triggers read back in a fixed order; one this version does not know leaves it run by hand")
	func trigger() {
		var items = PullRequestMenuItems()
		items.commands = [PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review", triggers: PullRequestTriggers([.approved, .passedPipeline]))]
		#expect(PullRequestMenuItems(rawValue: items.rawValue) == items)

		#expect(items.rawValue.contains(#"["passedPipeline","approved"]"#))

		let newer = items.rawValue.replacingOccurrences(of: #""approved""#, with: #""someFutureTrigger""#)
		#expect(PullRequestMenuItems(rawValue: newer)?.commands == [
			PullRequestCommand(id: UUID(0), title: "Review", prompt: "/review"),
		])
	}

	@Test("only the alternative with an unknown trigger is left out, and another shape leaves none")
	func unknownTriggers() {
		func triggers(_ json: String) -> PullRequestTriggers? {
			PullRequestMenuItems(
				rawValue: #"{"commands": [{"id": "00000000-0000-0000-0000-000000000000", "triggers": \#(json)}]}"#
			)?.commands.first?.triggers
		}
		#expect(triggers(#"[["approved", "someFutureTrigger"], ["conflicts"], []]"#) == PullRequestTriggers([.conflicts]))
		#expect(triggers(#"["approved"]"#)?.isEmpty == true)
	}

	@Test("conditions are named together, and only ones that can be met together are offered")
	func conditions() {
		#expect(Set<PullRequestTrigger>([.approved]).condition == "it is approved")
		#expect(Set<PullRequestTrigger>([.approved, .conflicts]).condition == "it has conflicts and it is approved")
		#expect(Set<PullRequestTrigger>().addable == PullRequestTrigger.allCases)
		#expect(Set<PullRequestTrigger>([.ready, .passedPipeline]).addable == [
			.conflicts, .unresolvedDiscussions, .changesRequested, .approved,
		])
		#expect(PullRequestTriggers([.conflicts], [.failedPipeline]).condition == "it has conflicts or its pipeline failed")
		#expect(PullRequestTriggers([.conflicts], [.approved, .ready]).condition
			== "it has conflicts, or it is approved and it is ready for review")
		#expect(!PullRequestTriggers([.conflicts], [.approved, .ready]).addable.contains(.conflicts))
		#expect(PullRequestTriggers([.conflicts], [.approved, .ready]).addable.contains(.draft))
		for trigger in PullRequestTrigger.allCases {
			#expect(trigger.opposite.map { $0.opposite == trigger } ?? true)
		}
	}

	@Test("a command changes places with its neighbour and stays put at the ends")
	func order() {
		let second = PullRequestCommand(id: UUID(1), title: "Second", prompt: "/second")
		let third = PullRequestCommand(id: UUID(2), title: "Third", prompt: "/third")
		var items = PullRequestMenuItems()
		items.commands = [review, second, third]
		#expect(!items.canMoveCommand(review.id, .up))
		#expect(items.canMoveCommand(review.id, .down))
		#expect(!items.canMoveCommand(third.id, .down))
		#expect(!items.canMoveCommand(UUID(9), .up))

		items.moveCommand(review.id, .up)
		items.moveCommand(third.id, .down)
		items.moveCommand(UUID(9), .down)
		#expect(items.commands == [review, second, third])
	}
}
