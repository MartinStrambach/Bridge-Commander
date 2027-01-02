import ActionButtons
import AppSettings
import ComposableArchitecture
import CreateWorktreeFeature
import GitActionsMenu
import GitCore
import GitGraphFeature
import PullRequestMenu
import StagingFeature
import ToolsIntegration
import WorktreeRemovalFeature
import YouTrackMenu

extension RepositoryRowReducer {
	@ObservableState
	struct State: Equatable, Identifiable {
		let id: String
		let path: String
		/// The repository the row's group is for: the row's own path, or for a worktree the one it
		/// belongs to. Nil only for a row built outside a group.
		let repositoryPath: String?
		var ticketId: String?

		var name: String
		var isWorktree: Bool
		/// Nil when HEAD is detached (`detachedHead` then names the commit) or not read yet.
		var branchName: String?
		/// The commit a detached HEAD points at, from the last status read.
		var detachedHead: String?

		/// The commit HEAD points at, from the last status read; nil until one succeeds.
		var headCommit: String?

		var unstagedChangesCount: Int
		var stagedChangesCount: Int

		var unpushedCommitCount: Int
		var commitsBehindCount: Int
		var hasRemoteBranch: Bool
		/// Why the last PR/MR fetch failed, as row-tooltip text. Nil while fetches
		/// succeed — including a confirmed "no PR" — so the warning self-clears.
		var prFetchError: String?
		var androidCR: CodeReviewState?
		var iosCR: CodeReviewState?
		var androidReviewerName: String?
		var iosReviewerName: String?
		var ticketState: TicketState?

		var xcodeButton: XcodeProjectButtonReducer.State
		var tuistButton: TuistButtonReducer.State
		var xcodeGenButton: XcodeGenButtonReducer.State
		var terminalButton: TerminalButtonReducer.State
		var claudeCodeButton: ClaudeCodeButtonReducer.State
		var androidStudioButton: AndroidStudioButtonReducer.State
		var ticketButton: TicketButtonReducer.State?
		/// Nil until a YouTrack fetch reports a state-machine State field with reachable
		/// transitions — there is nothing to offer otherwise, so the menu stays hidden.
		var youtrackButton: YouTrackButtonReducer.State?
		var webButton: WebButtonReducer.State?
		var shareButton: ShareButtonReducer.State
		var deleteWorktreeButton: DeleteWorktreeButtonReducer.State
		var createWorktreeButton: CreateWorktreeButtonReducer.State
		var gitActionsMenu: GitActionsMenuReducer.State
		/// Holds the branch's PR/MR; `RepositoryRowPullRequest.swift` has what the row shows of it.
		var pullRequestMenu: PullRequestMenuReducer.State

		var isLoaded = false
		/// A status fetch for `onAppear`/`refresh` is under way. A change on disk cancels it and
		/// fetches again, and that fetch must then still do what the refresh would have.
		var isRefreshingStatus = false
		/// What to start Claude on once the status fetch under way lands
		/// (`readFolder(beforeStarting:in:)`). Here so that a fetch replacing that one still does it.
		var fixAwaitingStatus: DueFix?
		/// The last `git status` failed, so what the row says of the folder is from an earlier one.
		var isStatusOutdated = false
		/// The stash moved in the same change on disk as something `git status` must read. The stash
		/// menu is keyed on the branch, which that read may change, so it is checked once the read
		/// lands rather than alongside it under the branch the row knew before.
		var isStashCheckPending = false

		/// The group's settings. `apply(_:)` is the only way to change them, because the ticket and
		/// the row's buttons are made from them.
		private(set) var settings: RepoGroupSettings

		@Presents
		var repositoryDetail: RepositoryDetail.State?

		@Presents
		var gitGraph: GitGraphReducer.State?

		/// Git finds no worktree at `path` any more (`ScannedRepository.isFolderMissing`). Kept on the
		/// delete button, whose confirmation says so too.
		var isFolderMissing: Bool {
			get { deleteWorktreeButton.isFolderMissing }
			set { deleteWorktreeButton.isFolderMissing = newValue }
		}

		var formattedBranchName: String {
			@Shared(.branchNameRegex)
			var regex = "[a-zA-Z]+-\\d+[_/]"

			guard let branchName else {
				return name
			}

			return BranchNameFormatter.format(branchName, ticketId: ticketId, branchNameRegex: regex)
		}

		/// The group builds a macOS app and no iOS one: Run starts it on this Mac, from the terminal
		/// toolbar rather than the simulator pane.
		var isMacOnly: Bool {
			settings.supportsMacOS && !settings.supportsIOS
		}

