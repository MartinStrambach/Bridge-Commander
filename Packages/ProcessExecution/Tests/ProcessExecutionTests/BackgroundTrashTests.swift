import Foundation
import Testing

@testable import ProcessExecution

@Suite("BackgroundTrash")
struct BackgroundTrashTests {
	private let root = NSTemporaryDirectory() + "BackgroundTrashTests-" + UUID().uuidString
	private var trash: BackgroundTrash { BackgroundTrash(folder: root + "/trash") }

	private func addFolder(_ name: String) throws -> String {
		let path = root + "/" + name
		try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
		try name.write(toFile: path + "/file", atomically: true, encoding: .utf8)
		return path
	}

	private func exists(_ path: String) -> Bool {
		FileManager.default.fileExists(atPath: path)
	}

	private func removeRoot() {
		try? FileManager.default.removeItem(atPath: root)
	}

	@Test("folders of one name are moved aside at once, deleted later, and leave no trash behind")
	func deletes() throws {
		defer { removeRoot() }
		let folders = try [addFolder("a/.build"), addFolder("b/.build")]

		let batch = try #require(trash.moveAside(folders))
		#expect(folders.allSatisfy { !exists($0) })
		#expect(batch.items.count == 2)

		batch.delete()
		BackgroundTrash.waitUntilIdle()
		#expect(!exists(trash.folder))
		#expect(exists(root + "/a"))
	}

	@Test("what is put back is where it was, with its contents")
	func putsBack() throws {
		defer { removeRoot() }
		let folders = try [addFolder("a/.build"), addFolder("b/.build")]

		let batch = try #require(trash.moveAside(folders))
		#expect(batch.putBack().isEmpty)

		#expect(try String(contentsOfFile: folders[0] + "/file", encoding: .utf8) == "a/.build")
		#expect(try String(contentsOfFile: folders[1] + "/file", encoding: .utf8) == "b/.build")
		#expect(!exists(trash.folder))
	}

	/// A build that is still running makes its folder again as soon as it is gone.
	@Test("a folder whose place was taken is kept, also by a sweep, and named")
	func keepsWhatCannotGoBack() throws {
		defer { removeRoot() }
		let folder = try addFolder(".build")
		let batch = try #require(trash.moveAside([folder]))
		_ = try addFolder(".build")

		let kept = batch.putBack()
		trash.deleteLeftovers()
		BackgroundTrash.waitUntilIdle()

		#expect(kept.count == 1)
		#expect(kept.allSatisfy { exists($0 + "/file") })
		#expect(exists(folder + "/file"))
	}

	@Test("what cannot be moved stays, without holding back the rest")
	func skipsWhatCannotBeMoved() throws {
		defer { removeRoot() }
		let folder = try addFolder(".build")

		let batch = try #require(trash.moveAside([root + "/missing", folder]))
		#expect(batch.items.map(\.path) == [folder])
		#expect(batch.putBack().isEmpty)

		#expect(trash.moveAside([root + "/missing"]) == nil)
		#expect(trash.moveAside([]) == nil)
		#expect(!exists(trash.folder))
	}

	/// As a crash would: too old, and no longer known to the app.
	private func abandon(_ batch: BackgroundTrash.Batch, isForgotten: Bool = true) throws {
		if isForgotten {
			batch.finish()
		}
		try FileManager.default.setAttributes(
			[.modificationDate: Date.now.addingTimeInterval(-BackgroundTrash.abandonedAge - 60)],
			ofItemAtPath: trash.folder + "/moving-" + batch.id
		)
	}

	/// The folder an item came from has to be older than the batch, whose date `abandon` sets back.
	private func ageFolder(_ path: String) throws {
		try FileManager.default.setAttributes([.creationDate: Date.distantPast], ofItemAtPath: path)
	}

	@Test("a new worktree at the same path does not get the old one's folders")
	func sweepKnowsANewWorktree() throws {
		defer { removeRoot() }
		let folder = try addFolder("worktree/.build")
		try abandon(#require(trash.moveAside([folder])))
		try FileManager.default.removeItem(atPath: root + "/worktree")
		try FileManager.default.createDirectory(atPath: root + "/worktree", withIntermediateDirectories: true)

		trash.deleteLeftovers()
		BackgroundTrash.waitUntilIdle()

		#expect(!exists(folder))
		#expect(!exists(trash.folder))
	}

	@Test("a sweep leaves a removal still under way alone, however long it has taken")
	func sweepSkipsOwnBatches() throws {
		defer { removeRoot() }
		let folder = try addFolder("worktree/.build")
		try ageFolder(root + "/worktree")
		let batch = try #require(trash.moveAside([folder]))
		try abandon(batch, isForgotten: false)

		trash.deleteLeftovers()
		BackgroundTrash.waitUntilIdle()

		#expect(!exists(folder))
		#expect(batch.putBack().isEmpty)
		#expect(exists(folder + "/file"))
	}

	@Test("what is discarded never goes back")
	func discards() throws {
		defer { removeRoot() }
		let folder = try addFolder("DerivedData/App")

		trash.discard([folder])
		BackgroundTrash.waitUntilIdle()

		#expect(!exists(folder))
		#expect(exists(root + "/DerivedData"))
		#expect(!exists(trash.folder))
	}

	@Test("a sweep puts back what a crash left moved aside, as its worktree is still there")
	func sweepPutsBack() throws {
		defer { removeRoot() }
		let folder = try addFolder("worktree/.build")
		try ageFolder(root + "/worktree")
		try abandon(#require(trash.moveAside([folder, root + "/worktree/missing"])))

		trash.deleteLeftovers()

		#expect(exists(folder + "/file"))
		#expect(!exists(trash.folder))
	}

	@Test("a sweep deletes what a crash left moved aside once its worktree is gone")
	func sweepDeletesWithoutWorktree() throws {
		defer { removeRoot() }
		let folder = try addFolder("worktree/.build")
		try abandon(#require(trash.moveAside([folder])))
		try FileManager.default.removeItem(atPath: root + "/worktree")

		trash.deleteLeftovers()
		BackgroundTrash.waitUntilIdle()

		#expect(!exists(root + "/worktree"))
		#expect(!exists(trash.folder))
	}

	@Test("a sweep deletes what a quit left, but not what another copy of the app is just moving")
	func sweepsLeftovers() throws {
		defer { removeRoot() }
		let interrupted = try addFolder("trash/deleting-1")
		let current = try addFolder("trash/moving-2")
		let unknown = try addFolder("trash/something")

		trash.deleteLeftovers()
		BackgroundTrash.waitUntilIdle()

		#expect(!exists(interrupted))
		#expect(exists(current))
		#expect(exists(unknown))
	}
}
