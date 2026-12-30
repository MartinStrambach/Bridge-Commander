import ComposableArchitecture
import SwiftUI
import AppUI
import ToolsIntegration

// MARK: - Xcode Project Button View

public struct XcodeProjectButtonView: View {
	public enum Style {
		case tool
		case compact
	}

	@Bindable
	public var store: StoreOf<XcodeProjectButtonReducer>

	public var style: Style = .tool

	private var isNotFound: Bool {
		store.projectState == .idle && store.projectPath == nil && store.generator == nil
	}

	private var buttonLabel: String {
		switch store.projectState {
		case .idle:
			if store.projectPath == nil {
				switch store.generator {
				case .tuist: "Install & Generate"
				case .xcodeGen: "Generate"
				case nil: "Not Found"
				}
			}
			else {
				"Xcode"
			}

		case .checking:
			"Checking"

		case .runningTi:
			"Installing"

		case .runningTg:
			"Generating"

		case .opening:
			"Opening"

		case .error:
			"Xcode"
		}
	}

	private var buttonIcon: String {
		if store.projectPath == nil, store.projectState == .idle {
			"exclamationmark.triangle"
		}
		else {
			"hammer"
		}
	}

	private var buttonTooltip: String {
		switch store.projectState {
		case .idle:
			if store.projectPath == nil {
				if let generator = store.generator {
					"Xcode project not found - click to run \(generator.generateDescription)"
				}
				else {
					"Project not found - check the group's Xcode Project Path or if the project exists on disk"
				}
			}
			else {
				"Open Xcode project or workspace"
			}

		default:
			store.projectState.displayMessage
		}
	}

	public init(store: StoreOf<XcodeProjectButtonReducer>, style: Style = .tool) {
		self.store = store
		self.style = style
	}

	public var body: some View {
		Group {
			switch style {
			case .tool:
				ToolButton(
					label: buttonLabel,
					icon: .systemImage(buttonIcon),
					tooltip: buttonTooltip,
					isProcessing: store.projectState.isProcessing,
					tint: store.projectPath == nil ? .statusWarning : nil,
					action: { store.send(.openProject) }
				)
				
			case .compact:
				// `ActionButton` has no processing state, so a tuist install & generate started
				// from the terminal toolbar ran with nothing on screen. Swap in a progress pill
				// instead, the same way the Tuist menu beside it does.
				if store.projectState.isProcessing {
					GitOperationProgressView(
						text: "\(buttonLabel)…",
						color: .orange,
						helpText: buttonTooltip
					)
					.fixedSize()
				}
				else {
					ActionButton(
						icon: .systemImage(buttonIcon),
						tooltip: buttonTooltip,
						color: store.projectPath == nil ? .statusWarning : nil,
						action: { store.send(.openProject) }
					)
				}
			}
		}
		.disabled(isNotFound)
		.xcodeProjectPresentations(store: store)
	}
}

public extension Store where State == XcodeProjectButtonReducer.State, Action == XcodeProjectButtonReducer.Action {
	/// The button as an entry of the repository row's "⋯" menu.
	var menuEntry: PopUpMenuAction {
		PopUpMenuAction(
			menuEntryTitle,
			systemImage: self.projectPath == nil ? "exclamationmark.triangle" : "hammer.fill",
			isEnabled: !(
				self.projectState.isProcessing
					|| (self.projectState == .idle && self.projectPath == nil && self.generator == nil)
			)
		) {
			self.send(.openProject)
		}
	}

	private var menuEntryTitle: String {
		switch self.projectState {
		case .idle, .error:
			if self.projectPath != nil {
				"Open in Xcode"
			}
			else if let generator = self.generator {
				generator == .tuist ? "Install & Generate Xcode Project" : "Generate Xcode Project"
			}
			else {
				"Xcode Project Not Found"
			}

		default:
			self.projectState.displayMessage
		}
	}
}

public extension View {
	/// The Xcode button's alerts. Applied by `XcodeProjectButtonView` itself; an
	/// `XcodeProjectMenuItem` needs it on a view outside the menu it sits in.
	func xcodeProjectPresentations(store: StoreOf<XcodeProjectButtonReducer>) -> some View {
		modifier(XcodeProjectPresentations(store: store))
	}
}

private struct XcodeProjectPresentations: ViewModifier {
	@Bindable
	var store: StoreOf<XcodeProjectButtonReducer>

	@Environment(\.presentsButtonAlerts)
	private var presentsAlerts

	func body(content: Content) -> some View {
		content
			.alert(presentsAlerts ? $store.scope(\.$alert, action: \.alert) : .constant(nil))
			.sheet(item: presentsAlerts ? $store.scope(\.$errorAlert, action: \.errorAlert) : .constant(nil)) { alertStore in
				ScrollableAlertView(store: alertStore)
			}
	}
}

#Preview {
	XcodeProjectButtonView(
		store: Store(
			initialState: XcodeProjectButtonReducer.State(
				repositoryPath: "/Users/test/projects/my-project",
				iosSubfolderPath: ""
			),
			reducer: {
				XcodeProjectButtonReducer()
			}
		)
	)
}
