import Foundation
import Testing

@testable import TerminalFeature

/// Collects what the detector reported, in order.
@MainActor
private final class Reported {
	var statuses: [TerminalSessionStatus] = []
	var reports: [TerminalProgramReport?] = []
}

/// Stands in for who holds the pane's foreground: a job (Claude, say) to begin with.
@MainActor
private final class Foreground {
	static let claude = PaneForeground.job(processGroup: 100)
	static let vim = PaneForeground.job(processGroup: 200)

	var current: PaneForeground? = claude
}

@MainActor
struct ProgramStatusDetectorTests {
	/// A delay no test will reach, so the only foreground checks that run are the ones a test asks
	/// for.
	private static let neverFires: TimeInterval = 3600


	private func makeDetector(
		reported: Reported,
		foreground: Foreground = Foreground()
	) -> ProgramStatusDetector {
		ProgramStatusDetector(
			label: "test",
			foreground: { foreground.current },
			foregroundCheckDelay: Self.neverFires,
			onStatusChange: { status, report in
				reported.statuses.append(status)
				reported.reports.append(report)
			}
		)
	}

	private static func report(
		_ state: TerminalProgramReport.State,
		program: String = "claude-code",
		message: String? = nil
	) -> TerminalProgramReport {
		TerminalProgramReport(program: program, state: state, message: message)
	}

	// MARK: - Reports

	@Test(arguments: [
		(TerminalProgramReport.State.working, TerminalSessionStatus.working),
		(.blocked(.permission), .waitingForInput),
		(.blocked(nil), .waitingForInput),
		(.done, .waitingForInput),
		(.idle, .waitingForInput),
		(.error, .waitingForInput),
	])
	func onlyWorkIsNotWaiting(state: TerminalProgramReport.State, status: TerminalSessionStatus) {
		#expect(ProgramStatusDetector.status(for: state) == status)
	}

	@Test func followsATurnThroughAPermissionDialog() {
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(Self.report(.idle))
		detector.statusReported(Self.report(.working))
		detector.statusReported(Self.report(.blocked(.permission)))
		detector.statusReported(Self.report(.working))
		detector.statusReported(Self.report(.done))

		#expect(reported.statuses == [.waitingForInput, .working, .waitingForInput, .working, .waitingForInput])
	}

	@Test func aDeclinedDialogIsPassedUpAsTheTurnEnding() {
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(Self.report(.blocked(.permission)))
		detector.statusReported(Self.report(.idle))
		detector.statusReported(Self.report(.done))

		#expect(reported.reports.map(\.?.state) == [.blocked(.permission), .idle])
	}

	@Test func aChangeToWaitingCarriesTheReport() {
		let blocked = Self.report(.blocked(.permission), program: "codex", message: "Allow write?")
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(blocked)
		detector.statusReported(Self.report(.working, program: "codex"))

		#expect(reported.reports == [blocked, nil])
	}

	@Test func anotherReasonForWaitingIsPassedOn() {
		// Escape in a permission dialog: Claude is back at its prompt without having worked.
		let blocked = Self.report(.blocked(.permission))
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(blocked)
		detector.statusReported(Self.report(.idle))

		#expect(reported.statuses == [.waitingForInput, .waitingForInput])
		#expect(reported.reports == [blocked, Self.report(.idle)])
	}

	@Test func theSameReasonInOtherWordsIsNot() {
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(Self.report(.done, message: "Renamed the class"))
		detector.statusReported(Self.report(.done, message: "Renamed the class and its tests"))

		#expect(reported.statuses == [.waitingForInput])
	}

	@Test func aClearedReportLeavesThePaneActive() {
		// Claude clears its records when it exits, which hands the pane back to the shell.
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(Self.report(.done))
		detector.statusReported(nil)

		#expect(reported.statuses == [.waitingForInput, .active])
	}

	@Test func workingIsToldApartFromNoReport() {
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(Self.report(.working))
		detector.statusReported(nil)

		#expect(reported.statuses == [.working, .active])
	}

	@Test func outputDoesNotChangeTheStatus() {
		// Every child repaints when the app resizes its pane. That output is not the program working.
		let reported = Reported()
		let detector = makeDetector(reported: reported)

		detector.statusReported(Self.report(.done))
		detector.outputReceived()

		#expect(reported.statuses == [.waitingForInput])
	}

	// MARK: - A report left behind

