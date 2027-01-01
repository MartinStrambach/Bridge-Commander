import ActivityLog
import AppKit
import ClaudeCode
import Dependencies
import DependenciesMacros
import Foundation

/// Connects the app to Claude Code's usage limits and reads them. Connecting and disconnecting
/// change the user's Claude Code settings, so only the buttons in Settings call those two.
@DependencyClient
public struct ClaudeUsageClient: Sendable {
	public var status: @Sendable () async throws -> ClaudeUsageConnectionStatus
	public var connect: @Sendable () async throws -> Void
	public var disconnect: @Sendable () async throws -> ClaudeUsageDisconnection
	/// The numbers that hold at a moment; none while not connected.
	public var limits: @Sendable (_ at: Date) async -> ClaudeRateLimits = { _ in ClaudeRateLimits() }
}

extension ClaudeUsageClient: DependencyKey {
	public static let liveValue: ClaudeUsageClient = {
		let connection = ClaudeUsageConnection(
			configDirectory: ClaudeConfig.directory(),
			appIdentifier: Bundle.main.bundleIdentifier ?? "BridgeCommander",
			isAppInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
		)
		// Serial, so that two clicks cannot edit Claude Code's settings at once.
		let queue = DispatchQueue(label: "BridgeCommander.ClaudeUsage", qos: .userInitiated)

		return ClaudeUsageClient(
			status: { try await onQueue(queue) { try connection.status() } },
			connect: {
				try await ActivityLog.shared.recordingErrors("Connect Claude usage limits") {
					try await onQueue(queue) { try connection.connect() }
				}
			},
			disconnect: {
				try await ActivityLog.shared.recordingErrors("Disconnect Claude usage limits") {
					try await onQueue(queue) { try connection.disconnect() }
				}
			},
			limits: { now in
				await (try? onQueue(queue) { connection.limits(at: now) }) ?? ClaudeRateLimits()
			}
		)
	}()
}

extension ClaudeUsageClient: TestDependencyKey {
	public static let testValue = ClaudeUsageClient()
}

/// Runs blocking file access off the cooperative pool.
private func onQueue<T: Sendable>(
	_ queue: DispatchQueue,
	_ work: @escaping @Sendable () throws -> T
) async throws -> T {
	try await withCheckedThrowingContinuation { continuation in
		queue.async {
			continuation.resume(with: Result { try work() })
		}
	}
}
