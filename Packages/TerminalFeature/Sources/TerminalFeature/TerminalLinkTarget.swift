import Foundation

/// A file a ⌘-clicked link in a pane names, and the line it points at.
public struct TerminalFileLink: Equatable, Sendable {
	/// Absolute and standardized. The file or directory existed when the link was clicked.
	public let path: String
	/// The line the link names after the path; the first one of a range.
	public let line: Int?

	public init(path: String, line: Int?) {
		self.path = path
		self.line = line
	}
}

/// What opening a ⌘-clicked link means.
///
/// SwiftTerm hands over the link's text: an OSC 8 hyperlink's URL, or a URL or path it found in the
/// output by itself. Its own handler checks a path against the app's working directory (`/`), not
/// the shell's, so the relative paths Claude Code prints (`Packages/Foo/Bar.swift:12`) opened
/// nothing; and it reads a bare `Bar.swift:12` as a URL whose scheme is `Bar.swift`. Here a path is
/// tried against the pane's directories first, and only text that names no file is taken as a URL.
public enum TerminalLinkTarget: Equatable, Sendable {
	case file(TerminalFileLink)
	/// Anything but a file — a web page, `mailto:` — for its default handler.
	case url(URL)

	/// - Parameter directories: Where a relative path is looked up, in order. The repository root
	///   goes last: a path from a git diff is relative to it, so those are looked up from the end.
	/// - Returns: `nil` for a link that names neither an existing file nor a URL.
	public init?(
		link: String,
		relativeTo directories: [String],
		fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
	) {
		let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty else {
			return nil
		}

		if let url = URL(string: text), url.isFileURL {
			guard fileExists(url.path) else {
				return nil
			}

			self = .file(TerminalFileLink(path: (url.path as NSString).standardizingPath, line: nil))
			return
		}

		let candidates = Self.pathCandidates(text)
		for (path, line) in candidates {
			if let resolved = Self.resolve(path, relativeTo: directories, fileExists: fileExists) {
				self = .file(TerminalFileLink(path: resolved, line: line))
				return
			}
		}

		// Only once the path as printed names nothing: a directory may really be called `a`.
		for (path, line) in candidates {
			if
				let diffPath = Self.withoutDiffPrefix(path),
				let resolved = Self.resolve(diffPath, relativeTo: directories.reversed(), fileExists: fileExists)
			{
				self = .file(TerminalFileLink(path: resolved, line: line))
				return
			}
		}

		// `Bar.swift:12` parses as a URL; one whose scheme is followed by nothing but a line and
		// column is a missing file, not something the default handler could open.
		guard
			let url = URL(string: text),
			let scheme = url.scheme,
			text.dropFirst(scheme.count + 1).wholeMatch(of: /\d+(?::\d+)?/) == nil
		else {
			return nil
		}

		self = .url(url)
	}

	/// The text as a path, and the text without the line after it together with that line. The
	/// whole text goes first, the way SwiftTerm checks it: a file's name may itself end that way.
	private static func pathCandidates(_ text: String) -> [(path: String, line: Int?)] {
		var candidates: [(path: String, line: Int?)] = [(text, nil)]
		if let (start, line) = lineSuffix(of: text), start != text.startIndex {
			candidates.append((String(text[..<start]), line))
		}
		return candidates
	}

	/// Where the line after a path starts, and its number. What compilers and Claude Code print
	/// (`:12`, `:12:5`, `:12-20`) and GitHub's anchors (`#L12`, `#L12-L20`, `#L12C3-L20C8`).
	private static func lineSuffix(of text: String) -> (start: String.Index, line: Int?)? {
		if let match = text.firstMatch(of: /:(\d+)(?::\d+)?(?:-\d+(?::\d+)?)?$/) {
			return (match.range.lowerBound, Int(match.1))
		}
		if let match = text.firstMatch(of: /#L(\d+)(?:C\d+)?(?:-L?\d+(?:C\d+)?)?$/) {
			return (match.range.lowerBound, Int(match.1))
		}
		return nil
	}

	/// The path without the `a/` or `b/` git puts before the two sides of a diff.
	private static func withoutDiffPrefix(_ path: String) -> String? {
		guard path.hasPrefix("a/") || path.hasPrefix("b/") else {
			return nil
		}

		let rest = path.dropFirst(2)
		// `a//etc/hosts` must not turn into an absolute path, nor `a/` into the directory itself.
		return rest.isEmpty || rest.hasPrefix("/") || rest.hasPrefix("~") ? nil : String(rest)
	}

	private static func resolve(
		_ path: String,
		relativeTo directories: [String],
		fileExists: (String) -> Bool
	) -> String? {
		let expanded = (path as NSString).expandingTildeInPath
		let absolutePaths = expanded.hasPrefix("/")
			? [expanded]
			: directories.map { ($0 as NSString).appendingPathComponent(expanded) }
		return absolutePaths
			.map { ($0 as NSString).standardizingPath }
			.first(where: fileExists)
	}
}
