import CoreGraphics
import Foundation

/// Finds what an app's accessibility tree leaves out because another process draws it, by
/// hit-testing the screen point by point.
///
/// Safari's tree is its toolbar only: the page belongs to a WebKit process, and neither the app's
/// elements nor the page's own root lead to the page's elements. Hit-testing returns them. The
/// method is idb's (`AXTranslationRequest.discoverRemoteElements`, MIT); the second, finer pass is
/// ours, so that an app with nothing to find costs only the coarse one.
struct SimulatorRemoteContentScan {
	/// Points between hits, across and down. Links in a paragraph and form controls are far smaller
	/// than the coarse step, but text around them is not, and one hit is enough to go finer.
	static let coarseStep = CGSize(width: 50, height: 50)
	static let fineStep = CGSize(width: 25, height: 50 / 3)

	struct Result<Element> {
		/// Without repeats, top to bottom.
		var found: [(frame: CGRect, element: Element)]
		/// False when time ran out, so elements may be missing.
		var isComplete: Bool
	}

	/// The screen in points, as the interface is laid out.
	var size: CGSize
	/// Frames of what the tree already lists; points inside are not asked about.
	var known: [CGRect]

	/// The elements `hitTest` finds. `hitTest` returns nil where
	/// there is nothing from another process; `isOutOfTime` ends the scan early with what it has.
	///
	/// The fine pass covers the coarse cells within one cell of something found, so a page's wide
	/// margins cost little. Going by each cell's own hit instead loses elements: a hit is an element
	/// near the point, not always the nearest (23 of 186 on a page of links).
	func run<Element>(
		isOutOfTime: () -> Bool = { false },
		hitTest: (CGPoint) -> (frame: CGRect, element: Element)?
	) -> Result<Element> {
		let screen = CGRect(origin: .zero, size: size)
		var covered = known.filter(isSmall)
		var found: [(frame: CGRect, element: Element)] = []
		var isComplete = true

		func visit(_ cells: [CGRect]) {
			for point in cells.map({ CGPoint(x: $0.midX, y: $0.midY) }) where !covered.contains(where: { $0.contains(point) }) {
				guard !isOutOfTime() else {
					isComplete = false
					return
				}
				// The same element comes back from points all around it.
				guard
					let hit = hitTest(point),
					hit.frame.intersects(screen),
					!found.contains(where: { $0.frame == hit.frame })
				else {
					continue
				}
				found.append(hit)
				if isSmall(hit.frame) {
					covered.append(hit.frame)
				}
			}
		}

		let coarse = Self.cells(of: screen, step: Self.coarseStep)
		visit(coarse)
		let surroundings = found.map { $0.frame.insetBy(dx: -Self.coarseStep.width, dy: -Self.coarseStep.height) }
		visit(
			coarse
				.filter { cell in surroundings.contains { $0.intersects(cell) } }
				.flatMap { Self.cells(of: $0, step: Self.fineStep) }
		)
		found.sort { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
		return Result(found: found, isComplete: isComplete)
	}

	/// A large frame is a container or a backdrop with more inside it, so it hides nothing.
	private func isSmall(_ frame: CGRect) -> Bool {
		frame.width * frame.height < size.width * size.height / 4
	}

	/// `rect` cut into cells of `step`, row by row; those at the far edges may be smaller.
	static func cells(of rect: CGRect, step: CGSize) -> [CGRect] {
		stride(from: rect.minY, to: rect.maxY, by: step.height).flatMap { y in
			stride(from: rect.minX, to: rect.maxX, by: step.width).map { x in
				CGRect(x: x, y: y, width: step.width, height: step.height).intersection(rect)
			}
		}
	}
}
