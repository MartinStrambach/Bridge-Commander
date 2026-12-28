import Foundation
import os
import XPC

/// How far a booted device that folds is open, as the guest reports it.
struct SimulatorFoldReading: Equatable, Sendable {
	/// Nil until the guest has said.
	var showsInnerPanel: Bool?
	/// In degrees: 0 closed, 180 flat. Nil until the guest has said.
	var hingeAngle: Double?

	/// The angle from which an open device counts as fully open.
	private static let flatAngle = 175.0

	/// Nil until the guest has said which panel it shows. The panel decides, not the angle: the
	/// interface moves to the inner panel past about 120° when opening, and back to the cover only
	/// somewhere between 80° and 60° when closing (checked live, 2026-12-28).
	var fold: SimulatorFold? {
		guard let showsInnerPanel else {
			return nil
		}
		guard showsInnerPanel else {
			return .closed
		}
		return (hingeAngle ?? 180) >= Self.flatAngle ? .open : .partiallyOpen
	}

	/// Whether a fold to `fold` is done: its panel shows, and the hinge has stopped where it was sent.
	func hasArrived(at fold: SimulatorFold) -> Bool {
		guard showsInnerPanel == fold.showsInnerPanel, let hingeAngle else {
			return false
		}
		return abs(hingeAngle - fold.hingeAngle) < 1
	}
}

/// Follows the hinge of every booted device that folds, so a fold made anywhere — here, or with
/// DeviceHub's slider — is seen.
///
/// Each device has two streams from its guest, for as long as it stays booted: the hinge angle, and
/// which display is in use. Both begin with the current state and send nothing while nothing
/// changes. They are opened off the caller's thread, so reading a device never waits on its guest;
/// `waitForReading` is for the callers that want the first answer.
final class SimulatorFoldMonitor: Sendable {
	static let shared = SimulatorFoldMonitor()

	/// How long after a stream ended, or could not be opened (early in a boot), it is tried again.
	private static let retryInterval: TimeInterval = 5

	private struct Entry {
		/// Tells this boot's streams from an earlier boot's.
		let boot: Double
		/// Tells these streams from the ones they replaced.
		let id = UUID()
		let startedAt = Date()
		var reading = SimulatorFoldReading()
		var hasEnded = false
		/// Set when a wait ran out with one of the streams not heard from, so the next does not wait again: a
		/// runtime may keep a stream open and never say anything on it.
		var isSilent = false
		var connections: [xpc_connection_t] = []
	}

	private let entries = OSAllocatedUnfairLock<[String: Entry]>(uncheckedState: [:])
	private let queue = DispatchQueue(label: "com.bridgecommander.simulator.fold")

	private init() {}

	/// What `device` last reported in the boot `boot`, starting to follow it if nothing does yet.
	/// Nil while it has not said which panel it shows.
	func reading(udid: String, boot: Double, device: AnyObject) -> SimulatorFoldReading? {
		let (reading, replaced, started) = entries.withLockUnchecked { entries -> (SimulatorFoldReading?, Entry?, UUID?) in
			let existing = entries[udid]
			if let existing, existing.boot == boot, !existing.hasEnded || existing.startedAt.timeIntervalSinceNow > -Self.retryInterval {
				return (existing.hasEnded ? nil : existing.reading, nil, nil)
			}
			let entry = Entry(boot: boot)
			entries[udid] = entry
			return (nil, existing, entry.id)
		}
		replaced?.connections.forEach(xpc_connection_cancel)
		if let started {
			let box = ObjectBox(object: device)
			queue.async { [self] in
				open(udid: udid, id: started, device: box.object)
			}
		}
		return reading?.fold == nil ? nil : reading
	}

	/// Stops following a device that is not booted.
	func stop(udid: String) {
		let entry = entries.withLockUnchecked { $0.removeValue(forKey: udid) }
		entry?.connections.forEach(xpc_connection_cancel)
	}

