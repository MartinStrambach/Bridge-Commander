import ClaudeCode
import ComposableArchitecture
import Foundation
import GitCore
import GitHosting
import Settings
import ToolsIntegration

/// How the list opens a worktree in the built-in terminal once it has been created and scanned.
public enum WorktreeTerminalLaunch: Equatable, Sendable {
	/// A first tab running the group's usual startup command.
	case terminal
	/// A first tab running this command instead.
	case command(String)

	/// What replaces the group's startup command, or nil to keep it.
	public var startupCommandOverride: String? {
		switch self {
		case .terminal: nil
		case let .command(command): command
		}
	}
}

/// A worktree of the repository, the main checkout included, with what the dialog needs to tell
/// whether a PR/MR is already checked out in it.
public struct LocalWorktree: Equatable, Sendable {
	let path: String
	let branch: String
	/// The fork's PR/MR head the branch was made from (`GitWorktreeCreator.pullRequestRefs`).
	var pullRequestRef: String?

	var name: String {
		URL(fileURLWithPath: path).lastPathComponent
	}
}

@Reducer
public struct CreateWorktreeButtonReducer {
	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		@Shared(.worktreeBasePath)
		var worktreeBasePath = "../worktrees"
		@Shared(.groupSettings)
		var groupSettings: [String: RepoGroupSettings] = [:]
		@Shared(.ticketBranchNameTemplate)
		var ticketBranchNameTemplate = BranchNameFormatter.defaultTicketBranchTemplate
		@Shared(.worktreeCreationFollowUp)
		var followUp = WorktreeCreationFollowUp.nothing
		/// The app-wide tab, used only where the group has not picked one of its own.
		@Shared(.defaultWorktreeSource)
		var legacyDefaultSource = WorktreeSource.branch
		var isCreating: Bool = false
		var showCreateDialog: Bool = false
		/// Reset to the group's `defaultWorktreeSource` (Settings) each time the dialog opens.
		var source: WorktreeSource = .branch
		var branchName: String = ""
		var availableBranches: [BranchInfo] = []
		var selectedBaseBranch: String = "master"
		var branchSearchText: String = ""
		var isLoadingBranches: Bool = false

		var ticketQuery: String = ""
		var tickets: [YouTrackIssueSummary] = []
		var isSearchingTickets = false
		var ticketSearchError: String?
		var selectedTicketId: String?

		var newTicket: NewTicketFormReducer.State

		/// The most recently updated open PRs/MRs, `openPullRequestLimit` of them.
		var pullRequests: [OpenPullRequest] = []
		var pullRequestFilter: String = ""
		/// What the host found for `pullRequestFilter`, `pullRequests` or not: the listing holds only
		/// the most recently updated, and the host also matches descriptions. Keeps a pick that is
		/// not listed, so the pick survives a new search as a listed one survives filtering.
		var searchedPullRequests: [OpenPullRequest] = []
		var isSearchingPullRequests = false
		var pullRequestSearchError: String?
		@Shared(.worktreeOnlyMyPullRequests)
		var onlyMyPullRequests = false
		@Shared(.worktreeStartFromLocalBase)
		var startFromLocalBase = false
		var isLoadingPullRequests = false
		var pullRequestError: String?
		var selectedPullRequestNumber: Int?
		/// The repository's worktrees on a branch, read as the dialog opens. A PR/MR checked out in
		/// one of them is marked and cannot be picked for another: git checks a branch out once.
		var localWorktrees: [LocalWorktree] = []

		/// Typed after `claude` when the follow-up runs Claude; blank starts it without a prompt.
		/// Prefilled from the picked ticket or PR; for a new ticket, a blank one is filled in once
		/// the ticket exists.
		var claudePrompt: String = ""

		public init(repositoryPath: String) {
			self.repositoryPath = repositoryPath
			self.newTicket = NewTicketFormReducer.State(repositoryPath: repositoryPath)
		}

		var repositoryName: String {
			URL(fileURLWithPath: repositoryPath).lastPathComponent
		}

		var filteredBranches: [BranchInfo] {
			guard !branchSearchText.isEmpty else { return availableBranches }
			return availableBranches.filter {
				$0.name == selectedBaseBranch ||
				$0.name.localizedCaseInsensitiveContains(branchSearchText)
			}
		}

		/// The group's YouTrack instance, or empty when the integration is off.
		var youtrackBaseURL: String {
			YouTrackURLBuilder.normalizedBase(groupSettings[repositoryPath]?.youtrackBaseURL ?? "")
		}

		var availableSources: [WorktreeSource] {
			(groupSettings[repositoryPath] ?? RepoGroupSettings()).worktreeSources
		}

