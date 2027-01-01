import AppUI
import ClaudeCode
import ComposableArchitecture
import SwiftUI

/// Connect and disconnect for Claude Code's usage limits, and what that does to its settings.
struct ClaudeUsageSettingsView: View {
	let store: StoreOf<ClaudeUsageSettingsReducer>

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text(
				"Shows in the built-in terminal's toolbar how much of your Claude usage limits is used and when they reset. Claude Code has these numbers for Pro, Max and Ultra subscriptions, or behind a gateway with a spend limit, and they appear after Claude's next answer."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Text(
				"Claude Code gives the numbers only to its status line command, so Connect changes your Claude Code settings: in \(Self.settingsPath), the command under statusLine becomes one that runs a script with your own command as its argument. The script saves the numbers for this app and then runs your command, so your status line looks the same. Nothing else in the file changes, and sessions already running use the script at once. The script is in the bridge-commander folder beside the file; where it is missing, your command runs without it. Disconnect puts your command back and deletes that folder."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
			.textSelection(.enabled)

			HStack(spacing: 8) {
				buttons
					.buttonStyle(.scaledBordered)
					.disabled(store.isWorking)

				if store.isWorking {
					ProgressView()
						.controlSize(.small)
				}
				else if store.status == .connected {
					Label("Connected", systemImage: "checkmark.circle.fill")
						.scaledFont(.caption)
						.foregroundColor(.statusSuccess)
				}
			}

			statusMessage
			if let disconnection = store.disconnection {
				message(Self.text(for: disconnection), systemImage: "info.circle", color: .secondary)
			}
			if let problem = store.problem {
				message(problem, systemImage: "xmark.octagon.fill", color: .statusError)
			}
		}
		.task { store.send(.refreshStatus) }
	}

	@ViewBuilder
	private var buttons: some View {
		switch store.status {
		case .notConnected:
			Button("Connect") { store.send(.connectButtonTapped) }

		case .connected:
			Button("Disconnect") { store.send(.disconnectButtonTapped) }

		case .replaced:
			Button("Connect Again") { store.send(.connectButtonTapped) }
			Button("Disconnect") { store.send(.disconnectButtonTapped) }

		case .inSettingsOnly(usedByOtherApp: false):
			Button("Connect") { store.send(.connectButtonTapped) }
			Button("Disconnect") { store.send(.disconnectButtonTapped) }

		case .inSettingsOnly(usedByOtherApp: true):
			Button("Connect") { store.send(.connectButtonTapped) }

		// Both buttons would refuse an altered command.
		case .altered, nil:
			Button("Check Again") { store.send(.refreshStatus) }
		}
	}

	@ViewBuilder
	private var statusMessage: some View {
		switch store.status {
		case .replaced:
			message(
				"The status line in Claude Code's settings was changed after you connected, so no new numbers arrive. Connect Again puts the script in front of the command that is there now. Disconnect leaves that command as it is.",
				systemImage: "exclamationmark.triangle.fill",
				color: .statusWarning
			)

		case .altered:
			message(
				"The status line command in Claude Code's settings runs this app's script, but it was edited into a form the app does not recognise. The script may still run and save numbers. The app does not connect or disconnect it, so as not to lose anything of yours. Undo the edit, or put your own command back under statusLine in \(Self.settingsPath), then click Check Again.",
				systemImage: "exclamationmark.triangle.fill",
				color: .statusWarning
			)

		case .inSettingsOnly(usedByOtherApp: false):
			message(
				"The script is in Claude Code's settings, but this app is not connected. The settings may have been synced from another Mac or restored from a backup. Connect shows the numbers here. Disconnect puts your own command back, also for a Mac that shares these settings.",
				systemImage: "info.circle",
				color: .secondary
			)

		// Just after Disconnect, its own message says the same.
		case .inSettingsOnly(usedByOtherApp: true) where store.disconnection == nil:
			message(
				"Another version of Bridge Commander on this Mac is connected. Connect shows the numbers here too. To put your own command back, disconnect there, so that it does not lose its connection.",
				systemImage: "info.circle",
				color: .secondary
			)

		default:
			EmptyView()
		}
	}

	private func message(_ text: String, systemImage: String, color: Color) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			Image(systemName: systemImage)
				.foregroundColor(color)
			Text(text)
				.foregroundColor(.secondary)
				.textSelection(.enabled)
		}
		.scaledFont(.caption)
	}

	private static var settingsPath: String {
		(ClaudeConfig.userSettingsFile(in: ClaudeConfig.directory()).path as NSString).abbreviatingWithTildeInPath
	}

	private static func text(for disconnection: ClaudeUsageDisconnection) -> String {
		switch disconnection {
		case .restored:
			"Disconnected. Your status line is back as it was."
		case .leftChanged:
			"Disconnected. Your status line had been changed since you connected, so it was left as it is."
		case .keptForOtherApp:
			"Disconnected. The script stays in Claude Code's settings because another version of Bridge Commander on this Mac uses it; disconnecting there puts your status line back."
		}
	}
}
