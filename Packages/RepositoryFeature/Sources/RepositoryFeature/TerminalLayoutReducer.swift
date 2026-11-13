import AppSettings
import ComposableArchitecture
import Foundation
import GitCore
import GitGraphFeature
import SimulatorFeature
import StagingFeature
import TerminalFeature

/// The terminal panel's toolbar and sheets: what exists only while the panel is on screen. The
/// tabs and panes are `TerminalWorkspaceReducer`'s, which outlives the panel being hidden; this
/// state is made when the panel is shown and dropped when it hides, which also cancels whatever
/// it had running.
@Reducer
struct TerminalLayoutReducer {
	@ObservableState
	struct State: Equatable {
		var isPushing = false
		var isFinishingMerge = false

		/// Written by the ⌘+/⌘−/⌘0 zoom actions. The panel view reads the same setting through its
		/// own `@Shared`, alongside the other terminal settings it resolves for the pane.
		@Shared(.terminalFontSize)
		var terminalFontSize = TerminalFontSize.default

		// No button state here: the toolbar scopes the opened row's own stores, so an operation
		// started from either view shows its progress in both, and hiding the panel (which drops
		// this state and cancels its effects) cannot kill it.

		/// The iOS simulator beside the terminal. Which repositories show it is a stored setting, so it survives
		/// this state being dropped when the panel hides.
		var simulatorPane = SimulatorPaneReducer.State()

		/// The Run popover of a repository that builds only for the Mac. A state of its own rather
		/// than `simulatorPane`, which in a split can be beside another repository meanwhile, with
		/// that one's project and schemes; made for the repository Run is for.
		@Presents
		var macRun: SimulatorPaneReducer.State?

		@Presents
		var stagingDetail: RepositoryDetail.State?

		@Presents
		var gitGraph: GitGraphReducer.State?
	}

	enum Action {
		case stagingButtonTapped(repositoryPath: String, iosSubfolderPath: String, reviewTarget: BranchReviewTarget)
		case gitGraphButtonTapped(repositoryPath: String, repositoryName: String)
		case pushButtonTapped(repositoryPath: String)
		/// From the "Push Failed" alert, when git refused the toolbar's push as non-fast-forward.
		case forcePushRequested(repositoryPath: String, rejected: GitRejectedPush)
		/// Names the repository pushed, which the panel may have switched away from meanwhile.
		case pushCompleted(repositoryPath: String, result: GitPushHelper.PushResult?, error: GitError?)
		case finishMergeButtonTapped(repositoryPath: String)
		case finishMergeCompleted(repositoryPath: String, error: GitError?)
		case stagingDetail(PresentationAction<RepositoryDetail.Action>)
		case gitGraph(PresentationAction<GitGraphReducer.Action>)
		/// ⌘R: refreshes the row of the repository with the keyboard.
		case refreshActiveRepoRequested
		case zoomInRequested
		case zoomOutRequested
		case resetZoomRequested
		case simulatorPane(SimulatorPaneReducer.Action)
		/// Opens the Run popover of a repository that builds only for the Mac, or closes it.
		case macRunButtonTapped(repositoryPath: String)
		case macRun(PresentationAction<SimulatorPaneReducer.Action>)
	}

	@Dependency(GitClient.self)
	private var gitClient

	var body: some Reducer<State, Action> {
		Scope(\.simulatorPane, action: \.simulatorPane) {
			SimulatorPaneReducer()
		}
		Reduce { state, action in
			switch action {
			case let .stagingButtonTapped(repositoryPath, iosSubfolderPath, reviewTarget):
				state.stagingDetail = RepositoryDetail.State(
					repositoryPath: repositoryPath,
					iosSubfolderPath: iosSubfolderPath,
					reviewTarget: reviewTarget
				)
				return .none

			case let .gitGraphButtonTapped(repositoryPath, repositoryName):
				state.gitGraph = .forRepository(path: repositoryPath, name: repositoryName)
				return .none

			case let .pushButtonTapped(repositoryPath):
				return push(&state, at: repositoryPath, mode: .normal)

			case let .forcePushRequested(repositoryPath, rejected):
				return push(&state, at: repositoryPath, mode: .forceWithLease(rejected))

			case .pushCompleted:
				state.isPushing = false
				return .none

			case let .finishMergeButtonTapped(repositoryPath):
				state.isFinishingMerge = true
				return .run { [gitClient] send in
					do {
						try await gitClient.finishMerge(repositoryPath)
						await send(.finishMergeCompleted(repositoryPath: repositoryPath, error: nil))
					}
					catch {
						let gitError = error as? GitError ?? .mergeFailed(error.localizedDescription)
						await send(.finishMergeCompleted(repositoryPath: repositoryPath, error: gitError))
					}
				}

			case .finishMergeCompleted:
				state.isFinishingMerge = false
				// Alert and row refresh are handled by RepositoryListReducer
				return .none

			case .stagingDetail,
			     .gitGraph:
				return .none

			case .refreshActiveRepoRequested:
				// Routed to a row refresh by RepositoryListReducer, which also re-detects the
				// row's Xcode project — the same state the toolbar's Xcode button shows.
				return .none

			// Zoom is stored, not per-pane: every terminal in the app renders at one size, and the
			// size the user zoomed to is still there after a restart — the same contract the
			// stepper in Settings writes to.
			case .zoomInRequested:
				state.$terminalFontSize.withLock { $0 = TerminalFontSize.zoomedIn(from: $0) }
				return .none

			case .zoomOutRequested:
				state.$terminalFontSize.withLock { $0 = TerminalFontSize.zoomedOut(from: $0) }
				return .none

			case .resetZoomRequested:
				state.$terminalFontSize.withLock { $0 = TerminalFontSize.default }
				return .none

			case let .macRunButtonTapped(repositoryPath):
				guard state.macRun == nil else {
					state.macRun = nil
					return .none
				}

				var macRun = SimulatorPaneReducer.State()
				macRun.repositoryPath = repositoryPath
				state.macRun = macRun
				return .none

			case .simulatorPane,
			     .macRun:
				return .none
			}
		}
		.ifLet(\.$macRun, action: \.macRun) {
			SimulatorPaneReducer()
		}
		.ifLet(\.$stagingDetail, action: \.stagingDetail) {
			RepositoryDetail()
		}
		.ifLet(\.$gitGraph, action: \.gitGraph) {
			GitGraphReducer()
		}
	}

	private func push(_ state: inout State, at repositoryPath: String, mode: GitPushHelper.Mode) -> Effect<Action> {
		state.isPushing = true
		return .run { [gitClient] send in
			do {
				let result = try await gitClient.push(at: repositoryPath, mode: mode)
				await send(.pushCompleted(repositoryPath: repositoryPath, result: result, error: nil))
			}
			catch {
				let gitError = error as? GitError ?? .pushFailed(error.localizedDescription)
				await send(.pushCompleted(repositoryPath: repositoryPath, result: nil, error: gitError))
			}
		}
	}
}
