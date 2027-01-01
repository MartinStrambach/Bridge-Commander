import AppSettings
import AppUI
import ComposableArchitecture
import Foundation
import GitHosting
import Testing
@testable import PullRequestMenu

// The user's commands that Claude is started on by itself.
@Suite("Command triggers")
@MainActor
struct CommandTriggerTests {
	private let id = UUID(0)
	private var task: AutomaticTask { .command(id) }

	/// The menu of a PR with one command, turned on for it unless told otherwise.
	private func menu(
		_ triggers: Set<PullRequestTrigger>,
		or other: Set<PullRequestTrigger> = [],
		_ details: PullRequestDetails,
		with tasks: Set<AutomaticTask>? = nil
	) -> PullRequestMenuReducer.State {
		setCommand(triggers, or: other)
		var remembered = fixes(tasks ?? [task])
		remembered.fixes[task]?.command = AutomaticFixes.Command(triggers: PullRequestTriggers(triggers, other))
		var menu = PullRequestMenuTests.menu(details).remembering(remembered)
		menu.show(details, of: "fix")
		return menu
	}

	private func setCommand(
		_ triggers: Set<PullRequestTrigger>,
		or other: Set<PullRequestTrigger> = [],
		prompt: String = "/review {url}"
	) {
		@Shared(.pullRequestMenuItems)
		var items = PullRequestMenuItems()
		$items.withLock {
			$0.commands = [PullRequestCommand(
				id: id,
				title: "Review",
				prompt: prompt,
				triggers: PullRequestTriggers(triggers, other)
			)]
		}
	}

	private func push(_ head: String, _ details: PullRequestDetails, to menu: inout PullRequestMenuReducer.State) {
		menu.checkout.headCommit = head
		menu.show(details, of: "fix")
	}

	private func isHeld(_ status: AutomaticFixStatus) -> Bool {
		if case .held = status { true } else { false }
	}

	// MARK: - Conditions

	@Test("is due when its condition is met, and only then", arguments: PullRequestTrigger.allCases)
	func conditions(trigger: PullRequestTrigger) {
		let (met, unmet): (PullRequestDetails, PullRequestDetails) = switch trigger {
		case .conflicts: (details(hasConflicts: true), details(hasConflicts: false))
		case .failedPipeline: (details(pipeline: .failed), details(pipeline: .running))
		case .unresolvedDiscussions: (details(discussions: 2), details(discussions: 0))
		case .passedPipeline: (details(pipeline: .success), details(pipeline: .running))
		case .changesRequested:
			(details(approvals: ApprovalStatus(decision: .changesRequested)), details(approvals: ApprovalStatus(decision: .approved)))
		case .approved:
			(details(approvals: ApprovalStatus(decision: .approved)), details(approvals: ApprovalStatus(decision: .reviewRequired)))
		case .draft: (details(state: .draft), details(state: .ready))
		case .ready: (details(state: .ready), details(state: .draft))
		}
		#expect(menu([trigger], met).dueFix?.task == task)
		#expect(menu([trigger], unmet).automaticFix(task) == .watching)
	}

	@Test("an MR that needs no approval is not approved until somebody does")
	func approvedByNobody() {
		let reviewer = Reviewer(username: "ann", displayName: "Ann")
		let nobody = details(approvals: ApprovalStatus(decision: .approved, approvalsRequired: 0))
		let somebody = details(approvals: ApprovalStatus(decision: .approved, approvedBy: [reviewer], approvalsRequired: 0))
		#expect(menu([.approved], nobody).dueFix == nil)
		#expect(menu([.approved], somebody).dueFix != nil)
	}

	@Test("a GitLab approval counts once GitLab finds no conflicts, which could hide requested changes")
	func approvedOnGitLab() {
		func approved(hasConflicts: Bool?) -> PullRequestDetails {
			details(provider: .gitlab, hasConflicts: hasConflicts, approvals: ApprovalStatus(decision: .approved))
		}
		#expect(menu([.approved], approved(hasConflicts: nil)).dueFix == nil)
		#expect(menu([.approved], approved(hasConflicts: true)).dueFix == nil)
		#expect(menu([.approved], approved(hasConflicts: false)).dueFix != nil)
	}

	// MARK: - Turning it on

	@Test("the button counts a command that is on, until it has another trigger")
	func enabledCount() {
		let passed = details(pipeline: .success)
		#expect(menu([.passedPipeline], passed, with: []).enabledCount == 0)
		#expect(menu([.passedPipeline], passed, with: [task, .conflicts]).enabledCount == 2)

		let menu = menu([.passedPipeline], passed)
		#expect(menu.enabledCount == 1)
		setCommand([.approved])
		#expect(menu.enabledCount == 0)
	}

