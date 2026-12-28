import CoreGraphics
import Foundation
import Testing
@testable import SimulatorFeature

struct SimulatorSwipeMotionTests {
	private let screen = CGSize(width: 402, height: 874)
	private let middle = CGPoint(x: 200, y: 600)

	private func motion(from start: CGPoint? = nil, to end: CGPoint = CGPoint(x: 200, y: 400), milliseconds: Int) -> SimulatorSwipeMotion {
		SimulatorSwipeMotion(from: start ?? middle, to: end, screenHeight: screen.height, duration: .milliseconds(milliseconds))
	}

	private func motion(of preset: SimulatorGesturePreset) -> SimulatorSwipeMotion {
		let path = preset.path(in: screen)
		return SimulatorSwipeMotion(from: path.from, to: path.to, screenHeight: screen.height, duration: path.duration)
	}

	@Test
	func aVerticalSwipeSlowsToAStop() {
		let motion = self.motion(milliseconds: 300)
		#expect(motion == .easesOut(fraction: 0.5))

		let travel = stride(from: 0.0, through: 1, by: 0.05).map(motion.travel)
		let steps = zip(travel.dropFirst(), travel).map { $0 - $1 }
		#expect(travel.first == 0)
		#expect(abs(travel.last! - 1) < 1e-9)
		#expect(steps.allSatisfy { $0 > 0 })
		// The last step is a small part of the first: the speed iOS reads for the fling is near zero.
		#expect(steps.last! < steps.first! / 10)
	}

	@Test
	func onlyTheLastMomentsOfALongSwipeSlowDown() {
		let motion = self.motion(milliseconds: 1500)
		#expect(motion == .easesOut(fraction: 0.1))
		// Constant speed until then.
		#expect(abs(motion.travel(at: 0.8) - 2 * motion.travel(at: 0.4)) < 1e-9)
	}

	/// Home and Notification Center are recognized by their flick; sideways swipes go back and turn
	/// pages.
	@Test(arguments: [
		SimulatorGesturePreset.swipeFromLeftEdge, .swipeFromRightEdge, .swipeFromTopEdge, .swipeFromBottomEdge,
		.scrollLeft, .scrollRight,
	])
	func edgeAndSidewaysSwipesStayFlicks(preset: SimulatorGesturePreset) {
		#expect(motion(of: preset) == .flick)
		#expect(motion(of: preset).travel(at: 0.25) == 0.25)
	}

	@Test(arguments: [SimulatorGesturePreset.scrollDown, .scrollUp])
	func verticalScrollPresetsDoNotFling(preset: SimulatorGesturePreset) {
		#expect(motion(of: preset) != .flick)
	}

	@Test
	func aSwipeStartingNearTheHomeIndicatorStaysAFlick() {
		#expect(motion(from: CGPoint(x: 200, y: 860), milliseconds: 300) == .flick)
		#expect(motion(from: CGPoint(x: 200, y: 840), milliseconds: 300) != .flick)
	}

	@Test
	func aVeryShortSwipeIsAFlick() {
		#expect(motion(milliseconds: 150) == .flick)
		#expect(motion(milliseconds: 160) != .flick)
	}
}
