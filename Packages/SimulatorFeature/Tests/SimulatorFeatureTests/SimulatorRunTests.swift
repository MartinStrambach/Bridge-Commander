import ComposableArchitecture
import CoreGraphics
import Foundation
import Testing
@testable import SimulatorFeature

@Suite("Run on the simulator")
struct SimulatorRunTests {
	// MARK: - Schemes

	/// A scheme whose Run action launches `name`, the target `target` of `App.xcodeproj` beside
	/// the scheme's container.
	private static func scheme(launching name: String?, target: String = "X", inLaunchAction: Bool = true) -> Data {
		let reference = name.map {
			"""
			<BuildableReference BuildableIdentifier = "primary" BlueprintIdentifier = "\(target)" BuildableName = "\($0)" \
			BlueprintName = "X" ReferencedContainer = "container:App.xcodeproj"/>
			"""
		} ?? ""
		let runnable = "<BuildableProductRunnable runnableDebuggingMode = \"0\">\(reference)</BuildableProductRunnable>"
		return Data("""
		<?xml version="1.0" encoding="UTF-8"?>
		<Scheme version = "1.7">
		   <BuildAction>
		      <BuildActionEntries>
		         <BuildActionEntry>
		            <BuildableReference BuildableName = "Framework.framework"/>
		         </BuildActionEntry>
		      </BuildActionEntries>
		   </BuildAction>
		   <TestAction>
		      <MacroExpansion>
		         <BuildableReference BuildableName = "Other.app"/>
		      </MacroExpansion>
		   </TestAction>
		   \(inLaunchAction ? "<LaunchAction buildConfiguration = \"Debug\">\(runnable)</LaunchAction>" : "<ProfileAction>\(runnable)</ProfileAction>")
		</Scheme>
		""".utf8)
	}

	@Test("a scheme's runnable app is what its Run action launches")
	func runnableProductOfLaunchAction() {
		#expect(XcodeSchemeScanner.runnableProductName(inScheme: Self.scheme(launching: "MyApp.app")) == "MyApp.app")
	}

	@Test("schemes that launch nothing, or not an app, are not runnable")
	func nonAppSchemesAreSkipped() {
		#expect(XcodeSchemeScanner.runnableProductName(inScheme: Self.scheme(launching: nil)) == nil)
		#expect(XcodeSchemeScanner.runnableProductName(inScheme: Self.scheme(launching: "Tool")) == nil)
		#expect(XcodeSchemeScanner.runnableProductName(inScheme: Self.scheme(launching: "App.app", inLaunchAction: false)) == nil)
	}

