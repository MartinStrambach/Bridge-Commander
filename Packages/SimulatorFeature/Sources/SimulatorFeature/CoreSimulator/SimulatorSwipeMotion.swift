import CoreGraphics
import Foundation

/// How a synthesized swipe's finger moves between its two points.
///
/// iOS takes a scroll's fling from the finger's speed over its last moves, so a finger lifted at full
/// speed scrolls on far past where it stopped; resting it before the lift does not help. A vertical
/// swipe therefore slows to a stop over its last moments and the content ends where the finger does.
/// The curve is idb's (`SimulatorHIDEvent.swipeTravelFraction`, MIT).
///
/// A sideways swipe keeps its flick, because it usually navigates rather than scrolls: without one, a
/// drag of half the screen no longer turned a page, and Settings no longer went back.
enum SimulatorSwipeMotion: Equatable, Sendable {
	/// Constant speed up to the lift: a flick.
	case flick
	/// Slows to a stop over the last `fraction` of the swipe's time.
	case easesOut(fraction: Double)

	static let slowdown = Duration.milliseconds(150)
	/// A swipe that starts this close to the top or bottom, in points, is a system gesture (home,
	/// Notification Center), which iOS recognizes by its flick.
	static let edgeMargin: CGFloat = 20

	/// The motion for a swipe on a screen `height` points high. One no longer than the slowdown
	/// stays a flick, which is how a caller asks for a fling.
	init(from start: CGPoint, to end: CGPoint, screenHeight height: CGFloat, duration: Duration) {
		let isVertical = abs(end.y - start.y) > abs(end.x - start.x)
		let isInside = start.y > Self.edgeMargin && start.y < height - Self.edgeMargin
		guard isVertical, isInside, duration > Self.slowdown else {
			self = .flick
			return
		}
		self = .easesOut(fraction: Self.slowdown / duration)
	}

	/// How much of the way the finger has gone at `progress` (0…1) of the swipe's time.
	func travel(at progress: Double) -> Double {
		guard case let .easesOut(fraction) = self else {
			return progress
		}
		let cruise = 1 - fraction
		let speed = 1 / (cruise + fraction / 2)
		guard progress > cruise else {
			return speed * progress
		}
		let slowing = min(progress, 1) - cruise
		return speed * (cruise + slowing - slowing * slowing / (2 * fraction))
	}
}
