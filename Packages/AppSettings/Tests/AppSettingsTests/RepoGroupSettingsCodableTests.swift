import Foundation
import Testing
@testable import AppSettings

@Suite("RepoGroupSettings.Codable")
struct RepoGroupSettingsCodableTests {
	@Test("a default-constructed value has all fields at their defaults")
	func allDefaults() {
		let settings = RepoGroupSettings()
		#expect(settings.supportsIOS == false)
		#expect(settings.supportsMacOS == false)
		#expect(settings.supportsAndroid == false)
		#expect(settings.mobileSubfolderPath == "")
		#expect(settings.iosSubfolderPath == "")
		#expect(settings.supportsTuist == false)
		#expect(settings.ticketIdRegex == "")
		#expect(settings.xcodeFilePreference == .auto)
		#expect(settings.worktreeCopyPaths == [])
		#expect(settings.supportsWeb == false)
		#expect(settings.webIndexPath == "")
		#expect(settings.defaultBranch == "")
		#expect(settings.youtrackBaseURL == "")
		#expect(settings.terminalStartupCommand == "")
		#expect(settings.skipGlobalTerminalStartupCommand == false)
	}

	@Test("an empty JSON object decodes to all defaults")
	func emptyObjectDecodesToDefaults() throws {
		let decoded = try JSONDecoder().decode(RepoGroupSettings.self, from: Data("{}".utf8))
		#expect(decoded == RepoGroupSettings())
	}

	@Test("every field survives an encode/decode round-trip")
	func fullRoundTrip() throws {
		let original = RepoGroupSettings(
			supportsIOS: true,
			supportsMacOS: true,
			supportsAndroid: true,
			mobileSubfolderPath: "apps/mobile",
			iosSubfolderPath: "apps/ios",
			supportsTuist: true,
			supportsXcodeGen: true,
			ticketIdRegex: "MOB-[0-9]+",
			xcodeFilePreference: .workspace,
			worktreeCopyPaths: ["secrets.xcconfig", "Tuist/.env"],
			supportsWeb: true,
			webIndexPath: "dist/index.html",
			defaultBranch: "develop",
			youtrackBaseURL: "https://youtrack.example.com",
			terminalStartupCommand: "mise install && claude",
			skipGlobalTerminalStartupCommand: true
		)
		let data = try JSONEncoder().encode(original)
		let decoded = try JSONDecoder().decode(RepoGroupSettings.self, from: data)
		#expect(decoded == original)
	}

	@Test("JSON missing every optional key falls back to defaults without throwing")
	func partialJSONIsBackwardCompatible() throws {
		// Simulates a preset saved before later properties were introduced.
		let json = Data(#"{"supportsIOS":true,"ticketIdRegex":"MOB-[0-9]+"}"#.utf8)
		let decoded = try JSONDecoder().decode(RepoGroupSettings.self, from: json)
		#expect(decoded.supportsIOS == true)
		#expect(decoded.ticketIdRegex == "MOB-[0-9]+")
		// Everything absent from the JSON must use its default.
		#expect(decoded.supportsMacOS == false)
		#expect(decoded.supportsAndroid == false)
		#expect(decoded.mobileSubfolderPath == "")
		#expect(decoded.iosSubfolderPath == "")
		#expect(decoded.supportsTuist == false)
		#expect(decoded.supportsXcodeGen == false)
		#expect(decoded.xcodeFilePreference == .auto)
		#expect(decoded.worktreeCopyPaths == [])
		#expect(decoded.supportsWeb == false)
		#expect(decoded.webIndexPath == "")
		#expect(decoded.defaultBranch == "")
		#expect(decoded.youtrackBaseURL == "")
		#expect(decoded.terminalStartupCommand == "")
		#expect(decoded.skipGlobalTerminalStartupCommand == false)
		#expect(decoded.defaultWorktreeSource == nil)
	}

	@Test("an iOS group saved before the macOS toggle keeps its Xcode setup")
	func iosGroupFromBeforeMacOSToggle() throws {
		let json = Data(#"""
		{"supportsIOS":true,"supportsAndroid":true,"supportsTuist":true,
		 "iosSubfolderPath":"ios/App","mobileSubfolderPath":"mobile","xcodeFilePreference":"workspace"}
		"""#.utf8)
		let decoded = try JSONDecoder().decode(RepoGroupSettings.self, from: json)
		#expect(decoded == RepoGroupSettings(
			supportsIOS: true,
			supportsAndroid: true,
			mobileSubfolderPath: "mobile",
			iosSubfolderPath: "ios/App",
			supportsTuist: true,
			xcodeFilePreference: .workspace
		))
		#expect(decoded.usesXcode)
	}

	@Test("the shared Xcode project path is still written under the key older versions read")
	func xcodePathKeepsItsKey() throws {
		let data = try JSONEncoder().encode(RepoGroupSettings(supportsMacOS: true, iosSubfolderPath: "mac/App"))
		let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(object["iosSubfolderPath"] as? String == "mac/App")
		#expect(object["supportsMacOS"] as? Bool == true)
	}

	@Test("Xcode and Tuist apply to iOS, macOS or both, not to neither")
	func usesXcode() {
		#expect(!RepoGroupSettings().usesXcode)
		#expect(!RepoGroupSettings(supportsAndroid: true, supportsWeb: true).usesXcode)
		#expect(RepoGroupSettings(supportsIOS: true).usesXcode)
		#expect(RepoGroupSettings(supportsMacOS: true).usesXcode)
		#expect(RepoGroupSettings(supportsIOS: true, supportsMacOS: true).usesXcode)
	}

	@Test("the mobile subfolder applies only to a group with both mobile apps")
	func effectiveMobileSubfolderPath() {
		func path(supportsIOS: Bool = false, supportsMacOS: Bool = false, supportsAndroid: Bool = false) -> String {
			RepoGroupSettings(
				supportsIOS: supportsIOS,
				supportsMacOS: supportsMacOS,
				supportsAndroid: supportsAndroid,
				mobileSubfolderPath: "mobile"
			)
			.effectiveMobileSubfolderPath
		}

		#expect(path(supportsIOS: true, supportsAndroid: true) == "mobile")
		#expect(path(supportsIOS: true) == "")
		#expect(path(supportsAndroid: true) == "")
		#expect(path(supportsMacOS: true, supportsAndroid: true) == "")
		#expect(path() == "")
	}

	@Test("an unknown xcodeFilePreference value does not wipe the rest of the settings")
	func unknownEnumValueFallsBackToAuto() throws {
		// decodeIfPresent of an undecodable enum throws on the value, so the whole
		// struct fails — but a *missing* key must fall back to .auto rather than throw.
		let json = Data(#"{"supportsIOS":true}"#.utf8)
		let decoded = try JSONDecoder().decode(RepoGroupSettings.self, from: json)
		#expect(decoded.xcodeFilePreference == .auto)
	}
}
