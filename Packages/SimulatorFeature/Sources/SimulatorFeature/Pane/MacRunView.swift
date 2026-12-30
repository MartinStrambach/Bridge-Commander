import AppUI
import ComposableArchitecture
import SwiftUI

/// The run bar on its own, for a repository that builds only for the Mac and so has no use for the
/// simulator above it: the content of the terminal toolbar's Run popover.
public struct MacRunView: View {
	let store: StoreOf<SimulatorPaneReducer>
	/// The workspace or project Run builds; `nil` when the repository has none.
	let projectPath: String?
	/// Whether the repository has a tab that Run opened, which Stop interrupts.
	let hasRunTab: Bool
	/// Interrupts what runs in the run tab, as in `SimulatorPaneView`.
	let onStop: () -> Void

	public init(
		store: StoreOf<SimulatorPaneReducer>,
		projectPath: String?,
		hasRunTab: Bool,
		onStop: @escaping () -> Void
	) {
		self.store = store
		self.projectPath = projectPath
		self.hasRunTab = hasRunTab
		self.onStop = onStop
	}

	public var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			RunBarView(store: store, projectPath: projectPath, isMacOnly: true, hasRunTab: hasRunTab, onStop: onStop)
			// The pane, whose banner shows this otherwise, is not on screen.
			if let message = store.errorMessage {
				Text(message)
					.scaledFont(.caption)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
					.padding([.horizontal, .bottom], 10)
			}
		}
		.frame(width: 340)
		// What is there now is from the simulator beside another repository's terminal.
		.onAppear { store.send(.errorDismissed) }
	}
}
