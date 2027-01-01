import ClaudeCode
import ComposableArchitecture
import Foundation
import Settings
import Testing

@testable import RepositoryFeature

private func limits(_ percentages: [ClaudeRateLimits.Limit: Double]) -> ClaudeRateLimits {
	ClaudeRateLimits(
		usages: percentages.mapValues {
			ClaudeRateLimits.Usage(
				usedPercentage: $0,
				resetsAt: Date(timeIntervalSince1970: 5000),
				capturedAt: Date(timeIntervalSince1970: 0)
			)
		}
	)
}

@MainActor
struct ClaudeUsageReducerTests {
	@Test func readsAgainEveryTenSecondsAndReportsOnlyChanges() async {
		let clock = TestClock()
		let current = LockIsolated(limits([.fiveHour: 10]))
		let reads = LockIsolated(0)
		let store = TestStore(initialState: ClaudeUsageReducer.State()) {
			ClaudeUsageReducer()
		} withDependencies: {
			$0.continuousClock = clock
			$0.date.now = Date(timeIntervalSince1970: 1000)
			$0[ClaudeUsageClient.self].limits = { now in
				#expect(now == Date(timeIntervalSince1970: 1000))
				reads.withValue { $0 += 1 }
				return current.value
			}
		}

		let task = await store.send(.task)
		await store.receive(\.limitsChanged) { $0.limits = limits([.fiveHour: 10]) }
		await clock.advance(by: .seconds(10))
		#expect(reads.value == 2)

		current.setValue(ClaudeRateLimits())
		await clock.advance(by: .seconds(10))
		await store.receive(\.limitsChanged) { $0.limits = ClaudeRateLimits() }
		await task.cancel()
	}
}

struct ClaudeUsagePresentationTests {
	@Test(arguments: [
		([:], nil),
		([.fiveHour: 10, .sevenDay: 50], "5h 10%"),
		([.sevenDay: 50], "7d 50%"),
		([.fiveHour: 10, .sevenDay: 80], "7d 80%"),
		([.fiveHour: 90, .sevenDay: 85], "5h 90%"),
		([.fiveHour: 99.9, .sevenDay: 100], "7d 100%"),
		([.fiveHour: 100, .sevenDay: 100], "5h 100%"),
		([.sevenDay: 20, .spend: 130.4], "Spend 130%"),
	] as [([ClaudeRateLimits.Limit: Double], String?)])
	func theHeadlineIsTheLimitThatMattersMost(percentages: [ClaudeRateLimits.Limit: Double], expected: String?) {
		let headline = limits(percentages).headline.map { "\($0.limit.shortName) \($0.usage.percentageText)" }
		#expect(headline == expected)
	}

	@Test(arguments: [(0, .normal), (79.9, .normal), (80, .high), (99.9, .high), (100, .reached), (130, .reached)] as [(Double, ClaudeUsageLevel)])
	func redOnlyOnceReached(percentage: Double, level: ClaudeUsageLevel) {
		#expect(ClaudeUsageLevel(percentage: percentage) == level)
	}

	@Test func aResetOnAnotherDayNamesTheDay() throws {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
		let locale = Locale(identifier: "en_GB")
		let now = Date(timeIntervalSince1970: 1_798_815_600) // 2027-01-01 15:00 UTC
		let today = claudeUsageResetText(now.addingTimeInterval(3600), now: now, calendar: calendar, locale: locale)
		let later = claudeUsageResetText(now.addingTimeInterval(3 * 86400), now: now, calendar: calendar, locale: locale)
		#expect(today == "16:00")
		#expect(later.contains("4 Jan") && later.contains("15:00"))
	}
}
