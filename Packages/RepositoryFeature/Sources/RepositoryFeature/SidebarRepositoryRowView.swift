import ComposableArchitecture
import SwiftUI
import AppUI
import TerminalFeature

struct SidebarRepositoryRowView: View {
	@State private var showKillConfirmation = false

	/// A store rather than a plain value: the badges below are refreshed counts, and a value
	/// read out of the parent's `IdentifiedArray` would be frozen at whenever that parent last
	/// rebuilt (TCA compares element ids only). Same wiring as the list's `RepositoryRowView`.
	let store: StoreOf<RepositoryRowReducer>
	let isActive: Bool
	/// One of the repository's terminals is on screen in a split, in a pane without the keyboard.
	var isInSplit = false
	let sessionStatus: TerminalSessionStatus?
	/// Off while the sidebar shows only rows with a terminal, where a green dot on every row says
	/// nothing; the waiting-for-input dot still shows.
	var showsActiveDot = true
	let onTap: () -> Void
	var onKill: (() -> Void)?
	/// Opens the repository in a pane beside the ones on screen. Nil when the panel has no room
	/// for another pane, or the repository is on screen already.
	var onOpenInSplit: (() -> Void)?

	var hasTerminalSession: Bool {
		sessionStatus != nil
	}

	var body: some View {
		Button(action: onTap) {
			HStack(spacing: 8) {
				// Terminal-active indicator dot
				TerminalStatusDotView(status: sessionStatus, size: 12, showsActive: showsActiveDot)

				VStack(alignment: .leading, spacing: 2) {
					HStack(spacing: 4) {
						if let ticketId = store.ticketId {
							Text(ticketId)
								.scaledFont(.caption2)
								.fontWeight(.medium)
								.foregroundStyle(.secondary)
								.lineLimit(1)
								.padding(.horizontal, 4)
								.padding(.vertical, 1)
								.background(Color.secondary.badgeFill, in: RoundedRectangle(cornerRadius: CornerRadius.small))
						}
						Text(store.formattedBranchName)
							.scaledFont(.caption)
							.fontWeight(isActive ? .semibold : .regular)
							.lineLimit(1)
							.foregroundColor(isActive || isInSplit ? .primary : .secondary)
					}

					Text(store.name)
						.scaledFont(.caption2)
						.foregroundColor(.secondary)
						.lineLimit(1)
				}

				Spacer()

				// Change count badges
				HStack(spacing: 4) {
					if store.stagedChangesCount > 0 {
						Text("\(store.stagedChangesCount)")
							.scaledFont(.caption2)
							.foregroundColor(.statusSuccess)
					}
					if store.unstagedChangesCount > 0 {
						Text("\(store.unstagedChangesCount)")
							.scaledFont(.caption2)
							.foregroundColor(.statusWarning)
					}
					if store.unpushedCommitCount > 0 {
						Text("\(store.unpushedCommitCount)")
							.scaledFont(.caption2)
							.foregroundColor(.statusInfo)
					}
				}
			}
			.padding(.horizontal, 8)
			.padding(.vertical, 6)
			.background(isActive ? Color.selectionFill : isInSplit ? Color.accentColor.opacity(0.07) : Color.clear)
			.cornerRadius(CornerRadius.control)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.contextMenu {
			Button("Open in Split", systemImage: "rectangle.split.2x1") {
				onOpenInSplit?()
			}
			.disabled(onOpenInSplit == nil)
			.labelStyle(.titleAndIcon)
			if hasTerminalSession, onKill != nil {
				Button("Kill Terminal", role: .destructive) {
					showKillConfirmation = true
				}
			}
		}
		.confirmationDialog("Kill Terminal?", isPresented: $showKillConfirmation) {
			if let onKill {
				Button("Kill Terminal", role: .destructive, action: onKill)
			}
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("This will terminate the terminal session for \"\(store.name)\".")
		}
	}
}
