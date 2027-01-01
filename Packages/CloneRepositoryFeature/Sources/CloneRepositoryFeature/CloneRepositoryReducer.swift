import AppSettings
import ComposableArchitecture
import Foundation
import GitCore

/// The sheet that clones a repository from a URL. The list adds what it cloned (`Delegate.cloned`).
@Reducer
public struct CloneRepositoryReducer {
	@ObservableState
	public struct State: Equatable {
		public var url = ""
		/// What the user typed for the folder's name; blank takes the URL's (`suggestedFolderName`).
		var customFolderName = ""
		fileprivate(set) var parentDirectory: String
		fileprivate(set) var isCloning = false
		/// Nil until git reports some, while it connects.
		fileprivate(set) var progress: GitCloneProgress?
		fileprivate(set) var errorMessage: String?

		@Shared(.cloneParentDirectory)
		fileprivate(set) var lastParentDirectory = ""

		/// Beside the last repository of the list, or the home folder.
		fileprivate let fallbackParentDirectory: String

		/// Starts at the folder last cloned into, if there is one.
		public init(trackedRepoPaths: [String]) {
			fallbackParentDirectory = trackedRepoPaths.last
				.map { URL(filePath: $0, directoryHint: .isDirectory).deletingLastPathComponent().path }
				?? NSHomeDirectory()
			parentDirectory = fallbackParentDirectory
			if !lastParentDirectory.isEmpty {
				parentDirectory = lastParentDirectory
			}
		}

		var trimmedURL: String {
			url.trimmingCharacters(in: .whitespacesAndNewlines)
		}

		var suggestedFolderName: String? {
			GitCloneHelper.folderName(for: url)
		}

		/// Where the clone goes; nil while there is no usable name for its folder.
		var destination: String? {
			let custom = customFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
			guard let name = custom.isEmpty ? suggestedFolderName : custom, GitCloneHelper.isValidFolderName(name) else {
				return nil
			}

			// With the hint: without it URL asks the disk what the path is, and this runs as the user types.
			return URL(filePath: parentDirectory, directoryHint: .isDirectory).appending(component: name).path
		}

		/// The typed name cannot be a folder's, which the sheet says beside the disabled Clone.
		var isCustomFolderNameInvalid: Bool {
			let custom = customFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
			return !custom.isEmpty && !GitCloneHelper.isValidFolderName(custom)
		}

		var canClone: Bool {
			!isCloning && !trimmedURL.isEmpty && destination != nil
		}
	}

	public enum Action: BindableAction {
		case binding(BindingAction<State>)
		case cancelTapped
		case cloneTapped
		case cloneFailed(String)
		/// The remembered location is gone: deleted, or on a drive that is not mounted.
		case lastParentDirectoryMissing
		case onAppear
		case parentDirectoryChosen(String)
		case progressed(GitCloneProgress)
		case delegate(Delegate)

		@CasePathable
		public enum Delegate: Equatable {
			/// The repository is at `path`.
			case cloned(path: String)
		}
	}

	@Dependency(GitCloneClient.self)
	private var gitCloneClient

	@Dependency(\.dismiss)
	private var dismiss

	public init() {}

	public var body: some Reducer<State, Action> {
		BindingReducer()
			// On a change rather than on every `.binding`: a text field writes its unchanged text back
			// when it gets the focus, which took the error away as soon as it was shown.
			.onChange(of: { [$0.url, $0.customFolderName] }) { _, state in
				// The error was about what the fields held before.
				state.errorMessage = nil
				return .none
			}
		Reduce { state, action in
			switch action {
			case .binding:
				return .none

			case .onAppear:
				let remembered = state.lastParentDirectory
				guard !remembered.isEmpty else {
					return .none
				}

				return .run { [gitCloneClient] send in
					if await !gitCloneClient.folderExists(remembered) {
						await send(.lastParentDirectoryMissing)
					}
				}

			case .lastParentDirectoryMissing:
				// Unless the user has chosen another meanwhile.
				if state.parentDirectory == state.lastParentDirectory {
					state.parentDirectory = state.fallbackParentDirectory
				}
				return .none

			case let .parentDirectoryChosen(path):
				state.parentDirectory = path
				state.errorMessage = nil
				return .none

			case .cloneTapped:
				guard state.canClone, let destination = state.destination else {
					return .none
				}

				state.isCloning = true
				state.progress = nil
				state.errorMessage = nil
				return .run { [gitCloneClient, url = state.trimmedURL] send in
					for try await progress in gitCloneClient.clone(url, destination) {
						await send(.progressed(progress))
					}
					await send(.delegate(.cloned(path: destination)))
				} catch: { error, send in
					await send(.cloneFailed(error.localizedDescription))
				}

			case let .progressed(progress):
				state.progress = progress
				return .none

			case let .cloneFailed(message):
				state.isCloning = false
				state.progress = nil
				state.errorMessage = message
				return .none

			case .cancelTapped:
				// Closing the sheet cancels a clone under way with the rest of its effects.
				return .run { [dismiss] _ in await dismiss() }

			case .delegate(.cloned):
				state.$lastParentDirectory.withLock { $0 = state.parentDirectory }
				return .none
			}
		}
	}
}