		/// A ticket was extracted but the group has no YouTrack URL, so the integration this row
		/// is configured for silently does nothing — surface that where the ticket button would be.
		var showsMissingYouTrackURLWarning: Bool {
			ticketId != nil && YouTrackURLBuilder.normalizedBase(settings.youtrackBaseURL).isEmpty
		}

		init(
			path: String,
			name: String,
			branchName: String?,
			isWorktree: Bool = false,
			repositoryPath: String? = nil,
			isFolderMissing: Bool = false,
			settings: RepoGroupSettings = RepoGroupSettings()
		) {
			self.id = path
			self.path = path
			self.repositoryPath = repositoryPath
			self.name = name
			self.isWorktree = isWorktree

			self.branchName = branchName

			self.settings = settings
			self.unstagedChangesCount = 0
			self.stagedChangesCount = 0

			self.unpushedCommitCount = 0
			self.commitsBehindCount = 0
			self.hasRemoteBranch = true

			self.xcodeButton = .init(repositoryPath: path, iosSubfolderPath: settings.iosSubfolderPath)
			self.tuistButton = .init(repositoryPath: path, iosSubfolderPath: settings.iosSubfolderPath)
			self.xcodeGenButton = .init(repositoryPath: path, iosSubfolderPath: settings.iosSubfolderPath)
			self.terminalButton = .init(repositoryPath: path)
			self.claudeCodeButton = .init(repositoryPath: path)
			self.androidStudioButton = .init(repositoryPath: path)
			self.shareButton = .init(branchName: branchName ?? name, ticketURL: "")
			self.deleteWorktreeButton = .init(
				name: branchName ?? name,
				path: path,
				defaultBranch: settings.defaultBranch,
				repositoryPath: repositoryPath,
				isFolderMissing: isFolderMissing
			)
			self.createWorktreeButton = .init(repositoryPath: path)
			// `branchName ?? name`, not `name`: the menu's stash lookup keys off the branch,
			// and the repository name is only a stand-in until the status fetch lands.
			self.gitActionsMenu = .init(
				repositoryPath: path,
				currentBranch: branchName ?? name,
				defaultBranch: settings.defaultBranch
			)
			self.pullRequestMenu = .init(
				path: path,
				repositoryPath: repositoryPath ?? path,
				checkout: .init(branch: branchName, isFolderMissing: isFolderMissing)
			)
			apply(settings)
		}

		/// Takes the group's settings over, to the buttons that work from them as well. The
		/// initializer ends with it, so a new row and one whose settings changed come out the same.
		mutating func apply(_ settings: RepoGroupSettings) {
			self.settings = settings
			updateTicket()

			let xcodeFilePreference = XcodeFilePreference(settings.xcodeFilePreference)
			xcodeButton.iosSubfolderPath = settings.iosSubfolderPath
			xcodeButton.xcodeFilePreference = xcodeFilePreference
			tuistButton.iosSubfolderPath = settings.iosSubfolderPath
			xcodeGenButton.iosSubfolderPath = settings.iosSubfolderPath
			xcodeGenButton.xcodeFilePreference = xcodeFilePreference

			let mobileSubfolderPath = settings.effectiveMobileSubfolderPath
			terminalButton.mobileSubfolderPath = mobileSubfolderPath
			claudeCodeButton.mobileSubfolderPath = mobileSubfolderPath
			androidStudioButton.mobileSubfolderPath = mobileSubfolderPath

			webButton = settings.supportsWeb && !settings.webIndexPath.isEmpty
				? .init(repositoryPath: path, webIndexPath: settings.webIndexPath)
				: nil
			gitActionsMenu.setDefaultBranch(settings.defaultBranch)
			deleteWorktreeButton.defaultBranch = settings.defaultBranch
		}

		/// Reads the ticket out of the branch name (the folder's while HEAD is detached), for the
		/// ticket button and the share text too. Without a YouTrack URL there is a ticket but no button.
		mutating func updateTicket() {
			ticketId = settings.ticketIdRegex.isEmpty
				? nil
				: GitBranchDetector.extractTicketId(from: branchName ?? name, pattern: settings.ticketIdRegex)
			ticketButton = ticketId.flatMap { id in
				YouTrackURLBuilder.issueURL(baseURL: settings.youtrackBaseURL, ticketId: id)
					.map { TicketButtonReducer.State(ticketId: id, ticketURL: $0) }
			}
			shareButton.updateTicketURL(ticketButton?.ticketURL ?? "")
		}
	}
}
