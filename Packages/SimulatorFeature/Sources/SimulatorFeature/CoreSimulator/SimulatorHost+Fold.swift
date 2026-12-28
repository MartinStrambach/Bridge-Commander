import Foundation
import os

/// Opening and closing a device that folds — the iPhone Duo — and keeping track of which of its
/// panels it shows.
///
/// CoreSimulator does not say whether such a device is open: both panels stay powered and lit
/// either way, and the one not in use just shows black. The guest does, so its hinge is followed
/// (`SimulatorFoldMonitor`), which also sees a fold made elsewhere, as in Xcode's DeviceHub. Until
/// it has answered, or on a runtime that does not, the state is the one last set from here during
/// the device's current boot (a fresh boot starts closed), recorded per boot so a restart of the
/// app keeps it.
extension SimulatorHost {
	/// Each open device's UDID, mapped to the `lastBootedAt` of the boot it was opened in (as
	/// `timeIntervalSinceReferenceDate`, under `boot`) and how far it is open (`fold`, a
	/// `SimulatorFold` raw value).
	private static let openDevicesKey = "simulatorOpenFoldableDevices"
	/// The inner panel of each device that is open now, set whenever a device is read, for the
	/// calls that are given only a UDID (the pane's screen, rotation). Calls given a
	/// `SimulatorDevice` go by its `screenID` instead.
	private static let openPanels = OSAllocatedUnfairLock<[String: SimulatorFoldDisplays.Panel]>(initialState: [:])

	static func foldDisplays(of device: AnyObject) -> SimulatorFoldDisplays? {
		guard
			let deviceType = ObjCRuntime.object(device, "deviceType"),
			let capabilities = ObjCRuntime.object(deviceType, "capabilities") as? [String: Any]
		else {
			return nil
		}
		return SimulatorFoldDisplays(capabilities: capabilities)
	}

	/// How far `device` is open now and its hinge's angle, if the guest says, refreshing what
	/// touches and the screen lookup go by.
	static func fold(
		of device: AnyObject,
		udid: String,
		displays: SimulatorFoldDisplays,
		isBooted: Bool
	) -> (fold: SimulatorFold, hingeAngle: Double?) {
		let boot = bootKey(of: device)
		let reading = isBooted ? SimulatorFoldMonitor.shared.reading(udid: udid, boot: boot, device: device) : nil
		if !isBooted {
			SimulatorFoldMonitor.shared.stop(udid: udid)
		}
		return openPanels.withLock { panels in
			let record = UserDefaults.standard.dictionary(forKey: openDevicesKey)?[udid] as? [String: Any]
			let recorded = isBooted && record?["boot"] as? Double == boot
				? (record?["fold"] as? String).flatMap(SimulatorFold.init(rawValue:)) ?? .closed
				: .closed
			let fold = reading?.fold ?? recorded
			panels[udid] = fold.showsInnerPanel ? displays.inner : nil
			return (fold, reading?.hingeAngle)
		}
	}

	/// The devices, once those that fold have said how far they are open: the guest's first answer
	/// takes a moment after the app starts or a device boots.
	public func devicesWithFolds() async throws -> [SimulatorDevice] {
		let all = try devices()
		let pending = all.filter { $0.isBooted && $0.fold != nil && $0.hingeAngle == nil }
		guard !pending.isEmpty else {
			return all
		}
		var hasAnswer = false
		for device in pending where try await SimulatorFoldMonitor.shared.waitForReading(udid: device.id, timeout: .seconds(1)) {
			hasAnswer = true
		}
		return hasAnswer ? try devices() : all
	}

	private static func record(_ fold: SimulatorFold, udid: String, device: AnyObject, displays: SimulatorFoldDisplays) {
		let boot = bootKey(of: device)
		openPanels.withLock { panels in
			var open = UserDefaults.standard.dictionary(forKey: openDevicesKey) ?? [:]
			open[udid] = fold.showsInnerPanel ? ["boot": boot, "fold": fold.rawValue] : nil
			UserDefaults.standard.set(open, forKey: openDevicesKey)
			panels[udid] = fold.showsInnerPanel ? displays.inner : nil
		}
	}

	/// Tells one boot from the next; `bootSessionUUID` is nil on these runtimes.
	private static func bootKey(of device: AnyObject) -> Double {
		(ObjCRuntime.object(device, "lastBootedAt") as? Date)?.timeIntervalSinceReferenceDate ?? 0
	}

	/// The panel shown instead of the main screen, if any: an open device's inner panel.
	static func openPanel(udid: String) -> SimulatorFoldDisplays.Panel? {
		openPanels.withLock { $0[udid] }
	}

	/// Opens, partially opens or closes a device that folds, and returns it as it then is, once
	/// SpringBoard has moved the interface to the other panel.
	public func setFold(device: SimulatorDevice, to fold: SimulatorFold) async throws -> SimulatorDevice {
		let simDevice = try simDevice(udid: device.id)
		guard let displays = Self.foldDisplays(of: simDevice) else {
			throw SimulatorError.notFoldable(device.name)
		}
		try await sendDeviceState(SimulatorDeviceStateReport.hinge(angle: fold.hingeAngle), udid: device.id)
		Self.record(fold, udid: device.id, device: simDevice, displays: displays)
		// The guest swings the hinge there over about a second, and moves the interface on the way.
		try await SimulatorFoldMonitor.shared.waitForReading(udid: device.id, timeout: .seconds(4)) { reading in
			reading.showsInnerPanel == fold.showsInnerPanel && reading.hingeAngle.map { abs($0 - fold.hingeAngle) < 1 } == true
		}

		guard let folded = try devices().first(where: { $0.id == device.id }) else {
			throw SimulatorError.deviceNotFound(device.id)
		}
		_ = await waitForScreenToSettle(device: folded)
		// SpringBoard defers orientation changes while it moves the interface between the panels
		// ("Display content mode transition"), past the screen settling: a rotation sent at once
		// was dropped about half the time, one sent 0.5 s or more later never (checked live,
		// 2026-10-08). Returning a little later keeps a rotation right after a fold from vanishing.
		try await Task.sleep(for: .seconds(1))
		return try devices().first(where: { $0.id == device.id }) ?? folded
	}
}

extension SimulatorDevice {
	/// Throws when a fold just made has not left the device as asked.
	func checkFold(is asked: SimulatorFold) throws(SimulatorError) {
		if let fold, fold != asked {
			throw .foldedOtherwise(device: name, asked: asked, actual: fold, hingeAngle: hingeAngle)
		}
	}
}
