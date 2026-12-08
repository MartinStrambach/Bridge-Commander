import Foundation
import Testing

@testable import GitCore

@Suite("GitChangeSettler")
struct GitChangeSettlerTests {
	private let start = ContinuousClock.Instant.now

	private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
		start.advanced(by: .milliseconds(milliseconds))
	}

	private func batch(
		_ repositoryPath: String,
		kinds: GitRepositoryChange.Kind = [],
		paths: [String] = []
	) -> GitChangeClassifier.Classification {
		GitChangeClassifier.Classification(
			kinds: kinds.isEmpty ? [:] : [repositoryPath: kinds],
			workingTreePaths: paths.isEmpty ? [:] : [repositoryPath: paths]
		)
	}

	@Test
	func aChangeIsHeldUntilItsRepositoryGoesQuiet() {
		var settler = GitChangeSettler()
		settler.add(batch("/r", kinds: .status), at: at(0))

		#expect(settler.takeDue(at: at(499)) == .init())
		#expect(settler.nextDeadline == at(500))
		#expect(settler.takeDue(at: at(500)) == batch("/r", kinds: .status))
		#expect(settler.nextDeadline == nil)
	}

	@Test
	func aBurstIsReportedOnceWithEverythingInIt() {
		var settler = GitChangeSettler()
		settler.add(batch("/r", paths: ["b.swift", "a.swift"]), at: at(0))
		settler.add(batch("/r", kinds: .stash, paths: ["a.swift"]), at: at(300))
		settler.add(batch("/r", kinds: .status), at: at(600))

		#expect(settler.takeDue(at: at(1099)) == .init())
		#expect(settler.takeDue(at: at(1100)) == GitChangeClassifier.Classification(
			kinds: ["/r": [.status, .stash]],
			workingTreePaths: ["/r": ["a.swift", "b.swift"]]
		))
	}

	@Test
	func aBurstThatNeverStopsIsStillReportedEveryMaxDelay() {
		var settler = GitChangeSettler()
		for milliseconds in stride(from: 0, through: 1900, by: 300) {
			settler.add(batch("/r", kinds: .status), at: at(milliseconds))
		}

		#expect(settler.nextDeadline == at(2000))
		#expect(settler.takeDue(at: at(2000)) == batch("/r", kinds: .status))
		// The next change starts a new wait.
		settler.add(batch("/r", kinds: .status), at: at(2100))
		#expect(settler.nextDeadline == at(2600))
	}

	@Test
	func repositoriesSettleIndependently() {
		var settler = GitChangeSettler()
		settler.add(batch("/busy", kinds: .status), at: at(0))
		settler.add(batch("/quiet", kinds: .status), at: at(100))
		settler.add(batch("/busy", kinds: .status), at: at(400))

		#expect(settler.takeDue(at: at(600)) == batch("/quiet", kinds: .status))
		#expect(settler.takeDue(at: at(899)) == .init())
		#expect(settler.takeDue(at: at(900)) == batch("/busy", kinds: .status))
	}

	@Test
	func aWatchThatEndsTakesEverythingHeld() {
		var settler = GitChangeSettler()
		settler.add(batch("/r", kinds: .status), at: at(0))
		settler.add(batch("/s", paths: ["a.swift"]), at: at(100))

		#expect(settler.takeAll() == GitChangeClassifier.Classification(
			kinds: ["/r": .status],
			workingTreePaths: ["/s": ["a.swift"]]
		))
		#expect(settler.nextDeadline == nil)
		#expect(settler.takeAll() == .init())
	}
}
