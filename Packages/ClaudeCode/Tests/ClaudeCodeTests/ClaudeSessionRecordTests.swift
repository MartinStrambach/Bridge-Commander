import Foundation
import Testing

@testable import ClaudeCode

struct ClaudeSessionRecordTests {
	private let sessionId = "948fa96a-ed30-4a60-ad45-46cd868d3433"

	@Test func readsTheSessionIdOfTheProcessNamedInTheRecord() {
		let record = Data(#"{"pid":3657,"sessionId":"\#(sessionId)","cwd":"/repos/alpha","kind":"interactive"}"#.utf8)

		#expect(ClaudeSessionRecord.sessionId(from: record, processId: 3657) == sessionId)
	}

	@Test func refusesARecordForAnotherProcess() {
		let record = Data(#"{"pid":3657,"sessionId":"\#(sessionId)"}"#.utf8)

		#expect(ClaudeSessionRecord.sessionId(from: record, processId: 4901) == nil)
	}

	@Test func refusesASessionIdThatIsNotAUUID() {
		let record = Data(#"{"pid":3657,"sessionId":"x; rm -rf ~"}"#.utf8)

		#expect(ClaudeSessionRecord.sessionId(from: record, processId: 3657) == nil)
	}

	@Test func refusesARecordInAnUnexpectedShape() {
		#expect(ClaudeSessionRecord.sessionId(from: Data("[]".utf8), processId: 3657) == nil)
	}
}
