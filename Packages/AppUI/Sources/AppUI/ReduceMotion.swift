import SwiftUI

public extension View {
	/// Drops the animations started with `withAnimation` or an animated binding from everything
	/// inside while Reduce Motion is on: rows sorting, tabs sliding, sections unfolding. They
	/// change at once instead. Fades and highlights written as `.animation(_:value:)` inside set
	/// their own animation further down and still run, as Reduce Motion allows; one of those that
	/// moves something has to check `accessibilityReduceMotion` itself.
	///
	/// A sheet has a view tree of its own and needs its own call.
	func respectsReduceMotion() -> some View {
		modifier(ReduceMotionModifier())
	}
}

private struct ReduceMotionModifier: ViewModifier {
	@Environment(\.accessibilityReduceMotion)
	private var reduceMotion

	func body(content: Content) -> some View {
		// Inside the closure rather than an `if` around the modifier: a branch here would give
		// everything below a new identity, and the terminals a new start, when the setting changes.
		content.transaction { transaction in
			if reduceMotion {
				transaction.animation = nil
			}
		}
	}
}
