import AppSettings
import AppUI
import ComposableArchitecture
import Foundation
import GitHosting
import KeychainStorage
import ToolsIntegration

/// Outcome of a "Test Connection" run against a hosting provider token.
public enum TokenTestState: Equatable, Sendable {
	case idle
	case testing
	case success(username: String)
	/// A passed check that says more than whose token it is (an owner's token: which owner it
	/// found), as a full sentence.
	case verified(message: String)
	case failure(message: String)
}

@Reducer
public struct SettingsReducer {
	@ObservableState
	public struct State: Equatable {
		@Shared(.youtrackAuthToken)
		public var youtrackAuthToken = ""

		@Shared(.githubToken)
		public var githubToken = ""

		@Shared(.gitlabToken)
		public var gitlabToken = ""

		@Shared(.githubOwnerTokens)
		public var githubOwnerTokens = GitHubOwnerTokens()

		@Shared(.periodicRefreshInterval)
		public var periodicRefreshInterval = PeriodicRefreshInterval.fiveMinutes

		@Shared(.groupSettings)
		public var groupSettings: [String: RepoGroupSettings] = [:]

		@Shared(.trackedRepoPaths)
		public var trackedRepoPaths: [String] = []

		@Shared(.branchNameRegex)
		public var branchNameRegex = "[a-zA-Z]+-\\d+[_/]"

		@Shared(.ticketBranchNameTemplate)
		public var ticketBranchNameTemplate = BranchNameFormatter.defaultTicketBranchTemplate

		@Shared(.openXcodeAfterGenerate)
		public var openXcodeAfterGenerate = true

		@Shared(.deleteDerivedDataOnWorktreeDelete)
		public var deleteDerivedDataOnWorktreeDelete = true

		@Shared(.activityLogIncludesReadOnlyGitCommands)
		public var activityLogIncludesReadOnlyGitCommands = false

		@Shared(.tuistCacheType)
		public var tuistCacheType = TuistCacheType.externalOnly

		@Shared(.terminalApp)
		public var terminalApp = TerminalApp.systemTerminal

		@Shared(.terminalOpeningBehavior)
		public var terminalOpeningBehavior = TerminalOpeningBehavior.newTab

		@Shared(.claudeCodeOpeningBehavior)
		public var claudeCodeOpeningBehavior = TerminalOpeningBehavior.newWindow

		@Shared(.pullRequestPrompts)
		public var pullRequestPrompts = PullRequestPrompts()

		@Shared(.pullRequestMenuItems)
		public var pullRequestMenuItems = PullRequestMenuItems()

		@Shared(.switchesToOpenBrowserTab)
		public var switchesToOpenBrowserTab = true

		@Shared(.fileOpenApplications)
		public var fileOpenApplications = FileOpenApplications()

		@Shared(.misePath)
		public var misePath = NSHomeDirectory() + "/.local/bin/mise"

		@Shared(.tuistRunMode)
		public var tuistRunMode = GeneratorRunMode.mise

		@Shared(.xcodeGenRunMode)
		public var xcodeGenRunMode = GeneratorRunMode.mise

		@Shared(.worktreeBasePath)
		public var worktreeBasePath = "../worktrees"

		/// Read only: what a group that has not picked its own dialog tab shows in its picker.
		@Shared(.defaultWorktreeSource)
		public var defaultWorktreeSource = WorktreeSource.branch

		@Shared(.terminalColorTheme)
		public var terminalColorTheme = TerminalThemeSelection.builtIn(.basicDark)

		@Shared(.terminalProfiles)
		public var terminalProfiles: [TerminalProfile] = []

		@Shared(.terminalCopyOnSelect)
		public var terminalCopyOnSelect = false

		@Shared(.terminalMouseReporting)
		public var terminalMouseReporting = true

		@Shared(.terminalReadsImageFiles)
		public var terminalReadsImageFiles = false

		@Shared(.terminalStartupCommand)
		public var terminalStartupCommand = ""

		@Shared(.terminalStartupCommandInNewTabs)
		public var terminalStartupCommandInNewTabs = false

		@Shared(.terminalNotifications)
		public var terminalNotifications = true

		@Shared(.terminalNotificationSource)
		public var terminalNotificationSource = TerminalNotificationSource.default

		@Shared(.automaticTabCloseDelay)
		public var automaticTabCloseDelay = AutomaticTabCloseDelay.default

		@Shared(.terminalFontSize)
		public var terminalFontSize = TerminalFontSize.default

		@Shared(.terminalFontName)
		public var terminalFontName = TerminalFontFamily.systemDefault

		@Shared(.uiFontSize)
		public var uiFontSize = UIFontSize.default

		@Shared(.repositoryRowLayout)
		public var repositoryRowLayout = RepositoryRowLayout.default

		public var youtrackTokenTest = TokenTestState.idle
		public var githubTokenTest = TokenTestState.idle
		public var gitlabTokenTest = TokenTestState.idle
		/// The verdicts of the GitHub owner tokens that were tested, by owner as listed.
		public var githubOwnerTokenTests: [String: TokenTestState] = [:]
		/// Nothing may change a token meanwhile: macOS can be asking the user about the Keychain, and
		/// an edit would wait for the answer on the main thread and then replace what was read.
		public var isRetryingTokenStorage = false

		/// Xcode's DerivedData, measured on request: a large folder takes a while to size.
		public var derivedDataUsage: DerivedDataUsage?
		public var isMeasuringDerivedData = false
		/// The kind whose folders are being deleted, while that runs.
		public var deletingDerivedDataKind: DerivedDataUsage.Kind?

		/// The settings file being exported; non-nil while the save panel is up.
		public var exportedSettings: SettingsBackupDocument?

		@Presents
		public var alert: AlertState<Action.Alert>?

		public init() {}
	}

