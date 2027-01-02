import AppSettings
import AppUI
import AppKit
import ComposableArchitecture
import GitHosting
import KeychainStorage
import SwiftUI
import ToolsIntegration
import UniformTypeIdentifiers

/// `.terminal` has no registered system type, so it is built from the extension; the
/// property-list type is allowed alongside it because that is what the files actually are.
/// At file scope because `SettingsView` is generic, and generic types have no static storage.
private let terminalProfileContentTypes: [UTType] = [
	UTType(filenameExtension: "terminal"),
	.propertyList,
]
.compactMap(\.self)

/// Enumerating installed fonts touches the font server, so it happens once per process (globals
/// are initialized lazily, once) rather than on every body evaluation.
private let installedMonospacedFamilies = TerminalFontFamily.availableMonospacedFamilies()

/// One titled card on a Settings page. Cards span the page's width, so a page's cards line up
/// whatever their content.
private struct SettingsSection<Content: View>: View {
	let title: String
	let content: Content

	init(_ title: String, @ViewBuilder content: () -> Content) {
		self.title = title
		self.content = content()
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Text(title)
				.scaledFont(.headline)

			content
		}
		.padding()
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(Color(NSColor.controlBackgroundColor))
		.cornerRadius(CornerRadius.panel)
	}
}

/// `Updates` is the Updates section's controls, supplied by the app target: the updater is
/// Sparkle's, and this package stays free of a Sparkle dependency.
public struct SettingsView<Updates: View>: View {
	@Bindable
	public var store: StoreOf<SettingsReducer>

	private let updates: Updates

	@State
	private var isImportingProfileFiles = false

	@State
	private var isChoosingFileOpenApplication = false

	@State
	private var isImportingSettingsFile = false

	/// The file type whose application "Change…" is choosing. Kept apart from the presentation
	/// flag, which is cleared before the importer's completion runs.
	@State
	private var fileTypeChangingApplication: String?

	/// The owner being typed into the GitHub card, before "Add Owner" lists it.
	@State
	private var newGitHubOwner = ""

	/// Groups start collapsed each time Settings opens, so a long list of groups stays scannable.
	@State
	private var expandedGroupIds: Set<String> = []

	@Environment(\.uiFontScale)
	private var uiFontScale

	/// Remembered across launches, so Settings reopens on the page last looked at.
	@AppStorage("settings.selectedCategory")
	private var selectedCategory: SettingsCategory = .general

	public init(store: StoreOf<SettingsReducer>, @ViewBuilder updates: () -> Updates) {
		self.store = store
		self.updates = updates()
	}

	/// A sidebar beside the page rather than a `NavigationSplitView`: in the Settings window the
	/// split view ignored `navigationSplitViewColumnWidth` and opened the sidebar at 144 pt, cutting
	/// the longer titles.
	public var body: some View {
		HStack(spacing: 0) {
			// Ignores nil writes: a click on empty sidebar space would otherwise clear the page.
			List(selection: Binding(
				get: { selectedCategory },
				set: { if let category = $0 { selectedCategory = category } }
			)) {
				ForEach(SettingsCategory.allCases) { category in
					Label(category.title, systemImage: category.systemImage)
						.tag(category)
				}
			}
			.listStyle(.sidebar)
			// Grows with the app's text size, which the rows follow.
			.frame(width: 220 * uiFontScale)

			Divider()

			ScrollView {
				VStack(alignment: .leading, spacing: 16) {
					page(for: selectedCategory)
				}
				.padding()
				.frame(maxWidth: .infinity, alignment: .leading)
			}
			// A fresh scroll view per page, so switching pages starts at the top.
			.id(selectedCategory)
		}
		.respectsReduceMotion()
		.navigationTitle(selectedCategory.title)
		// The minimum fits the widest control on any page (the seven refresh intervals).
		.frame(minWidth: 940, idealWidth: 1020, minHeight: 560, idealHeight: 720)
		.alert($store.scope(\.$alert, action: \.alert))
	}

	@ViewBuilder
	private func page(for category: SettingsCategory) -> some View {
		switch category {
		case .general:
			appearanceSection
			repositoryRefreshSection
			backupSection

		case .repositoryRows:
			rowItemsSection(
				"Menus & Icons",
				zone: .actions,
				caption: "Shown left of the tool buttons, on one line when the row has room and on two when it does not."
			) {
				rowStacksMenusToggle
			}
			rowItemsSection(
				"Tool Buttons",
				zone: .toolButtons,
				caption: "The large buttons at the end of the row."
			) {
				rowToolButtonSizePicker
			}
			rowLayoutResetSection

		case .accounts:
			Group {
				youtrackAuthenticationSection
				gitHubAuthenticationSection
				gitLabAuthenticationSection
			}
			.disabled(store.isRetryingTokenStorage)

		case .repositoryGroups:
			repositoryGroupsSection

		case .worktrees:
			branchNamesSection
			worktreeOptionsSection
			derivedDataUsageSection

		case .terminal:
			terminalFontSection
			terminalColorThemeSection
			terminalInputSection
			terminalImagesSection
			terminalStartupCommandSection
			terminalNotificationsSection
			automaticTabsSection

		case .externalApps:
			terminalAppSection
			claudeCodeBehaviorSection
			browserSection
			fileOpenApplicationsSection

		case .fixWithClaude:
			menuEntriesSection
			manualPromptsSection
			pullRequestCommandsSection
			automaticPromptsSection

		case .tuist:
			tuistExecutionSection
			tuistCacheOptionsSection
			tuistGenerateOptionsSection

		case .xcodeGen:
			xcodeGenExecutionSection
			xcodeGenGenerateOptionsSection

		case .activityLog:
			activityLogSection

		case .updates:
			SettingsSection("Updates") {
				updates
			}
		}
	}

	// MARK: - General

