import ComposableArchitecture
import Foundation

/// An entry the user added to the pull request menu: a name, and what Claude is asked when it is
/// chosen. The prompt takes the same placeholders as `PullRequestPrompts`.
public struct PullRequestCommand: Codable, Equatable, Identifiable, Sendable {
	private enum CodingKeys: CodingKey {
		case id, title, prompt, triggers
	}

	public let id: UUID
	/// Both kept as typed, so that a field being cleared and written anew stays clear.
	public var title: String
	public var prompt: String
	/// What all has to be so for it to run by itself; empty for one that is only run when chosen.
	public var triggers: Set<PullRequestTrigger>

	public init(id: UUID, title: String = "", prompt: String = "", triggers: Set<PullRequestTrigger> = []) {
		self.id = id
		self.title = title
		self.prompt = prompt
		self.triggers = triggers
	}

	/// A missing text reads as empty: failing would take the other commands and the hidden entries,
	/// or the whole backup file, with it. So would a trigger this version does not know, with which
	/// the command reads as having none: without that one alone it would run when it was not to.
	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		id = try container.decode(UUID.self, forKey: .id)
		title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
		prompt = try container.decodeIfPresent(String.self, forKey: .prompt) ?? ""
		let names = try container.decodeIfPresent([String].self, forKey: .triggers) ?? []
		let known = names.compactMap(PullRequestTrigger.init(rawValue:))
		triggers = known.count == names.count ? Set(known) : []
	}

	public func encode(to encoder: any Encoder) throws {
		var container = encoder.container(keyedBy: CodingKeys.self)
		try container.encode(id, forKey: .id)
		try container.encode(title, forKey: .title)
		try container.encode(prompt, forKey: .prompt)
		// Not as the set, whose order changes from one launch to the next.
		try container.encode(triggers.ordered, forKey: .triggers)
	}

	/// The title on one line: an imported one can hold line breaks.
	public var menuTitle: String {
		title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
	}

	/// Whether it has both a name to show and something to ask; the menu leaves it out until then.
	public var isComplete: Bool {
		!menuTitle.isEmpty && !prompt.allSatisfy(\.isWhitespace)
	}

	/// What Claude is asked, the placeholders filled in.
	public func prompt(value: (PullRequestPrompts.Placeholder) -> String?) -> String {
		PullRequestPrompts.fill(prompt.trimmingCharacters(in: .whitespacesAndNewlines), value: value)
	}

	/// See `PullRequestPrompts.canBeTooLong(for:)`.
	public var canBeTooLong: Bool {
		PullRequestPrompts.isTooLong(prompt(value: PullRequestPrompts.longValue))
	}
}

/// What the pull request menu holds, as the user has it in Settings ▸ Fix with Claude: which of
/// its own entries are hidden, and the user's commands.
///
/// The hidden ones are stored rather than the shown ones, so that an entry a later version adds
/// shows up. Stored in user defaults as a JSON string; an entry this version does not know is
/// dropped.
public struct PullRequestMenuItems: Equatable, Sendable {
	/// The entries the app brings.
	public enum DefaultEntry: String, CaseIterable, Identifiable, Sendable {
		case conflicts
		case failedPipeline
		case unresolvedDiscussions
		case fixAll
		case automaticConflicts
		case automaticFailedPipeline
		case mergeWhenReady

		public var id: Self { self }

		public var title: String {
			switch self {
			case .conflicts: PullRequestPrompts.Kind.conflicts.title
			case .failedPipeline: PullRequestPrompts.Kind.failedPipeline.title
			case .unresolvedDiscussions: PullRequestPrompts.Kind.unresolvedDiscussions.title
			case .fixAll: "Fix All"
			case .automaticConflicts: PullRequestPrompts.Kind.automaticConflicts.title
			case .automaticFailedPipeline: PullRequestPrompts.Kind.automaticFailedPipeline.title
			case .mergeWhenReady: "Merge When Ready"
			}
		}
	}

	public enum MoveDirection: Sendable {
		case up
		case down
	}

	public var hiddenEntries: Set<DefaultEntry> = []
	/// In the order the menu shows them.
	public var commands: IdentifiedArrayOf<PullRequestCommand> = []

	public init() {}

	/// Entries named by `DefaultEntry`'s raw value, as a settings backup holds them.
	public init(hiddenEntryNames: [String], commands: [PullRequestCommand]) {
		hiddenEntries = Set(hiddenEntryNames.compactMap(DefaultEntry.init(rawValue:)))
		self.commands = IdentifiedArray(commands, uniquingIDsWith: { first, _ in first })
	}

	public var hiddenEntryNames: [String] {
		hiddenEntries.map(\.rawValue).sorted()
	}

	/// The commands the menu shows.
	public var completeCommands: [PullRequestCommand] {
		commands.filter(\.isComplete)
	}

	/// Whether the command has another one to change places with in that direction.
	public func canMoveCommand(_ id: PullRequestCommand.ID, _ direction: MoveDirection) -> Bool {
		neighbour(of: id, direction) != nil
	}

	/// Changes places with the command next to it; does nothing at the end of the list.
	public mutating func moveCommand(_ id: PullRequestCommand.ID, _ direction: MoveDirection) {
		guard let index = commands.index(id: id), let neighbour = neighbour(of: id, direction) else {
			return
		}
		commands.swapAt(index, neighbour)
	}

	private func neighbour(of id: PullRequestCommand.ID, _ direction: MoveDirection) -> Int? {
		guard let index = commands.index(id: id) else {
			return nil
		}
		let neighbour = direction == .up ? index - 1 : index + 1
		return commands.indices.contains(neighbour) ? neighbour : nil
	}

	/// Those of `imported` that change something here. An unfinished one never takes the place of a
	/// command: it may have been exported before its prompt was written, which nothing else keeps.
	func changes(from imported: [PullRequestCommand]) -> [PullRequestCommand] {
		imported.filter { command in
			guard let current = commands[id: command.id] else {
				return true
			}
			return command.isComplete && command != current
		}
	}

	/// Spelled out: as a `RawRepresentable` the type would otherwise pick up the standard library's
	/// `==` that compares raw values.
	public static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.hiddenEntries == rhs.hiddenEntries && lhs.commands == rhs.commands
	}
}

extension PullRequestMenuItems: RawRepresentable {
	private struct Stored: Codable {
		var hidden: [String]?
		var commands: [PullRequestCommand]?
	}

	public init?(rawValue: String) {
		guard let stored = try? JSONDecoder().decode(Stored.self, from: Data(rawValue.utf8)) else {
			return nil
		}
		self.init(hiddenEntryNames: stored.hidden ?? [], commands: stored.commands ?? [])
	}

	public var rawValue: String {
		let encoder = JSONEncoder()
		// Stable output, so unchanged items are never written back as a "new" value.
		encoder.outputFormatting = .sortedKeys
		guard let data = try? encoder.encode(Stored(hidden: hiddenEntryNames, commands: commands.elements)) else {
			return ""
		}
		return String(decoding: data, as: UTF8.self)
	}
}