	public enum Action {
		case setYouTrackToken(String)
		case setGitHubToken(String)
		case setGitLabToken(String)
		case clearGitHubToken
		case clearGitLabToken
		case testYouTrackTokenButtonTapped
		case testGitHubTokenButtonTapped
		case testGitLabTokenButtonTapped
		case youTrackTokenTestFinished(TokenTestState)
		case gitHubTokenTestFinished(TokenTestState)
		case gitLabTokenTestFinished(TokenTestState)
		case addGitHubOwner(String)
		case setGitHubOwnerToken(owner: String, token: String)
		case removeGitHubOwner(String)
		case testGitHubOwnerTokenButtonTapped(owner: String)
		case gitHubOwnerTokenTestFinished(owner: String, TokenTestState)
		case retryTokenStorageButtonTapped
		case tokenStorageRetried
		case setPeriodicRefreshInterval(PeriodicRefreshInterval)
		case setGroupSupportsIOS(groupId: String, value: Bool)
		case setGroupSupportsMacOS(groupId: String, value: Bool)
		case setGroupSupportsAndroid(groupId: String, value: Bool)
		case setGroupMobileSubfolderPath(groupId: String, path: String)
		case setGroupIOSSubfolderPath(groupId: String, path: String)
		case setGroupSupportsTuist(groupId: String, value: Bool)
		case setGroupSupportsXcodeGen(groupId: String, value: Bool)
		case setGroupTicketIdRegex(groupId: String, regex: String)
		case setGroupXcodeFilePreference(groupId: String, preference: RepoGroupSettings.XcodeFile)
		case setGroupWorktreeCopyPaths(groupId: String, value: [String])
		case setGroupSupportsWeb(groupId: String, value: Bool)
		case setGroupWebIndexPath(groupId: String, path: String)
		case setGroupDefaultBranch(groupId: String, value: String)
		case setGroupYouTrackBaseURL(groupId: String, value: String)
		case setGroupTerminalStartupCommand(groupId: String, value: String)
		case setGroupSkipGlobalTerminalStartupCommand(groupId: String, value: Bool)
		case setGroupDefaultWorktreeSource(groupId: String, source: WorktreeSource)
		case setBranchNameRegex(String)
		case setTicketBranchNameTemplate(String)
		case setOpenXcodeAfterGenerate(Bool)
		case setDeleteDerivedDataOnWorktreeDelete(Bool)
		case measureDerivedDataButtonTapped
		case derivedDataUsageUpdated(DerivedDataUsage)
		case derivedDataMeasurementFinished
		case deleteDerivedDataButtonTapped(DerivedDataUsage.Kind)
		case derivedDataDeletionFinished(DerivedDataDeletion)
		case setActivityLogIncludesReadOnlyGitCommands(Bool)
		case setTuistCacheType(TuistCacheType)
		case setTerminalApp(TerminalApp)
		case setTerminalOpeningBehavior(TerminalOpeningBehavior)
		case setClaudeCodeOpeningBehavior(TerminalOpeningBehavior)
		case setPullRequestPrompt(PullRequestPrompts.Kind, String)
		case resetPullRequestPromptButtonTapped(PullRequestPrompts.Kind)
		case setPullRequestMenuEntryShown(PullRequestMenuItems.DefaultEntry, Bool)
		case addPullRequestCommandButtonTapped
		case setPullRequestCommandTitle(PullRequestCommand.ID, String)
		case setPullRequestCommandPrompt(PullRequestCommand.ID, String)
		/// With "and" to the alternative at that place, or with "or" as one of its own.
		case addPullRequestCommandTrigger(PullRequestCommand.ID, PullRequestTrigger, toAlternativeAt: Int?)
		case removePullRequestCommandTrigger(PullRequestCommand.ID, PullRequestTrigger, fromAlternativeAt: Int)
		case movePullRequestCommandButtonTapped(PullRequestCommand.ID, PullRequestMenuItems.MoveDirection)
		case removePullRequestCommandButtonTapped(PullRequestCommand.ID)
		case setSwitchesToOpenBrowserTab(Bool)
		case fileOpenApplicationSelected(fileType: String, application: URL)
		case removeFileOpenApplicationButtonTapped(fileType: String)
		case setWorktreeBasePath(String)
		case setMisePath(String)
		case setTuistRunMode(GeneratorRunMode)
		case setXcodeGenRunMode(GeneratorRunMode)
		case setTerminalColorTheme(TerminalThemeSelection)
		case setTerminalCopyOnSelect(Bool)
		case setTerminalMouseReporting(Bool)
		case setTerminalReadsImageFiles(Bool)
		case setTerminalStartupCommand(String)
		case setTerminalStartupCommandInNewTabs(Bool)
		case setTerminalNotifications(Bool)
		case setTerminalNotificationSource(TerminalNotificationSource)
		case setAutomaticTabCloseDelay(AutomaticTabCloseDelay)
		case setTerminalFontSize(Double)
		case setTerminalFontName(String)
		case setUIFontSize(Double)
		case setRowToolButtonSize(RepositoryRowLayout.ToolButtonSize)
		case setRowStacksMenus(Bool)
		case setRowItemPlacement(RepositoryRowItem, RepositoryRowItemPlacement)
		case moveRowItems(RepositoryRowItem.Zone, fromOffsets: IndexSet, toOffset: Int)
		case resetRowLayoutButtonTapped
		case importFromTerminalAppButtonTapped
		case profileFilesSelected([URL])
		case profilesImported([TerminalProfile])
		case profileImportFailed(message: String)
		case deleteProfileButtonTapped(name: String)
		case exportSettingsButtonTapped
		case settingsExportDismissed
		case settingsExportFailed(message: String)
		case settingsFileSelected(URL)
		case settingsFileLoaded(SettingsBackup, skippedRepositoryPaths: [String])
		case settingsImportFailed(message: String)
		case clearTokenButtonTapped
		case alert(PresentationAction<Alert>)

		@CasePathable
		public enum Alert: Equatable {
			case confirmClearToken
			case confirmDeleteDerivedData(DerivedDataUsage.Kind)
			case confirmRemovePullRequestCommand(PullRequestCommand.ID)
			case exportSettings(includingTokens: Bool)
			case confirmImportSettings(SettingsBackup)
		}
	}

	@Dependency(TokenVerificationClient.self)
	private var tokenVerification

	@Dependency(YouTrackClient.self)
	private var youtrack

	@Dependency(TerminalProfileImportClient.self)
	private var profileImport

	@Dependency(DerivedDataUsageClient.self)
	private var derivedDataUsageClient

	@Dependency(SettingsBackupClient.self)
	private var settingsBackup

	@Dependency(\.date.now)
	private var now

	@Dependency(\.uuid)
	private var uuid

	/// One per provider. Every action that resets a verdict to `.idle` also cancels its test:
	/// `.idle` re-enables the Test button, and a run still in flight would otherwise land its
	/// verdict on a token or URL it was never run against.
	private enum CancelID: Hashable {
		case youTrackTest
		case gitHubTest
		case gitLabTest
		case gitHubOwnerTest(owner: String)
		case derivedDataMeasurement
		case tokenStorageRetry
	}

	public init() {}

