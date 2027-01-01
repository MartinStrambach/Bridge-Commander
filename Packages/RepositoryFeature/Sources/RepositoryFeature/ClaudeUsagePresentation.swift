import AppUI
import ClaudeCode
import Foundation
import SwiftUI

/// How pressing a used percentage is.
enum ClaudeUsageLevel: Equatable {
	case normal
	case high
	case reached

	init(percentage: Double) {
		switch percentage {
		case 100...: self = .reached
		case 80...: self = .high
		default: self = .normal
		}
	}

	var color: Color? {
		switch self {
		case .normal: nil
		case .high: .statusWarning
		case .reached: .statusError
		}
	}
}

extension ClaudeRateLimits.Limit {
	var shortName: String {
		switch self {
		case .fiveHour: "5h"
		case .sevenDay: "7d"
		case .spend: "Spend"
		}
	}

	var name: String {
		switch self {
		case .fiveHour: "5-hour limit"
		case .sevenDay: "7-day limit"
		case .spend: "Spend limit"
		}
	}
}

extension ClaudeRateLimits.Usage {
	/// Rounded down, so that 100% only ever means the limit is reached.
	var percentageText: String {
		"\(Int(min(usedPercentage, 9999)))%"
	}

	var level: ClaudeUsageLevel {
		ClaudeUsageLevel(percentage: usedPercentage)
	}
}

extension ClaudeRateLimits {
	/// The limits there are numbers for, in the order the popover lists them.
	var listed: [(limit: Limit, usage: Usage)] {
		Limit.allCases.compactMap { limit in
			usages[limit].map { (limit, $0) }
		}
	}

	/// The one the toolbar shows: the 5-hour limit, unless another is closer to stopping Claude.
	/// Only a limit that is high or reached takes its place, so that the label does not change from
	/// one to the other while all is well.
	var headline: (limit: Limit, usage: Usage)? {
		guard let first = listed.first else {
			return nil
		}

		return listed.dropFirst().reduce(first) { shown, next in
			next.usage.level != .normal && next.usage.usedPercentage > shown.usage.usedPercentage ? next : shown
		}
	}
}

/// "14:30", or with the day when that is not today: "Mon, 4 Jan at 14:30".
func claudeUsageResetText(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
	var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
		.hour()
		.minute()
	if !calendar.isDate(date, inSameDayAs: now) {
		style = style.weekday(.abbreviated).day().month(.abbreviated)
	}
	return date.formatted(style)
}
