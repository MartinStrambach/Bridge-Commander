import Testing
@testable import AppSettings

@Suite("AutomaticTabCloseDelay")
struct AutomaticTabCloseDelayTests {
	@Test("the stored value is the delay in minutes, and never has none")
	func durations() {
		#expect(AutomaticTabCloseDelay.allCases.map(\.rawValue) == [0, 5, 10, 60])
		#expect(AutomaticTabCloseDelay.allCases.map(\.duration) == [nil, .seconds(300), .seconds(600), .seconds(3600)])
		#expect(AutomaticTabCloseDelay.default == .tenMinutes)
	}
}