	@Test("off until turned on for the PR, which asks first and shows the prompt")
	func confirmed() async throws {
		setCommand([.passedPipeline])
		let store = TestStore(initialState: PullRequestMenuTests.menu(details(pipeline: .success))) { PullRequestMenuReducer() }
		store.exhaustivity = .off
		#expect(store.state.dueFix == nil)

		await store.send(.automaticFixToggled(task, true))
		#expect(store.state.automaticFixes.isEmpty)
		let message = try #require(store.state.alert?.message.map { String(state: $0) })
		#expect(message.contains("its pipeline passed"))
		#expect(message.contains("/review {url}"))
		#expect(message.contains("starts right away"))

		let command = try #require(store.state.menuItems.commands[id: id])
		await store.send(.alert(.presented(.runAutomatically(command, prUrl: prUrl))))
		let due = DueFix(task: task, occurrence: "passedPipeline aaa")
		await store.receive(\.delegate.automaticFixDue, due)
		#expect(store.state.startAutomaticFix(due) == "claude '/review \(prUrl)'")
		#expect(store.state.automaticFix(task) == .started)
		#expect(store.state.startAutomaticFix(due) == nil)

		await store.send(.automaticFixToggled(task, false))
		#expect(store.state.automaticFixes.isEmpty)
	}

	@Test("an answer about a command that was changed meanwhile turns nothing on")
	func changedWhileAsked() async throws {
		setCommand([.approved])
		let store = TestStore(initialState: PullRequestMenuTests.menu()) { PullRequestMenuReducer() }
		store.exhaustivity = .off
		await store.send(.automaticFixToggled(task, true))
		let shown = try #require(store.state.menuItems.commands[id: id])
		setCommand([.failedPipeline])
		await store.send(.alert(.presented(.runAutomatically(shown, prUrl: prUrl))))
		#expect(store.state.automaticFixes.isEmpty)
		#expect(store.state.alert.map { String(state: $0.title) } == "Nothing Was Changed")
	}

	@Test("the menu has a switch only for a command with a trigger")
	func entry() {
		func titles(_ triggers: Set<PullRequestTrigger>) -> [String] {
			setCommand(triggers)
			let store = Store(initialState: PullRequestMenuTests.menu()) { PullRequestMenuReducer() }
			return PullRequestMenuView.entries(store: store).flatMap { entry -> [String] in
				guard case let .section("Your Commands", entries) = entry else {
					return []
				}
				return entries.compactMap {
					if case let .action(action) = $0 { action.title } else { nil }
				}
			}
		}
		#expect(titles([]) == ["Review"])
		#expect(titles([.approved]) == ["Review", "Run “Review” Automatically"])
	}

	@Test("the tooltip says that it runs by itself, or what holds it back")
	func tooltip() {
		var menu = menu([.failedPipeline], details())
		#expect(menu.tooltip.contains("runs “Review” automatically"))
		menu.checkout.hasUncommittedChanges = true
		#expect(menu.tooltip.contains("“Review” is on hold: there are uncommitted changes"))
		#expect(menu.dueFix == nil)
	}

	// MARK: - Once each time

	@Test("a passed pipeline starts it once per commit, three times in all, whatever comes between")
	func passedPipeline() {
		var menu = menu([.passedPipeline], details(pipeline: .success))
		for head in ["c1", "c2", "c3"] {
			push(head, details(pipeline: .failed, head: head), to: &menu)
			#expect(menu.dueFix == nil)
			push(head, details(pipeline: .success, head: head), to: &menu)
			#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
			#expect(menu.dueFix == nil)
		}
		push("c4", details(pipeline: .success, head: "c4"), to: &menu)
		#expect(isHeld(menu.automaticFix(task)))
	}

	@Test("an approval starts it once, also when the command pushes, and again once given anew")
	func approval() {
		func approved(_ head: String) -> PullRequestDetails {
			details(head: head, approvals: ApprovalStatus(decision: .approved))
		}

		var menu = menu([.approved], approved("aaa"))
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		push("bbb", approved("bbb"), to: &menu)
		#expect(menu.automaticFix(task) == .started)

		// Not reported: says nothing about the approval.
		push("bbb", details(head: "bbb"), to: &menu)
		push("bbb", approved("bbb"), to: &menu)
		#expect(menu.automaticFix(task) == .started)

		push("bbb", details(head: "bbb", approvals: ApprovalStatus(decision: .reviewRequired)), to: &menu)
		push("bbb", approved("bbb"), to: &menu)
		#expect(menu.dueFix != nil)
		#expect(menu.fix(task)?.attempts == 1)
	}

