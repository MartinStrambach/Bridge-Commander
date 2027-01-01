import AppSettings
import AppUI
import ToolsIntegration

// AppSettings stores these choices as types of its own, because it depends on neither package.

extension ToolButtonSize {
	init(_ stored: RepositoryRowLayout.ToolButtonSize) {
		self = switch stored {
		case .small: .small
		case .medium: .medium
		case .large: .large
		}
	}
}

extension XcodeFilePreference {
	init(_ stored: RepoGroupSettings.XcodeFile) {
		self = switch stored {
		case .auto: .auto
		case .workspace: .workspace
		case .project: .project
		}
	}
}
