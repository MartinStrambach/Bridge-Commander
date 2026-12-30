import SwiftUI

/// An indicator dot showing terminal session state, 6pt by default.
/// Green for a running terminal, amber for waitingForInput (pulsing unless told not to or Reduce
/// Motion is on), clear otherwise.
public struct TerminalStatusDotView: View {
	public let status: TerminalSessionStatus?
	public let size: CGFloat
	/// `false` leaves a running terminal's green dot out (its space stays), for lists where every
	/// row has a terminal and only the ones needing attention should stand out.
	public let showsActive: Bool
	/// `false` keeps the amber dot still, for a place close to what the user is reading.
	public let pulses: Bool

	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	public init(
		status: TerminalSessionStatus?,
		size: CGFloat = 6,
		showsActive: Bool = true,
		pulses: Bool = true
	) {
		self.status = status
		self.size = size
		self.showsActive = showsActive
		self.pulses = pulses
	}

	public var body: some View {
		if status == .waitingForInput, pulses, !reduceMotion {
			PulsingAmberDot(size: size)
		}
		else {
			Circle()
				.fill(stillColor)
				.frame(width: size, height: size)
		}
	}

	private var stillColor: Color {
		if status == .waitingForInput {
			return .orange
		}
		return status?.isLive == true && showsActive ? .green : .clear
	}
}

private struct PulsingAmberDot: View {
	let size: CGFloat

	@State private var pulsing = false

	var body: some View {
		Circle()
			.fill(Color.orange)
			.frame(width: size, height: size)
			.scaleEffect(pulsing ? 1.4 : 1.0)
			.onAppear {
				withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
					pulsing = true
				}
			}
	}
}