	@Test("requested changes are not taken back while GitLab looks for conflicts, or names those instead")
	func requestedChanges() {
		func request(_ decision: ApprovalDecision, hasConflicts: Bool?) -> PullRequestDetails {
			details(hasConflicts: hasConflicts, approvals: ApprovalStatus(decision: decision))
		}

		var menu = menu([.changesRequested], request(.changesRequested, hasConflicts: false))
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		for hasConflicts in [nil, true] {
			menu.show(request(.reviewRequired, hasConflicts: hasConflicts), of: "fix")
			menu.show(request(.changesRequested, hasConflicts: false), of: "fix")
			#expect(menu.automaticFix(task) == .started)
		}

		menu.show(request(.reviewRequired, hasConflicts: false), of: "fix")
		menu.show(request(.changesRequested, hasConflicts: false), of: "fix")
		#expect(menu.dueFix != nil)
		#expect(menu.fix(task)?.attempts == 1)
	}

	@Test("a new discussion starts it again, a resolved one does not, three times in all")
	func discussions() {
		var menu = menu([.unresolvedDiscussions], details(discussions: 3))
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		menu.show(details(discussions: 1), of: "fix")
		#expect(menu.automaticFix(task) == .started)
		menu.show(details(discussions: 2), of: "fix")
		#expect(menu.dueFix != nil)
		#expect(menu.fix(task)?.attempts == 1)

		menu.show(details(discussions: 0), of: "fix")
		#expect(menu.fix(task)?.command?.startedOn.isEmpty == true)
		#expect(menu.fix(task)?.attempts == 1)
	}

	@Test("the count begins again once the pipeline passes")
	func fixedPipeline() {
		var menu = menu([.failedPipeline], details())
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		menu.show(details(pipeline: .success), of: "fix")
		#expect(menu.fix(task)?.attempts == 0)
	}

	@Test("chosen by hand while its condition is met, it is not started on that again")
	func chosenByHand() async {
		let store = TestStore(initialState: menu([.failedPipeline], details())) { PullRequestMenuReducer() }
		store.exhaustivity = .off
		await store.send(.commandTapped(id))
		#expect(store.state.automaticFix(task) == .started)
		#expect(store.state.fix(task)?.attempts == 0)
	}

	@Test("waits for the conflicts when those are resolved automatically")
	func conflictsFirst() {
		let both: Set<AutomaticTask> = [.conflicts, task]
		#expect(menu([.ready], details(hasConflicts: true), with: both).dueFix?.task == .conflicts)
		#expect(isHeld(menu([.ready], details(hasConflicts: true), with: both).automaticFix(task)))
		#expect(menu([.ready], details(hasConflicts: false), with: both).dueFix?.task == task)
	}

	@Test("one about conflicts runs beside the app's own fix, and comes before a pipeline fix")
	func conflictsCommand() {
		let conflicts = details(hasConflicts: true)
		let beside = menu([.conflicts], conflicts, with: [.conflicts, task])
		#expect(beside.dueFix?.task == .conflicts)
		#expect(beside.dueFix.flatMap(beside.startAutomaticFix) != nil)
		#expect(beside.dueFix?.task == task)

		let before = menu([.conflicts], conflicts, with: [.failedPipeline, task])
		#expect(before.dueFix?.task == task)
		#expect(isHeld(before.automaticFix(.failedPipeline)))
	}

	// MARK: - Several conditions

	@Test("with several conditions it is due only while all of them are met")
	func allConditions() {
		let triggers: Set<PullRequestTrigger> = [.approved, .passedPipeline]
		let approved = ApprovalStatus(decision: .approved)
		#expect(menu(triggers, details(pipeline: .success, approvals: approved)).dueFix?.task == task)
		#expect(menu(triggers, details(pipeline: .success)).automaticFix(task) == .watching)
		#expect(menu(triggers, details(pipeline: .running, approvals: approved)).automaticFix(task) == .watching)
	}

	@Test("it starts again once any of its conditions is met anew")
	func anyConditionAnew() {
		func passed(_ head: String, discussions: Int, _ pipeline: PipelineState = .success) -> PullRequestDetails {
			details(pipeline: pipeline, discussions: discussions, head: head)
		}

		var menu = menu([.passedPipeline, .unresolvedDiscussions], passed("aaa", discussions: 3))
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		menu.show(passed("aaa", discussions: 1), of: "fix")
		#expect(menu.automaticFix(task) == .started)
		menu.show(passed("aaa", discussions: 2), of: "fix")
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)

