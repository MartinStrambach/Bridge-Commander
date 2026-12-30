import KeychainStorage
import Sharing

// MARK: - ToolsIntegration Shared Keys

public nonisolated extension SharedReaderKey where Self == KeychainKey<String> {
	static var youtrackAuthToken: Self {
		keychain("youtrackAuthToken")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<String> {
	static var misePath: Self {
		appStorage("misePath")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<GeneratorRunMode> {
	static var tuistRunMode: Self {
		appStorage("tuistRunMode")
	}

	static var xcodeGenRunMode: Self {
		appStorage("xcodeGenRunMode")
	}
}

public extension SharedReaderKey where Self == AppStorageKey<TuistCacheType> {
	static var tuistCacheType: Self {
		appStorage("tuistCacheType")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<TerminalOpeningBehavior> {
	static var terminalOpeningBehavior: Self {
		appStorage("terminalOpeningBehavior")
	}

	static var claudeCodeOpeningBehavior: Self {
		appStorage("claudeCodeOpeningBehavior")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<TerminalApp> {
	static var terminalApp: Self {
		appStorage("terminalApp")
	}
}

public nonisolated extension SharedReaderKey where Self == AppStorageKey<FileOpenApplications> {
	/// The applications chosen for files no application claims; see `FileOpenApplications`.
	static var fileOpenApplications: Self {
		appStorage("fileOpenApplications")
	}
}
