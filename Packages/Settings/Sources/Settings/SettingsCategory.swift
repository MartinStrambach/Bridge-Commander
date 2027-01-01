/// A page of the Settings window, listed in its sidebar.
enum SettingsCategory: String, CaseIterable, Identifiable {
	case general
	case repositoryRows
	case accounts
	case repositoryGroups
	case worktrees
	case terminal
	case externalApps
	case fixWithClaude
	case tuist
	case xcodeGen
	case activityLog
	case updates

	var id: Self { self }

	var title: String {
		switch self {
		case .general: "General"
		case .repositoryRows: "Repository Rows"
		case .accounts: "Accounts"
		case .repositoryGroups: "Repository Groups"
		case .worktrees: "Branches & Worktrees"
		case .terminal: "Terminal"
		case .externalApps: "External Apps"
		case .fixWithClaude: "Fix with Claude"
		case .tuist: "Tuist"
		case .xcodeGen: "XcodeGen"
		case .activityLog: "Activity Log"
		case .updates: "Updates"
		}
	}

	var systemImage: String {
		switch self {
		case .general: "gearshape"
		case .repositoryRows: "rectangle.grid.1x2"
		case .accounts: "person.crop.circle"
		case .repositoryGroups: "folder"
		case .worktrees: "arrow.triangle.branch"
		case .terminal: "terminal"
		case .externalApps: "app.badge"
		case .fixWithClaude: "wand.and.sparkles"
		case .tuist: "hammer"
		case .xcodeGen: "gearshape.2"
		case .activityLog: "list.bullet.rectangle"
		case .updates: "arrow.down.circle"
		}
	}
}