		push("bbb", passed("bbb", discussions: 2, .running), to: &menu)
		#expect(menu.automaticFix(task) == .watching)
		push("bbb", passed("bbb", discussions: 2), to: &menu)
		#expect(menu.dueFix != nil)
		#expect(menu.fix(task)?.attempts == 2)
	}

	@Test("the count begins again when the problem among its conditions is gone, not when another is")
	func countWithSeveral() {
		var menu = menu([.failedPipeline, .draft], details(state: .draft))
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		menu.show(details(state: .ready), of: "fix")
		#expect(menu.fix(task)?.command?.startedOn[.draft] == nil)
		#expect(menu.fix(task)?.attempts == 1)
		menu.show(details(state: .draft, pipeline: .success), of: "fix")
		#expect(menu.fix(task)?.attempts == 0)
	}

	@Test("nothing waits for the conflicts when the command about them needs something else as well")
	func conflictsAndMore() {
		let triggers: Set<PullRequestTrigger> = [.conflicts, .draft]
		let both: Set<AutomaticTask> = [.failedPipeline, task]
		#expect(menu(triggers, details(hasConflicts: true), with: both).dueFix?.task == .failedPipeline)

		let draft = menu(triggers, details(state: .draft, hasConflicts: true), with: both)
		#expect(draft.dueFix?.task == task)
		#expect(isHeld(draft.automaticFix(.failedPipeline)))
		#expect(isHeld(menu(triggers, details(state: .draft), with: both).automaticFix(.failedPipeline)))
	}

	@Test("an approved GitLab MR with conflicts starts a command that needs both")
	func approvedWithConflictsOnGitLab() {
		let approved = details(provider: .gitlab, hasConflicts: true, approvals: ApprovalStatus(decision: .approved))
		#expect(menu([.approved, .conflicts], approved).dueFix?.task == task)
	}

	@Test("the question names all the conditions; another one added turns it off")
	func addedCondition() async throws {
		setCommand([.failedPipeline, .draft])
		let store = TestStore(initialState: PullRequestMenuTests.menu(details(state: .draft))) { PullRequestMenuReducer() }
		store.exhaustivity = .off
		await store.send(.automaticFixToggled(task, true))
		let message = try #require(store.state.alert?.message.map { String(state: $0) })
		#expect(message.contains("finds that its pipeline failed and it is a draft, Claude Code"))
		#expect(message.contains("3 tries in a row after which it is still so that its pipeline failed."))

		let menu = menu([.failedPipeline], details())
		#expect(menu.automaticFix(task) != .off)
		setCommand([.failedPipeline, .ready])
		#expect(menu.automaticFix(task) == .off)
	}

	// MARK: - Alternatives

	@Test("with alternatives it is due while any one is met, and one start is for all that are")
	func alternatives() {
		let approved = ApprovalStatus(decision: .approved)
		#expect(menu([.approved, .draft], or: [.passedPipeline], details(pipeline: .running, approvals: approved)).dueFix == nil)

		var menu = menu([.conflicts], or: [.failedPipeline], details(hasConflicts: true))
		#expect(menu.dueFix?.occurrence == "conflicts aaa\nfailedPipeline aaa \(prUrl)/checks")
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		#expect(menu.automaticFix(task) == .started)
		// The conflicts are gone, the pipeline is still the one Claude was started on.
		menu.show(details(hasConflicts: false), of: "fix")
		#expect(menu.automaticFix(task) == .started)
	}

	@Test("another alternative met later starts it again; the first is still remembered")
	func laterAlternative() {
		let approved = ApprovalStatus(decision: .approved)
		var menu = menu([.approved], or: [.passedPipeline], details(pipeline: .running, approvals: approved))
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		menu.show(details(pipeline: .success), of: "fix")
		#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
		menu.show(details(pipeline: .success, approvals: approved), of: "fix")
		#expect(menu.automaticFix(task) == .started)
	}

	@Test("the count begins again only once the problems it was started on are gone")
	func countWithAlternatives() {
		func attempts(_ other: PullRequestTrigger, after details: PullRequestDetails) -> Int? {
			var menu = menu([.failedPipeline], or: [other], PullRequestMenuTests.details(hasConflicts: false))
			#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
			menu.show(details, of: "fix")
			return menu.fix(task)?.attempts
		}
		#expect(attempts(.conflicts, after: details(hasConflicts: false)) == 1)
		#expect(attempts(.conflicts, after: details(pipeline: .success)) == 0)
		#expect(attempts(.passedPipeline, after: details(pipeline: .success, hasConflicts: false)) == 1)
	}

	@Test("without a pipeline, conflicts that are resolved each time never use up the starts")
	func countWithoutPipeline() {
		var menu = menu([.conflicts], or: [.failedPipeline], details(pipeline: nil, hasConflicts: true))
		for head in ["c1", "c2", "c3", "c4"] {
			push(head, details(pipeline: nil, hasConflicts: true, head: head), to: &menu)
			#expect(menu.dueFix.flatMap(menu.startAutomaticFix) != nil)
			push(head, details(pipeline: nil, hasConflicts: nil, head: head), to: &menu)
			#expect(menu.fix(task)?.attempts == 1)
			push(head, details(pipeline: nil, hasConflicts: false, head: head), to: &menu)
			#expect(menu.fix(task)?.attempts == 0)
		}
	}

	@Test("the question says so when it will wait for what the host finds about conflicts")
	func questionWhileConflictsAreUnknown() async throws {
		setCommand([.conflicts], or: [.failedPipeline])
		let store = TestStore(initialState: PullRequestMenuTests.menu()) { PullRequestMenuReducer() }
		store.exhaustivity = .off
		await store.send(.automaticFixToggled(task, true))
		let message = try #require(store.state.alert?.message.map { String(state: $0) })
		#expect(message.contains("not started on it yet: it is not known yet whether there are conflicts"))
		#expect(!message.contains("starts right away"))
	}

	@Test("about conflicts or something else, it waits until the host knows whether there are conflicts")
	func waitsForItsOwnConflicts() {
		#expect(isHeld(menu([.conflicts], or: [.failedPipeline], details()).automaticFix(task)))
		#expect(menu([.conflicts], or: [.failedPipeline], details(hasConflicts: false)).dueFix != nil)
	}

	@Test("waits for conflicts that are resolved automatically, unless it is started on them itself")
	func alternativesAndConflicts() {
		let both: Set<AutomaticTask> = [.conflicts, task]
		let conflicts = menu([.conflicts], or: [.ready], details(hasConflicts: true), with: both)
		#expect(conflicts.dueFix?.task == .conflicts)
		#expect(!isHeld(conflicts.automaticFix(task)))
		#expect(isHeld(menu([.conflicts], or: [.ready], details(), with: both).automaticFix(task)))
		#expect(isHeld(menu([.conflicts, .draft], or: [.ready], details(hasConflicts: true), with: both).automaticFix(task)))
	}

	// MARK: - Changed in Settings

	@Test("another trigger turns it off, also once the old one is back")
	func otherTrigger() {
		var menu = menu([.failedPipeline], details())
		setCommand([.ready])
		#expect(menu.automaticFix(task) == .off)
		#expect(menu.dueFix == nil)
		menu.show(details(), of: "fix")
		setCommand([.failedPipeline])
		#expect(menu.automaticFix(task) == .off)
	}

	@Test("off while it has no prompt, and forgotten once it has no trigger")
	func changedCommand() {
		var menu = menu([.failedPipeline], details())
		setCommand([.failedPipeline], prompt: " ")
		menu.show(details(), of: "fix")
		#expect(menu.automaticFix(task) == .off)
		#expect(menu.fix(task) != nil)

		setCommand([])
		menu.show(details(), of: "fix")
		#expect(menu.automaticFixes.isEmpty)
		setCommand([.failedPipeline])
		#expect(menu.automaticFix(task) == .off)
	}

	@Test("forgetting a removed command leaves the app's own fixes on")
	func removedCommand() {
		var menu = menu([.failedPipeline], details(), with: [.failedPipeline, task])
		@Shared(.pullRequestMenuItems)
		var items = PullRequestMenuItems()
		$items.withLock { $0.commands = [] }
		menu.show(details(), of: "fix")
		#expect(menu.automaticFixes[prUrl] == fixes())
	}

	@Test("stored beside the app's own fixes, whose older files still read")
	func storage() throws {
		var remembered = fixes([.conflicts, .failedPipeline, task])
		remembered.fixes[task]?.command = AutomaticFixes.Command(
			triggers: PullRequestTriggers([.approved, .ready], [.conflicts]),
			startedOn: [.conflicts: "conflicts aaa"]
		)
		let data = try JSONEncoder().encode(remembered)
		#expect(try JSONDecoder().decode(AutomaticFixes.self, from: data) == remembered)

		let older = #"{"repositoryPath": "/repos/app", "path": "/repos/app-fix", "fixes": {"failedPipeline": {"attempts": 0}}}"#
		#expect(try JSONDecoder().decode(AutomaticFixes.self, from: Data(older.utf8)) == fixes())
	}
}
