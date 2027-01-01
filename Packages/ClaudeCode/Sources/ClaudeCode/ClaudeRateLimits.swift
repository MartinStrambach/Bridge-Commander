import Foundation

/// How much of the account's usage limits is used, as Claude Code tells its status line command
/// (`rate_limits` in the JSON on its standard input; code.claude.com/docs/en/statusline).
///
/// Claude Code has the numbers only from a session's first answer on, and only for Pro, Max and
/// Ultra subscribers or behind a gateway with a spend limit. Any of the limits may be missing.
public struct ClaudeRateLimits: Equatable, Sendable {
	/// The raw values are the keys in `rate_limits`.
	public enum Limit: String, CaseIterable, Sendable {
		case fiveHour = "five_hour"
		case sevenDay = "seven_day"
		case spend = "spend_limit"
	}

	public struct Usage: Equatable, Sendable {
		/// From 0 to 100; a spend limit can be exceeded.
		public let usedPercentage: Double
		public let resetsAt: Date
		/// When the session that reported these numbers first did.
		public let capturedAt: Date

		public init(usedPercentage: Double, resetsAt: Date, capturedAt: Date) {
			self.usedPercentage = usedPercentage
			self.resetsAt = resetsAt
			self.capturedAt = capturedAt
		}

		/// Reads one limit's object, or `nil` when it lacks the two fields each one has.
		public init?(data: Data, capturedAt: Date) {
			struct Fields: Decodable {
				let usedPercentage: Double
				let resetsAt: Double

				enum CodingKeys: String, CodingKey {
					case usedPercentage = "used_percentage"
					case resetsAt = "resets_at"
				}
			}

			guard
				let fields = try? JSONDecoder().decode(Fields.self, from: data),
				fields.usedPercentage >= 0
			else {
				return nil
			}

			self.init(
				usedPercentage: fields.usedPercentage,
				resetsAt: Date(timeIntervalSince1970: fields.resetsAt),
				capturedAt: capturedAt
			)
		}
	}

	public var usages: [Limit: Usage]

	public init(usages: [Limit: Usage] = [:]) {
		self.usages = usages
	}

	public var lastCapturedAt: Date? {
		usages.values.map(\.capturedAt).max()
	}

	/// Which of several sessions' numbers for one limit hold now: the latest captured, unless its
	/// limit has been reset since.
	///
	/// Numbers captured within a minute of each other are told apart by what they say instead. Once
	/// the status line command is changed, every running session reports at once, an idle one with
	/// the numbers of its last answer. Use only grows until the reset, so there the later reset is
	/// the newer, and then the higher percentage.
	///
	/// - Parameter newestFirst: Sorted by `capturedAt`. Read no further than needed, so it can be
	///   lazy.
	public static func current(of newestFirst: some Sequence<Usage>, at now: Date) -> Usage? {
		var current: Usage?
		var latestCapture: Date?
		for usage in newestFirst where usage.resetsAt > now {
			guard let best = current, let latest = latestCapture else {
				current = usage
				latestCapture = usage.capturedAt
				continue
			}

			guard latest.timeIntervalSince(usage.capturedAt) <= 60 else {
				break
			}

			let resetDifference = usage.resetsAt.timeIntervalSince(best.resetsAt)
			if abs(resetDifference) > 60 ? resetDifference > 0 : usage.usedPercentage > best.usedPercentage {
				current = usage
			}
		}
		return current
	}
}
