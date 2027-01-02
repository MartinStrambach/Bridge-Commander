import ComposableArchitecture
import Foundation
import GitCore
import ToolsIntegration

@Reducer
public struct FileChangeList: Sendable {
	enum ListType: Equatable {
		case staged
		case unstaged
		/// A whole branch's files, which can only be looked at.
		case branch
	}

	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		let iosSubfolderPath: String
		let listType: ListType
		var files: [FileChange] = []
		var selectedFileIds: Set<String> = []
		var isLoading = true
		/// Unresolved review discussions by file; only the whole branch's list has them.
		var discussionCounts: [FileChange.ID: Int] = [:]

		@Presents
		var alert: AlertState<Action.Alert>?

		var isReadOnly: Bool {
			listType == .branch
		}

		init(repositoryPath: String, iosSubfolderPath: String, listType: ListType) {
			self.repositoryPath = repositoryPath
			self.iosSubfolderPath = iosSubfolderPath
			self.listType = listType
		}
	}

	public enum Action {
		case updateSelection(Set<String>)
		case toggleTapped(FileChange)
		case toggleSelectedTapped
		case toggleAllTapped
		case spaceKeyPressed
		case moveSelection(by: Int)
		case openInIDE(FileChange)
		case openInIDEFailed(String)
		case alert(PresentationAction<Alert>)
		case delegate(Delegate)

		public enum Alert: Equatable {}

		public enum Delegate {
			case toggleAll([FileChange])
			case discardChanges([FileChange])
			case deleteUntracked([FileChange])
			case deleteConflicted([FileChange])
		}
	}

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case let .updateSelection(ids):
				state.selectedFileIds = ids
				return .none

			case .toggleTapped where state.isReadOnly,
			     .toggleSelectedTapped where state.isReadOnly,
			     .toggleAllTapped where state.isReadOnly,
			     .spaceKeyPressed where state.isReadOnly:
				return .none

			case let .toggleTapped(file):
				// If multiple files are selected and this file is among them, toggle all selected.
				// Otherwise toggle just this file.
				if state.selectedFileIds.count > 1, state.selectedFileIds.contains(file.id) {
					let files = state.files.filter { state.selectedFileIds.contains($0.id) }
					return .send(.delegate(.toggleAll(files)))
				}
				return .send(.delegate(.toggleAll([file])))

			case .toggleSelectedTapped:
				let files = state.files.filter { state.selectedFileIds.contains($0.id) }
				return .send(.delegate(.toggleAll(files)))

			case .toggleAllTapped:
				return .send(.delegate(.toggleAll(state.files)))

			case let .moveSelection(offset):
				// Arrow keys step from the selection's edge in the direction of travel, so a
				// multi-selection collapses onto the neighbouring file rather than jumping back.
				let selectedIndices = state.files.indices.filter { state.selectedFileIds.contains(state.files[$0].id) }
				let target: Int
				if let edge = offset < 0 ? selectedIndices.first : selectedIndices.last {
					target = min(max(edge + offset, 0), state.files.count - 1)
				}
				else if let first = state.files.indices.first {
					target = first
				}
				else {
					return .none
				}

				// Routed through `updateSelection` so the parent loads the diff exactly as it
				// does for a click.
				return .send(.updateSelection([state.files[target].id]))

			case .spaceKeyPressed:
				guard !state.selectedFileIds.isEmpty else {
					return .none
				}

				let files = state.files.filter { state.selectedFileIds.contains($0.id) }
				state.selectedFileIds.removeAll()
				return .send(.delegate(.toggleAll(files)))

			case let .openInIDE(file):
				return .run { [path = state.repositoryPath, iosSubfolderPath = state.iosSubfolderPath] send in
					do {
						let xcodeProjectPath = XcodeProjectDetector.findXcodeProject(
							in: path,
							iosSubfolderPath: iosSubfolderPath
						)
						try await FileOpener.openFileInIDE(
							filePath: file.path,
							repositoryPath: path,
							xcodeProjectPath: xcodeProjectPath
						)
					}
					catch {
						await send(.openInIDEFailed(error.localizedDescription))
					}
				}

			case let .openInIDEFailed(message):
				state.alert = AlertState {
					TextState("Failed to Open File")
				} message: {
					TextState(message)
				}
				return .none

			case .alert:
				return .none

			case .delegate:
				return .none
			}
		}
		.ifLet(\.$alert, action: \.alert)
	}
}