	/// Waits until what `udid` reports meets `condition`, for `timeout` at most and no longer than
	/// its streams last or say anything. Returns whether it did.
	@discardableResult
	func waitForReading(
		udid: String,
		timeout: Duration,
		until condition: @Sendable (SimulatorFoldReading) -> Bool = { $0.fold != nil && $0.hingeAngle != nil }
	) async throws -> Bool {
		let clock = ContinuousClock()
		let deadline = clock.now + timeout
		while true {
			guard let entry = entries.withLockUnchecked({ $0[udid] }), !entry.hasEnded else {
				return false
			}
			if condition(entry.reading) {
				return true
			}
			guard !entry.isSilent else {
				return false
			}
			guard clock.now < deadline else {
				entries.withLockUnchecked { entries in
					if entries[udid]?.id == entry.id, let reading = entries[udid]?.reading, reading.fold == nil || reading.hingeAngle == nil {
						entries[udid]!.isSilent = true
					}
				}
				return false
			}
			try await Task.sleep(for: .milliseconds(50))
		}
	}

	// MARK: - Streams

	/// Runs on `queue`.
	private func open(udid: String, id: UUID, device: AnyObject) {
		do {
			try open(
				service: SimulatorCoreDeviceStream.hingeService,
				request: SimulatorCoreDeviceStream.request(
					action: SimulatorCoreDeviceStream.hingeAction,
					udid: udid,
					input: SimulatorCoreDeviceStream.hingeInput
				),
				udid: udid,
				id: id,
				device: device
			) { event, reading in
				reading.hingeAngle = SimulatorCoreDeviceStream.hingeAngle(in: event) ?? reading.hingeAngle
			}
			try open(
				service: SimulatorCoreDeviceStream.displayService,
				request: SimulatorCoreDeviceStream.request(
					action: SimulatorCoreDeviceStream.displayAction,
					udid: udid,
					input: SimulatorCoreDeviceStream.dictionary([:])
				),
				udid: udid,
				id: id,
				device: device
			) { event, reading in
				reading.showsInnerPanel = SimulatorCoreDeviceStream.showsInnerPanel(in: event) ?? reading.showsInnerPanel
			}
		}
		catch {
			end(udid: udid, id: id)
		}
	}

	private func open(
		service: String,
		request: xpc_object_t,
		udid: String,
		id: UUID,
		device: AnyObject,
		update: @escaping @Sendable (xpc_object_t, inout SimulatorFoldReading) -> Void
	) throws {
		let connection = try SimulatorHIDConnection.makeConnection(device: device, service: service)
		xpc_connection_set_target_queue(connection, queue)
		xpc_connection_set_event_handler(connection) { [weak self] event in
			guard xpc_get_type(event) == XPC_TYPE_DICTIONARY else {
				// Interrupted or invalid: the stream does not come back by itself.
				self?.end(udid: udid, id: id)
				return
			}
			self?.entries.withLockUnchecked { entries in
				if entries[udid]?.id == id {
					update(event, &entries[udid]!.reading)
					entries[udid]!.isSilent = false
				}
			}
			SimulatorCoreDeviceStream.acknowledge(event)
		}
		xpc_connection_resume(connection)

		let isCurrent = entries.withLockUnchecked { entries in
			guard entries[udid]?.id == id, entries[udid]?.hasEnded == false else {
				return false
			}
			entries[udid]!.connections.append(connection)
			return true
		}
		guard isCurrent else {
			xpc_connection_cancel(connection)
			return
		}
		// Answered when the stream ends: with an error when the guest does not offer it.
		xpc_connection_send_message_with_reply(connection, request, queue) { [weak self] _ in
			self?.end(udid: udid, id: id)
		}
	}

	/// Drops what the streams said: with one gone, a reading would only grow stale.
	private func end(udid: String, id: UUID) {
		let connections = entries.withLockUnchecked { entries -> [xpc_connection_t] in
			guard entries[udid]?.id == id else {
				return []
			}
			defer {
				entries[udid]!.hasEnded = true
				entries[udid]!.connections = []
			}
			return entries[udid]!.connections
		}
		connections.forEach(xpc_connection_cancel)
	}
}