	/// Drops every token verdict and stops the tests still running, for changes that can touch any
	/// token. An owner has an entry for as long as its test runs, so the entries name them all.
	private static func resetTokenTests(in state: inout State) -> Effect<Action> {
		let ownerTests = state.githubOwnerTokenTests.keys.map {
			Effect<Action>.cancel(id: CancelID.gitHubOwnerTest(owner: $0))
		}
		state.youtrackTokenTest = .idle
		state.githubTokenTest = .idle
		state.gitlabTokenTest = .idle
		state.githubOwnerTokenTests = [:]
		return .merge(
			[
				.cancel(id: CancelID.youTrackTest),
				.cancel(id: CancelID.gitHubTest),
				.cancel(id: CancelID.gitLabTest),
			] + ownerTests
		)
	}

	/// Adds imported profiles to the stored list, replacing any with the same name.
	///
	/// Replacing rather than uniquifying is what makes re-importing after an edit in Terminal.app
	/// behave: the name is the profile's identity on both sides, so "Solarized Dark" imported
	/// twice is one updated profile, not "Solarized Dark" and "Solarized Dark 2".
	static func merge(_ imported: [TerminalProfile], into existing: [TerminalProfile]) -> [TerminalProfile] {
		var merged = existing
		for profile in imported {
			if let index = merged.firstIndex(where: { $0.name == profile.name }) {
				merged[index] = profile
			}
			else {
				merged.append(profile)
			}
		}
		return merged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	/// Adopts an imported profile's font when that profile is picked as the terminal's theme.
	///
	/// A font is part of a profile in Terminal.app, so selecting one here brings its typeface
	/// along with its colors — which does mean a theme switch overwrites a font chosen by hand in
	/// this pane, the same way it overwrites the colors.
	///
	/// The size applies whenever the profile carries one, because any point size is renderable.
	/// The family only applies when it still resolves: several of Terminal's profiles name faces
	/// bundled inside Terminal.app that `NSFont(name:size:)` cannot find, and storing one would
	/// silently drop the terminal onto the system face — worse than leaving the current typeface
	/// alone, and invisible in the font picker, which only lists installed families.
	static func adoptProfileFont(for selection: TerminalThemeSelection, in state: inout State) {
		guard
			case let .imported(name) = selection,
			let font = state.terminalProfiles.first(where: { $0.name == name })?.font
		else { return }

		state.$terminalFontSize.withLock { $0 = TerminalFontSize.clamped(font.size) }
		guard font.isAvailable else { return }
		state.$terminalFontName.withLock { $0 = font.name }
	}

	/// Encodes the current settings for the save panel, or reports why it could not.
	private func exportSettings(includingTokens: Bool, state: inout State) -> Effect<Action> {
		let exportedAt = now
		do {
			let backup = SettingsBackup(state: state, includesTokens: includingTokens, exportedAt: exportedAt)
			state.exportedSettings = try SettingsBackupDocument(
				data: backup.encoded(),
				filename: SettingsBackup.defaultFilename(exportedAt: exportedAt)
			)
			return .none
		}
		catch {
			return .send(.settingsExportFailed(message: error.localizedDescription))
		}
	}

	/// Asks whether tokens go in the file, and names those that cannot. With none that can, there is
	/// nothing to include, but going straight to the save panel would hide that they are missing.
	static func exportTokensAlert(for state: State) -> AlertState<Action.Alert> {
		var paragraphs: [String] = []
		if state.hasTokens {
			paragraphs.append(
				"The settings file is plain text. With tokens included, anyone who can read it can use your YouTrack, GitHub and GitLab accounts."
			)
		}
		let unreadable = state.unreadableTokenNames
		if !unreadable.isEmpty {
			paragraphs.append(
				"Left out, because the Keychain could not be read: \(unreadable.joined(separator: ", ")). Settings ▸ Accounts says why and can try again."
			)
		}
		return AlertState {
			TextState(state.hasTokens ? "Include Access Tokens?" : "Access Tokens Cannot Be Exported")
		} actions: {
			ButtonState(action: .exportSettings(includingTokens: false)) {
				TextState("Export Without Tokens")
			}
			if state.hasTokens {
				ButtonState(action: .exportSettings(includingTokens: true)) {
					TextState("Include Tokens")
				}
			}
			ButtonState(role: .cancel) {
				TextState("Cancel")
			}
		} message: {
			TextState(paragraphs.joined(separator: "\n\n"))
		}
	}

	static func removePullRequestCommandAlert(_ command: PullRequestCommand) -> AlertState<Action.Alert> {
		AlertState {
			TextState(command.menuTitle.isEmpty ? "Remove This Command?" : "Remove “\(command.menuTitle)”?")
		} actions: {
			ButtonState(role: .destructive, action: .confirmRemovePullRequestCommand(command.id)) {
				TextState("Remove")
			}
			ButtonState(role: .cancel) {
				TextState("Cancel")
			}
		} message: {
			TextState("Its prompt is deleted with it.")
		}
	}

	static func importSettingsAlert(
		_ backup: SettingsBackup,
		skippedRepositoryPaths: [String],
		current state: State
	) -> AlertState<Action.Alert> {
		var message = "Settings in the file replace your current ones. Its repositories, repository groups, terminal profiles and pull request commands are added to yours."
		if backup.includesTokens {
			message += backup.githubOwnerTokens == nil
				? " Its access tokens replace yours."
				: " Its access tokens replace yours; GitHub tokens for other owners replace only those owners' tokens."
		}
		message += " Terminal settings apply to tabs opened afterwards."
		let commands = backup.commandsChanged(from: state)
		if !commands.isEmpty {
			message += "\n\nCommands and prompts it sets, which new terminal tabs, Tuist, XcodeGen or Claude will run:\n"
				+ commands.map { "• \($0)" }.joined(separator: "\n")
		}
		if !skippedRepositoryPaths.isEmpty {
			message += "\n\nNot on this Mac, so not added to your repositories:\n"
				+ skippedRepositoryPaths.map { "• \($0)" }.joined(separator: "\n")
		}
		if let exportedAt = backup.exportedAt {
			message += "\n\nExported \(exportedAt.formatted(date: .long, time: .shortened))."
		}
		return AlertState {
			TextState("Import Settings?")
		} actions: {
			ButtonState(action: .confirmImportSettings(backup)) {
				TextState("Import")
			}
			ButtonState(role: .cancel) {
				TextState("Cancel")
			}
		} message: {
			TextState(message)
		}
	}

	private func measureDerivedData(_ state: inout State) -> Effect<Action> {
		state.isMeasuringDerivedData = true
		return .run { [derivedDataUsageClient] send in
			for await usage in derivedDataUsageClient.measure() {
				await send(.derivedDataUsageUpdated(usage))
			}
			await send(.derivedDataMeasurementFinished)
		}
		.cancellable(id: CancelID.derivedDataMeasurement, cancelInFlight: true)
	}

	static func deleteDerivedDataAlert(kind: DerivedDataUsage.Kind, tally: DerivedDataUsage.Tally) -> AlertState<Action.Alert> {
		let folders = tally.folders == 1 ? "1 Folder" : "\(tally.folders) Folders"
		let (title, explanation) = switch kind {
		case .leftover:
			(
				"Delete \(folders) of DerivedData Leftovers?",
				"They hold only logs and resolved packages of projects Xcode no longer tracks."
			)
		default:
			(
				"Delete \(folders) of Orphaned DerivedData?",
				"Their projects no longer exist. If one comes back, Xcode builds it from scratch."
			)
		}
		return AlertState {
			TextState(title)
		} actions: {
			ButtonState(role: .destructive, action: .confirmDeleteDerivedData(kind)) {
				TextState("Delete")
			}
			ButtonState(role: .cancel) {
				TextState("Cancel")
			}
		} message: {
			TextState("\(explanation) This frees \(tally.bytes.formatted(.byteCount(style: .file))).")
		}
	}

	/// Runs a verification call and condenses its result into displayable state.
	private static func tokenTestOutcome(
		provider: PullRequestProvider,
		_ verify: @Sendable () async throws -> String
	) async -> TokenTestState {
		do {
			return try await .success(username: verify())
		}
		catch {
			return .failure(message: tokenTestFailureMessage(for: error, provider: provider))
		}
	}

	/// The YouTrack instances the token is used against: each tracked group's URL, once, in the
	/// order the groups are listed. The token is global but the URL is per group, so a test has to
	/// name an instance — and a token can work on one instance and not another.
	static func youTrackInstances(in state: State) -> [String] {
		var instances: [String] = []
		var seen = Set<String>()
		for groupId in state.trackedRepoPaths {
			let base = YouTrackURLBuilder.normalizedBase(state.groupSettings[groupId]?.youtrackBaseURL ?? "")
			if !base.isEmpty, seen.insert(base.lowercased()).inserted {
				instances.append(base)
			}
		}
		return instances
	}

	/// Folds the per-instance results into one verdict. Every line names its instance, so with
	/// several configured it is clear which one the token failed on.
	static func youTrackTokenTestOutcome(
		_ results: [(instance: String, result: Result<String, any Error>)]
	) -> TokenTestState {
		let logins = results.compactMap { try? $0.result.get() }
		if logins.count == results.count {
			return .success(username: zip(logins, results)
				.map { "\($0) on \(displayName(ofInstance: $1.instance))" }
				.joined(separator: ", "))
		}
		return .failure(message: results.map { instance, result in
			let outcome = switch result {
			case let .success(login): "authenticated as \(login)"
			case let .failure(error): youTrackTokenTestFailureMessage(for: error)
			}
			return "\(displayName(ofInstance: instance)): \(outcome)"
		}.joined(separator: "\n"))
	}

	/// The instance as a user recognizes it: its base URL without the scheme.
	private static func displayName(ofInstance base: String) -> String {
		base.replacing(/^https?:\/\//.ignoresCase(), with: "")
	}

	private static func youTrackTokenTestFailureMessage(for error: any Error) -> String {
		switch error {
		case YouTrackServiceError.httpFailure(statusCode: 401):
			"HTTP 401 — the token is invalid, revoked, or expired."

		case YouTrackServiceError.httpFailure(statusCode: 403):
			"HTTP 403 — the token lacks access; check that its scope includes YouTrack."

		// A wrong base URL tends to answer with a web page (200) or a 404, not with an auth error.
		case YouTrackServiceError.httpFailure(statusCode: 404),
		     YouTrackServiceError.unexpectedResponse:
			"no YouTrack API answered at this URL — check the group's YouTrack URL."

		case let YouTrackServiceError.httpFailure(statusCode):
			"HTTP \(statusCode)."

		case YouTrackServiceError.invalidURL:
			"the YouTrack URL is not a valid URL."

		default:
			error.localizedDescription
		}
	}

	/// Import errors carry their own wording; anything else falls back to the system message.
	static func importFailureMessage(_ error: Error) -> String {
		(error as? TerminalProfileImportError)?.errorDescription ?? error.localizedDescription
	}

	static func importSuccessMessage(_ profiles: [TerminalProfile]) -> String {
		let summary = profiles.count == 1
			? "Imported “\(profiles[0].name)”."
			: "Imported \(profiles.count) profiles."

		return ([summary] + [missingPaletteNote(profiles), unavailableFontNote(profiles)].compactMap(\.self))
			.joined(separator: " ")
	}

	/// Worth saying out loud: several of Apple's bundled profiles set only a text and background
	/// color, so picking one changes less than the user might expect.
	private static func missingPaletteNote(_ profiles: [TerminalProfile]) -> String? {
		let names = profiles.filter { $0.ansi == nil }.map(\.name)
		guard !names.isEmpty else { return nil }

		let quoted = names.map { "“\($0)”" }.formatted(.list(type: .and))
		let verb = names.count == 1 ? "defines" : "define"
		return "\(quoted) \(verb) no ANSI colors, so the default palette is used for those."
	}

	/// Reported here rather than left to be noticed at selection: Terminal's profiles routinely
	/// name faces bundled inside Terminal.app, which this app cannot load, and silently keeping
	/// the current typeface would otherwise look like the font simply was not imported.
	private static func unavailableFontNote(_ profiles: [TerminalProfile]) -> String? {
		let affected = profiles.compactMap { profile -> (profile: String, font: String)? in
			guard let font = profile.font, !font.isAvailable else { return nil }
			return (profile.name, font.name)
		}
		guard let first = affected.first else { return nil }

		guard affected.count == 1 else {
			let quoted = affected.map { "“\($0.profile)”" }.formatted(.list(type: .and))
			return "\(quoted) use fonts that are not installed, "
				+ "so selecting them keeps your current typeface."
		}
		return "“\(first.profile)” uses \(first.font), which is not installed, "
			+ "so selecting it keeps your current typeface."
	}

	/// Leads with the owner the check found, since that is what the row is about; whose token it is
	/// comes second, as for an organization's fine-grained token it is still a person.
	/// `isFineGrained`: only such a token has repositories selected for it, the usual reason one
	/// that passes still fails on a row.
	static func ownerTokenVerifiedMessage(_ verification: GitHubOwnerTokenVerification, isFineGrained: Bool) -> String {
		let found = verification.isOrganization
			? "Found the \(verification.owner) organization, and it accepts the token."
			: "Found the GitHub user \(verification.owner)."
		let selection = isFineGrained ? " A repository not selected for it still fails on its row." : ""
		return "\(found) The token belongs to \(verification.login).\(selection)"
	}

	static func ownerTokenTestFailureMessage(for error: Error, owner: String) -> String {
		switch error {
		case GitHostingError.ownerNotFound:
			"GitHub has no user or organization named \(owner). Use the first part of the repository's address, github.com/owner/repo."

		// The organization's own words: they name the policy and link the token's page.
		case let GitHostingError.unauthenticated(reason?):
			reason

		default:
			tokenTestFailureMessage(for: error, provider: .github)
		}
	}

	private static func tokenTestFailureMessage(for error: Error, provider: PullRequestProvider) -> String {
		switch error {
		case GitHostingError.missingToken:
			"Enter a token first."

		case GitHostingError.httpFailure(statusCode: 401):
			"HTTP 401 — the token is invalid, revoked, or expired."

		case GitHostingError.httpFailure(statusCode: 403):
			"HTTP 403 — the token lacks API access; check its scopes."

		case let GitHostingError.httpFailure(statusCode):
			"HTTP \(statusCode)."

		case let GitHostingError.unauthenticated(reason?):
			"\(provider == .gitlab ? "GitLab" : "GitHub") accepted the request but returned no user: \(reason)"

		case GitHostingError.unauthenticated where provider == .gitlab:
			"GitLab accepted the request but returned no user. Fine-grained tokens cannot use the GraphQL API this app relies on — use a personal, project, or group token with the read_api scope."

		case GitHostingError.unauthenticated:
			"GitHub accepted the request but returned no user — the token likely cannot call the GraphQL API; check its type and permissions."

		default:
			error.localizedDescription
		}
	}

	/// Whether the action edits a stored token.
	private static func editsToken(_ action: Action) -> Bool {
		switch action {
		case .setYouTrackToken, .setGitHubToken, .setGitLabToken, .clearGitHubToken, .clearGitLabToken,
		     .addGitHubOwner, .setGitHubOwnerToken, .removeGitHubOwner, .alert(.presented(.confirmClearToken)):
			true
		default:
			false
		}
	}

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			// The cards are disabled then, but a field losing its focus to that can still write.
			if state.isRetryingTokenStorage, Self.editsToken(action) {
				return .none
			}

			switch action {
			// Tokens are trimmed because a paste often carries a trailing newline, which
			// corrupts the Bearer header and makes every request fail with a silent 401.
			case let .setYouTrackToken(token):
				state.$youtrackAuthToken.withLock { $0 = token.trimmingCharacters(in: .whitespacesAndNewlines) }
				state.youtrackTokenTest = .idle
				return .cancel(id: CancelID.youTrackTest)

			case let .setGitHubToken(token):
				state.$githubToken.withLock { $0 = token.trimmingCharacters(in: .whitespacesAndNewlines) }
				// A verdict describes the token it was run against — a different token
				// must not inherit it.
				state.githubTokenTest = .idle
				return .cancel(id: CancelID.gitHubTest)

			case let .setGitLabToken(token):
				state.$gitlabToken.withLock { $0 = token.trimmingCharacters(in: .whitespacesAndNewlines) }
				state.gitlabTokenTest = .idle
				return .cancel(id: CancelID.gitLabTest)

			case .clearGitHubToken:
				state.$githubToken.withLock { $0 = "" }
				state.githubTokenTest = .idle
				return .cancel(id: CancelID.gitHubTest)

			case .clearGitLabToken:
				state.$gitlabToken.withLock { $0 = "" }
				state.gitlabTokenTest = .idle
				return .cancel(id: CancelID.gitLabTest)

			case .retryTokenStorageButtonTapped:
				state.isRetryingTokenStorage = true
				return .run { [
					youtrackAuthToken = state.$youtrackAuthToken,
					githubToken = state.$githubToken,
					githubOwnerTokens = state.$githubOwnerTokens,
					gitlabToken = state.$gitlabToken
				] send in
					await youtrackAuthToken.retryStorage()
					await githubToken.retryStorage()
					await githubOwnerTokens.retryStorage()
					await gitlabToken.retryStorage()
					await send(.tokenStorageRetried)
				}
				.cancellable(id: CancelID.tokenStorageRetry, cancelInFlight: true)

			case .tokenStorageRetried:
				state.isRetryingTokenStorage = false
				// The retry may have loaded other tokens than the verdicts are about.
				return Self.resetTokenTests(in: &state)

			case .testYouTrackTokenButtonTapped:
				guard !state.youtrackAuthToken.isEmpty else {
					state.youtrackTokenTest = .failure(message: "Enter a token first.")
					return .none
				}
				let instances = Self.youTrackInstances(in: state)
				guard !instances.isEmpty else {
					state.youtrackTokenTest = .failure(
						message: "Set a YouTrack URL on a repository group (Repository Groups below) to test against."
					)
					return .none
				}
				state.youtrackTokenTest = .testing
				return .run { [token = state.youtrackAuthToken, youtrack] send in
					let results = await withTaskGroup(of: (Int, Result<String, any Error>).self) { group in
						for (index, instance) in instances.enumerated() {
							group.addTask {
								do {
									return try await (index, .success(youtrack.verifyToken(instance, token)))
								}
								catch {
									return (index, .failure(error))
								}
							}
						}
						var results: [(Int, Result<String, any Error>)] = []
						for await result in group {
							results.append(result)
						}
						return results.sorted { $0.0 < $1.0 }.map { (instance: instances[$0.0], result: $0.1) }
					}
					await send(.youTrackTokenTestFinished(Self.youTrackTokenTestOutcome(results)))
				}
				.cancellable(id: CancelID.youTrackTest, cancelInFlight: true)

			case let .youTrackTokenTestFinished(outcome):
				state.youtrackTokenTest = outcome
				return .none

			case .testGitHubTokenButtonTapped:
				state.githubTokenTest = .testing
				return .run { [token = state.githubToken, tokenVerification] send in
					await send(.gitHubTokenTestFinished(Self.tokenTestOutcome(provider: .github) {
						try await tokenVerification.verifyGitHubToken(token)
					}))
				}
				.cancellable(id: CancelID.gitHubTest, cancelInFlight: true)

			case .testGitLabTokenButtonTapped:
				state.gitlabTokenTest = .testing
				return .run { [token = state.gitlabToken, tokenVerification] send in
					await send(.gitLabTokenTestFinished(Self.tokenTestOutcome(provider: .gitlab) {
						try await tokenVerification.verifyGitLabToken(token)
					}))
				}
				.cancellable(id: CancelID.gitLabTest, cancelInFlight: true)

			case let .gitHubTokenTestFinished(outcome):
				state.githubTokenTest = outcome
				return .none

			case let .gitLabTokenTestFinished(outcome):
				state.gitlabTokenTest = outcome
				return .none

			case let .addGitHubOwner(owner):
				state.$githubOwnerTokens.withLock { $0.add(owner) }
				return .none

			// Owner actions act on the owner as listed: the verdict and its cancel id are keyed by
			// that spelling, while the tokens match owners regardless of case.
			case let .setGitHubOwnerToken(owner, token):
				// An owner that is not listed is not added back: a field torn down with its row
				// can still write after the owner was removed.
				guard let owner = state.githubOwnerTokens.listedOwner(owner) else {
					return .none
				}
				state.$githubOwnerTokens.withLock { $0.setToken(token, forOwner: owner) }
				state.githubOwnerTokenTests[owner] = nil
				return .cancel(id: CancelID.gitHubOwnerTest(owner: owner))

			case let .removeGitHubOwner(owner):
				guard let owner = state.githubOwnerTokens.listedOwner(owner) else {
					return .none
				}
				state.$githubOwnerTokens.withLock { $0.remove(owner) }
				state.githubOwnerTokenTests[owner] = nil
				return .cancel(id: CancelID.gitHubOwnerTest(owner: owner))

			case let .testGitHubOwnerTokenButtonTapped(owner):
				guard let owner = state.githubOwnerTokens.listedOwner(owner) else {
					return .none
				}
				state.githubOwnerTokenTests[owner] = .testing
				let token = state.githubOwnerTokens.token(forOwner: owner) ?? ""
				return .run { [tokenVerification] send in
					let outcome: TokenTestState
					do {
						let verification = try await tokenVerification.verifyGitHubOwnerToken(token, owner)
						outcome = .verified(message: Self.ownerTokenVerifiedMessage(
							verification,
							isFineGrained: token.hasPrefix("github_pat_")
						))
					}
					catch {
						outcome = .failure(message: Self.ownerTokenTestFailureMessage(for: error, owner: owner))
					}
					await send(.gitHubOwnerTokenTestFinished(owner: owner, outcome))
				}
				.cancellable(id: CancelID.gitHubOwnerTest(owner: owner), cancelInFlight: true)

			case let .gitHubOwnerTokenTestFinished(owner, outcome):
				state.githubOwnerTokenTests[owner] = outcome
				return .none

			case let .setPeriodicRefreshInterval(interval):
				state.$periodicRefreshInterval.withLock { $0 = interval }
				return .none

			case let .setGroupSupportsIOS(groupId, value):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].supportsIOS = value }
				return .none

			case let .setGroupSupportsMacOS(groupId, value):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].supportsMacOS = value }
				return .none

			case let .setGroupSupportsAndroid(groupId, value):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].supportsAndroid = value }
				return .none

			case let .setGroupMobileSubfolderPath(groupId, path):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].mobileSubfolderPath = path }
				return .none

			case let .setGroupIOSSubfolderPath(groupId, path):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].iosSubfolderPath = path }
				return .none

			case let .setGroupSupportsTuist(groupId, value):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].supportsTuist = value }
				return .none

			case let .setGroupSupportsXcodeGen(groupId, value):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].supportsXcodeGen = value }
				return .none

			case let .setGroupTicketIdRegex(groupId, regex):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].ticketIdRegex = regex }
				return .none

			case let .setGroupXcodeFilePreference(groupId, preference):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].xcodeFilePreference = preference }
				return .none

			case let .setGroupWorktreeCopyPaths(groupId, value):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].worktreeCopyPaths = value }
				return .none

			case let .setGroupSupportsWeb(groupId, value):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].supportsWeb = value }
				return .none

			case let .setGroupWebIndexPath(groupId, path):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].webIndexPath = path }
				return .none

			case let .setGroupDefaultBranch(groupId, value):
				// Trim so a whitespace-only entry is stored as empty (= master/main fallback),
				// keeping every downstream consumer (resolver, merge, alerts) consistent.
				let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].defaultBranch = trimmed }
				return .none

			case let .setGroupYouTrackBaseURL(groupId, value):
				// Whitespace-trim only; trailing slashes and a pasted "/api" suffix are handled at
				// consumption by YouTrackURLBuilder — stripping "/" here would fight the
				// per-keystroke TextField binding (typing "https://" would collapse).
				let trimmedURL = value.trimmingCharacters(in: .whitespacesAndNewlines)
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].youtrackBaseURL = trimmedURL }
				// The verdict names the instances it ran against; a changed URL is a different one.
				state.youtrackTokenTest = .idle
				return .cancel(id: CancelID.youTrackTest)

			case let .setGroupTerminalStartupCommand(groupId, value):
				// Stored untrimmed: the TextField binding writes on every keystroke, and trimming
				// here would eat the space typed between words. Consumers trim.
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].terminalStartupCommand = value }
				return .none

			case let .setGroupDefaultWorktreeSource(groupId, source):
				state.$groupSettings.withLock { $0[groupId, default: RepoGroupSettings()].defaultWorktreeSource = source }
				return .none

			case let .setGroupSkipGlobalTerminalStartupCommand(groupId, value):
				state.$groupSettings.withLock {
					$0[groupId, default: RepoGroupSettings()].skipGlobalTerminalStartupCommand = value
				}
				return .none

			case let .setBranchNameRegex(regex):
				state.$branchNameRegex.withLock { $0 = regex }
				return .none

			case let .setTicketBranchNameTemplate(template):
				state.$ticketBranchNameTemplate.withLock { $0 = template }
				return .none

			case let .setOpenXcodeAfterGenerate(shouldOpen):
				state.$openXcodeAfterGenerate.withLock { $0 = shouldOpen }
				return .none

			case let .setDeleteDerivedDataOnWorktreeDelete(value):
				state.$deleteDerivedDataOnWorktreeDelete.withLock { $0 = value }
				return .none

			case .measureDerivedDataButtonTapped:
				return measureDerivedData(&state)

			case let .derivedDataUsageUpdated(usage):
				state.derivedDataUsage = usage
				return .none

			case .derivedDataMeasurementFinished:
				state.isMeasuringDerivedData = false
				return .none

			case let .deleteDerivedDataButtonTapped(kind):
				guard let tally = state.derivedDataUsage?[kind], tally.folders > 0 else {
					return .none
				}
				state.alert = Self.deleteDerivedDataAlert(kind: kind, tally: tally)
				return .none

			case let .alert(.presented(.confirmDeleteDerivedData(kind))):
				state.deletingDerivedDataKind = kind
				return .run { [derivedDataUsageClient] send in
					await send(.derivedDataDeletionFinished(derivedDataUsageClient.deleteFolders(kind)))
				}

			case let .derivedDataDeletionFinished(deletion):
				state.deletingDerivedDataKind = nil
				if !deletion.failures.isEmpty {
					state.alert = AlertState {
						TextState("Some Folders Were Not Deleted")
					} actions: {
						ButtonState(role: .cancel) {
							TextState("OK")
						}
					} message: {
						TextState(deletion.failures.joined(separator: "\n\n"))
					}
				}
				// Subtracted rather than measured again, which would take as long as the first
				// measurement. The usage records each folder's kind and size, so a folder the
				// deletion classified differently still comes off the tally it was counted in.
				state.derivedDataUsage?.removeFolders(named: deletion.deletedFolders)
				return .none

			case let .setActivityLogIncludesReadOnlyGitCommands(value):
				state.$activityLogIncludesReadOnlyGitCommands.withLock { $0 = value }
				return .none

			case let .setTuistCacheType(cacheType):
				state.$tuistCacheType.withLock { $0 = cacheType }
				return .none

			case let .setTerminalApp(app):
				state.$terminalApp.withLock { $0 = app }
				return .none

			case let .setTerminalOpeningBehavior(behavior):
				state.$terminalOpeningBehavior.withLock { $0 = behavior }
				return .none

			case let .setClaudeCodeOpeningBehavior(behavior):
				state.$claudeCodeOpeningBehavior.withLock { $0 = behavior }
				return .none

			case let .setPullRequestPrompt(kind, text):
				state.$pullRequestPrompts.withLock { $0.setText(text, for: kind) }
				return .none

			case let .resetPullRequestPromptButtonTapped(kind):
				state.$pullRequestPrompts.withLock { $0.reset(kind) }
				return .none

			case let .setPullRequestMenuEntryShown(entry, isShown):
				state.$pullRequestMenuItems.withLock {
					if isShown {
						$0.hiddenEntries.remove(entry)
					}
					else {
						$0.hiddenEntries.insert(entry)
					}
				}
				return .none

			case .addPullRequestCommandButtonTapped:
				let command = PullRequestCommand(id: uuid())
				state.$pullRequestMenuItems.withLock { _ = $0.commands.append(command) }
				return .none

			case let .setPullRequestCommandTitle(id, title):
				state.$pullRequestMenuItems.withLock { $0.commands[id: id]?.title = title }
				return .none

			case let .setPullRequestCommandPrompt(id, prompt):
				state.$pullRequestMenuItems.withLock { $0.commands[id: id]?.prompt = prompt }
				return .none

			case let .addPullRequestCommandTrigger(id, trigger, index):
				state.$pullRequestMenuItems.withLock {
					$0.commands[id: id]?.triggers.add(trigger, toAlternativeAt: index)
				}
				return .none

			case let .removePullRequestCommandTrigger(id, trigger, index):
				state.$pullRequestMenuItems.withLock {
					$0.commands[id: id]?.triggers.remove(trigger, fromAlternativeAt: index)
				}
				return .none

			case let .movePullRequestCommandButtonTapped(id, direction):
				state.$pullRequestMenuItems.withLock { $0.moveCommand(id, direction) }
				return .none

			case let .removePullRequestCommandButtonTapped(id):
				guard let command = state.pullRequestMenuItems.commands[id: id] else {
					return .none
				}
				// Nothing else has the prompt; one without any is no loss.
				guard command.prompt.allSatisfy(\.isWhitespace) else {
					state.alert = Self.removePullRequestCommandAlert(command)
					return .none
				}
				state.$pullRequestMenuItems.withLock { _ = $0.commands.remove(id: id) }
				return .none

			case let .alert(.presented(.confirmRemovePullRequestCommand(id))):
				state.$pullRequestMenuItems.withLock { _ = $0.commands.remove(id: id) }
				return .none

			case let .setSwitchesToOpenBrowserTab(value):
				state.$switchesToOpenBrowserTab.withLock { $0 = value }
				return .none

			case let .fileOpenApplicationSelected(fileType, application):
				// A bundle without an identifier could not be found again, so it is not stored.
				guard let bundleIdentifier = FileOpenApplications.bundleIdentifier(ofApplicationAt: application) else {
					return .none
				}
				state.$fileOpenApplications.withLock { $0.bundleIdentifiers[fileType] = bundleIdentifier }
				return .none

			case let .removeFileOpenApplicationButtonTapped(fileType):
				state.$fileOpenApplications.withLock { $0.bundleIdentifiers[fileType] = nil }
				return .none

			case let .setWorktreeBasePath(path):
				state.$worktreeBasePath.withLock { $0 = path }
				return .none

			case let .setMisePath(path):
				state.$misePath.withLock { $0 = path }
				return .none

			case let .setTuistRunMode(mode):
				state.$tuistRunMode.withLock { $0 = mode }
				return .none

			case let .setXcodeGenRunMode(mode):
				state.$xcodeGenRunMode.withLock { $0 = mode }
				return .none

			case let .setTerminalColorTheme(theme):
				state.$terminalColorTheme.withLock { $0 = theme }
				Self.adoptProfileFont(for: theme, in: &state)
				return .none

			case let .setTerminalCopyOnSelect(value):
				state.$terminalCopyOnSelect.withLock { $0 = value }
				return .none

			case let .setTerminalMouseReporting(value):
				state.$terminalMouseReporting.withLock { $0 = value }
				return .none

			case let .setTerminalReadsImageFiles(value):
				state.$terminalReadsImageFiles.withLock { $0 = value }
				return .none

			case let .setTerminalStartupCommand(value):
				// Stored untrimmed for the same reason as the group command: consumers trim.
				state.$terminalStartupCommand.withLock { $0 = value }
				return .none

			case let .setTerminalStartupCommandInNewTabs(value):
				state.$terminalStartupCommandInNewTabs.withLock { $0 = value }
				return .none

			case let .setTerminalNotifications(value):
				state.$terminalNotifications.withLock { $0 = value }
				return .none

			case let .setTerminalNotificationSource(value):
				state.$terminalNotificationSource.withLock { $0 = value }
				return .none

			case let .setAutomaticTabCloseDelay(value):
				state.$automaticTabCloseDelay.withLock { $0 = value }
				return .none

			case let .setTerminalFontSize(size):
				state.$terminalFontSize.withLock { $0 = TerminalFontSize.clamped(size) }
				return .none

			case let .setTerminalFontName(name):
				// Stored even if the font cannot be resolved right now; `TerminalFontFamily.resolve`
				// falls back to the system face, so a name that stops resolving degrades rather
				// than leaving the terminal with no font.
				state.$terminalFontName.withLock { $0 = name }
				return .none

			case let .setUIFontSize(size):
				state.$uiFontSize.withLock { $0 = UIFontSize.clamped(size) }
				return .none

			case let .setRowToolButtonSize(size):
				state.$repositoryRowLayout.withLock { $0.toolButtonSize = size }
				return .none

			case let .setRowStacksMenus(stacksMenus):
				state.$repositoryRowLayout.withLock { $0.stacksMenus = stacksMenus }
				return .none

			case let .setRowItemPlacement(item, placement):
				state.$repositoryRowLayout.withLock { $0.setPlacement(placement, for: item) }
				return .none

			case let .moveRowItems(zone, source, destination):
				state.$repositoryRowLayout.withLock {
					$0.move(in: zone, fromOffsets: source, toOffset: destination)
				}
				return .none

			case .resetRowLayoutButtonTapped:
				state.$repositoryRowLayout.withLock { $0 = .default }
				return .none

			case .importFromTerminalAppButtonTapped:
				return .run { [profileImport] send in
					do {
						await send(.profilesImported(try await profileImport.importFromTerminalApp()))
					}
					catch {
						await send(.profileImportFailed(message: Self.importFailureMessage(error)))
					}
				}

			case let .profileFilesSelected(urls):
				return .run { [profileImport] send in
					var imported: [TerminalProfile] = []
					// One bad file does not abandon the rest of a multi-file selection; the
					// first failure is reported once everything importable is in.
					var failure: String?
					for url in urls {
						do {
							imported.append(contentsOf: try await profileImport.importFromFile(url))
						}
						catch {
							failure = failure ?? Self.importFailureMessage(error)
						}
					}
					if !imported.isEmpty {
						await send(.profilesImported(imported))
					}
					if let failure {
						await send(.profileImportFailed(message: failure))
					}
				}

			case let .profilesImported(profiles):
				state.$terminalProfiles.withLock { $0 = Self.merge(profiles, into: $0) }
				state.alert = AlertState {
					TextState("Profiles Imported")
				} actions: {
					ButtonState(role: .cancel) { TextState("OK") }
				} message: {
					TextState(Self.importSuccessMessage(profiles))
				}
				return .none

			case let .profileImportFailed(message):
				state.alert = AlertState {
					TextState("Import Failed")
				} actions: {
					ButtonState(role: .cancel) { TextState("OK") }
				} message: {
					TextState(message)
				}
				return .none

			case let .deleteProfileButtonTapped(name):
				state.$terminalProfiles.withLock { $0.removeAll { $0.name == name } }
				// Leaving the selection pointing at a deleted profile would still render (it
				// falls back), but the picker would show nothing selected.
				if state.terminalColorTheme == .imported(name: name) {
					state.$terminalColorTheme.withLock { $0 = .builtIn(.basicDark) }
				}
				return .none

			case .exportSettingsButtonTapped:
				// Asked only when there is a token to leave out, or one that has to be.
				guard state.hasTokens || !state.unreadableTokenNames.isEmpty else {
					return exportSettings(includingTokens: false, state: &state)
				}
				state.alert = Self.exportTokensAlert(for: state)
				return .none

			case let .alert(.presented(.exportSettings(includingTokens))):
				return exportSettings(includingTokens: includingTokens, state: &state)

			case .settingsExportDismissed:
				state.exportedSettings = nil
				return .none

			case let .settingsExportFailed(message):
				state.exportedSettings = nil
				state.alert = AlertState {
					TextState("Export Failed")
				} actions: {
					ButtonState(role: .cancel) { TextState("OK") }
				} message: {
					TextState(message)
				}
				return .none

			case let .settingsFileSelected(url):
				return .run { [settingsBackup] send in
					do {
						var backup = try await SettingsBackup.decoded(from: settingsBackup.readFile(url))
						// Tracking a path that is not here would show a repository that cannot
						// load. Its group settings still import, for when it is added later.
						let missing = await settingsBackup.missingDirectories(backup.trackedRepoPaths ?? [])
						backup.trackedRepoPaths?.removeAll { missing.contains($0) }
						await send(.settingsFileLoaded(backup, skippedRepositoryPaths: missing))
					}
					catch {
						await send(.settingsImportFailed(message: error.localizedDescription))
					}
				}

			case let .settingsFileLoaded(backup, skippedRepositoryPaths):
				state.alert = Self.importSettingsAlert(
					backup,
					skippedRepositoryPaths: skippedRepositoryPaths,
					current: state
				)
				return .none

			case let .alert(.presented(.confirmImportSettings(backup))):
				let trackedBefore = state.trackedRepoPaths.count
				backup.apply(to: &state)
				let addsRepositories = state.trackedRepoPaths.count > trackedBefore
				state.alert = AlertState {
					TextState("Settings Imported")
				} actions: {
					ButtonState(role: .cancel) { TextState("OK") }
				} message: {
					TextState(
						addsRepositories
							? "Repositories added by the import appear after the next refresh (⌘R)."
							: "Your settings now match the file."
					)
				}
				// Verdicts describe the tokens and URLs they ran against, which may have changed.
				return Self.resetTokenTests(in: &state)

			case let .settingsImportFailed(message):
				state.alert = AlertState {
					TextState("Import Failed")
				} actions: {
					ButtonState(role: .cancel) { TextState("OK") }
				} message: {
					TextState(message)
				}
				return .none

			case .clearTokenButtonTapped:
				state.alert = AlertState {
					TextState("Clear Token")
				} actions: {
					ButtonState(role: .destructive, action: .confirmClearToken) {
						TextState("Clear")
					}
					ButtonState(role: .cancel) {
						TextState("Cancel")
					}
				} message: {
					TextState(
						"Are you sure you want to clear the token? YouTrack features will not work without a valid token."
					)
				}
				return .none

			case .alert(.presented(.confirmClearToken)):
				state.$youtrackAuthToken.withLock { $0 = "" }
				state.youtrackTokenTest = .idle
				return .cancel(id: CancelID.youTrackTest)

			case .alert:
				return .none
			}
		}
		.ifLet(\.$alert, action: \.alert)
	}
}
