import AppUI
import ClaudeCode
import ComposableArchitecture
import SwiftUI

/// How much of Claude's usage limits is used, such as "5h 37%", with all of them in a popover.
/// Nothing at all without numbers.
struct ClaudeUsageIndicator: View {
	let store: StoreOf<ClaudeUsageReducer>

	@State
	private var isPopoverShown = false

	var body: some View {
		// A stack, because `task` does not run on a view that is empty.
		HStack(spacing: 0) {
			if let (limit, usage) = store.limits.headline {
				Button {
					isPopoverShown.toggle()
				} label: {
					Text("\(limit.shortName) \(usage.percentageText)")
						.monospacedDigit()
						.foregroundStyle(usage.level.color ?? .primary)
				}
				.buttonStyle(.scaledBordered)
				.controlSize(.small)
				.fixedSize()
				.help("Claude usage limits")
				.accessibilityLabel("Claude usage, \(limit.name): \(usage.percentageText) used")
				.popover(isPresented: $isPopoverShown, arrowEdge: .bottom) {
					ClaudeUsageDetails(limits: store.limits)
				}
			}
		}
		.task { await store.send(.task).finish() }
	}
}

/// Each limit with its use and reset time, and when the numbers last changed. Claude may have
/// answered since without moving them by a whole step.
struct ClaudeUsageDetails: View {
	let limits: ClaudeRateLimits

	var body: some View {
		// Keeps the age and the day of the resets right while the popover stays open.
		TimelineView(.periodic(from: .now, by: 30)) { context in
			VStack(alignment: .leading, spacing: 10) {
				Text("Claude Usage Limits")
					.scaledFont(.headline)

				ForEach(limits.listed, id: \.limit) { limit, usage in
					row(limit, usage, now: context.date)
				}

				if let changed = limits.lastCapturedAt {
					Text("Numbers last changed \(Self.age(of: changed, now: context.date))")
						.scaledFont(.caption)
						.foregroundStyle(.secondary)
				}
			}
			.padding()
			.frame(minWidth: 260, alignment: .leading)
			.fixedSize()
		}
	}

	private func row(_ limit: ClaudeRateLimits.Limit, _ usage: ClaudeRateLimits.Usage, now: Date) -> some View {
		VStack(alignment: .leading, spacing: 3) {
			HStack {
				Text(limit.name)
				Spacer(minLength: 24)
				Text(usage.percentageText)
					.monospacedDigit()
					.fontWeight(.medium)
					.foregroundStyle(usage.level.color ?? .primary)
			}
			.scaledFont(.callout)

			ProgressView(value: min(usage.usedPercentage, 100), total: 100)
				.tint(usage.level.color ?? .accentColor)
				.accessibilityHidden(true)

			Text("Resets \(claudeUsageResetText(usage.resetsAt, now: now))")
				.scaledFont(.caption)
				.foregroundStyle(.secondary)
		}
		.accessibilityElement(children: .combine)
	}

	private static func age(of date: Date, now: Date) -> String {
		guard now.timeIntervalSince(date) >= 60 else {
			return "just now"
		}

		return date.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
	}
}