	@Test("a workspace's projects resolve against nested groups")
	func workspaceProjectPaths() {
		let contents = Data("""
		<?xml version="1.0" encoding="UTF-8"?>
		<Workspace version = "1.0">
		   <FileRef location = "group:MyApp/MyApp.xcodeproj"></FileRef>
		   <FileRef location = "group:README.md"></FileRef>
		   <Group location = "container:" name = "Dependencies">
		      <FileRef location = "group:Tuist/Facebook.xcodeproj"></FileRef>
		      <Group location = "group:Nested">
		         <FileRef location = "group:../Inner.xcodeproj"></FileRef>
		      </Group>
		      <Group name = "Folder only">
		         <FileRef location = "group:Plain.xcodeproj"></FileRef>
		      </Group>
		   </Group>
		   <FileRef location = "absolute:/elsewhere/Other.xcodeproj"></FileRef>
		</Workspace>
		""".utf8)

		let paths = XcodeSchemeScanner.projectPaths(inWorkspaceContents: contents, workspaceDirectory: "/repo/ios")

		#expect(paths == [
			"/repo/ios/MyApp/MyApp.xcodeproj",
			"/repo/ios/Tuist/Facebook.xcodeproj",
			"/repo/ios/Inner.xcodeproj",
			"/repo/ios/Plain.xcodeproj",
			"/elsewhere/Other.xcodeproj",
		])
	}

	@Test("the scanner reads shared and user schemes of the workspace's projects")
	func scannerFindsRunnableSchemes() throws {
		let root = FileManager.default.temporaryDirectory.appending(component: "SchemeScan-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: root) }
		let workspace = root.appending(component: "App.xcworkspace")
		let project = root.appending(component: "App/App.xcodeproj")
		let shared = project.appending(component: "xcshareddata/xcschemes")
		let user = project.appending(component: "xcuserdata/tester.xcuserdatad/xcschemes")
		for folder in [workspace, shared, user] {
			try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		}
		try Data(#"<Workspace><FileRef location = "group:App/App.xcodeproj"/></Workspace>"#.utf8)
			.write(to: workspace.appending(component: "contents.xcworkspacedata"))
		try Self.scheme(launching: "App.app").write(to: shared.appending(component: "App.xcscheme"))
		try Self.scheme(launching: "App.app").write(to: shared.appending(component: "Widgets.xcscheme"))
		try Self.scheme(launching: "Kit.framework").write(to: shared.appending(component: "Kit.xcscheme"))
		try Self.scheme(launching: "Debug.app").write(to: user.appending(component: "app debug.xcscheme"))
		try Self.scheme(launching: "Other.app").write(to: user.appending(component: "App.xcscheme"))

		let scan = XcodeSchemeScanner.scanSchemeFiles(in: workspace.path(percentEncoded: false), userName: "tester")

		#expect(scan.foundSchemeFiles)
		#expect(scan.schemes == [
			XcodeScheme(name: "App", productName: "App.app"),
			XcodeScheme(name: "app debug", productName: "Debug.app"),
			XcodeScheme(name: "Widgets", productName: "App.app"),
		])
	}

	@Test("a project with no scheme files is told from one whose schemes run nothing")
	func noSchemeFiles() throws {
		let project = FileManager.default.temporaryDirectory.appending(component: "NoSchemes-\(UUID().uuidString).xcodeproj")
		defer { try? FileManager.default.removeItem(at: project) }
		try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

		let scan = XcodeSchemeScanner.scanSchemeFiles(in: project.path(percentEncoded: false), userName: "tester")

		#expect(!scan.foundSchemeFiles)
		#expect(scan.schemes.isEmpty)
	}

	// MARK: - Platform

	/// A project file with `projectSettings` at the project level and two targets: "Mac App" with
	/// `macSettings` (id `MAC`) and "Phone" with `iOSSettings` (id `IOS`).
	private static func projectFile(projectSettings: String, macSettings: String, iOSSettings: String) -> Data {
		Data("""
		// !$*UTF8*$!
		{
			archiveVersion = 1;
			objects = {
				ROOT /* Project object */ = {
					isa = PBXProject;
					buildConfigurationList = PL /* Build configuration list for PBXProject */;
					targets = (MAC, IOS);
				};
				PL = {isa = XCConfigurationList; buildConfigurations = (PD, PR); defaultConfigurationName = Release;};
				PD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {\(projectSettings)};};
				PR = {isa = XCBuildConfiguration; name = Release; buildSettings = {\(projectSettings)};};
				MAC /* Mac */ = {isa = PBXNativeTarget; name = "Mac App"; buildConfigurationList = ML;};
				ML = {isa = XCConfigurationList; buildConfigurations = (MD); defaultConfigurationName = Debug;};
				MD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {\(macSettings)};};
				IOS = {isa = PBXNativeTarget; name = Phone; buildConfigurationList = IL;};
				IL = {isa = XCConfigurationList; buildConfigurations = (ID); defaultConfigurationName = Debug;};
				ID = {isa = XCBuildConfiguration; name = Debug; buildSettings = {\(iOSSettings)};};
			};
			rootObject = ROOT;
		}
		""".utf8)
	}

	@Test("the platform comes from SUPPORTED_PLATFORMS, else SDKROOT")
	func platformFromBuildSettings() {
		#expect(XcodeTargetPlatform.platform(buildSettings: ["SDKROOT": "macosx"]) == .macOS)
		#expect(XcodeTargetPlatform.platform(buildSettings: ["SDKROOT": "iphoneos"]) == .iOS)
		#expect(XcodeTargetPlatform.platform(buildSettings: ["SDKROOT": "appletvos"]) == nil)
		#expect(XcodeTargetPlatform.platform(buildSettings: [:]) == nil)
		// A multiplatform target runs on the simulator, which the pane is for.
		#expect(XcodeTargetPlatform.platform(buildSettings: [
			"SDKROOT": "auto",
			"SUPPORTED_PLATFORMS": "iphoneos iphonesimulator macosx",
		]) == .iOS)
		#expect(XcodeTargetPlatform.platform(buildSettings: ["SDKROOT": "iphoneos", "SUPPORTED_PLATFORMS": "macosx"]) == .macOS)
		#expect(XcodeTargetPlatform.platform(buildSettings: ["SUPPORTED_PLATFORMS": ["macosx"]]) == .macOS)
		#expect(XcodeTargetPlatform.platform(buildSettings: ["SDKROOT": "macosx", "SUPPORTED_PLATFORMS": "$(inherited)"]) == .macOS)
	}

	@Test("a target inherits the project's settings and overrides them")
	func targetSettingsOverProject() throws {
		let data = Self.projectFile(
			projectSettings: "SDKROOT = macosx;",
			macSettings: "PRODUCT_NAME = Mac;",
			iOSSettings: "SDKROOT = iphoneos;"
		)
		let objects = try #require(XcodeTargetPlatform.objects(inProjectFile: data))

		#expect(XcodeTargetPlatform.platform(ofTarget: "MAC", objects: objects, configuration: "Debug") == .macOS)
		#expect(XcodeTargetPlatform.platform(ofTarget: "IOS", objects: objects, configuration: "Debug") == .iOS)
		#expect(XcodeTargetPlatform.platform(ofTarget: "NONE", objects: objects, configuration: "Debug") == nil)
	}

	@Test("the scheme's configuration decides, else the list's default")
	func configurationChoice() throws {
		let data = Data("""
		{
			objects = {
				ROOT = {isa = PBXProject; buildConfigurationList = PL;};
				PL = {isa = XCConfigurationList; buildConfigurations = (PD, PR); defaultConfigurationName = Release;};
				PD = {isa = XCBuildConfiguration; name = Debug; buildSettings = {SDKROOT = iphoneos;};};
				PR = {isa = XCBuildConfiguration; name = Release; buildSettings = {SDKROOT = macosx;};};
				T = {isa = PBXNativeTarget; name = T;};
			};
		}
		""".utf8)
		let objects = try #require(XcodeTargetPlatform.objects(inProjectFile: data))

		#expect(XcodeTargetPlatform.platform(ofTarget: "T", objects: objects, configuration: "Debug") == .iOS)
		#expect(XcodeTargetPlatform.platform(ofTarget: "T", objects: objects, configuration: nil) == .macOS)
	}

	@Test("the scanner reads each scheme's platform from the project it references")
	func scannerReadsPlatform() throws {
		let root = FileManager.default.temporaryDirectory.appending(component: "SchemePlatform-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: root) }
		let project = root.appending(component: "Sub/App.xcodeproj")
		let shared = project.appending(component: "xcshareddata/xcschemes")
		try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
		try Self.projectFile(projectSettings: "SDKROOT = iphoneos;", macSettings: "SDKROOT = macosx;", iOSSettings: "")
			.write(to: project.appending(component: "project.pbxproj"))
		try Self.scheme(launching: "Mac.app", target: "MAC").write(to: shared.appending(component: "Mac.xcscheme"))
		try Self.scheme(launching: "Phone.app", target: "IOS").write(to: shared.appending(component: "Phone.xcscheme"))
		try Self.scheme(launching: "Lost.app", target: "GONE").write(to: shared.appending(component: "Lost.xcscheme"))

		let scan = XcodeSchemeScanner.scanSchemeFiles(in: project.path(percentEncoded: false), userName: "tester")

		#expect(scan.schemes == [
			XcodeScheme(name: "Lost", productName: "Lost.app", platform: nil),
			XcodeScheme(name: "Mac", productName: "Mac.app", platform: .macOS),
			XcodeScheme(name: "Phone", productName: "Phone.app", platform: .iOS),
		])
		var projects = XcodeTargetPlatform.Projects()
		#expect(projects.platform(ofTargetNamed: "Mac App", inProject: project.path(percentEncoded: false)) == .macOS)
		// Read once: the second answer comes without the file.
		try FileManager.default.removeItem(at: project)
		#expect(projects.platform(ofTargetNamed: "Phone", inProject: project.path(percentEncoded: false)) == .iOS)
	}

	@Test("xcodebuild -list's schemes are read for a project and for a workspace")
	func listedSchemeNames() {
		let project = Data(#"{"project":{"configurations":["Debug"],"name":"App","schemes":["App","Kit"],"targets":["App"]}}"#.utf8)
		let workspace = Data(#"{"workspace":{"name":"App","schemes":["App"]}}"#.utf8)

		#expect(XcodeSchemeScanner.schemeNames(inListJSON: project) == ["App", "Kit"])
		#expect(XcodeSchemeScanner.schemeNames(inListJSON: workspace) == ["App"])
		#expect(XcodeSchemeScanner.schemeNames(inListJSON: Data("xcodebuild: error".utf8)).isEmpty)
	}

	// MARK: - Command

	@Test("words with shell syntax are single-quoted, plain ones left bare")
	func shellQuoting() {
		#expect(SimulatorRunCommand.shellQuoted("/repo/ios/App.xcworkspace") == "/repo/ios/App.xcworkspace")
		#expect(SimulatorRunCommand.shellQuoted("iPhone 17 Pro") == "'iPhone 17 Pro'")
		#expect(SimulatorRunCommand.shellQuoted("it's $HOME") == #"'it'\''s $HOME'"#)
		#expect(SimulatorRunCommand.shellQuoted("") == "''")
		#expect(SimulatorRunCommand.shellQuoted("Žluťoučký") == "'Žluťoučký'")
	}

	@Test("the command passes the project, scheme, product and device to the script")
	func command() {
		let device = SimulatorDevice(
			id: "ABC-123",
			name: "iPhone 17 Pro",
			runtimeName: "iOS 27.0",
			state: .booted,
			screenPixelSize: CGSize(width: 1206, height: 2622),
			screenScale: 3
		)
		let command = SimulatorRunCommand.command(
			scriptPath: "/Users/me/Library/Application Support/bc/Scripts/run-ios-app.sh",
			projectPath: "/repo/ios/App.xcworkspace",
			scheme: XcodeScheme(name: "App", productName: "App.app"),
			device: device
		)

		#expect(command == "/bin/bash '/Users/me/Library/Application Support/bc/Scripts/run-ios-app.sh' /repo/ios/App.xcworkspace App App.app ABC-123 'iPhone 17 Pro'")

		let madeUp = SimulatorRunCommand.command(
			scriptPath: "/s.sh",
			projectPath: "/repo/App.xcodeproj",
			scheme: XcodeScheme(name: "App", productName: nil),
			device: device
		)
		#expect(madeUp == "/bin/bash /s.sh /repo/App.xcodeproj App '' ABC-123 'iPhone 17 Pro'")

		let mac = SimulatorRunCommand.command(
			scriptPath: "/s.sh",
			projectPath: "/repo/App.xcodeproj",
			scheme: XcodeScheme(name: "App", productName: "App.app", platform: .macOS),
			device: device
		)
		#expect(mac == "/bin/bash /s.sh /repo/App.xcodeproj App App.app mac 'My Mac'")
	}

	@Test("a hostile project, scheme or product name reaches the script as it is, and runs nothing")
	func hostileNamesStayWords() throws {
		let url = FileManager.default.temporaryDirectory.appending(component: "arguments-\(UUID().uuidString).sh")
		defer { try? FileManager.default.removeItem(at: url) }
		try "printf '%s\\n' \"$@\"".write(to: url, atomically: true, encoding: .utf8)
		let project = "/repo/$(echo ran)/It's `echo ran`.xcodeproj"
		let scheme = "A & B; echo \"ran\""
		let product = "$(echo ran) > x.app"
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/bin/bash")
		process.arguments = ["-c", SimulatorRunCommand.command(
			scriptPath: url.path(percentEncoded: false),
			projectPath: project,
			scheme: XcodeScheme(name: scheme, productName: product, platform: .macOS),
			device: nil
		)]
		let output = Pipe()
		process.standardOutput = output
		try process.run()
		let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
		process.waitUntilExit()

		#expect(printed.split(separator: "\n").map(String.init) == [project, scheme, product, "mac", "My Mac"])
	}

	@Test("the script is valid bash")
	func scriptParses() throws {
		let url = FileManager.default.temporaryDirectory.appending(component: "run-\(UUID().uuidString).sh")
		defer { try? FileManager.default.removeItem(at: url) }
		try SimulatorRunCommand.script.write(to: url, atomically: true, encoding: .utf8)
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/bin/bash")
		process.arguments = ["-n", url.path(percentEncoded: false)]
		try process.run()
		process.waitUntilExit()
		#expect(process.terminationStatus == 0)
		#expect(SimulatorRunCommand.script.hasPrefix("#!/bin/bash\n"))
	}
}

@MainActor
struct SimulatorPaneRunTests {
	private nonisolated static let device = SimulatorDevice(
		id: "A",
		name: "iPhone",
		runtimeName: "iOS 27.0",
		state: .booted,
		screenPixelSize: CGSize(width: 1206, height: 2622),
		screenScale: 3
	)

	private nonisolated static let schemes = [
		XcodeScheme(name: "App", productName: "App.app"),
		XcodeScheme(name: "Widgets", productName: "App.app"),
	]

	@Test("a project's schemes load with the one named after it chosen")
	func schemesLoadWithProjectNamedChosen() async {
		let store = TestStore(initialState: SimulatorPaneReducer.State()) {
			SimulatorPaneReducer()
		} withDependencies: {
			$0[SimulatorClient.self].runnableSchemes = { _ in [XcodeScheme(name: "Alpha", productName: "A.app")] + Self.schemes }
			$0[SimulatorClient.self].storedSchemeName = { _ in nil }
		}

		await store.send(.projectChanged("/repo/ios/App.xcworkspace")) {
			$0.projectPath = "/repo/ios/App.xcworkspace"
		}
		await store.receive(.schemesLoaded([XcodeScheme(name: "Alpha", productName: "A.app")] + Self.schemes, storedName: nil)) {
			$0.schemes = [XcodeScheme(name: "Alpha", productName: "A.app")] + Self.schemes
			$0.hasLoadedSchemes = true
			$0.selectedSchemeName = "App"
		}
	}

	@Test("the scheme last run wins, and is looked up by the project's file name")
	func storedSchemeWins() async {
		let askedFor = LockIsolated<String?>(nil)
		let store = TestStore(initialState: SimulatorPaneReducer.State()) {
			SimulatorPaneReducer()
		} withDependencies: {
			$0[SimulatorClient.self].runnableSchemes = { _ in Self.schemes }
			$0[SimulatorClient.self].storedSchemeName = { name in
				askedFor.setValue(name)
				return "Widgets"
			}
		}

		await store.send(.projectChanged("/worktrees/feature/ios/App.xcworkspace")) {
			$0.projectPath = "/worktrees/feature/ios/App.xcworkspace"
		}
		await store.receive(.schemesLoaded(Self.schemes, storedName: "Widgets")) {
			$0.schemes = Self.schemes
			$0.hasLoadedSchemes = true
			$0.selectedSchemeName = "Widgets"
		}
		#expect(askedFor.value == "App.xcworkspace")
	}

	@Test("a repository without a project has nothing to run")
	func noProjectClearsSchemes() async {
		var initial = SimulatorPaneReducer.State()
		initial.projectPath = "/repo/App.xcodeproj"
		initial.schemes = Self.schemes
		initial.selectedSchemeName = "App"
		let store = TestStore(initialState: initial) {
			SimulatorPaneReducer()
		}

		await store.send(.projectChanged(nil)) {
			$0.projectPath = nil
			$0.schemes = []
			$0.selectedSchemeName = nil
			$0.hasLoadedSchemes = true
		}
		#expect(!store.state.canRun)
	}

	@Test("in a macOS-only repository every scheme runs on this Mac, and another project's are gone at once")
	func macOnlyRepositoryRunsSchemesOnMac() async {
		var initial = SimulatorPaneReducer.State()
		initial.projectPath = "/repo/ios/Other.xcodeproj"
		initial.schemes = Self.schemes
		initial.selectedSchemeName = "Widgets"
		initial.devices = [Self.device]
		initial.selectedDeviceId = "A"
		let store = TestStore(initialState: initial) {
			SimulatorPaneReducer()
		} withDependencies: {
			$0[SimulatorClient.self].runnableSchemes = { _ in
				[
					XcodeScheme(name: "Both", productName: "Both.app", platform: .iOS),
					XcodeScheme(name: "Unknown", productName: "Unknown.app"),
				]
			}
			$0[SimulatorClient.self].storedSchemeName = { _ in nil }
		}
		let onMac = [
			XcodeScheme(name: "Both", productName: "Both.app", platform: .macOS),
			XcodeScheme(name: "Unknown", productName: "Unknown.app", platform: .macOS),
		]

		await store.send(.projectChanged("/repo/mac/App.xcodeproj", isMacOnly: true)) {
			$0.projectPath = "/repo/mac/App.xcodeproj"
			$0.isMacOnly = true
			$0.schemes = []
		}
		#expect(!store.state.canRun)
		await store.receive(.schemesLoaded(onMac, storedName: nil)) {
			$0.schemes = onMac
			$0.selectedSchemeName = "Both"
			$0.hasLoadedSchemes = true
		}
		#expect(store.state.canRun)

		// iOS turned on in Settings: the same project's schemes are placed again before Run.
		await store.send(.projectChanged("/repo/mac/App.xcodeproj")) {
			$0.isMacOnly = false
			$0.schemes = []
			$0.hasLoadedSchemes = false
		}
		store.exhaustivity = .off
		await store.receive(\.schemesLoaded)
		#expect(store.state.schemes.map(\.platform) == [.iOS, nil])
	}

	@Test("Run asks for the run tab with the command for the scheme and the shown device")
	func runRequestsTab() async {
		var initial = SimulatorPaneReducer.State()
		initial.projectPath = "/repo/App.xcworkspace"
		initial.schemes = Self.schemes
		initial.selectedSchemeName = "Widgets"
		initial.devices = [Self.device]
		initial.selectedDeviceId = "A"
		initial.repositoryPath = "/repo"
		let stored = LockIsolated<[String: String]>([:])
		let store = TestStore(initialState: initial) {
			SimulatorPaneReducer()
		} withDependencies: {
			$0[SimulatorClient.self].storeSchemeName = { name, project in stored.withValue { $0[project] = name } }
			$0[SimulatorClient.self].runCommand = { project, scheme, device in
				"run \(project) \(scheme.name) \(device?.id ?? "none")"
			}
		}

		await store.send(.runButtonTapped)
		await store.receive(.delegate(.runRequested(command: "run /repo/App.xcworkspace Widgets A", title: "Widgets", repositoryPath: "/repo")))
		#expect(stored.value == ["App.xcworkspace": "Widgets"])
	}

	@Test("a Mac app runs on this Mac, with no simulator needed and the one shown left shut down")
	func macAppRunsWithoutDevice() async {
		var shutdown = Self.device
		shutdown.state = .shutdown
		var initial = SimulatorPaneReducer.State()
		initial.projectPath = "/repo/Mac.xcodeproj"
		initial.repositoryPath = "/repo"
		initial.schemes = [XcodeScheme(name: "Mac", productName: "Mac.app", platform: .macOS)]
		initial.selectedSchemeName = "Mac"
		#expect(initial.canRun)
		initial.devices = [shutdown]
		initial.selectedDeviceId = "A"
		let ranOn = LockIsolated<[SimulatorDevice?]>([])
		// `boot` is left unimplemented: booting the simulator would fail the test.
		let store = TestStore(initialState: initial) {
			SimulatorPaneReducer()
		} withDependencies: {
			$0[SimulatorClient.self].storeSchemeName = { _, _ in }
			$0[SimulatorClient.self].runCommand = { _, _, device in
				ranOn.withValue { $0.append(device) }
				return "run mac"
			}
		}

		await store.send(.runButtonTapped)
		await store.receive(.delegate(.runRequested(command: "run mac", title: "Mac", repositoryPath: "/repo")))
		#expect(ranOn.value == [nil])
	}

	@Test("Run boots a shut-down device while the app builds")
	func runBootsShutDownDevice() async {
		var shutdown = Self.device
		shutdown.state = .shutdown
		var initial = SimulatorPaneReducer.State()
		initial.projectPath = "/repo/App.xcworkspace"
		initial.schemes = Self.schemes
		initial.selectedSchemeName = "App"
		initial.devices = [shutdown]
		initial.selectedDeviceId = "A"
		let booted = LockIsolated<[String]>([])
		let store = TestStore(initialState: initial) {
			SimulatorPaneReducer()
		} withDependencies: {
			$0[SimulatorClient.self].storeSchemeName = { _, _ in }
			$0[SimulatorClient.self].runCommand = { _, _, _ in "run" }
			$0[SimulatorClient.self].boot = { id in booted.withValue { $0.append(id) } }
		}
		store.exhaustivity = .off

		await store.send(.runButtonTapped)
		await store.finish()
		await store.skipReceivedActions()
		#expect(booted.value == ["A"])
	}
}