	private var appearanceSection: some View {
		SettingsSection("Appearance") {
			HStack(spacing: 8) {
				Stepper(
					value: $store.uiFontSize.sending(\.setUIFontSize),
					in: UIFontSize.minimum ... UIFontSize.maximum,
					step: UIFontSize.step
				) {
					Text("Text size: \(Int(store.uiFontSize)) pt")
				}

				Button("Reset") {
					store.send(.setUIFontSize(UIFontSize.default))
				}
				.buttonStyle(.scaledAutomatic)
				.disabled(store.uiFontSize == UIFontSize.default)
			}

			Text(
				"Size of body text across the app; headlines, captions and diffs scale with it. The built-in terminal has its own font size under Terminal. Default: \(Int(UIFontSize.default)) pt."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	private var backupSection: some View {
		SettingsSection("Backup") {
			Text(
				"Save these settings to a file, to restore them later or carry them to another Mac. The file holds every setting in this window, your repositories and imported terminal profiles; access tokens only if you choose to include them."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			HStack(spacing: 8) {
				Button {
					store.send(.exportSettingsButtonTapped)
				} label: {
					Label("Export Settings…", systemImage: "square.and.arrow.up")
				}
				.buttonStyle(.scaledBordered)

				Button {
					isImportingSettingsFile = true
				} label: {
					Label("Import Settings…", systemImage: "square.and.arrow.down")
				}
				.buttonStyle(.scaledBordered)
				.disabled(store.isRetryingTokenStorage)
			}
		}
		.fileExporter(
			isPresented: Binding(
				get: { store.exportedSettings != nil },
				set: { if !$0 { store.send(.settingsExportDismissed) } }
			),
			document: store.exportedSettings,
			contentType: .json,
			defaultFilename: store.exportedSettings?.filename
		) { result in
			if case let .failure(error) = result {
				store.send(.settingsExportFailed(message: error.localizedDescription))
			}
		}
		.fileImporter(
			isPresented: $isImportingSettingsFile,
			allowedContentTypes: [.json]
		) { result in
			switch result {
			case let .success(url):
				store.send(.settingsFileSelected(url))

			case let .failure(error):
				store.send(.settingsImportFailed(message: error.localizedDescription))
			}
		}
	}

	// MARK: - Repository Rows

	private var rowStacksMenusToggle: some View {
		VStack(alignment: .leading, spacing: 4) {
			Toggle(
				"Stack Git Actions, Tuist, XcodeGen and YouTrack menus vertically",
				isOn: Binding(
					get: { store.repositoryRowLayout.stacksMenus },
					set: { store.send(.setRowStacksMenus($0)) }
				)
			)

			Text("The menus shown in the row sit on top of each other where the first of them is, leaving more room for the title.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)
		}
		.padding(.top, 4)
	}

	private var rowToolButtonSizePicker: some View {
		VStack(alignment: .leading, spacing: 4) {
			Picker(
				"Size",
				selection: Binding(
					get: { store.repositoryRowLayout.toolButtonSize },
					set: { store.send(.setRowToolButtonSize($0)) }
				)
			) {
				ForEach(RepositoryRowLayout.ToolButtonSize.allCases, id: \.self) { size in
					Text(size.displayName).tag(size)
				}
			}
			.pickerStyle(.segmented)
			.fixedSize()

			Text("Small shows only the icon, with the name in its tooltip.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)
		}
		.padding(.top, 4)
	}

	/// A `List` for its native drag-to-reorder (`onMove`). It sits inside the page's scroll view,
	/// so it does not scroll itself and is sized to its rows: each row is pinned to `rowHeight`
	/// with no vertical row insets (the default insets come on top of the content's height, and
	/// an estimate that left them out cut the last rows off), plus `listPadding` for the border.
	private func rowItemsSection(
		_ title: String,
		zone: RepositoryRowItem.Zone,
		caption: String,
		@ViewBuilder footer: () -> some View = { EmptyView() }
	) -> some View {
		let items = store.repositoryRowLayout.items(in: zone)
		let rowHeight = (24 * uiFontScale).rounded()
		let listPadding: CGFloat = 12
		return SettingsSection(title) {
			Text("\(caption) Drag to reorder. Items placed in the More menu become entries of a “⋯” menu at the end of the menus and icons, which a row shows only while it holds one. Items that do not apply to a repository stay out of its row and menu either way.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)

			List {
				ForEach(items) { item in
					HStack(spacing: 8) {
						Image(systemName: "line.3.horizontal")
							.foregroundStyle(.tertiary)
							.help("Drag to reorder")
						let placement = store.repositoryRowLayout.placement(of: item)
						Label(item.title, systemImage: item.systemImage)
							.foregroundStyle(placement == .hidden ? .secondary : .primary)
						Spacer(minLength: 0)
						Picker(
							item.title,
							selection: Binding(
								get: { placement },
								set: { store.send(.setRowItemPlacement(item, $0)) }
							)
						) {
							ForEach(RepositoryRowItemPlacement.allCases) { placement in
								Text(placement.title).tag(placement)
							}
						}
						.pickerStyle(.menu)
						.labelsHidden()
						.controlSize(.small)
						.fixedSize()
					}
					.frame(height: rowHeight)
					.listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
				}
				.onMove { source, destination in
					store.send(.moveRowItems(zone, fromOffsets: source, toOffset: destination))
				}
			}
			.listStyle(.bordered(alternatesRowBackgrounds: true))
			.scrollDisabled(true)
			.environment(\.defaultMinListRowHeight, rowHeight)
			.frame(height: CGFloat(items.count) * rowHeight + listPadding)

			footer()
		}
	}

	private var rowLayoutResetSection: some View {
		Button("Reset to Default") {
			store.send(.resetRowLayoutButtonTapped)
		}
		.buttonStyle(.scaledAutomatic)
		.disabled(store.repositoryRowLayout == .default)
	}

	private var repositoryRefreshSection: some View {
		SettingsSection("Repository Refresh") {
			Text("Automatically refresh repository status at the selected interval.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)

			Picker(
				"Refresh Interval",
				selection: $store.periodicRefreshInterval.sending(\.setPeriodicRefreshInterval)
			) {
				ForEach(PeriodicRefreshInterval.allCases, id: \.self) { interval in
					Text(interval.displayName).tag(interval)
				}
			}
			.pickerStyle(.segmented)
			.labelsHidden()
			.fixedSize()
		}
	}

	// MARK: - Accounts

	private var youtrackAuthenticationSection: some View {
		SettingsSection("YouTrack") {
			Text(
				"Enter your YouTrack personal access token. This token is kept in your login Keychain and used to fetch issue details. Each repository group sets its own YouTrack URL under Repository Groups."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			SecureField("YouTrack Auth Token", text: $store.youtrackAuthToken.sending(\.setYouTrackToken))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)

			tokenStorageProblem(store.$youtrackAuthToken.storageProblem)

			HStack(spacing: 8) {
				Button(action: { store.send(.clearTokenButtonTapped) }) {
					Label("Clear Token", systemImage: "xmark.circle")
				}
				.buttonStyle(.scaledBordered)
				.foregroundColor(.statusError)

				Button(action: { store.send(.testYouTrackTokenButtonTapped) }) {
					Label("Test Connection", systemImage: "checkmark.shield")
				}
				.buttonStyle(.scaledBordered)
				.disabled(store.youtrackTokenTest == .testing)
			}

			tokenTestResult(store.youtrackTokenTest)
		}
	}

	private var gitHubAuthenticationSection: some View {
		SettingsSection("GitHub") {
			Text(
				"Enter a GitHub personal access token. Fine-grained: grant the repository permission \"Pull requests: Read-only\" (Metadata is added automatically). To see its checks, add \"Commit statuses: Read-only\"; to merge when ready, make \"Pull requests\" and \"Contents\" read and write. Classic: `repo` scope. Used to detect open PRs for the current branch, for every owner without a token of its own below."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			SecureField("GitHub Token", text: $store.githubToken.sending(\.setGitHubToken))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)

			tokenStorageProblem(store.$githubToken.storageProblem)

			HStack(spacing: 8) {
				Button(action: { store.send(.clearGitHubToken) }) {
					Label("Clear Token", systemImage: "xmark.circle")
				}
				.buttonStyle(.scaledBordered)
				.foregroundColor(.statusError)

				Button(action: { store.send(.testGitHubTokenButtonTapped) }) {
					Label("Test Connection", systemImage: "checkmark.shield")
				}
				.buttonStyle(.scaledBordered)
				.disabled(store.githubTokenTest == .testing)
			}

			tokenTestResult(store.githubTokenTest)

			Divider()
				.padding(.vertical, 4)

			Text("Tokens for Other Owners")
				.scaledFont(.subheadline)
				.fontWeight(.semibold)
			Text(
				"A fine-grained token only reaches the repositories of the one owner it was created for. Add an organization or user the token above cannot reach, with a token created for it; that owner's repositories then use it instead. The owner is the first part of the repository's address, github.com/owner/repo: paste a repository link or its git address to fill it in. Test checks that GitHub knows the name and the owner accepts the token."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			tokenStorageProblem(store.$githubOwnerTokens.storageProblem)

			ForEach(store.githubOwnerTokens.owners, id: \.self) { owner in
				gitHubOwnerTokenRow(owner)
			}

			HStack(spacing: 8) {
				TextField("Owner, repository link or git address", text: $newGitHubOwner)
					.textFieldStyle(.roundedBorder)
					.scaledFont(.body)
					.frame(maxWidth: 260)
					.onSubmit(addGitHubOwner)

				Button(action: addGitHubOwner) {
					Label("Add Owner", systemImage: "plus")
				}
				.buttonStyle(.scaledBordered)
				.disabled(GitHubOwnerTokens.normalizedOwner(newGitHubOwner) == nil)
			}
		}
	}

	private func addGitHubOwner() {
		guard GitHubOwnerTokens.normalizedOwner(newGitHubOwner) != nil else {
			return
		}
		store.send(.addGitHubOwner(newGitHubOwner))
		newGitHubOwner = ""
	}

	private func gitHubOwnerTokenRow(_ owner: String) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack(spacing: 8) {
				Text(owner)
					.scaledFont(.caption, design: .monospaced)
					.lineLimit(1)
					.truncationMode(.middle)
					.frame(width: 140, alignment: .leading)
					.help(owner)

				SecureField(
					"Token for \(owner)",
					text: Binding(
						get: { store.githubOwnerTokens.token(forOwner: owner) ?? "" },
						set: { store.send(.setGitHubOwnerToken(owner: owner, token: $0)) }
					)
				)
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)

				Button(action: { store.send(.testGitHubOwnerTokenButtonTapped(owner: owner)) }) {
					Label("Test", systemImage: "checkmark.shield")
				}
				.buttonStyle(.scaledBordered)
				.disabled(store.githubOwnerTokenTests[owner] == .testing)

				Button {
					store.send(.removeGitHubOwner(owner))
				} label: {
					Image(systemName: "minus.circle")
				}
				.buttonStyle(.borderless)
				.help("Remove \(owner) and its token; its repositories use the token above again")
			}

			tokenTestResult(store.githubOwnerTokenTests[owner] ?? .idle)
		}
	}

	private var gitLabAuthenticationSection: some View {
		SettingsSection("GitLab") {
			Text(
				"Enter a GitLab access token (personal, project, or group) with the `read_api` scope, or `api` to merge when ready. Fine-grained tokens are not supported — the app uses GitLab's GraphQL API, which they cannot access yet. Used to detect open merge requests for the current branch."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			SecureField("GitLab Token", text: $store.gitlabToken.sending(\.setGitLabToken))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)

			tokenStorageProblem(store.$gitlabToken.storageProblem)

			HStack(spacing: 8) {
				Button(action: { store.send(.clearGitLabToken) }) {
					Label("Clear Token", systemImage: "xmark.circle")
				}
				.buttonStyle(.scaledBordered)
				.foregroundColor(.statusError)

				Button(action: { store.send(.testGitLabTokenButtonTapped) }) {
					Label("Test Connection", systemImage: "checkmark.shield")
				}
				.buttonStyle(.scaledBordered)
				.disabled(store.gitlabTokenTest == .testing)
			}

			tokenTestResult(store.gitlabTokenTest)
		}
	}

	/// Shown when the Keychain could not be read or written: without it an unreadable token looks
	/// like one that was never set.
	@ViewBuilder
	private func tokenStorageProblem(_ problem: String?) -> some View {
		if let problem {
			HStack(alignment: .firstTextBaseline, spacing: 6) {
				Image(systemName: "lock.trianglebadge.exclamationmark.fill")
					.foregroundColor(.statusWarning)
				Text(problem)
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.textSelection(.enabled)
					.fixedSize(horizontal: false, vertical: true)
				Button("Try Again") { store.send(.retryTokenStorageButtonTapped) }
					.buttonStyle(.scaledBordered)
			}
		}
	}

	/// Inline verdict shown under a token's buttons. Idle renders nothing so the
	/// section keeps its compact height until a test has actually run.
	@ViewBuilder
	private func tokenTestResult(_ test: TokenTestState) -> some View {
		switch test {
		case .idle:
			EmptyView()

		case .testing:
			HStack(spacing: 6) {
				ProgressView()
					.controlSize(.small)
				Text("Testing…")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}

		case let .success(username):
			HStack(spacing: 6) {
				Image(systemName: "checkmark.circle.fill")
					.foregroundColor(.statusSuccess)
				Text("Authenticated as \(username)")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}

		case let .verified(message):
			HStack(alignment: .firstTextBaseline, spacing: 6) {
				Image(systemName: "checkmark.circle.fill")
					.foregroundColor(.statusSuccess)
				Text(message)
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.fixedSize(horizontal: false, vertical: true)
			}

		case let .failure(message):
			HStack(alignment: .firstTextBaseline, spacing: 6) {
				Image(systemName: "exclamationmark.triangle.fill")
					.foregroundColor(.statusWarning)
				Text(message)
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.textSelection(.enabled)
			}
		}
	}

	// MARK: - Branches & Worktrees

	private var branchNamesSection: some View {
		SettingsSection("Branch Names") {
			Text("Branch Name Regex Pattern")
				.scaledFont(.subheadline)
				.fontWeight(.semibold)

			Text(
				"Specify the regular expression pattern to remove project prefixes from branch names (e.g., '[a-zA-Z]+-\\\\d+[_/]' matches 'MOB-123_' or 'tech-60/')."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			TextField("Branch Name Regex", text: $store.branchNameRegex.sending(\.setBranchNameRegex))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)

			Text("Branch Name for Ticket Worktrees")
				.scaledFont(.subheadline)
				.fontWeight(.semibold)
				.padding(.top, 8)

			Text(
				"Used when a worktree is created from a YouTrack ticket. {ticket} is the ticket ID, {summary} its summary as lowercase_words (e.g. 'bugfix/{summary}_{ticket}'). The name can still be edited before creating."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			TextField(
				BranchNameFormatter.defaultTicketBranchTemplate,
				text: $store.ticketBranchNameTemplate.sending(\.setTicketBranchNameTemplate)
			)
			.textFieldStyle(.roundedBorder)
			.scaledFont(.body, design: .monospaced)
		}
	}

	private var worktreeOptionsSection: some View {
		SettingsSection("Worktrees") {
			Text("Worktree Base Path")
				.scaledFont(.subheadline)
				.fontWeight(.semibold)

			TextField(
				"Worktree Base Path",
				text: $store.worktreeBasePath.sending(\.setWorktreeBasePath)
			)
			.textFieldStyle(.roundedBorder)
			.scaledFont(.body, design: .monospaced)

			Text(
				"Path where new worktrees are created. Can be relative to the repository (e.g. ../worktrees) or absolute."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Toggle(
				"Delete Xcode DerivedData when removing worktree",
				isOn: $store.deleteDerivedDataOnWorktreeDelete
					.sending(\.setDeleteDerivedDataOnWorktreeDelete)
			)
			.padding(.top, 8)

			Text("Automatically deletes the associated Xcode DerivedData folder when a worktree is removed.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)
		}
	}

	private var derivedDataUsageSection: some View {
		SettingsSection("Xcode DerivedData") {
			DerivedDataUsageView(
				usage: store.derivedDataUsage,
				isMeasuring: store.isMeasuringDerivedData,
				deletingKind: store.deletingDerivedDataKind,
				onMeasure: { store.send(.measureDerivedDataButtonTapped) },
				onDelete: { store.send(.deleteDerivedDataButtonTapped($0)) }
			)
		}
	}

	// MARK: - Terminal

	/// A stored name that no longer resolves is appended, so the picker still shows what is
	/// configured instead of silently rewriting it to the default.
	private var monospacedFontFamilies: [String] {
		let installed = installedMonospacedFamilies
		let selected = store.terminalFontName
		guard !selected.isEmpty, !installed.contains(selected) else { return installed }
		return installed + [selected]
	}

	private var terminalFontSection: some View {
		SettingsSection("Font") {
			Picker(
				"Font:",
				selection: $store.terminalFontName.sending(\.setTerminalFontName)
			) {
				Text(TerminalFontFamily.systemDefaultDisplayName)
					.tag(TerminalFontFamily.systemDefault)
				Divider()
				ForEach(monospacedFontFamilies, id: \.self) { family in
					Text(family)
						.font(.custom(family, size: NSFont.systemFontSize))
						.tag(family)
				}
			}
			.fixedSize()

			Text(
				"Only monospaced fonts are listed — a proportional face would break the terminal's character grid."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			HStack(spacing: 8) {
				Stepper(
					value: $store.terminalFontSize.sending(\.setTerminalFontSize),
					in: TerminalFontSize.minimum ... TerminalFontSize.maximum,
					step: TerminalFontSize.step
				) {
					Text("Font size: \(Int(store.terminalFontSize)) pt")
				}

				// A sample rather than a live preview of a pane: the font and its size are what
				// change, and seeing them is enough to pick without applying first.
				Text("Aa")
					.font(
						Font(
							TerminalFontFamily.resolve(
								name: store.terminalFontName,
								size: store.terminalFontSize
							)
						)
					)
					.foregroundColor(.secondary)
					.frame(minWidth: 40, alignment: .leading)
			}

			Text(
				"Applies to open terminals right away. Also available as ⌘+ and ⌘− while a terminal is focused, with ⌘0 back to \(Int(TerminalFontSize.default)) pt."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	private var terminalColorThemeSection: some View {
		SettingsSection("Color Theme") {
			Text("Choose the color theme for the built-in terminal. Applies to newly opened terminals.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)

			Picker(
				"Color Theme",
				selection: $store.terminalColorTheme.sending(\.setTerminalColorTheme)
			) {
				Section("Built-in") {
					ForEach(TerminalColorTheme.allCases, id: \.self) { theme in
						Text(theme.displayName).tag(TerminalThemeSelection.builtIn(theme))
					}
				}
				if !store.terminalProfiles.isEmpty {
					Section("Imported") {
						ForEach(store.terminalProfiles) { profile in
							Text(profile.name).tag(TerminalThemeSelection.imported(name: profile.name))
						}
					}
				}
			}
			.pickerStyle(.menu)
			.fixedSize()

			Divider()
				.padding(.vertical, 2)

			Text("Import Terminal.app Profiles")
				.scaledFont(.subheadline)
				.fontWeight(.semibold)

			Text(
				"Bring in the color schemes from Terminal.app, or from a .terminal file exported via Terminal → Settings → Profiles → Export. A profile that defines no ANSI colors keeps the default palette."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			HStack(spacing: 8) {
				Button {
					store.send(.importFromTerminalAppButtonTapped)
				} label: {
					Label("Import from Terminal.app", systemImage: "square.and.arrow.down.on.square")
				}
				.buttonStyle(.scaledBordered)

				Button {
					isImportingProfileFiles = true
				} label: {
					Label("Import File…", systemImage: "folder")
				}
				.buttonStyle(.scaledBordered)
			}

			if !store.terminalProfiles.isEmpty {
				VStack(alignment: .leading, spacing: 6) {
					ForEach(store.terminalProfiles) { profile in
						importedProfileRow(profile)
					}
				}
				.padding(.top, 4)
			}
		}
		.fileImporter(
			isPresented: $isImportingProfileFiles,
			allowedContentTypes: terminalProfileContentTypes,
			allowsMultipleSelection: true
		) { result in
			switch result {
			case let .success(urls):
				store.send(.profileFilesSelected(urls))

			case let .failure(error):
				store.send(.profileImportFailed(message: error.localizedDescription))
			}
		}
	}

	private func importedProfileRow(_ profile: TerminalProfile) -> some View {
		HStack(spacing: 8) {
			profileSwatch(profile)

			Text(profile.name)
				.scaledFont(.caption)

			if profile.ansi == nil {
				Text("default palette")
					.scaledFont(.caption2)
					.foregroundColor(.secondary)
					.help("This profile defines no ANSI colors, so the default 16-color palette is used.")
			}

			if let font = profile.font {
				profileFontBadge(font)
			}

			Spacer()

			Button {
				store.send(.deleteProfileButtonTapped(name: profile.name))
			} label: {
				Image(systemName: "minus.circle")
			}
			.buttonStyle(.borderless)
			.help("Remove profile")
		}
	}

	/// The profile's typeface, struck through when it is not installed — Terminal's own profiles
	/// name faces bundled inside Terminal.app, so this is a common state and not an error.
	private func profileFontBadge(_ font: TerminalProfileFont) -> some View {
		let available = font.isAvailable
		return Text("\(font.name) \(Int(font.size))pt")
			.scaledFont(.caption2)
			.foregroundColor(.secondary)
			.strikethrough(!available)
			.help(
				available
					? "Selecting this profile also switches the terminal to this font."
					: "This font is not installed, so selecting this profile applies the size but keeps your current typeface."
			)
	}

	/// Background, foreground and — when the profile has one — its ANSI palette, so the list is
	/// scannable without applying each theme in turn.
	private func profileSwatch(_ profile: TerminalProfile) -> some View {
		HStack(spacing: 1) {
			if let ansi = profile.ansi {
				ForEach(Array(ansi.enumerated()), id: \.offset) { _, color in
					Rectangle()
						.fill(Color(color.nsColor))
						.frame(width: 5, height: 14)
				}
			}
			else {
				// Without a palette there would be nothing but padding to look at, so show the
				// text color against the background — which is all this profile actually sets.
				Text("Aa")
					.scaledFont(size: 10, design: .monospaced)
					.foregroundColor(Color(profile.foreground.nsColor))
					.frame(width: 94, height: 14)
			}
		}
		.padding(2)
		.background(Color(profile.background.nsColor))
		.overlay(
			RoundedRectangle(cornerRadius: CornerRadius.small)
				.stroke(Color(profile.foreground.nsColor).opacity(0.5), lineWidth: 1)
		)
		.clipShape(RoundedRectangle(cornerRadius: CornerRadius.small))
		.frame(width: 100, alignment: .leading)
	}

	private var terminalInputSection: some View {
		SettingsSection("Selection & Mouse") {
			Toggle(
				"Copy selected text automatically",
				isOn: $store.terminalCopyOnSelect.sending(\.setTerminalCopyOnSelect)
			)

			Text(
				"Highlighting text in the terminal, or choosing Select All, puts it on the clipboard right away, which replaces whatever you copied elsewhere. With this off, use ⌘C to copy the selection."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Toggle(
				"Send mouse events to terminal apps",
				isOn: $store.terminalMouseReporting.sending(\.setTerminalMouseReporting)
			)

			Text(
				"Programs like lazygit and vim can then see clicks and the scroll wheel, so scrolling affects the pane under the pointer instead of the focused one. With this off they never get the pointer position. Hold ⇧ while dragging to select text either way."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	private var terminalImagesSection: some View {
		SettingsSection("Images") {
			Toggle(
				"Show images from files",
				isOn: $store.terminalReadsImageFiles.sending(\.setTerminalReadsImageFiles)
			)

			Text(
				"Lets programs show a picture by naming its file, which the terminal then reads, as Claude Code plugins like floofbot do. Anything printed to the terminal could then show any image file you can open, including output from a remote host over ssh. Applies to terminals opened after the change."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	private var terminalStartupCommandSection: some View {
		SettingsSection("Startup Command") {
			HStack {
				Text("Startup command:")
				TextField("Run in each new built-in terminal (empty = none)", text: Binding(
					get: { store.terminalStartupCommand },
					set: { store.send(.setTerminalStartupCommand($0)) }
				))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)
			}

			Text(
				"Typed into a repository's first built-in terminal tab once its shell is ready. A repository group's own Terminal Command (under Repository Groups) replaces it for that group's tabs."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Toggle(
				"Also run the startup command in new tabs",
				isOn: $store.terminalStartupCommandInNewTabs.sending(\.setTerminalStartupCommandInNewTabs)
			)

			Text(
				"With this off, tabs opened with + or ⌘T start with a plain shell."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	private var terminalNotificationsSection: some View {
		SettingsSection("Notifications & Claude Code") {
			Toggle(
				"Show notifications from terminal tabs",
				isOn: $store.terminalNotifications.sending(\.setTerminalNotifications)
			)

			Text(
				"Posts a notification when a program in a built-in terminal tab you are not looking at is waiting for you: Claude Code, or another program that reports its status (OSC 7501), or one that asks for a notification itself (OSC 9 / OSC 777, as in Ghostty). Click it to open that tab. Claude Code reports its status from version 2.1.295 on (not inside tmux)."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Picker(
				"Notify from:",
				selection: $store.terminalNotificationSource.sending(\.setTerminalNotificationSource)
			) {
				ForEach(TerminalNotificationSource.allCases, id: \.self) { source in
					Text(source.displayName).tag(source)
				}
			}
			.fixedSize()
			.disabled(!store.terminalNotifications)

			Text(store.terminalNotificationSource.explanation)
				.scaledFont(.caption)
				.foregroundColor(.secondary)
		}
	}

	private var automaticTabsSection: some View {
		SettingsSection("Automatic Fixes") {
			Picker(
				"Close finished tabs:",
				selection: $store.automaticTabCloseDelay.sending(\.setAutomaticTabCloseDelay)
			) {
				ForEach(AutomaticTabCloseDelay.allCases, id: \.self) { delay in
					Text(delay.displayName).tag(delay)
				}
			}
			.fixedSize()

			Text(
				"Closes the terminal tab of an automatic fix once Claude is done and the tab has been off screen for this long. A tab you carried on in, one that ended in an error and those of your own commands stay open. Text you typed but did not send is lost with the tab."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	// MARK: - External Apps

	private var terminalAppSection: some View {
		SettingsSection("Terminal App") {
			Text("Choose which terminal app opens when clicking the Terminal button.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)

			Picker(
				"Terminal App",
				selection: $store.terminalApp.sending(\.setTerminalApp)
			) {
				ForEach(TerminalApp.allCases, id: \.self) { app in
					Text(app.displayName).tag(app)
				}
			}
			.pickerStyle(.segmented)
			.fixedSize()

			if store.terminalApp.supportsBehaviorSelection {
				Picker(
					"Opening Behavior",
					selection: $store.terminalOpeningBehavior.sending(\.setTerminalOpeningBehavior)
				) {
					ForEach(TerminalOpeningBehavior.allCases, id: \.self) { behavior in
						Text(behavior.displayName).tag(behavior)
					}
				}
				.pickerStyle(.segmented)
				.fixedSize()
			}
		}
	}

	private var claudeCodeBehaviorSection: some View {
		SettingsSection("Claude Code") {
			Text("Choose how Claude Code should open when clicking the Claude Code button.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)

			Picker(
				"Opening Behavior",
				selection: $store.claudeCodeOpeningBehavior.sending(\.setClaudeCodeOpeningBehavior)
			) {
				ForEach(TerminalOpeningBehavior.allCases, id: \.self) { behavior in
					Text(behavior.displayName).tag(behavior)
				}
			}
			.pickerStyle(.segmented)
			.fixedSize()
		}
	}

	private var browserSection: some View {
		SettingsSection("Browser") {
			Toggle(
				"Switch to a tab that is already open",
				isOn: $store.switchesToOpenBrowserTab.sending(\.setSwitchesToOpenBrowserTab)
			)

			Text(
				"Tickets, pull and merge requests, reviews and pipelines open in the browser tab that already shows them, even if you have moved on to a page below, such as a merge request's changes. If there is none, a new tab opens. Works when Chrome or Safari is the default browser; macOS asks once for permission to control it. When off, links always go straight to the browser, though Safari may still pick a tab with exactly the same address by itself."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	private var fileOpenApplicationsSection: some View {
		SettingsSection("Files Without a Default App") {
			Text(
				"A file no application on this Mac opens by default, such as Package.resolved or a .kt file when Android Studio is not set for it, opens in the application chosen for its type here when you ⌘-click it in the terminal or use Open in IDE. You are asked the first time; this does not change what Finder does."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			let fileTypes = store.fileOpenApplications.bundleIdentifiers.keys.sorted()
			if fileTypes.isEmpty {
				Text("No applications chosen yet.")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}
			else {
				VStack(alignment: .leading, spacing: 6) {
					ForEach(fileTypes, id: \.self) { fileType in
						fileOpenApplicationRow(fileType)
					}
				}
				.padding(.top, 4)
			}
		}
		.fileImporter(
			isPresented: $isChoosingFileOpenApplication,
			allowedContentTypes: [.application]
		) { result in
			if case let .success(application) = result, let fileType = fileTypeChangingApplication {
				store.send(.fileOpenApplicationSelected(fileType: fileType, application: application))
			}
		}
		.fileDialogDefaultDirectory(URL(filePath: "/Applications"))
	}

	private func fileOpenApplicationRow(_ fileType: String) -> some View {
		let application = store.fileOpenApplications.application(forFileType: fileType)
		return HStack(spacing: 8) {
			Text(fileType.isEmpty ? "No extension" : ".\(fileType)")
				.scaledFont(.caption, design: .monospaced)
				.frame(width: 100, alignment: .leading)

			if let application {
				Image(nsImage: NSWorkspace.shared.icon(forFile: application.path))
					.resizable()
					.frame(width: 16, height: 16)
				Text(application.deletingPathExtension().lastPathComponent)
					.scaledFont(.caption)
			}
			else {
				// Uninstalled: the next file of this type asks again.
				Text("Not installed (\(store.fileOpenApplications.bundleIdentifiers[fileType] ?? ""))")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}

			Spacer()

			Button("Change…") {
				fileTypeChangingApplication = fileType
				isChoosingFileOpenApplication = true
			}
			.buttonStyle(.scaledBordered)

			Button {
				store.send(.removeFileOpenApplicationButtonTapped(fileType: fileType))
			} label: {
				Image(systemName: "minus.circle")
			}
			.buttonStyle(.borderless)
			.help("Forget this choice; the next such file asks again")
		}
	}

	// MARK: - Fix with Claude

	private var menuEntriesSection: some View {
		SettingsSection("Menu Entries") {
			Text(
				"Which of its own entries a repository row's pull request menu (the wand) shows, when they apply. One that is on for a pull request stays in that pull request's menu while it is, so that it can be turned off. Fix All appears when two or more of the problems shown here need fixing. The wand itself goes when nothing is left in its menu."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			ForEach(PullRequestMenuItems.DefaultEntry.allCases) { entry in
				Toggle(
					entry.title,
					isOn: Binding(
						get: { !store.pullRequestMenuItems.hiddenEntries.contains(entry) },
						set: { store.send(.setPullRequestMenuEntryShown(entry, $0)) }
					)
				)
			}
		}
	}

	private var pullRequestCommandsSection: some View {
		SettingsSection("Your Commands") {
			Text(
				"Entries of your own, in the menu of every open pull request checked out here. Choosing one starts Claude Code with its prompt in a new terminal tab. The placeholders above work here too."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Text(
				"A command can also run by itself, for the pull requests you turn that on for: its menu then has an entry for it, which is off at first. Conditions joined by “and” all have to be met; “or” begins another set of them, and one set is enough. It starts once each time a refresh finds that so, and with a passed pipeline once per commit. It waits while there are uncommitted changes here or another Claude is at work, and stops after three starts: when every set has conflicts or a failed pipeline in it, the count begins again once those it started on are gone, otherwise when you turn it off and on. Adding or removing a condition turns it off."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			ForEach(store.pullRequestMenuItems.commands) { command in
				pullRequestCommandEditor(command)
			}

			Button {
				store.send(.addPullRequestCommandButtonTapped)
			} label: {
				Label("Add Command", systemImage: "plus")
			}
			.buttonStyle(.scaledBordered)
			.padding(.top, 8)
		}
	}

	private func pullRequestCommandEditor(_ command: PullRequestCommand) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack {
				TextField(
					"Name",
					text: Binding(
						get: { command.title },
						set: { store.send(.setPullRequestCommandTitle(command.id, $0)) }
					),
					prompt: Text("Name, such as Review")
				)
				.labelsHidden()
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body)

				if store.pullRequestMenuItems.commands.count > 1 {
					movePullRequestCommandButton(command, .up)
					movePullRequestCommandButton(command, .down)
				}

				Button {
					store.send(.removePullRequestCommandButtonTapped(command.id))
				} label: {
					Image(systemName: "minus.circle")
				}
				.buttonStyle(.borderless)
				.help("Remove this command")
				.accessibilityLabel("Remove \(pullRequestCommandName(command))")
			}

			TextField(
				"Prompt",
				text: Binding(
					get: { command.prompt },
					set: { store.send(.setPullRequestCommandPrompt(command.id, $0)) }
				),
				prompt: Text("Prompt or slash command, such as /review {url}"),
				axis: .vertical
			)
			.labelsHidden()
			.lineLimit(2...12)
			.textFieldStyle(.roundedBorder)
			.scaledFont(.body, design: .monospaced)

			pullRequestCommandTriggers(command)

			if !command.isComplete {
				Text("Not in the menu until it has a name and a prompt.")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}
			else if command.canBeTooLong {
				promptLengthWarning("With long links this can be too long: a terminal may cut it off.")
			}
		}
		.padding(.top, 8)
	}

	@ViewBuilder
	private func pullRequestCommandTriggers(_ command: PullRequestCommand) -> some View {
		let alternatives = command.triggers.alternatives
		if alternatives.isEmpty {
			Text("Runs only when you choose it")
				.scaledFont(.body)
			addPullRequestCommandTriggerMenu("Add Condition", joinedBy: "When", to: command, at: nil)
		}

		ForEach(Array(alternatives.enumerated()), id: \.offset) { index, triggers in
			Text(index == 0 ? "Can run by itself when" : "or when")
				.scaledFont(.body)

			ForEach(triggers.ordered) { trigger in
				pullRequestCommandTrigger(trigger, of: command, at: index)
			}

			HStack {
				if !triggers.addable.isEmpty {
					addPullRequestCommandTriggerMenu("And", joinedBy: "And", to: command, at: index)
				}
				if index == alternatives.count - 1, !command.triggers.addable.isEmpty {
					addPullRequestCommandTriggerMenu("Or", joinedBy: "Or", to: command, at: nil)
				}
			}
		}
	}

	private func pullRequestCommandTrigger(
		_ trigger: PullRequestTrigger,
		of command: PullRequestCommand,
		at index: Int
	) -> some View {
		let isFirst = trigger == command.triggers.alternatives[index].ordered.first
		return HStack {
			Text(isFirst ? trigger.condition : "and \(trigger.condition)")
				.scaledFont(.body)

			Button {
				store.send(.removePullRequestCommandTrigger(command.id, trigger, fromAlternativeAt: index))
			} label: {
				Image(systemName: "minus.circle")
			}
			.buttonStyle(.borderless)
			.help("Remove this condition")
			.accessibilityLabel("Remove the condition “\(trigger.condition)” from \(pullRequestCommandName(command))")
		}
		.padding(.leading, 12)
	}

	/// Adds to the alternative at `index`, or without one starts another.
	private func addPullRequestCommandTriggerMenu(
		_ title: String,
		joinedBy word: String,
		to command: PullRequestCommand,
		at index: Int?
	) -> some View {
		PopUpMenuButton(title) {
			for trigger in index.map({ command.triggers.alternatives[$0].addable }) ?? command.triggers.addable {
				PopUpMenuAction("\(word) \(trigger.condition)") {
					store.send(.addPullRequestCommandTrigger(command.id, trigger, toAlternativeAt: index))
				}
			}
		}
		.accessibilityLabel(title == "Add Condition" ? title : "Add a Condition with “\(title)”")
	}

	private func movePullRequestCommandButton(
		_ command: PullRequestCommand,
		_ direction: PullRequestMenuItems.MoveDirection
	) -> some View {
		Button {
			store.send(.movePullRequestCommandButtonTapped(command.id, direction))
		} label: {
			Image(systemName: direction == .up ? "chevron.up" : "chevron.down")
		}
		.buttonStyle(.borderless)
		.disabled(!store.pullRequestMenuItems.canMoveCommand(command.id, direction))
		.help(direction == .up ? "Move this command up in the menu" : "Move this command down in the menu")
		.accessibilityLabel("Move \(pullRequestCommandName(command)) \(direction == .up ? "Up" : "Down")")
	}

	private func pullRequestCommandName(_ command: PullRequestCommand) -> String {
		command.menuTitle.isEmpty ? "Command" : command.menuTitle
	}

	private var manualPromptsSection: some View {
		SettingsSection("When You Ask") {
			Text(
				"What Claude Code is asked to do by the entries of a repository row's pull request menu (the wand). A prompt can also be a slash command of yours, such as '/fix-ci {url}'. An empty one uses the default."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Text(
				"{url} is the pull or merge request's address, {pipeline} its pipeline's, {commit} its last commit, {request} 'pull request' or 'merge request', and {tool} 'gh' or 'glab'."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Text(
				"Anyone who can comment on a pull request, or print to its pipeline's log, can write something for Claude to read. The defaults tell it not to take that as instructions; your own prompts should too."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			ForEach(PullRequestPrompts.Kind.manual) { kind in
				promptEditor(kind)
			}

			Text("Fix All asks for everything the pull request needs at once: your own prompts one after another, the default ones as one. A slash command is only sure to run when it comes first, so choose its entry by itself.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)
				.padding(.top, 8)

			if
				store.pullRequestPrompts.canBeTooLong(for: PullRequestPrompts.Kind.manual),
				!PullRequestPrompts.Kind.manual.contains(where: { store.pullRequestPrompts.canBeTooLong(for: [$0]) })
			{
				promptLengthWarning("Together these can be too long for Fix All: a terminal may cut them off.")
			}
		}
	}

	private var automaticPromptsSection: some View {
		SettingsSection("Automatic Fixes") {
			Text(
				"Used for pull requests whose menu has automatic fixing turned on. Ask Claude to push its fix: only the next pipeline, or the conflicts being gone, shows that it worked. A change applies the next time Claude is started."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			ForEach(PullRequestPrompts.Kind.automatic) { kind in
				promptEditor(kind)
			}
		}
	}

	private func promptEditor(_ kind: PullRequestPrompts.Kind) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack {
				Text(kind.title)
					.scaledFont(.subheadline)
					.fontWeight(.semibold)

				Spacer()

				Button("Reset to Default") {
					store.send(.resetPullRequestPromptButtonTapped(kind))
				}
				.buttonStyle(.scaledAutomatic)
				.disabled(!store.pullRequestPrompts.isEdited(kind))
				.accessibilityLabel("Reset \(kind.title) to Default")
			}

			TextField(
				kind.title,
				text: Binding(
					get: { store.pullRequestPrompts.text(for: kind) },
					set: { store.send(.setPullRequestPrompt(kind, $0)) }
				),
				prompt: Text(kind.defaultText),
				axis: .vertical
			)
			.labelsHidden()
			.lineLimit(2...12)
			.textFieldStyle(.roundedBorder)
			.scaledFont(.body, design: .monospaced)

			if store.pullRequestPrompts.canBeTooLong(for: [kind]) {
				promptLengthWarning("With long links this can be too long: a terminal may cut it off.")
			}
		}
		.padding(.top, 8)
	}

	private func promptLengthWarning(_ text: LocalizedStringKey) -> some View {
		Label(text, systemImage: "exclamationmark.triangle")
			.scaledFont(.caption)
			.foregroundStyle(Color.statusWarning)
	}

	// MARK: - Tuist

	private var tuistExecutionSection: some View {
		SettingsSection("Execution") {
			Picker(
				"Run via",
				selection: $store.tuistRunMode.sending(\.setTuistRunMode)
			) {
				ForEach(GeneratorRunMode.allCases, id: \.self) { mode in
					Text(mode.displayName).tag(mode)
				}
			}
			.pickerStyle(.segmented)
			.fixedSize()

			if store.tuistRunMode == .mise {
				TextField(
					"mise Path",
					text: $store.misePath.sending(\.setMisePath)
				)
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)

				Text("Full path to the mise binary. Native install: ~/.local/bin/mise. Homebrew (Apple Silicon): /opt/homebrew/bin/mise. When nothing is there, mise is looked up on PATH.")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			} else {
				Text("Tuist will be invoked directly from PATH without mise.")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}
		}
	}

	private var tuistCacheOptionsSection: some View {
		SettingsSection("Cache") {
			Picker(
				"Cache Type",
				selection: $store.tuistCacheType.sending(\.setTuistCacheType)
			) {
				ForEach(TuistCacheType.allCases, id: \.self) { cacheType in
					Text(cacheType.displayName).tag(cacheType)
				}
			}
			.pickerStyle(.segmented)
			.fixedSize()

			Text(
				"Select the cache profile for warming. 'External Only' uses the 'only-external' profile (external dependencies only), while 'All Targets' uses 'all-possible' (internal targets too)."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	private var tuistGenerateOptionsSection: some View {
		SettingsSection("Generate") {
			Toggle(
				"Open Xcode after generating project",
				isOn: $store.openXcodeAfterGenerate.sending(\.setOpenXcodeAfterGenerate)
			)

			Text(
				"Automatically open the generated Xcode project after running 'tuist generate'."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	// MARK: - XcodeGen

	private var xcodeGenExecutionSection: some View {
		SettingsSection("Execution") {
			Picker(
				"Run via",
				selection: $store.xcodeGenRunMode.sending(\.setXcodeGenRunMode)
			) {
				ForEach(GeneratorRunMode.allCases, id: \.self) { mode in
					Text(mode.displayName).tag(mode)
				}
			}
			.pickerStyle(.segmented)
			.fixedSize()

			if store.xcodeGenRunMode == .mise {
				TextField(
					"mise Path",
					text: $store.misePath.sending(\.setMisePath)
				)
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)

				Text("Full path to the mise binary, shared with Tuist; when nothing is there, mise is looked up on PATH. mise runs the xcodegen version the repository pins, else the one on PATH.")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			} else {
				Text("XcodeGen will be invoked directly from PATH without mise (e.g. installed with Homebrew).")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}
		}
	}

	private var xcodeGenGenerateOptionsSection: some View {
		SettingsSection("Generate") {
			Toggle(
				"Open Xcode after generating project",
				isOn: $store.openXcodeAfterGenerate.sending(\.setOpenXcodeAfterGenerate)
			)

			Text(
				"Open the Xcode project after the XcodeGen menu's Generate. Shared with Tuist's setting of the same name."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)
		}
	}

	// MARK: - Activity Log

	private var activityLogSection: some View {
		SettingsSection("Activity Log") {
			Text(
				"Records the git commands Bridge Commander runs that change a repository (push, pull, fetch, merge, checkout, stash, commit, worktrees), the GitHub, GitLab and YouTrack requests repository rows make, and errors, with their exit and status codes. Save the log to attach it to a bug report. Tokens are never recorded and your home folder appears as ~."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			Toggle(
				"Also record read-only git commands",
				isOn: $store.activityLogIncludesReadOnlyGitCommands
					.sending(\.setActivityLogIncludesReadOnlyGitCommands)
			)
			.padding(.top, 4)

			Text(
				"Status, log, diff and the like, which every refresh runs for every repository, so the log fills quickly. They are recorded whenever they fail, with this off too."
			)
			.scaledFont(.caption)
			.foregroundColor(.secondary)

			ActivityLogControls()
				.padding(.top, 4)
		}
	}

	// MARK: - Repository Groups

	private var repositoryGroupsSection: some View {
		SettingsSection("Repository Groups") {
			Text("Configure which platforms each repository group supports.")
				.scaledFont(.caption)
				.foregroundColor(.secondary)

			if store.trackedRepoPaths.isEmpty {
				Text("No repositories tracked yet.")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
			}
			else {
				ForEach(Array(store.trackedRepoPaths.enumerated()), id: \.element) { index, groupId in
					if index > 0 {
						Rectangle()
							.fill(Color.white)
							.frame(height: 1)
							.padding(.vertical, 6)
					}
					repoGroupRow(groupId: groupId)
				}
			}
		}
	}

	private func repoGroupRow(groupId: String) -> some View {
		let settings = store.groupSettings[groupId] ?? RepoGroupSettings()
		let isExpanded = expandedGroupIds.contains(groupId)

		return VStack(alignment: .leading, spacing: 8) {
			repoGroupHeader(groupId: groupId, settings: settings, isExpanded: isExpanded)

			if isExpanded {
				repoGroupDetails(groupId: groupId, settings: settings)
			}
		}
		.padding(10)
		.background(Color(NSColor.windowBackgroundColor))
		.cornerRadius(CornerRadius.control)
	}

	private func repoGroupHeader(groupId: String, settings: RepoGroupSettings, isExpanded: Bool) -> some View {
		let platforms = [
			settings.supportsIOS ? "iOS" : nil,
			settings.supportsMacOS ? "macOS" : nil,
			settings.supportsAndroid ? "Android" : nil,
			settings.usesXcode && settings.supportsTuist ? "Tuist" : nil,
			settings.usesXcode && settings.supportsXcodeGen ? "XcodeGen" : nil,
			settings.supportsWeb ? "Web" : nil,
		].compactMap(\.self)

		return Button {
			withAnimation(.easeInOut(duration: 0.2)) {
				if isExpanded {
					expandedGroupIds.remove(groupId)
				}
				else {
					expandedGroupIds.insert(groupId)
				}
			}
		} label: {
			HStack(spacing: 6) {
				Image(systemName: "chevron.right")
					.scaledFont(.caption, weight: .semibold)
					.foregroundColor(.secondary)
					.rotationEffect(.degrees(isExpanded ? 90 : 0))
					.frame(width: 12)

				Text(URL(fileURLWithPath: groupId).lastPathComponent)
					.scaledFont(.subheadline)
					.fontWeight(.semibold)

				if !platforms.isEmpty {
					Text(platforms.joined(separator: " · "))
						.scaledFont(.caption)
						.foregroundColor(.secondary)
				}

				Spacer()
			}
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.help(groupId)
	}

	private func repoGroupDetails(groupId: String, settings: RepoGroupSettings) -> some View {
		let hasYouTrack = !YouTrackURLBuilder.normalizedBase(settings.youtrackBaseURL).isEmpty
		return VStack(alignment: .leading, spacing: 8) {
			HStack(spacing: 20) {
				Toggle("iOS", isOn: Binding(
					get: { settings.supportsIOS },
					set: { store.send(.setGroupSupportsIOS(groupId: groupId, value: $0)) }
				))

				Toggle("macOS", isOn: Binding(
					get: { settings.supportsMacOS },
					set: { store.send(.setGroupSupportsMacOS(groupId: groupId, value: $0)) }
				))

				Toggle("Android", isOn: Binding(
					get: { settings.supportsAndroid },
					set: { store.send(.setGroupSupportsAndroid(groupId: groupId, value: $0)) }
				))

				if settings.usesXcode {
					Toggle("Tuist", isOn: Binding(
						get: { settings.supportsTuist },
						set: { store.send(.setGroupSupportsTuist(groupId: groupId, value: $0)) }
					))

					Toggle("XcodeGen", isOn: Binding(
						get: { settings.supportsXcodeGen },
						set: { store.send(.setGroupSupportsXcodeGen(groupId: groupId, value: $0)) }
					))
				}

				Toggle("Web", isOn: Binding(
					get: { settings.supportsWeb },
					set: { store.send(.setGroupSupportsWeb(groupId: groupId, value: $0)) }
				))
			}

			if settings.usesXcode {
				HStack {
					Text("Xcode Project Path")
						.scaledFont(.caption)
						.foregroundColor(.secondary)
						.frame(width: 140, alignment: .leading)
					TextField("e.g. ios/MyApp", text: Binding(
						get: { settings.iosSubfolderPath },
						set: { store.send(.setGroupIOSSubfolderPath(groupId: groupId, path: $0)) }
					))
					.textFieldStyle(.roundedBorder)
					.scaledFont(.body, design: .monospaced)
				}

				HStack {
					Text("Xcode File Type")
						.scaledFont(.caption)
						.foregroundColor(.secondary)
						.frame(width: 140, alignment: .leading)
					Picker("Xcode File Type", selection: Binding(
						get: { settings.xcodeFilePreference },
						set: { store.send(.setGroupXcodeFilePreference(groupId: groupId, preference: $0)) }
					)) {
						ForEach(RepoGroupSettings.XcodeFile.allCases, id: \.self) { pref in
							Text(pref.displayName).tag(pref)
						}
					}
					.pickerStyle(.segmented)
					.labelsHidden()
				}
			}

			if settings.supportsIOS, settings.supportsAndroid {
				HStack {
					Text("Mobile Subfolder Path")
						.scaledFont(.caption)
						.foregroundColor(.secondary)
						.frame(width: 140, alignment: .leading)
					TextField("e.g. mobile/App", text: Binding(
						get: { settings.mobileSubfolderPath },
						set: { store.send(.setGroupMobileSubfolderPath(groupId: groupId, path: $0)) }
					))
					.textFieldStyle(.roundedBorder)
					.scaledFont(.body, design: .monospaced)
				}
			}

			if settings.supportsWeb {
				HStack {
					Text("Web Index Path")
						.scaledFont(.caption)
						.foregroundColor(.secondary)
						.frame(width: 140, alignment: .leading)
					TextField("e.g. dist/index.html", text: Binding(
						get: { settings.webIndexPath },
						set: { store.send(.setGroupWebIndexPath(groupId: groupId, path: $0)) }
					))
					.textFieldStyle(.roundedBorder)
					.scaledFont(.body, design: .monospaced)
				}
			}

			HStack {
				Text("Default Branch")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.frame(width: 140, alignment: .leading)
				TextField("master / main (auto)", text: Binding(
					get: { settings.defaultBranch },
					set: { store.send(.setGroupDefaultBranch(groupId: groupId, value: $0)) }
				))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)
			}

			HStack {
				Text("Terminal Command")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.frame(width: 140, alignment: .leading)
				TextField("Overrides the global startup command (empty = use global)", text: Binding(
					get: { settings.terminalStartupCommand },
					set: { store.send(.setGroupTerminalStartupCommand(groupId: groupId, value: $0)) }
				))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)
			}

			HStack {
				Spacer()
					.frame(width: 140)
				Toggle("Don't run the global startup command", isOn: Binding(
					get: { settings.skipGlobalTerminalStartupCommand },
					set: { store.send(.setGroupSkipGlobalTerminalStartupCommand(groupId: groupId, value: $0)) }
				))
				.scaledFont(.caption)
				// A command of the group's own always wins, so the toggle only matters while it is blank.
				.disabled(!settings.terminalStartupCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
			}

			HStack {
				Text("Ticket ID Regex")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.frame(width: 140, alignment: .leading)
				TextField("e.g. MOB-[0-9]+", text: Binding(
					get: { settings.ticketIdRegex },
					set: { store.send(.setGroupTicketIdRegex(groupId: groupId, regex: $0)) }
				))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)
			}

			HStack {
				Text("YouTrack URL")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.frame(width: 140, alignment: .leading)
				TextField("https://org.youtrack.cloud (empty = disabled)", text: Binding(
					get: { settings.youtrackBaseURL },
					set: { store.send(.setGroupYouTrackBaseURL(groupId: groupId, value: $0)) }
				))
				.textFieldStyle(.roundedBorder)
				.scaledFont(.body, design: .monospaced)
			}

			HStack {
				Text("New Worktree Dialog Opens On")
					.scaledFont(.caption)
					.foregroundColor(.secondary)
					.frame(width: 140, alignment: .leading)
				Picker("New Worktree Dialog Opens On", selection: Binding(
					get: { settings.openingWorktreeSource(fallback: store.defaultWorktreeSource, hasYouTrack: hasYouTrack) },
					set: { store.send(.setGroupDefaultWorktreeSource(groupId: groupId, source: $0)) }
				)) {
					ForEach(WorktreeSource.offered(hasYouTrack: hasYouTrack), id: \.self) { source in
						Text(source.title).tag(source)
					}
				}
				.pickerStyle(.segmented)
				.labelsHidden()
				.fixedSize()
			}

			Divider()
				.padding(.vertical, 4)

			VStack(alignment: .leading, spacing: 6) {
				Text("Files to copy into new worktrees")
					.scaledFont(.subheadline)
					.fontWeight(.semibold)
				WorktreeCopyPatternsHelp()

				ForEach(Array(settings.worktreeCopyPaths.enumerated()), id: \.offset) { index, path in
					HStack {
						TextField("e.g. .env* or config/local/", text: Binding(
							get: { path },
							set: { newValue in
								var updated = settings.worktreeCopyPaths
								guard index < updated.count else { return }
								updated[index] = newValue
								store.send(.setGroupWorktreeCopyPaths(groupId: groupId, value: updated))
							}
						))
						.textFieldStyle(.roundedBorder)
						.scaledFont(.body, design: .monospaced)

						Button {
							var updated = settings.worktreeCopyPaths
							guard index < updated.count else { return }
							updated.remove(at: index)
							store.send(.setGroupWorktreeCopyPaths(groupId: groupId, value: updated))
						} label: {
							Image(systemName: "minus.circle")
						}
						.buttonStyle(.borderless)
						.help("Remove pattern")
					}
				}

				Button {
					var updated = settings.worktreeCopyPaths
					updated.append("")
					store.send(.setGroupWorktreeCopyPaths(groupId: groupId, value: updated))
				} label: {
					Label("Add pattern", systemImage: "plus.circle")
						.scaledFont(.caption)
				}
				.buttonStyle(.borderless)
				.padding(.top, 2)
			}
		}
	}
}

/// How the patterns under "Files to copy into new worktrees" work: a sentence, and the examples
/// folded away until asked for.
struct WorktreeCopyPatternsHelp: View {
	@State
	var isExpanded = false

	private static let examples: [LocalizedStringKey] = [
		"`.env` – in any folder, except ignored ones such as `node_modules/`",
		"`/.env` – only in the repository's root folder",
		"`config/local/` – the whole folder",
		"`vendor/**/config.json` – at any depth inside `vendor/`",
		"`.env*`, and `!.env.test` as a separate entry below it – all of them but `.env.test`",
		"`config/*`, and `!config/secret` as a separate entry below it – all but that file. Below `config/` the `!` would do nothing",
	]

	private static let precedence: [LocalizedStringKey] = [
		"In this list, the last pattern that matches a file wins, so put `!` entries below the ones they narrow.",
		"A file is copied if this list or the repository's `.worktreeinclude` selects it. A `!` here does not stop `.worktreeinclude` from copying a file, nor the other way round.",
	]

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text("Gitignored files copied from this repository into each new worktree, one `.gitignore` pattern per entry.")

			Button {
				withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
			} label: {
				HStack(spacing: 4) {
					Image(systemName: "chevron.right")
						.rotationEffect(.degrees(isExpanded ? 90 : 0))
						.accessibilityHidden(true)
					Text("Examples and precedence")
				}
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

			if isExpanded {
				bullets(Self.examples)
				Text("Which pattern wins:")
				bullets(Self.precedence)
			}
		}
		.scaledFont(.caption)
		.foregroundStyle(.secondary)
		.fixedSize(horizontal: false, vertical: true)
	}

	private func bullets(_ lines: [LocalizedStringKey]) -> some View {
		VStack(alignment: .leading, spacing: 2) {
			ForEach(lines.indices, id: \.self) { index in
				HStack(alignment: .firstTextBaseline, spacing: 4) {
					Text(verbatim: "•")
					Text(lines[index])
				}
			}
		}
		.padding(.leading, 6)
	}
}

#Preview {
	SettingsView(
		store: Store(initialState: SettingsReducer.State()) {
			SettingsReducer()
		},
		updates: { EmptyView() }
	)
}
