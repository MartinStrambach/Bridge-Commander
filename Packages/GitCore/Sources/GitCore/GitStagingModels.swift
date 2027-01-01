import Foundation

// MARK: - File Change Status

public enum FileChangeStatus: String, Equatable, Sendable {
	case added = "A"
	case modified = "M"
	case deleted = "D"
	case renamed = "R"
	case copied = "C"
	case untracked = "?"
	case typeChanged = "T"
	case conflicted = "U"

	public var displayName: String {
		switch self {
		case .added: "Added"
		case .modified: "Modified"
		case .deleted: "Deleted"
		case .renamed: "Renamed"
		case .copied: "Copied"
		case .untracked: "Untracked"
		case .typeChanged: "Type Changed"
		case .conflicted: "Conflicted"
		}
	}

	public var iconName: String {
		switch self {
		case .added: "plus.circle.fill"
		case .modified: "pencil.circle.fill"
		case .deleted: "minus.circle.fill"
		case .renamed: "arrow.triangle.2.circlepath.circle.fill"
		case .copied: "doc.on.doc.fill"
		case .untracked: "questionmark.circle.fill"
		case .typeChanged: "arrow.left.arrow.right.circle.fill"
		case .conflicted: "exclamationmark.triangle.fill"
		}
	}
}

// MARK: - File Change

public nonisolated struct FileChange: Identifiable, Equatable, Sendable {
	public let id: String
	public let path: String
	public let status: FileChangeStatus
	public let oldPath: String? // For renames
	public let addedLines: Int? // nil when unknown (e.g. binary files)
	public let removedLines: Int?

	public var fileName: String {
		(path as NSString).lastPathComponent
	}

	public var directoryPath: String {
		(path as NSString).deletingLastPathComponent
	}

	public init(path: String, status: FileChangeStatus, oldPath: String? = nil, addedLines: Int? = nil, removedLines: Int? = nil) {
		self.id = path
		self.path = path
		self.status = status
		self.oldPath = oldPath
		self.addedLines = addedLines
		self.removedLines = removedLines
	}

	public func withLineStats(_ stats: GitLineStats?) -> FileChange {
		FileChange(path: path, status: status, oldPath: oldPath, addedLines: stats?.added, removedLines: stats?.removed)
	}
}

// MARK: - Line Stats

public nonisolated struct GitLineStats: Equatable, Sendable {
	public let added: Int
	public let removed: Int

	public init(added: Int, removed: Int) {
		self.added = added
		self.removed = removed
	}
}

// MARK: - Diff Hunk

public nonisolated struct DiffHunk: Identifiable, Equatable, Sendable {
	public let id: String
	public let header: String // e.g., "@@ -1,5 +1,6 @@"
	public let oldStart: Int
	public let oldCount: Int
	public let newStart: Int
	public let newCount: Int
	public let lines: [DiffLine]

	public var patch: String {
		([header] + lines.map(\.rawLine)).joined(separator: "\n")
	}

	public init(header: String, oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, lines: [DiffLine]) {
		self.id = header
		self.header = header
		self.oldStart = oldStart
		self.oldCount = oldCount
		self.newStart = newStart
		self.newCount = newCount
		self.lines = lines
	}
}

// MARK: - Diff Line

public nonisolated struct DiffLine: Identifiable, Equatable, Sendable {
	public enum LineType: Equatable, Sendable {
		case context
		case addition
		case deletion
	}

	public let id: String
	/// The line as git printed it, prefix included. A Windows line ending leaves its carriage return
	/// here, which a patch has to give back to match the file.
	public let rawLine: String
	public let type: LineType
	/// The line's text for display, without the prefix and the carriage return of a Windows line ending.
	public let content: String
	public let oldLineNumber: Int?
	public let newLineNumber: Int?
	public let inlineChanges: [Range<String.Index>]
	/// Set when git followed this line with `\ No newline at end of file`. That marker describes the
	/// line above it rather than being a line of its own, so it is carried here; patch generation has
	/// to write it back out or `git apply` will reject the patch (modified files) or silently
	/// re-terminate the file (new files).
	public let hasNoNewlineAtEndOfFile: Bool

	public init(
		rawLine: String,
		id: String,
		oldLineNumber: Int?,
		newLineNumber: Int?,
		inlineChanges: [Range<String.Index>] = [],
		hasNoNewlineAtEndOfFile: Bool = false
	) {
		self.id = id
		self.rawLine = rawLine
		self.oldLineNumber = oldLineNumber
		self.newLineNumber = newLineNumber
		self.inlineChanges = inlineChanges
		self.hasNoNewlineAtEndOfFile = hasNoNewlineAtEndOfFile

		let text = rawLine.hasSuffix("\r") ? rawLine.dropLast() : Substring(rawLine)
		if rawLine.hasPrefix("+") {
			self.type = .addition
			self.content = String(text.dropFirst())
		}
		else if rawLine.hasPrefix("-") {
			self.type = .deletion
			self.content = String(text.dropFirst())
		}
		else {
			self.type = .context
			self.content = String(rawLine.hasPrefix(" ") ? text.dropFirst() : text)
		}
	}

	public func withInlineChanges(_ changes: [Range<String.Index>]) -> DiffLine {
		DiffLine(
			rawLine: rawLine,
			id: id,
			oldLineNumber: oldLineNumber,
			newLineNumber: newLineNumber,
			inlineChanges: changes,
			hasNoNewlineAtEndOfFile: hasNoNewlineAtEndOfFile
		)
	}
}

// MARK: - Image Diff

/// Raw bytes of the two versions of a changed image. A side is nil when the file does not exist
/// there: an added image has no old side, a deleted image has no new side.
public nonisolated struct ImageDiff: Equatable, Sendable {
	public let oldImageData: Data?
	public let newImageData: Data?

	public init(oldImageData: Data?, newImageData: Data?) {
		self.oldImageData = oldImageData
		self.newImageData = newImageData
	}
}

// MARK: - File Diff

public nonisolated struct FileDiff: Equatable, Sendable {
	public let fileChange: FileChange
	public let hunks: [DiffHunk]
	public let isBinary: Bool
	/// Set alongside `isBinary` when the file is a renderable image, so the UI can show both
	/// versions instead of a placeholder.
	public let imageDiff: ImageDiff?

	public var hasChanges: Bool {
		!hunks.isEmpty
	}

	public init(fileChange: FileChange, hunks: [DiffHunk], isBinary: Bool = false, imageDiff: ImageDiff? = nil) {
		self.fileChange = fileChange
		self.hunks = hunks
		self.isBinary = isBinary
		self.imageDiff = imageDiff
	}
}
