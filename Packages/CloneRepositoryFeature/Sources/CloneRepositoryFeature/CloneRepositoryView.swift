import AppKit
import AppUI
import ComposableArchitecture
import GitCore
import SwiftUI

public struct CloneRepositoryView: View {
	@Bindable
	var store: StoreOf<CloneRepositoryReducer>

	@FocusState
	private var isURLFocused: Bool

	public init(store: StoreOf<CloneRepositoryReducer>) {
		self.store = store
	}

	public var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			VStack(alignment: .leading, spacing: 16) {
				header
				fields
				status
			}
			.padding(20)

			footer
		}
		.frame(width: 520)
		// Escape cancels through the button; nothing else may close the sheet over a running clone.
		.interactiveDismissDisabled(store.isCloning)
		.respectsReduceMotion()
		.onAppear {
			isURLFocused = true
			store.send(.onAppear)
		}
	}

	private var header: some View {
		HStack(spacing: 12) {
			RepositoryIcon(isWorktree: false, isMergeInProgress: false)

			VStack(alignment: .leading, spacing: 2) {
				Text("Clone Repository")
					.scaledFont(.title3)
					.fontWeight(.medium)
				Text("Downloads a repository and adds it to the list")
					.scaledFont(.callout)
					.foregroundStyle(.secondary)
			}
		}
	}

	private var fields: some View {
		Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
			GridRow {
				fieldLabel("URL")
				TextField("URL", text: $store.url, prompt: Text("https://… or git@…"))
					.focused($isURLFocused)
			}
			GridRow {
				fieldLabel("Folder Name")
				TextField(
					"Folder Name",
					text: $store.customFolderName,
					prompt: Text(store.suggestedFolderName ?? "From the URL")
				)
			}
			GridRow {
				fieldLabel("Location")
				HStack(spacing: 8) {
					Text((store.parentDirectory as NSString).abbreviatingWithTildeInPath)
						.scaledFont(.body)
						.lineLimit(1)
						.truncationMode(.middle)
						.help(store.parentDirectory)
						.frame(maxWidth: .infinity, alignment: .leading)
					Button("Choose…", action: chooseParentDirectory)
						.buttonStyle(.scaledBordered)
				}
			}
		}
		.textFieldStyle(.roundedBorder)
		.disabled(store.isCloning)
	}

	private func fieldLabel(_ text: String) -> some View {
		Text(text)
			.scaledFont(.callout)
			.foregroundStyle(.secondary)
			.gridColumnAlignment(.trailing)
	}

	/// The clone's progress, or why it failed or cannot start.
	@ViewBuilder
	private var status: some View {
		if store.isCloning {
			VStack(alignment: .leading, spacing: 4) {
				// Indeterminate until git reports a step.
				ProgressView(value: store.progress?.fraction)
					.progressViewStyle(.linear)
				Text(store.progress.map { "\($0.phase)… \($0.fraction.formatted(.percent.precision(.fractionLength(0))))" } ?? "Connecting…")
					.scaledFont(.caption)
					.foregroundStyle(.secondary)
					.monospacedDigit()
					.lineLimit(1)
			}
		}
		else if store.isCustomFolderNameInvalid {
			Text("The folder name must be a single name, without “/”.")
				.scaledFont(.callout)
				.foregroundStyle(.secondary)
		}
		else if let message = store.errorMessage {
			Label {
				Text(message)
					.textSelection(.enabled)
					.fixedSize(horizontal: false, vertical: true)
			} icon: {
				Image(systemName: "exclamationmark.triangle.fill")
			}
			.scaledFont(.callout)
			.foregroundStyle(Color.statusError)
		}
	}

	private var footer: some View {
		HStack {
			Spacer()

			Button("Cancel") {
				store.send(.cancelTapped)
			}
			.buttonStyle(.scaledAutomatic)
			.keyboardShortcut(.cancelAction)

			Button("Clone") {
				store.send(.cloneTapped)
			}
			.buttonStyle(.scaledBorderedProminent)
			.keyboardShortcut(.defaultAction)
			.disabled(!store.canClone)
		}
		.controlSize(.large)
		.padding(.horizontal, 20)
		.padding(.vertical, 16)
		.background(.bar)
		.overlay(alignment: .top) {
			Divider()
		}
	}

	private func chooseParentDirectory() {
		let panel = NSOpenPanel()
		panel.canChooseFiles = false
		panel.canChooseDirectories = true
		panel.canCreateDirectories = true
		panel.allowsMultipleSelection = false
		panel.directoryURL = URL(fileURLWithPath: store.parentDirectory)
		panel.message = "Choose the folder to clone into"
		panel.prompt = "Choose"

		if panel.runModal() == .OK, let url = panel.url {
			store.send(.parentDirectoryChosen(url.path))
		}
	}
}

#Preview {
	CloneRepositoryView(
		store: Store(initialState: CloneRepositoryReducer.State(trackedRepoPaths: [])) {
			CloneRepositoryReducer()
		}
	)
}
