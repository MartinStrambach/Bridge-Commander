import CoreGraphics
import Foundation
import Testing
@testable import SimulatorFeature

struct SimulatorRemoteContentScanTests {
	private let screen = CGSize(width: 400, height: 800)

	/// Hit-tests `elements` as the simulator does: the one under the point, else the nearest within
	/// `reach` points above or below it.
	private func scan(
		_ elements: [String: CGRect],
		known: [CGRect] = [],
		reach: CGFloat = 0,
		maximumPoints: Int = .max
	) -> (names: [String], points: [CGPoint], isComplete: Bool) {
		var points: [CGPoint] = []
		let result = SimulatorRemoteContentScan(size: screen, known: known)
			.run(isOutOfTime: { points.count >= maximumPoints }) { point -> (frame: CGRect, element: String)? in
				points.append(point)
				let hits = elements.filter { $0.value.insetBy(dx: 0, dy: -reach).contains(point) }
				return hits.min { $0.value.height < $1.value.height }.map { (frame: $0.value, element: $0.key) }
			}
		return (result.found.map(\.element), points, result.isComplete)
	}

	@Test
	func anAppWithNothingRemoteCostsOnlyTheCoarsePass() {
		let result = scan([:])
		#expect(result.names.isEmpty)
		#expect(result.points.count == 8 * 16)
		#expect(result.isComplete)
	}

	@Test
	func pointsOverKnownElementsAreSkipped() {
		let toolbar = CGRect(x: 0, y: 700, width: 400, height: 100)
		let result = scan([:], known: [toolbar])
		#expect(result.points.count == 8 * 14)
		#expect(!result.points.contains { toolbar.contains($0) })
	}

	/// A backdrop the size of the screen says nothing about what is on it.
	@Test
	func aScreenSizedElementHidesNothing() {
		let whole = CGRect(origin: .zero, size: screen)
		#expect(scan([:], known: [whole]).points.count == 8 * 16)
		let result = scan(["page": whole, "button": CGRect(x: 10, y: 100, width: 120, height: 60)])
		#expect(result.names == ["page", "button"])
	}

	/// The coarse pass meets only the paragraph; the link and the button below it lie between its
	/// rows, at y 125 and 175.
	@Test
	func oneHitStartsTheFinerPassThatFindsSmallElements() {
		let result = scan([
			"button": CGRect(x: 8, y: 180, width: 85, height: 21),
			"paragraph": CGRect(x: 8, y: 110, width: 300, height: 30),
			"link": CGRect(x: 8, y: 145, width: 71, height: 21),
		])
		#expect(result.names == ["paragraph", "link", "button"])
	}

	@Test
	func anElementHitFromSeveralPointsIsListedOnce() {
		#expect(scan(["line": CGRect(x: 0, y: 100, width: 400, height: 20)], reach: 60).names == ["line"])
	}

	@Test
	func elementsOffScreenAreLeftOut() {
		let below = CGRect(x: 0, y: 900, width: 400, height: 20)
		#expect(scan(["below": below], reach: 200).names.isEmpty)
	}

	@Test
	func runningOutOfTimeKeepsWhatWasFound() {
		let result = scan(["first": CGRect(x: 0, y: 0, width: 200, height: 50), "last": CGRect(x: 0, y: 740, width: 200, height: 50)], maximumPoints: 20)
		#expect(result.names == ["first"])
		#expect(result.points.count == 20)
		#expect(!result.isComplete)
	}
}
