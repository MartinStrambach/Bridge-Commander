/// How long the terminal tab of a finished automatic fix stays open while nobody looks at it.
public nonisolated enum AutomaticTabCloseDelay: Int, CaseIterable, Equatable, Sendable {
	case never = 0
	case fiveMinutes = 5
	case tenMinutes = 10
	case oneHour = 60

	public static let `default` = Self.tenMinutes

	public var displayName: String {
		switch self {
		case .never: "Never"
		case .fiveMinutes: "After 5 minutes"
		case .tenMinutes: "After 10 minutes"
		case .oneHour: "After 1 hour"
		}
	}

	/// Nil when the tab is not closed by itself.
	public var duration: Duration? {
		self == .never ? nil : .seconds(rawValue * 60)
	}
}
