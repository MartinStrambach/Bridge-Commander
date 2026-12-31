import ActivityLog
import Darwin
import Foundation
import Synchronization

/// A folder that things to be deleted are renamed into, so that whoever wants them gone does not
/// wait while their files are deleted one by one: a rename takes the same time for one file as for
/// a build folder of 30 000. The deleting happens in the background, and what a quit interrupts is
/// finished by `deleteLeftovers` at a later launch.
public nonisolated struct BackgroundTrash: Equatable, Sendable {
	/// What a batch's folder name says about it, for a sweep that finds it later — possibly one by
	/// another copy of the app (the Debug build shares repositories with the release one).
	enum Stage: String {
		/// Moved here, and may still be put back.
		case moving
		/// Given up for deletion.
		case deleting
		/// Could not be put back where it belongs. The user was told where it is; never deleted.
		case kept
	}

	/// A batch still `moving` after this long belongs to an app that quit or crashed in between.
	static let abandonedAge: TimeInterval = 60 * 60

	/// The file in a batch's folder that says where its items were, for a sweep to put them back.
	static let originsFileName = "origins.json"

	/// Every trash's deletions take turns: two at once only compete for the same disk.
	private static let queue = DispatchQueue(label: "BackgroundTrash", qos: .utility)

	/// Batches neither deleted nor taken by the user's Trash. Left alone until the next launch, or
	/// every sweep would fail on them, and log it, again.
	private static let undeletable = Mutex<Set<String>>([])

	/// The ids of this app's batches still `moving`. Their age says nothing: the Mac may have slept.
	private static let moving = Mutex<Set<String>>([])

	let folder: String

	/// - Parameter folder: Created when needed and removed once empty. It has to be on the volume
	///   of what is moved into it, as nothing is ever copied.
	public init(folder: String) {
		self.folder = folder
	}

	/// Renames the items into the trash. One that cannot be renamed (another volume, a read-only
	/// folder) stays where it is, for the caller to delete its own way.
	/// - Returns: What was moved, to be deleted or put back; nil when nothing was.
	public func moveAside(_ paths: [String]) -> Batch? {
		moveAside(paths, as: .moving)
	}

	/// Renames the items into the trash and deletes them in the background, for items that are
	/// never to go back. One that cannot be renamed stays, as with `moveAside`.
	public func discard(_ paths: [String]) {
		guard let batch = moveAside(paths, as: .deleting) else {
			return
		}

		delete(batchFolder(.deleting, id: batch.id))
	}

	private func moveAside(_ paths: [String], as stage: Stage) -> Batch? {
		guard !paths.isEmpty else {
			return nil
		}

		let id = UUID().uuidString
		let batchFolder = batchFolder(stage, id: id)
		guard (try? FileManager.default.createDirectory(atPath: batchFolder, withIntermediateDirectories: true)) != nil else {
			return nil
		}

		// Numbered, as a worktree has many folders of one name.
		let candidates = paths.enumerated().map { index, path in
			Batch.Item(path: path, name: "\(index)-\((path as NSString).lastPathComponent)")
		}
		let originsFile = batchFolder + "/" + Self.originsFileName
		// Before anything moves: without it, a crash would leave folders no one can put back.
		guard (try? JSONEncoder().encode(candidates).write(to: URL(filePath: originsFile), options: .atomic)) != nil else {
			rmdir(batchFolder)
			rmdir(folder)
			return nil
		}

		// `rename`, not `FileManager.moveItem`, which copies to another volume.
		let items = candidates.filter { rename($0.path, batchFolder + "/" + $0.name) == 0 }
		guard !items.isEmpty else {
			unlink(originsFile)
			rmdir(batchFolder)
			rmdir(folder)
			return nil
		}

		if stage == .moving {
			_ = Self.moving.withLock { $0.insert(id) }
		}
		return Batch(trash: self, id: id, items: items)
	}

	/// Deletes, in the background, what an earlier run of the app did not get to. What that run had
	/// only moved aside goes back where it was, if the folder around it is still there: whatever
	/// was to be deleted then was not. A folder made since, by a new worktree at the same path, is
	/// not the one it came from.
	public func deleteLeftovers() {
		let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
		for name in names {
			if name.hasPrefix(Stage.deleting.rawValue + "-") {
				delete(folder + "/" + name)
			}
			else if let (batch, movedAt) = abandonedBatch(name) {
				settle(batch, movedAt: movedAt)
			}
		}
	}

	private func settle(_ batch: Batch, movedAt: Date) {
		let isWanted = batch.items.contains { item in
			let parent = (item.path as NSString).deletingLastPathComponent
			let created = (try? FileManager.default.attributesOfItem(atPath: parent))?[.creationDate] as? Date
			return created.map { $0 <= movedAt } ?? false
		}
		guard isWanted else {
			batch.delete()
			return
		}

		let stuck = batch.putBack()
		if !stuck.isEmpty {
			ActivityLog.shared.record(
				.error,
				"Could not put back what an interrupted removal had moved aside; kept at \(stuck.joined(separator: ", "))"
			)
		}
	}

	/// Returns once everything handed over so far has been deleted.
	static func waitUntilIdle() {
		queue.sync {}
	}

	/// The batch in the folder of this name, if an app that is gone left it `moving`. One whose
	/// origins cannot be read is left alone.
	private func abandonedBatch(_ name: String) -> (batch: Batch, movedAt: Date)? {
		let prefix = Stage.moving.rawValue + "-"
		let id = String(name.dropFirst(prefix.count))
		let path = folder + "/" + name
		let fileManager = FileManager.default
		guard
			name.hasPrefix(prefix),
			!Self.moving.withLock({ $0.contains(id) }),
			let modified = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
			Date.now.timeIntervalSince(modified) > Self.abandonedAge,
			let origins = try? Data(contentsOf: URL(filePath: path + "/" + Self.originsFileName)),
			let items = try? JSONDecoder().decode([Batch.Item].self, from: origins)
		else {
			return nil
		}

		let batch = Batch(
			trash: self,
			id: id,
			items: items.filter { fileManager.fileExists(atPath: path + "/" + $0.name) }
		)
		return (batch, modified)
	}

	private func batchFolder(_ stage: Stage, id: String) -> String {
		"\(folder)/\(stage.rawValue)-\(id)"
	}

	private func delete(_ batchFolder: String) {
		Self.queue.async {
			let fileManager = FileManager.default
			// A sweep can hand over a batch that is already waiting for its turn.
			guard
				fileManager.fileExists(atPath: batchFolder),
				!Self.undeletable.withLock({ $0.contains(batchFolder) })
			else {
				return
			}

			do {
				try fileManager.removeItem(atPath: batchFolder)
			}
			catch {
				// The user's Trash takes, in one rename, even what cannot be unlinked, and there it
				// can be seen: left here, it would take up space nobody knows of.
				let isInUserTrash = (try? fileManager.trashItem(at: URL(filePath: batchFolder), resultingItemURL: nil)) != nil
				let isStillThere = fileManager.fileExists(atPath: batchFolder)
				if isStillThere {
					_ = Self.undeletable.withLock { $0.insert(batchFolder) }
				}
				if isStillThere || isInUserTrash {
					ActivityLog.shared.record(
						error,
						context: "Deleting \(batchFolder) in the background\(isInUserTrash ? " (moved to the Trash instead)" : "")"
					)
				}
			}
			// Only succeeds once the last batch is gone.
			rmdir(folder)
		}
	}
}

