import ActivityLog
import Sharing

extension SharedReaderKey where Self == AppStorageKey<Bool> {
	/// Whether the activity log records every git command rather than only those that change
	/// something or fail. ActivityLog reads the same user defaults key on each command.
	static var activityLogIncludesReadOnlyGitCommands: Self {
		appStorage(ActivityLog.includesReadOnlyGitCommandsKey)
	}
}
