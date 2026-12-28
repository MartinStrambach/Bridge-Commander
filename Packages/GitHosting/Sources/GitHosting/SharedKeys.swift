import KeychainStorage
import Sharing

public nonisolated extension SharedReaderKey where Self == KeychainKey<String> {
	static var githubToken: Self {
		keychain("githubToken")
	}

	static var gitlabToken: Self {
		keychain("gitlabToken")
	}
}

public nonisolated extension SharedReaderKey where Self == KeychainKey<GitHubOwnerTokens> {
	/// GitHub tokens for owners `githubToken` does not reach; see `GitHubOwnerTokens`.
	static var githubOwnerTokens: Self {
		keychain("githubOwnerTokens", empty: GitHubOwnerTokens())
	}
}