public nonisolated extension BackgroundTrash {
	/// What one `moveAside` moved. It ends with either `delete` or `putBack`.
	struct Batch: Equatable, Sendable {
		struct Item: Codable, Equatable, Sendable {
			/// Where it was.
			let path: String
			/// Its name within the batch's folder.
			let name: String
		}

		let trash: BackgroundTrash
		let id: String
		let items: [Item]

		/// Deletes the batch in the background.
		public func delete() {
			defer { finish() }
			let deleting = trash.batchFolder(.deleting, id: id)
			let isMarked = rename(trash.batchFolder(.moving, id: id), deleting) == 0
			trash.delete(isMarked ? deleting : trash.batchFolder(.moving, id: id))
		}

		/// Renames everything back to where it was.
		/// - Returns: Where each item is that could not go back, because something else took its
		///   place meanwhile, say. Those are kept for good.
		public func putBack() -> [String] {
			defer { finish() }
			let moving = trash.batchFolder(.moving, id: id)
			let stuck = items.filter { rename(moving + "/" + $0.name, $0.path) != 0 }
			guard !stuck.isEmpty else {
				unlink(moving + "/" + BackgroundTrash.originsFileName)
				rmdir(moving)
				rmdir(trash.folder)
				return []
			}

			let kept = trash.batchFolder(.kept, id: id)
			let isMarked = rename(moving, kept) == 0
			return stuck.map { (isMarked ? kept : moving) + "/" + $0.name }
		}

		/// After the batch's folder has been renamed or removed, so no sweep takes it in between.
		func finish() {
			_ = BackgroundTrash.moving.withLock { $0.remove(id) }
		}
	}
}