	@Test func aReportLeftByACrashedProgramIsSetAside() {
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.done))

		foreground.current = .shell
		detector.checkForeground()

		#expect(reported.statuses == [.waitingForInput, .active])
	}

	@Test func aSuspendedProgramIsTakenUpAgainWhenItComesBack() {
		// A Claude brought back with `fg` reports again only when its state next changes.
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.done))

		foreground.current = .shell
		detector.checkForeground()
		foreground.current = Foreground.claude
		detector.checkForeground()

		#expect(reported.statuses == [.waitingForInput, .active, .waitingForInput])
	}

	@Test func anotherJobDoesNotTakeUpASuspendedProgramsReport() {
		// Claude leaves its records standing when suspended with Ctrl-Z. Running vim meanwhile is not
		// Claude back, and must not turn the pane amber with Claude's old report.
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.idle))

		foreground.current = .shell
		detector.checkForeground()
		foreground.current = Foreground.vim
		detector.checkForeground()
		#expect(reported.statuses == [.waitingForInput, .active])
		#expect(!detector.isReportStanding, "vim's notifications are its own")

		foreground.current = Foreground.claude
		detector.checkForeground()
		#expect(reported.statuses == [.waitingForInput, .active, .waitingForInput])
	}

	@Test func anotherJobInTheForegroundSetsAReportAside() {
		// Suspended and straight into another job, with no quiet moment at the prompt in between.
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.done))

		foreground.current = Foreground.vim
		detector.checkForeground()

		#expect(reported.statuses == [.waitingForInput, .active])
	}

	@Test func aReportFromAnUnknownJobIsSetAsideOnlyForTheShell() {
		// Delivered while the shell held the foreground — just after its program crashed — so whose
		// it was is not known; only the shell's foreground says it was left behind.
		let reported = Reported()
		let foreground = Foreground()
		foreground.current = .shell
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.error))

		foreground.current = Foreground.vim
		detector.checkForeground()
		#expect(reported.statuses == [.waitingForInput])

		foreground.current = .shell
		detector.checkForeground()
		#expect(reported.statuses == [.waitingForInput, .active])
	}

	@Test func outputArmsTheForegroundCheck() async {
		// The shell drawing its prompt after a crashed program is the output that leads to the check.
		let reported = Reported()
		let foreground = Foreground()
		let detector = ProgramStatusDetector(
			label: "test",
			foreground: { foreground.current },
			foregroundCheckDelay: 0.05,
			onStatusChange: { status, _ in reported.statuses.append(status) }
		)
		detector.statusReported(Self.report(.done))
		foreground.current = .shell

		detector.outputReceived()

		#expect(await eventually { reported.statuses == [.waitingForInput, .active] })
	}

	@Test func outputWithoutAReportChecksNothing() async throws {
		// A plain shell's output costs no foreground read.
		var checks = 0
		let detector = ProgramStatusDetector(
			label: "test",
			foreground: {
				checks += 1
				return .shell
			},
			foregroundCheckDelay: 0.01,
			onStatusChange: { _, _ in }
		)

		detector.outputReceived()
		try await Task.sleep(for: .milliseconds(200))

		#expect(checks == 0)
	}

	@Test func stoppingCancelsAnArmedCheck() async throws {
		let reported = Reported()
		let foreground = Foreground()
		let detector = ProgramStatusDetector(
			label: "test",
			foreground: { foreground.current },
			foregroundCheckDelay: 0.05,
			onStatusChange: { status, _ in reported.statuses.append(status) }
		)
		detector.statusReported(Self.report(.done))
		foreground.current = .shell

		detector.outputReceived()
		detector.stop()
		try await Task.sleep(for: .milliseconds(300))

		#expect(reported.statuses == [.waitingForInput])
	}

	@Test func aForegroundThatCannotBeToldLeavesTheReportStanding() {
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.done))

		foreground.current = nil
		detector.checkForeground()

		#expect(reported.statuses == [.waitingForInput])
	}

	@Test func aReportLeftBehindStaysSoOnceTheShellIsGone() {
		// Claude crashed, then the user exited the shell. SwiftTerm keeps a `done` record past the
		// exit, and the check its last output armed finds no foreground to read: taking the report
		// up again would turn the dead tab amber for good.
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.done))
		foreground.current = .shell
		detector.checkForeground()

		foreground.current = nil
		detector.checkForeground()

		#expect(reported.statuses == [.waitingForInput, .active])
		#expect(!detector.isReportStanding)
	}

	@Test func aNewReportIsBelievedAfterOneWasSetAside() {
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.done))
		foreground.current = .shell
		detector.checkForeground()

		detector.statusReported(Self.report(.idle))

		#expect(reported.statuses == [.waitingForInput, .active, .waitingForInput])
	}

	@Test func aReportStandsUntilClearedOrSetAside() {
		let foreground = Foreground()
		let detector = makeDetector(reported: Reported(), foreground: foreground)
		#expect(!detector.isReportStanding, "a plain shell reports nothing")

		detector.statusReported(Self.report(.working))
		#expect(detector.isReportStanding, "working counts too: the program speaks for itself")

		foreground.current = .shell
		detector.checkForeground()
		#expect(!detector.isReportStanding, "a report left behind by a crash speaks for nobody")

		detector.statusReported(Self.report(.idle))
		#expect(detector.isReportStanding)

		detector.statusReported(nil)
		#expect(!detector.isReportStanding)
	}

	// MARK: - Stopping

	@Test func reportsNothingOnceStopped() {
		// A killed pane gets one last burst as its shell and Claude exit, Claude's clear among it.
		// Reporting that would set a status for a session the reducer has already dropped.
		let reported = Reported()
		let foreground = Foreground()
		let detector = makeDetector(reported: reported, foreground: foreground)
		detector.statusReported(Self.report(.done))

		detector.stop()
		detector.statusReported(nil)
		foreground.current = .shell
		detector.checkForeground()

		#expect(reported.statuses == [.waitingForInput], "a stopped detector has nothing more to say")
	}

	/// Polls the main actor until `condition` holds, for up to five seconds.
	private func eventually(_ condition: () -> Bool) async -> Bool {
		let clock = ContinuousClock()
		let deadline = clock.now + .seconds(5)
		while !condition(), clock.now < deadline {
			try? await Task.sleep(for: .milliseconds(20))
		}
		return condition()
	}
}

struct PendingMainHopTests {
	@Test func queuesOneHopAtATime() {
		let hop = PendingMainHop()

		#expect(hop.claim())
		#expect(!hop.claim(), "a hop is already queued")

		hop.release()
		#expect(hop.claim(), "output after the hop ran queues another")
	}
}
