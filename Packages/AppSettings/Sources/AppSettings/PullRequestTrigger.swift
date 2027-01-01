/// A condition for starting Claude on one of the user's pull request commands by itself, on the
/// PRs/MRs that has been turned on for. `PullRequestTriggers` puts several together.
public enum PullRequestTrigger: String, CaseIterable, Codable, CodingKeyRepresentable, Identifiable, Sendable {
	case conflicts
	case failedPipeline
	case unresolvedDiscussions
	case passedPipeline
	case changesRequested
	case approved
	case draft
	case ready

	public var id: Self { self }

	/// What has to be so, to follow "when" or "that".
	public var condition: String {
		switch self {
		case .conflicts: "it has conflicts"
		case .failedPipeline: "its pipeline failed"
		case .unresolvedDiscussions: "it has unresolved discussions"
		case .passedPipeline: "its pipeline passed"
		case .changesRequested: "a reviewer requested changes"
		case .approved: "it is approved"
		case .draft: "it is a draft"
		case .ready: "it is ready for review"
		}
	}

	/// The condition that is never met together with this one.
	var opposite: Self? {
		switch self {
		case .conflicts, .unresolvedDiscussions: nil
		case .failedPipeline: .passedPipeline
		case .passedPipeline: .failedPipeline
		case .changesRequested: .approved
		case .approved: .changesRequested
		case .draft: .ready
		case .ready: .draft
		}
	}
}

/// The conditions a command runs by itself on, put together with "and" and "or".
public struct PullRequestTriggers: Equatable, Sendable {
	/// One of these has to be met, which takes all the conditions in it. None is empty.
	public private(set) var alternatives: [Set<PullRequestTrigger>]

	public init(alternatives: [Set<PullRequestTrigger>]) {
		self.alternatives = alternatives.filter { !$0.isEmpty }
	}

	public init(_ alternatives: Set<PullRequestTrigger>...) {
		self.init(alternatives: alternatives)
	}

	public var isEmpty: Bool {
		alternatives.isEmpty
	}

	/// What has to be so, to follow "when" or "that".
	public var condition: String {
		let conditions = alternatives.map(\.condition)
		guard let last = conditions.last, conditions.count > 1 else {
			return conditions.first ?? ""
		}
		// The comma keeps an "and" from reading across the "or".
		let separator = alternatives.contains { $0.count > 1 } ? ", or " : " or "
		return conditions.dropLast().joined(separator: ", ") + separator + last
	}

	/// Those that can be added with "or": one that is an alternative by itself would add nothing.
	public var addable: [PullRequestTrigger] {
		PullRequestTrigger.allCases.filter { !alternatives.contains([$0]) }
	}

	/// Adds a condition to the alternative at `index`, with "and"; without one, as an alternative of
	/// its own, with "or".
	public mutating func add(_ trigger: PullRequestTrigger, toAlternativeAt index: Int?) {
		guard let index else {
			alternatives.append([trigger])
			return
		}
		guard alternatives.indices.contains(index) else {
			return
		}
		alternatives[index].insert(trigger)
	}

	public mutating func remove(_ trigger: PullRequestTrigger, fromAlternativeAt index: Int) {
		guard alternatives.indices.contains(index) else {
			return
		}
		alternatives[index].remove(trigger)
		if alternatives[index].isEmpty {
			alternatives.remove(at: index)
		}
	}
}

extension PullRequestTriggers: Codable {
	/// An alternative with a trigger this version does not know is left out: without that trigger
	/// alone it would be met when it was not to. So is anything of another shape, since failing
	/// would take the user's other commands with it.
	public init(from decoder: any Decoder) throws {
		let names = (try? decoder.singleValueContainer().decode([[String]].self)) ?? []
		alternatives = names.compactMap { names in
			let known = names.compactMap(PullRequestTrigger.init(rawValue:))
			return known.isEmpty || known.count < names.count ? nil : Set(known)
		}
	}

	/// Not as the sets, whose order changes from one launch to the next.
	public func encode(to encoder: any Encoder) throws {
		var container = encoder.singleValueContainer()
		try container.encode(alternatives.map(\.ordered))
	}
}

extension Set<PullRequestTrigger> {
	/// In the order they are named and stored in, whatever the order they were chosen in.
	public var ordered: [PullRequestTrigger] {
		PullRequestTrigger.allCases.filter(contains)
	}

	/// What all has to be so, to follow "when" or "that".
	public var condition: String {
		let conditions = ordered.map(\.condition)
		guard let last = conditions.last, conditions.count > 1 else {
			return conditions.first ?? ""
		}
		return conditions.dropLast().joined(separator: ", ") + " and " + last
	}

	/// Those that can be added with "and": not there yet, and possible together with the ones that
	/// are.
	public var addable: [PullRequestTrigger] {
		PullRequestTrigger.allCases.filter { trigger in
			!contains(trigger) && !(trigger.opposite.map(contains) ?? false)
		}
	}
}
