import Foundation

public nonisolated extension String {
	/// The text with the credentials taken out of every URL in it, for a log or an error message.
	///
	/// All of an HTTP URL's user part goes, since a token can stand alone in it
	/// (`https://<token>@github.com/…`). Any other URL loses only a password: the `git` of
	/// `ssh://git@host` is no secret, and says which login was tried.
	var redactingURLCredentials: String {
		// Up to the last `@` before the path: git takes a password with an unescaped `@` in it. One
		// with an unescaped `/` git rejects, but the failed command is logged all the same; there a
		// colon followed by more than a port number tells it from a path with an `@`.
		replacing(/(?<scheme>https?:\/\/)(?:[^\/\s]*@|[^\/\s:@]*:(?!\d+(?:\/|\s|$))\S*@)/.ignoresCase()) { "\($0.output.scheme)<redacted>@" }
			.replacing(/(?<user>[a-z][a-z0-9+.\-]*:\/\/[^\/\s:@]*):(?:[^\/\s]*@|(?!\d+(?:\/|\s|$))\S*@)/.ignoresCase()) { "\($0.output.user):<redacted>@" }
	}
}
