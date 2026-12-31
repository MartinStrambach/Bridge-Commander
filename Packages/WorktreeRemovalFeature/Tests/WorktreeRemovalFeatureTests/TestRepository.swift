import Foundation
import GitCore
@testable import WorktreeRemovalFeature

/// A repository on `main` with a linked worktree on `feature`.
struct TestRepository {
	let root: String
	let path: String
	let worktreePath: String

	init(separateGitDirectory: Bool = false) throws {
		root = NSTemporaryDirectory() + "WorktreeRemovalFeatureTests-" + UUID().uuidString
		path = root + "/repo"
		worktreePath = root + "/worktree"
		try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
		try git("init", "--initial-branch=main")
		if separateGitDirectory {
			try FileManager.default.createDirectory(atPath: root + "/store", withIntermediateDirectories: true)
			try git("init", "--separate-git-dir", root + "/store/data")
		}
		try git("config", "user.email", "test@example.com")
		try git("config", "user.name", "Test")
		try git("config", "commit.gpgsign", "false")
		try git("commit", "--allow-empty", "-m", "base")
		try git("worktree", "add", "-b", "feature", worktreePath)
	}

	func removal(at commit: String, repositoryPath: String? = nil) -> WorktreeRemoval {
		WorktreeRemoval(
			name: "feature",
			path: worktreePath,
			repositoryPath: repositoryPath ?? path,
			defaultBranch: "",
			expectedBranch: WorktreeRemoval.ExpectedBranch(name: "feature", commit: commit)
		)
	}

	@discardableResult
	func git(_ arguments: String...) throws -> String {
		let process = Process()
		process.executableURL = URL(filePath: "/usr/bin/git")
		process.arguments = arguments
		process.currentDirectoryURL = URL(filePath: path)
		let output = Pipe()
		process.standardOutput = output
		process.standardError = Pipe()
		try process.run()
		let data = output.fileHandleForReading.readDataToEndOfFile()
		process.waitUntilExit()
		guard process.terminationStatus == 0 else {
			throw GitError.logFailed("git \(arguments.joined(separator: " "))")
		}
		return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
	}

	func remove() {
		try? FileManager.default.removeItem(atPath: root)
	}
}
