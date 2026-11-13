import ClaudeCode
import Foundation

public enum TerminalSessionStatus: Equatable, Sendable {
	case launching
	/// A shell, or a program that does not say what it is doing.
	case active
	/// The program in the tab reports that it is working (Claude in the middle of a turn).
	case working
	/// The program in the tab reports that it is waiting for the user.
	case waitingForInput
	case failed(String)

	/// Whether a usable terminal still sits behind the session. `.failed` sessions linger in state
	/// after the shell exits but show no status dot and have no attached view, so they read as
	/// "no terminal" to anything filtering on terminal activity.
	public var isLive: Bool {
		switch self {
		case .launching, .active, .working, .waitingForInput:
			true
		case .failed:
			false
		}
	}

	/// How much a status says when a repository's tabs are summed up in one dot: a tab waiting
	/// for the user outranks one at work, which outranks one doing nothing in particular, then one
	/// still starting, and a dead tab counts only when the repository has nothing else.
	private var summaryRank: Int {
		switch self {
		case .waitingForInput:
			4
		case .working:
			3
		case .active:
			2
		case .launching:
			1
		case .failed:
			0
		}
	}

	/// The one of two tabs' statuses that stands for both.
	public func summarized(with other: Self) -> Self {
		other.summaryRank > summaryRank ? other : self
	}
}

extension Collection<TerminalSession> {
	/// One status per repository, for the dot beside it: the most pressing among its tabs, so a
	/// second tab waiting for the user shows while the first is at work.
	public var statusByRepository: [String: TerminalSessionStatus] {
		Dictionary(map { ($0.repositoryPath, $0.status) }, uniquingKeysWith: { $0.summarized(with: $1) })
	}
}

/// How far a tab the app opened unasked (an automatic run) has got. Saved with the tab, by raw value.
public enum AutomaticRun: String, Codable, Equatable, Sendable {
	case running
	/// The program ended its turn. Work after this is the user's, carrying on in the tab.
	case finished
	/// The user carried on once the work was finished, or left the program for the shell.
	case takenOver
}

public struct TerminalSession: Identifiable, Equatable, Sendable {
	public let id: UUID
	public let repositoryPath: String
	public let startingDirectory: String
	/// The command the settings give this tab, or `nil` to leave it idle. A tab reopened to resume
	/// a Claude conversation types the resume instead (`commandToType`), but keeps this: a retry, or
	/// a later relaunch that finds no Claude running in it, goes by what the tab was opened to run.
	public let startupCommand: String?
	/// The Claude Code conversation this tab picks back up as it opens, if it was reopened at
	/// launch with one running in it.
	public let resumedClaudeSessionId: String?
	/// What the shell is given once it is up: the resume of the conversation the tab had, or else
	/// its startup command.
	public let commandToType: String?
	/// The startup command asks for one piece of work (Claude with a prompt) rather than setting
	/// the tab up. The tab is reopened at the next launch without it, or the work would start again.
	public let runsCommandOnce: Bool
	public var tabIndex: Int
	public var status: TerminalSessionStatus
	/// Set while a tab opened with a startup command has yet to reach its first prompt. That prompt
	/// is the command — Claude, typically — having started, not Claude done with something the user
	/// asked for, so it gets no notification. Not set for a one-time command: there the first wait
	/// is Claude done with the work, or asking for a permission.
	public var awaitsStartupPrompt: Bool
	/// Until when a one-time command counts as starting up: its status is `.active` from the moment
	/// the shell is up, seconds before Claude reports that it works. Nil once it has reported. A
	/// limit, because a program that is missing or too old never does.
	public var firstReportDeadline: Date?
	/// Set on a tab the app opened unasked, for as long as the tab is open: it is highlighted and can
	/// be filtered on. Until the user takes it over, the next such tab may replace it.
	public var automaticRun: AutomaticRun?
	/// What the automatic run was for. Only a run of the same kind may replace the tab.
	public var automaticRunKind: String?
	/// Set on a tab opened to run something — an app built for the simulator pane — rather than
	/// as a shell, and shown as its name. Running it again replaces the tab, and it is not reopened
	/// at the next launch, which would run it again.
	public let runTitle: String?
	/// What the program in the tab last called it with the terminal title escape (OSC 0/2), cleaned
	/// for display; `nil` until it sets one, or when it sets an empty one. Claude Code sets a short
	/// summary of the conversation.
	public var title: String?

	public var isRunTab: Bool {
		runTitle != nil
	}

	/// Whether the next tab the app opens unasked may take this one's place. A program with a dialog
	/// up is `.waitingForInput` as well, so its pane has to be asked first
	/// (`TerminalViewStore.isBlockedOnDialog(inAnyOf:)`).
	public var isReplaceable: Bool {
		guard automaticRun == .running || automaticRun == .finished else {
			return false
		}

		return switch status {
		case .waitingForInput, .failed:
			true
		case .launching:
			// Restored at launch and not started yet, since the panel has not been open.
			automaticRun == .finished
		case .active, .working:
			false
		}
	}

	/// Takes a status the pane reports, and with it whether the user has taken the tab over.
	/// `report` is what the program said as it started waiting.
	public mutating func changeStatus(to newStatus: TerminalSessionStatus, report: TerminalProgramReport?) {
		switch newStatus {
		case .working where automaticRun == .finished:
			automaticRun = .takenOver
		case .active where automaticRun != nil && status != .launching:
			// The program is gone, and the shell is the user's.
			automaticRun = .takenOver
		case .waitingForInput where automaticRun == .running && report?.isBlocked != true:
			automaticRun = .finished
		case .launching, .active, .working, .waitingForInput, .failed:
			break
		}
		status = newStatus
	}

	/// The tab's name in the tab bar and in notifications: what it was opened to run, else the
	/// title its program set, else its number.
	public var tabTitle: String {
		runTitle ?? title ?? "Terminal \(tabIndex)"
	}

	/// - Parameter id: Reducers pass one from the `uuid` dependency, so a test can name the
	///   session a reducer opened; the default is for fixtures and call sites outside a reducer.
	public init(
		id: UUID = UUID(),
		repositoryPath: String,
		startingDirectory: String? = nil,
		startupCommand: String? = nil,
		runsCommandOnce: Bool = false,
		resumingClaudeSession claudeSessionId: String? = nil,
		runTitle: String? = nil,
		title: String? = nil,
		tabIndex: Int = 1
	) {
		self.id = id
		self.repositoryPath = repositoryPath
		self.startingDirectory = startingDirectory ?? repositoryPath
		let command = startupCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		self.startupCommand = command.isEmpty ? nil : command
		let resumeCommand = claudeSessionId.flatMap { ClaudeCommand.resume(sessionId: $0) }
		self.resumedClaudeSessionId = resumeCommand == nil ? nil : claudeSessionId
		self.commandToType = resumeCommand ?? self.startupCommand
		self.runsCommandOnce = runsCommandOnce
		self.runTitle = runTitle
		self.title = title
		self.tabIndex = tabIndex
		self.status = .launching
		// A resumed Claude booting to its prompt is no more news than a fresh one.
		self.awaitsStartupPrompt = commandToType != nil && !runsCommandOnce
		self.firstReportDeadline = runsCommandOnce ? Date.now.addingTimeInterval(60) : nil
	}
}