		var selectedTicket: YouTrackIssueSummary? {
			selectedTicketId.flatMap { id in tickets.first { $0.id == id } }
		}

		/// The listed PRs/MRs the filter matches, then what the host found beyond them.
		var filteredPullRequests: [OpenPullRequest] {
			var shown = pullRequests
			if let query = OpenPullRequestQuery(pullRequestFilter) {
				let matches = pullRequests.filter(query.matches)
				shown = matches + searchedPullRequests.filter { found in
					!matches.contains { $0.number == found.number }
				}
			}
			return onlyMyPullRequests ? shown.filter(\.isAuthoredByViewer) : shown
		}

		var selectedPullRequest: OpenPullRequest? {
			selectedPullRequestNumber.flatMap { number in
				pullRequests.first { $0.number == number } ?? searchedPullRequests.first { $0.number == number }
			}
		}

		/// The worktree that already has the PR/MR's branch checked out, if any.
		func existingWorktree(for pullRequest: OpenPullRequest) -> LocalWorktree? {
			guard pullRequest.isFromFork else {
				return localWorktrees.first { $0.branch == pullRequest.sourceBranch }
			}
			// A fork's branch names are guesses that can name any local branch (a fork's PR often
			// comes from its `main`); only a branch the creator made for this PR/MR counts.
			return localWorktrees.first { worktree in
				worktree.pullRequestRef == pullRequest.headRef
					&& pullRequest.forkBranchCandidates.contains(worktree.branch)
			}
		}

		var selectedPullRequestWorktree: LocalWorktree? {
			selectedPullRequest.flatMap(existingWorktree(for:))
		}

		var canCreate: Bool {
			switch source {
			case .branch:
				!availableBranches.isEmpty && (!createNewBranch || !branchName.isEmpty)
			case .ticket:
				!availableBranches.isEmpty && selectedTicket != nil && !branchName.isEmpty
			case .newTicket:
				!availableBranches.isEmpty && newTicket.canSubmit
			case .pullRequest:
				selectedPullRequest != nil && selectedPullRequestWorktree == nil
			}
		}

		var createNewBranch: Bool = true

		/// Whether the dialog shows where the new branch starts: only when a new branch is made.
		var showsStartPoint: Bool {
			source == .ticket || source == .newTicket || (source == .branch && createNewBranch)
		}

		/// Whether the start is the user's to pick: the base is both a local branch and one on
		/// `origin`. Otherwise the creator uses whichever exists, and the picker just shows it.
		var canChooseStartPoint: Bool {
			guard let base = selectedBase else {
				return false
			}
			return base.existsLocally && base.existsRemotely
		}

		/// Where the new branch starts: the remembered pick when the base has both sides, else the
		/// side that has it.
		var startsFromOrigin: Bool {
			guard let base = selectedBase, !canChooseStartPoint else {
				return !startFromLocalBase
			}
			return !base.existsLocally
		}

		private var selectedBase: BranchInfo? {
			availableBranches.first { $0.name == selectedBaseBranch }
		}

