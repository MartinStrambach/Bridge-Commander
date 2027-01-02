import ActionButtons
import AppSettings
import ComposableArchitecture
import Foundation
import GitCore
import Testing
import ToolsIntegration
@testable import RepositoryFeature

// The iOS and macOS group toggles share the Xcode button, Tuist and the Xcode project path;
// only iOS brings the simulator and counts towards the mobile subfolder.
@Suite("Repository platform settings")
@MainActor
struct RepositoryPlatformSettingsTests {
	@Test("Run leaves the simulator out only for a group with macOS and no iOS")
	func rowIsMacOnly() {
		#expect(row(supportsMacOS: true).isMacOnly)
		#expect(!row(supportsIOS: true, supportsMacOS: true).isMacOnly)
		#expect(!row(supportsIOS: true).isMacOnly)
		#expect(!row().isMacOnly)
	}

	@Test("a macOS group's rows get the Xcode project path but stay non-iOS")
	func macOSGroupRows() async {
		@Shared(.groupSettings) var groupSettings: [String: RepoGroupSettings] = [:]
		$groupSettings.withLock {
			$0 = ["/repos/mac": RepoGroupSettings(supportsMacOS: true, iosSubfolderPath: "App", supportsTuist: true)]
		}
		let store = makeStore()
		store.exhaustivity = .off

		await store.send(.didScanGroup(rootPath: "/repos/mac", rows: [mainRepo("/repos/mac")]))

		let header = store.state.repositoryGroups[id: "/repos/mac"]?.header
		#expect(header?.settings.supportsMacOS == true)
		#expect(header?.settings.supportsIOS == false)
		#expect(header?.settings.usesXcode == true)
		#expect(header?.settings.supportsTuist == true)
		#expect(header?.xcodeButton.iosSubfolderPath == "App")
		#expect(header?.tuistButton.iosSubfolderPath == "App")
	}

	@Test("switching a group from iOS to macOS updates its existing rows")
	func groupSettingsChangeAppliesMacOS() async {
		@Shared(.groupSettings) var groupSettings: [String: RepoGroupSettings] = [:]
		$groupSettings.withLock { $0 = ["/repos/app": RepoGroupSettings(supportsIOS: true)] }
		let store = makeStore()
		store.exhaustivity = .off

		await store.send(.didScanGroup(rootPath: "/repos/app", rows: [mainRepo("/repos/app")]))
		#expect(store.state.repositoryGroups[id: "/repos/app"]?.header.settings.supportsIOS == true)

		$groupSettings.withLock { $0 = ["/repos/app": RepoGroupSettings(supportsMacOS: true, iosSubfolderPath: "mac")] }
		await store.send(.view(.groupSettingsChanged))

		let header = store.state.repositoryGroups[id: "/repos/app"]?.header
		#expect(header?.settings.supportsIOS == false)
		#expect(header?.settings.supportsMacOS == true)
		#expect(header?.settings.usesXcode == true)
		#expect(header?.xcodeButton.iosSubfolderPath == "mac")
	}

	@Test("macOS with Android does not move tools into the mobile subfolder")
	func macOSIsNotMobile() async {
		@Shared(.groupSettings) var groupSettings: [String: RepoGroupSettings] = [:]
		$groupSettings.withLock {
			$0 = ["/repos/mac": RepoGroupSettings(supportsMacOS: true, supportsAndroid: true, mobileSubfolderPath: "mobile")]
		}
		let store = makeStore()
		store.exhaustivity = .off

		await store.send(.didScanGroup(rootPath: "/repos/mac", rows: [mainRepo("/repos/mac")]))

		let header = store.state.repositoryGroups[id: "/repos/mac"]?.header
		#expect(header?.terminalButton.mobileSubfolderPath == "")
		#expect(header?.claudeCodeButton.mobileSubfolderPath == "")
		#expect(header?.androidStudioButton.mobileSubfolderPath == "")
	}

	/// Whatever a setting reaches in a new row, a change of it has to reach in one already there.
	@Test("a row whose settings changed is the same as one created with them")
	func changedSettingsMatchNewRow() {
		let settings = RepoGroupSettings(
			supportsIOS: true,
			supportsAndroid: true,
			mobileSubfolderPath: "mobile",
			iosSubfolderPath: "ios",
			supportsTuist: true,
			supportsXcodeGen: true,
			ticketIdRegex: "[A-Z]+-\\d+",
			xcodeFilePreference: .project,
			supportsWeb: true,
			webIndexPath: "dist/index.html",
			defaultBranch: "develop",
			youtrackBaseURL: "https://youtrack.example.com"
		)
		let configured = ticketRow(settings)
		let unconfigured = ticketRow(RepoGroupSettings())
		#expect(configured.ticketButton?.ticketId == "MOB-1")
		#expect(configured.webButton != nil)

		var row = unconfigured
		row.apply(settings)
		expectNoDifference(row, configured)

		row.apply(RepoGroupSettings())
		expectNoDifference(row, unconfigured)
	}

	// MARK: - Helpers

	private func ticketRow(_ settings: RepoGroupSettings) -> RepositoryRowReducer.State {
		RepositoryRowReducer.State(
			path: "/repos/app-feature",
			name: "app-feature",
			branchName: "MOB-1_feature",
			isWorktree: true,
			repositoryPath: "/repos/app",
			settings: settings
		)
	}

	private func row(supportsIOS: Bool = false, supportsMacOS: Bool = false) -> RepositoryRowReducer.State {
		RepositoryRowReducer.State(
			path: "/repos/app",
			name: "app",
			branchName: "main",
			settings: RepoGroupSettings(supportsIOS: supportsIOS, supportsMacOS: supportsMacOS)
		)
	}

	private func makeStore() -> TestStoreOf<RepositoryListReducer> {
		TestStore(initialState: RepositoryListReducer.State()) {
			RepositoryListReducer()
		} withDependencies: {
			$0.continuousClock = ImmediateClock()
			$0[GitClient.self].getCurrentBranch = { _ in
				GitPorcelainStatus(parsing: "", didSucceed: false)
			}
			$0[XcodeClient.self].findXcodeProject = { _, _, _ in nil }
			$0[LastOpenedDirectoryClient.self].load = { nil }
		}
	}

	private func mainRepo(_ path: String) -> ScannedRepository {
		ScannedRepository(
			path: path,
			name: URL(fileURLWithPath: path).lastPathComponent,
			directory: path,
			isWorktree: false,
			branchName: "master"
		)
	}
}
