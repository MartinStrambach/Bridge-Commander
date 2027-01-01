import Foundation
import Testing

@testable import ClaudeCode

struct ClaudeRateLimitsTests {
	private let now = Date(timeIntervalSince1970: 1_000_000)

	private func usage(_ percentage: Double, resetsIn: TimeInterval = 3600, age: TimeInterval) -> ClaudeRateLimits.Usage {
		ClaudeRateLimits.Usage(
			usedPercentage: percentage,
			resetsAt: now.addingTimeInterval(resetsIn),
			capturedAt: now.addingTimeInterval(-age)
		)
	}

	@Test func readsALimit() throws {
		let data = Data(#"{"used_percentage":23.5,"resets_at":1738425600,"period":"monthly"}"#.utf8)
		let usage = try #require(ClaudeRateLimits.Usage(data: data, capturedAt: now))
		#expect(usage.usedPercentage == 23.5)
		#expect(usage.resetsAt == Date(timeIntervalSince1970: 1_738_425_600))
	}

	@Test(arguments: [#"{"used_percentage":1}"#, #"{"used_percentage":null,"resets_at":1}"#, "{", ""])
	func anIncompleteLimitIsNone(text: String) {
		#expect(ClaudeRateLimits.Usage(data: Data(text.utf8), capturedAt: now) == nil)
	}

	/// Also when it is lower: limits are now and then reset early.
	@Test func theNewestWins() {
		let usages = [usage(10, age: 0), usage(80, age: 600)]
		#expect(ClaudeRateLimits.current(of: usages, at: now)?.usedPercentage == 10)
	}

	@Test func aLimitThatHasBeenResetIsLeftOut() {
		let usages = [usage(90, resetsIn: -1, age: 10), usage(20, age: 5000)]
		#expect(ClaudeRateLimits.current(of: usages, at: now)?.usedPercentage == 20)
		#expect(ClaudeRateLimits.current(of: [usage(90, resetsIn: 0, age: 10)], at: now) == nil)
	}

	/// All sessions report together when the command changes; the idle ones say less.
	@Test func ofNumbersCapturedTogetherTheHigherIsNewer() {
		let usages = [usage(30, age: 0), usage(45, age: 1), usage(40, age: 2), usage(99, age: 300)]
		#expect(ClaudeRateLimits.current(of: usages, at: now)?.usedPercentage == 45)
	}

	@Test func ofNumbersCapturedTogetherTheLaterResetIsNewer() {
		let usages = [usage(95, resetsIn: 600, age: 0), usage(3, resetsIn: 18000, age: 1)]
		#expect(ClaudeRateLimits.current(of: usages, at: now)?.usedPercentage == 3)
	}
}