		@Presents
		public var errorAlert: AlertState<Action.ErrorAlert>?
	}

	public enum Action: BindableAction {
		case binding(BindingAction<State>)
		case newTicket(NewTicketFormReducer.Action)
		case showDialog
		case cancelCreation
		case confirmCreation
		case errorAlert(PresentationAction<ErrorAlert>)
		case didCreateSuccessfully(
			copyResult: WorktreeFileCopier.Result?,
			warnings: [String] = [],
			worktreePath: String,
			launch: WorktreeTerminalLaunch?
		)
		case didFailWithError(String)
		case loadBranches
		case branchesLoaded([BranchInfo])
		case localWorktreesLoaded([LocalWorktree])
		case sourceChanged(WorktreeSource)
		case followUpChanged(WorktreeCreationFollowUp)
		case searchTickets
		case ticketsLoaded(query: String, [YouTrackIssueSummary])
		case ticketSearchFailed(query: String, String)
		case ticketSelected(String?)
		case loadPullRequests
		case pullRequestsLoaded([OpenPullRequest])
		case pullRequestsFailed(String)
		case pullRequestSearchLoaded(filter: String, [OpenPullRequest])
		case pullRequestSearchFailed(filter: String, String)
		case pullRequestSelected(Int?)
		case onlyMyPullRequestsChanged(Bool)
		case startFromLocalBaseChanged(Bool)

		public enum ErrorAlert: Equatable {}
	}

	private enum CancelID {
		case ticketSearch
		case pullRequests
		case pullRequestSearch
		case localWorktrees
	}

	/// Typing pauses this long before YouTrack is asked, so a search is not sent per keystroke.
	static let ticketSearchDebounce = Duration.milliseconds(300)

	/// The same pause before the PR/MR host is searched for the filter text.
	static let pullRequestSearchDebounce = Duration.milliseconds(300)

	@Dependency(YouTrackClient.self)
	private var youTrackClient

	@Dependency(PullRequestClient.self)
	private var pullRequestClient

	@Dependency(GitClient.self)
	private var gitClient

	@Dependency(\.continuousClock)
	private var clock

	public init() {}

	public var body: some Reducer<State, Action> {
		BindingReducer()
		Scope(\.newTicket, action: \.newTicket) {
			NewTicketFormReducer()
		}
		Reduce { state, action in
			switch action {
			case .binding(\.branchName):
				// Git rejects whitespace in ref names; swap it for underscores as the user types
				// so the field always shows the name that will actually be created.
				state.branchName = GitBranchNameSanitizer.sanitize(state.branchName)
				return .none

			case .binding(\.ticketQuery):
				return searchTickets(in: &state, debounce: true)

			case .binding(\.pullRequestFilter):
				return searchPullRequests(in: &state, debounce: true)

			case .showDialog:
				state.showCreateDialog = true
				state.branchName = ""
				state.claudePrompt = ""
				state.source = (state.groupSettings[state.repositoryPath] ?? RepoGroupSettings())
					.openingWorktreeSource(fallback: state.legacyDefaultSource)
				return .merge(
					.send(.loadBranches),
					loadLocalWorktrees(at: state.repositoryPath),
					loadSourceItems(for: state.source, in: &state)
				)

			case .loadBranches:
				state.isLoadingBranches = true
				return .run { [path = state.repositoryPath] send in
					let branches = await GitBranchListHelper.listBranchesWithInfo(at: path)
					await send(.branchesLoaded(branches))
				}

			case let .branchesLoaded(branches):
				state.availableBranches = branches
				state.isLoadingBranches = false
				// Pre-select the per-group default branch, falling back to master/main.
				let configured = state.groupSettings[state.repositoryPath]?.defaultBranch ?? ""
				if let resolved = DefaultBranchResolver.resolveBaseBranch(
					configured: configured,
					available: branches.map(\.name)
				) {
					state.selectedBaseBranch = resolved
				}
				return .none

			case let .localWorktreesLoaded(worktrees):
				state.localWorktrees = worktrees
				return .none

			case let .sourceChanged(source):
				guard state.availableSources.contains(source), source != state.source else {
					return .none
				}
				state.source = source
				// The branch name and prompt belong to whatever was picked in the source just
				// left; carrying them over would create the previous ticket's branch.
				state.branchName = ""
				state.claudePrompt = ""
				state.selectedTicketId = nil
				state.selectedPullRequestNumber = nil
				return loadSourceItems(for: source, in: &state)

			case .newTicket:
				return .none

			case let .startFromLocalBaseChanged(local):
				state.$startFromLocalBase.withLock { $0 = local }
				return .none

			case let .followUpChanged(followUp):
				state.$followUp.withLock { $0 = followUp }
				return .none

			case .searchTickets:
				return searchTickets(in: &state, debounce: false)

			case let .ticketsLoaded(query, tickets):
				// A slower answer to an older query must not replace the current one's.
				guard query == state.ticketQuery else {
					return .none
				}
				state.isSearchingTickets = false
				state.ticketSearchError = nil
				state.tickets = tickets
				if let selected = state.selectedTicketId, !tickets.contains(where: { $0.id == selected }) {
					state.selectedTicketId = nil
					state.branchName = ""
					state.claudePrompt = ""
				}
				return .none

			case let .ticketSearchFailed(query, message):
				guard query == state.ticketQuery else {
					return .none
				}
				state.isSearchingTickets = false
				state.ticketSearchError = message
				state.tickets = []
				return .none

			case let .ticketSelected(ticketId):
				// The list writes its selection back on reload; re-selecting the same ticket must
				// not throw away an edited branch name.
				guard ticketId != state.selectedTicketId else {
					return .none
				}
				state.selectedTicketId = ticketId
				guard let ticket = state.selectedTicket else {
					state.branchName = ""
					state.claudePrompt = ""
					return .none
				}
				state.branchName = GitBranchNameSanitizer.sanitize(
					BranchNameFormatter.branchName(
						ticketId: ticket.id,
						summary: ticket.summary,
						template: state.ticketBranchNameTemplate
					)
				)
				state.claudePrompt = Self.claudePrompt(for: ticket, baseURL: state.youtrackBaseURL)
				return .none

			case .loadPullRequests:
				state.isLoadingPullRequests = true
				state.pullRequestError = nil
				return .run { [path = state.repositoryPath, gitClient, pullRequestClient] send in
					guard let remote = await gitClient.getOriginRemote(at: path) else {
						await send(.pullRequestsFailed("This repository has no origin remote."))
						return
					}
					guard ["github.com", "gitlab.com"].contains(remote.host.lowercased()) else {
						await send(.pullRequestsFailed("origin is on \(remote.host); only github.com and gitlab.com are supported."))
						return
					}
					do {
						await send(.pullRequestsLoaded(try await pullRequestClient.listOpen(remote: remote)))
					}
					catch {
						await send(.pullRequestsFailed(Self.pullRequestErrorMessage(for: error, host: remote.host)))
					}
				}
				.cancellable(id: CancelID.pullRequests, cancelInFlight: true)
				.merge(with: searchPullRequests(in: &state, debounce: false))

			case let .pullRequestsLoaded(pullRequests):
				state.isLoadingPullRequests = false
				state.pullRequestError = nil
				state.pullRequests = pullRequests
				if state.selectedPullRequestNumber != nil, state.selectedPullRequest == nil {
					state.selectedPullRequestNumber = nil
					state.claudePrompt = ""
				}
				return .none

			case let .pullRequestsFailed(message):
				state.isLoadingPullRequests = false
				state.pullRequestError = message
				state.pullRequests = []
				// Whatever stopped the listing stops the search too; the error says it once.
				state.searchedPullRequests = []
				state.isSearchingPullRequests = false
				state.pullRequestSearchError = nil
				return .cancel(id: CancelID.pullRequestSearch)

			case let .pullRequestSearchLoaded(filter, found):
				// A slower answer to an older filter must not replace the current one's.
				guard filter == state.pullRequestFilter else {
					return .none
				}
				state.isSearchingPullRequests = false
				state.pullRequestSearchError = nil
				setSearchedPullRequests(found, in: &state)
				return .none

			case let .pullRequestSearchFailed(filter, message):
				guard filter == state.pullRequestFilter else {
					return .none
				}
				state.isSearchingPullRequests = false
				state.pullRequestSearchError = message
				return .none

			case let .pullRequestSelected(number):
				guard number != state.selectedPullRequestNumber else {
					return .none
				}
				state.selectedPullRequestNumber = number
				state.claudePrompt = state.selectedPullRequest.map(Self.claudePrompt(for:)) ?? ""
				return .none

			case let .onlyMyPullRequestsChanged(onlyMine):
				state.$onlyMyPullRequests.withLock { $0 = onlyMine }
				// A pick the checkbox hides would still be what Create checks out.
				if onlyMine, let selected = state.selectedPullRequest, !selected.isAuthoredByViewer {
					state.selectedPullRequestNumber = nil
					state.claudePrompt = ""
				}
				return .none

			case .cancelCreation:
				state.showCreateDialog = false
				resetDialog(&state)
				return .merge(
					.cancel(id: CancelID.ticketSearch),
					.cancel(id: CancelID.pullRequests),
					.cancel(id: CancelID.pullRequestSearch),
					.cancel(id: CancelID.localWorktrees)
				)

			case .confirmCreation:
				guard state.canCreate else {
					return .none
				}
				if state.source == .newTicket {
					return createTicketAndWorktree(&state)
				}
				guard let request = creationRequest(from: state) else {
					return .none
				}

				state.showCreateDialog = false
				state.isCreating = true
				let copyPatterns = state.groupSettings[state.repositoryPath]?.worktreeCopyPaths ?? []
				let launch = Self.launch(for: state.followUp, claudePrompt: state.claudePrompt)
				return .run { [
					request,
					path = state.repositoryPath,
					worktreeBasePath = state.worktreeBasePath,
					copyPatterns,
					launch
				] send in
					do {
						let (worktreeURL, copyResult) = try await Self.createWorktree(
							request,
							repositoryPath: path,
							worktreeBasePath: worktreeBasePath,
							copyPatterns: copyPatterns
						)
						await send(.didCreateSuccessfully(
							copyResult: copyResult,
							worktreePath: worktreeURL.path,
							launch: launch
						))
					}
					catch {
						await send(.didFailWithError(error.localizedDescription))
					}
				}

			case let .didCreateSuccessfully(copyResult, warnings, _, _):
				state.isCreating = false
				resetDialog(&state)
				var lines = warnings
				if let result = copyResult, result.hasWarnings {
					if !result.unmatched.isEmpty {
						if !lines.isEmpty { lines.append("") }
						lines.append("No gitignored files match:")
						lines.append(contentsOf: result.unmatched.map { "  • \($0)" })
					}
					if !result.failed.isEmpty {
						if !lines.isEmpty { lines.append("") }
						lines.append("Failed to copy:")
						lines.append(contentsOf: result.failureLines.map { "  \($0)" })
					}
				}
				if !lines.isEmpty {
					state.errorAlert = AlertState {
						TextState("Worktree created with warnings")
					} actions: {
						ButtonState(role: .cancel) {
							TextState("OK")
						}
					} message: {
						TextState(lines.joined(separator: "\n"))
					}
				}
				return .none

			case let .didFailWithError(error):
				state.isCreating = false
				state.errorAlert = AlertState {
					TextState("Creation Error")
				} actions: {
					ButtonState(role: .cancel) {
						TextState("OK")
					}
				} message: {
					TextState(error)
				}
				return .none

			case .errorAlert:
				return .none

			default:
				return .none
			}
		}
		.ifLet(\.$errorAlert, action: \.errorAlert)
	}

	// MARK: - Helpers

	/// The arguments `GitWorktreeCreator` gets for the dialog's current source.
	struct CreationRequest: Equatable, Sendable {
		/// A PR/MR from a fork: its branch is not on `origin`, so its head is fetched from the ref
		/// `origin` keeps it under, onto a local branch of the first free candidate name.
		struct ForkCheckout: Equatable, Sendable {
			let headRef: String
			let branchCandidates: [String]
		}

		let branchName: String
		let baseBranch: String
		let createNewBranch: Bool
		/// A new branch starts at `origin/<baseBranch>` rather than the local one.
		var startFromOrigin = false
		var fork: ForkCheckout?
	}

	func creationRequest(from state: State) -> CreationRequest? {
		switch state.source {
		case .newTicket:
			// The branch is named after a ticket that does not exist yet; see
			// `createTicketAndWorktree`.
			return nil

		case .branch, .ticket:
			let branchName = GitBranchNameSanitizer.sanitize(state.branchName)
			// A ticket always gets a branch of its own; only the plain source may check out
			// the base branch as it is.
			let createNewBranch = state.source == .ticket || state.createNewBranch
			guard !createNewBranch || !branchName.isEmpty else {
				return nil
			}
			return CreationRequest(
				branchName: branchName,
				baseBranch: state.selectedBaseBranch,
				createNewBranch: createNewBranch,
				startFromOrigin: createNewBranch && state.startsFromOrigin
			)

		case .pullRequest:
			// The PR's branch is checked out as is — creating a new one off it would leave the
			// worktree's commits outside the PR. The creator makes a local tracking branch when
			// only origin has it.
			guard let pullRequest = state.selectedPullRequest else {
				return nil
			}
			return CreationRequest(
				branchName: pullRequest.sourceBranch,
				baseBranch: pullRequest.sourceBranch,
				createNewBranch: false,
				fork: pullRequest.isFromFork
					? .init(headRef: pullRequest.headRef, branchCandidates: pullRequest.forkBranchCandidates)
					: nil
			)
		}
	}

	/// Lists the repository's worktrees with the fork PR/MR each one's branch was made for. Ones
	/// still being checked out count: their branch is taken already.
	private func loadLocalWorktrees(at path: String) -> Effect<Action> {
		.run { [gitClient] send in
			async let listed = gitClient.listWorktrees(path)
			async let pullRequestRefs = gitClient.pullRequestRefs(path)
			let (all, refs) = await (listed, pullRequestRefs)
			let worktrees = all.compactMap { worktree in
				worktree.branchName.map { LocalWorktree(path: worktree.path, branch: $0, pullRequestRef: refs[$0]) }
			}
			await send(.localWorktreesLoaded(worktrees))
		}
		// A dialog closed and reopened quickly must not get the older listing last.
		.cancellable(id: CancelID.localWorktrees, cancelInFlight: true)
	}

	/// Starts the list the source picks from, unless it is already loaded or loading.
	private func loadSourceItems(for source: WorktreeSource, in state: inout State) -> Effect<Action> {
		switch source {
		case .branch:
			return .none
		case .ticket:
			// Always re-run: the user's open tickets change between openings of the dialog.
			return searchTickets(in: &state, debounce: false)
		case .newTicket:
			return .send(.newTicket(.load))
		case .pullRequest:
			guard !state.isLoadingPullRequests else {
				return .none
			}
			return .send(.loadPullRequests)
		}
	}

	/// Searches YouTrack for the current query. The spinner shows from the keystroke on, debounce
	/// included, so the list never looks settled while a newer answer is still coming.
	private func searchTickets(in state: inout State, debounce: Bool) -> Effect<Action> {
		let baseURL = state.youtrackBaseURL
		guard !baseURL.isEmpty else {
			return .none
		}
		let query = state.ticketQuery
		state.isSearchingTickets = true
		@Shared(.youtrackAuthToken)
		var authToken = ""

		return .run { [authToken, clock, youTrackClient] send in
			if debounce {
				try await clock.sleep(for: Self.ticketSearchDebounce)
			}
			do {
				let tickets = try await youTrackClient.searchIssues(
					query: query,
					baseURL: baseURL,
					authToken: authToken.trimmingCharacters(in: .whitespacesAndNewlines)
				)
				await send(.ticketsLoaded(query: query, tickets))
			}
			catch is CancellationError {}
			catch {
				await send(.ticketSearchFailed(query: query, Self.ticketErrorMessage(for: error)))
			}
		}
		.cancellable(id: CancelID.ticketSearch, cancelInFlight: true)
	}

	/// Searches the PR/MR host for the filter text, which finds what the listing leaves out. The
	/// listed matches show at once; the spinner shows from the keystroke on, as for tickets.
	private func searchPullRequests(in state: inout State, debounce: Bool) -> Effect<Action> {
		let filter = state.pullRequestFilter
		// A failed listing (no token, unsupported host) would fail the search the same way.
		guard let query = OpenPullRequestQuery(filter), state.pullRequestError == nil else {
			setSearchedPullRequests([], in: &state)
			state.isSearchingPullRequests = false
			state.pullRequestSearchError = nil
			return .cancel(id: CancelID.pullRequestSearch)
		}
		// Hits the new text still matches stay while the host is asked again, so the list does not
		// blink at every keystroke.
		setSearchedPullRequests(state.searchedPullRequests.filter(query.matches), in: &state)
		state.isSearchingPullRequests = true
		state.pullRequestSearchError = nil

		return .run { [path = state.repositoryPath, clock, gitClient, pullRequestClient] send in
			if debounce {
				try await clock.sleep(for: Self.pullRequestSearchDebounce)
			}
			// The listing reports a missing or unsupported origin.
			guard let remote = await gitClient.getOriginRemote(at: path) else {
				await send(.pullRequestSearchLoaded(filter: filter, []))
				return
			}
			do {
				let found = try await pullRequestClient.searchOpen(remote: remote, query: query)
				await send(.pullRequestSearchLoaded(filter: filter, found))
			}
			catch is CancellationError {}
			catch {
				await send(.pullRequestSearchFailed(
					filter: filter,
					Self.pullRequestErrorMessage(for: error, host: remote.host, searching: true)
				))
			}
		}
		.cancellable(id: CancelID.pullRequestSearch, cancelInFlight: true)
	}

	/// Replaces the search hits, keeping a pick that is not listed.
	private func setSearchedPullRequests(_ found: [OpenPullRequest], in state: inout State) {
		var found = found
		if let picked = state.selectedPullRequest,
		   !state.pullRequests.contains(where: { $0.number == picked.number }),
		   !found.contains(where: { $0.number == picked.number }) {
			found.append(picked)
		}
		state.searchedPullRequests = found
	}

	private func resetDialog(_ state: inout State) {
		state.branchName = ""
		state.branchSearchText = ""
		state.availableBranches = []
		state.tickets = []
		state.ticketSearchError = nil
		state.isSearchingTickets = false
		state.selectedTicketId = nil
		state.pullRequests = []
		state.pullRequestFilter = ""
		state.pullRequestError = nil
		state.searchedPullRequests = []
		state.isSearchingPullRequests = false
		state.pullRequestSearchError = nil
		state.isLoadingPullRequests = false
		state.selectedPullRequestNumber = nil
		state.localWorktrees = []
		state.claudePrompt = ""
		state.newTicket = NewTicketFormReducer.State(repositoryPath: state.repositoryPath)
	}

	/// Creates the worktree for `request` and copies the group's files into it.
	private static func createWorktree(
		_ request: CreationRequest,
		repositoryPath path: String,
		worktreeBasePath: String,
		copyPatterns: [String]
	) async throws -> (URL, WorktreeFileCopier.Result?) {
		let worktreeURL = if let fork = request.fork {
			try await GitWorktreeCreator.createWorktree(
				fetching: fork.headRef,
				branchCandidates: fork.branchCandidates,
				repositoryPath: path,
				worktreeBasePath: worktreeBasePath
			)
		}
		else {
			try await GitWorktreeCreator.createWorktree(
				branchName: request.branchName,
				baseBranch: request.baseBranch,
				repositoryPath: path,
				createNewBranch: request.createNewBranch,
				startFromOrigin: request.startFromOrigin,
				worktreeBasePath: worktreeBasePath
			)
		}
		let copyResult: WorktreeFileCopier.Result? = copyPatterns.isEmpty
			? nil
			: await WorktreeFileCopier.copy(patterns: copyPatterns, from: URL(fileURLWithPath: path), to: worktreeURL)
		return (worktreeURL, copyResult)
	}

	/// Files the New Ticket tab's ticket, then makes the worktree on a branch named after it, and
	/// only then moves the ticket to In Progress, so a failed worktree leaves the ticket Open.
	/// A worktree that fails after the ticket was filed says which ticket, so retrying from the
	/// Ticket tab does not file a second one.
	private func createTicketAndWorktree(_ state: inout State) -> Effect<Action> {
		guard let issue = state.newTicket.issue, let project = state.newTicket.selectedProject else {
			return .none
		}
		state.showCreateDialog = false
		state.isCreating = true
		@Shared(.youtrackAuthToken)
		var authToken = ""

		return .run { [
			issue,
			project,
			authToken = authToken.trimmingCharacters(in: .whitespacesAndNewlines),
			baseURL = state.youtrackBaseURL,
			template = state.ticketBranchNameTemplate,
			baseBranch = state.selectedBaseBranch,
			startFromOrigin = state.startsFromOrigin,
			moveToInProgress = state.newTicket.moveToInProgress,
			fieldValuesOnceInProgress = state.newTicket.fieldValuesOnceInProgress,
			followUp = state.followUp,
			claudePrompt = state.claudePrompt.trimmingCharacters(in: .whitespacesAndNewlines),
			path = state.repositoryPath,
			worktreeBasePath = state.worktreeBasePath,
			copyPatterns = state.groupSettings[state.repositoryPath]?.worktreeCopyPaths ?? [],
			youTrackClient
		] send in
			let ticket: YouTrackIssueSummary
			do {
				ticket = try await youTrackClient.createIssue(issue: issue, baseURL: baseURL, authToken: authToken)
			}
			catch {
				await send(.didFailWithError(Self.newTicketErrorMessage(for: error, project: project)))
				return
			}
			// Right after filing, so a field the worktree step outlives is still set.
			var warnings = await Self.applyFieldValues(
				issue.fieldValues,
				ticketId: ticket.id,
				baseURL: baseURL,
				authToken: authToken,
				youTrackClient: youTrackClient
			)

			let request = CreationRequest(
				branchName: GitBranchNameSanitizer.sanitize(
					BranchNameFormatter.branchName(ticketId: ticket.id, summary: ticket.summary, template: template)
				),
				baseBranch: baseBranch,
				createNewBranch: true,
				startFromOrigin: startFromOrigin
			)
			let worktreeURL: URL
			let copyResult: WorktreeFileCopier.Result?
			do {
				(worktreeURL, copyResult) = try await Self.createWorktree(
					request,
					repositoryPath: path,
					worktreeBasePath: worktreeBasePath,
					copyPatterns: copyPatterns
				)
			}
			catch {
				await send(.didFailWithError(
					"Created \(ticket.id), but the worktree failed: \(error.localizedDescription)\n\n"
						+ "Pick \(ticket.id) on the Ticket tab to try again."
				))
				return
			}

			if moveToInProgress {
				if let warning = await Self.moveToInProgress(
					ticketId: ticket.id,
					baseURL: baseURL,
					authToken: authToken,
					youTrackClient: youTrackClient
				) {
					warnings.append(warning)
					warnings += fieldValuesOnceInProgress.map {
						"\(ticket.id)'s \($0.field) was not set: the ticket shows it only once it is In Progress."
					}
				}
				else {
					// Fields the ticket shows only from In Progress on exist only now.
					warnings += await Self.applyFieldValues(
						fieldValuesOnceInProgress,
						ticketId: ticket.id,
						baseURL: baseURL,
						authToken: authToken,
						youTrackClient: youTrackClient
					)
				}
			}
			let prompt = claudePrompt.isEmpty ? Self.claudePrompt(for: ticket, baseURL: baseURL) : claudePrompt
			await send(.didCreateSuccessfully(
				copyResult: copyResult,
				warnings: warnings,
				worktreePath: worktreeURL.path,
				launch: Self.launch(for: followUp, claudePrompt: prompt)
			))
		}
	}

	/// Sets the new ticket's picked field values.
	/// - Returns: a line per field that could not be set.
	static func applyFieldValues(
		_ values: [YouTrackFieldValue],
		ticketId: String,
		baseURL: String,
		authToken: String,
		youTrackClient: YouTrackClient
	) async -> [String] {
		guard !values.isEmpty else {
			return []
		}
		do {
			let failures = try await youTrackClient.applyFieldValues(
				values: values,
				to: ticketId,
				baseURL: baseURL,
				authToken: authToken
			)
			return failures.map { "\(ticketId)'s \($0)" }
		}
		catch {
			return ["\(ticketId)'s fields were not set: \(NewTicketFormReducer.errorMessage(for: error, doing: "read them"))"]
		}
	}

	/// Applies the State transition YouTrack presents as In Progress.
	/// - Returns: why it could not, or nil once it has.
	static func moveToInProgress(
		ticketId: String,
		baseURL: String,
		authToken: String,
		youTrackClient: YouTrackClient
	) async -> String? {
		let failure = "\(ticketId) was not moved to In Progress"
		do {
			let details = try await youTrackClient.fetchIssueDetails(for: ticketId, baseURL: baseURL, authToken: authToken)
			guard let fieldId = details.stateFieldId,
			      let transition = details.stateTransitions.first(where: {
			      	TicketState(rawValue: $0.presentation) == .inProgress
			      })
			else {
				return "\(failure): YouTrack offers no such transition from its state."
			}
			try await youTrackClient.applyStateEvent(ticketId, fieldId, transition.eventId, baseURL, authToken)
			return nil
		}
		catch {
			return "\(failure): \(error.localizedDescription)"
		}
	}

	static func launch(for followUp: WorktreeCreationFollowUp, claudePrompt: String) -> WorktreeTerminalLaunch? {
		switch followUp {
		case .nothing: nil
		case .openTerminal: .terminal
		case .runClaude: .command(ClaudeCommand.make(prompt: claudePrompt))
		}
	}

	static func claudePrompt(for ticket: YouTrackIssueSummary, baseURL: String) -> String {
		let link = YouTrackURLBuilder.issueURL(baseURL: baseURL, ticketId: ticket.id).map { " (\($0))" } ?? ""
		return "Work on YouTrack ticket \(ticket.id): \(ticket.summary)\(link)"
	}

	static func claudePrompt(for pullRequest: OpenPullRequest) -> String {
		"Continue work on \(pullRequest.provider == .gitlab ? "MR" : "PR") \(pullRequest.reference): "
			+ "\(pullRequest.title) (\(pullRequest.url))"
	}

	static func ticketErrorMessage(for error: Error) -> String {
		switch error {
		case YouTrackServiceError.missingToken:
			"Add a YouTrack token in Settings to search tickets."
		case YouTrackServiceError.httpFailure(statusCode: 400):
			"YouTrack could not read that query."
		case YouTrackServiceError.httpFailure(statusCode: 401),
		     YouTrackServiceError.httpFailure(statusCode: 403):
			"YouTrack rejected the token — check it in Settings."
		case let YouTrackServiceError.httpFailure(statusCode):
			"YouTrack search failed: HTTP \(statusCode)"
		default:
			"YouTrack search failed: \(error.localizedDescription)"
		}
	}

	static func newTicketErrorMessage(for error: Error, project: YouTrackProject) -> String {
		switch error {
		case YouTrackServiceError.httpFailure(statusCode: 403):
			"The YouTrack token may not create tickets in \(project.shortName)."
		case YouTrackServiceError.httpFailure(statusCode: 400):
			"YouTrack refused the ticket — a required field of \(project.shortName) may be missing."
		default:
			NewTicketFormReducer.errorMessage(for: error, doing: "create the ticket")
		}
	}

	/// `searching`: the message is about the filter's search rather than the listing.
	static func pullRequestErrorMessage(for error: Error, host: String, searching: Bool = false) -> String {
		let provider = host.lowercased() == "gitlab.com" ? "GitLab" : "GitHub"
		let failed = "\(provider) \(searching ? "search" : "request") failed"
		switch error {
		case GitHostingError.missingToken:
			return "Add a \(provider) token in Settings to \(searching ? "search" : "list") open \(provider == "GitLab" ? "MRs" : "PRs")."
		case let GitHostingError.unauthenticated(reason?):
			return "The \(provider) token can't access this repository: \(reason)"
		case GitHostingError.httpFailure(statusCode: 401),
		     GitHostingError.unauthenticated:
			return "The \(provider) token can't access this repository — check it in Settings."
		case let GitHostingError.httpFailure(statusCode):
			return "\(failed): HTTP \(statusCode)"
		default:
			return "\(failed): \(error.localizedDescription)"
		}
	}
}
