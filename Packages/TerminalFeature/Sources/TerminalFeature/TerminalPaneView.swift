import AppKit
import ClaudeCode
import Foundation
import SwiftTerm
import Synchronization

/// A terminal pane that reports whether the program in it — Claude Code, or anything else that
/// reports its status — is waiting for the user, and knows the Claude conversation it runs.
///
/// The judgement lives in `ProgramStatusDetector`. This type owns the pane and forwards it what
/// the program reports (OSC 7501) and when output arrives. Notifications the program asks for go
/// straight up to the session.
public final class TerminalPaneView: LocalProcessTerminalView {
	public let repositoryPath: String
	public let sessionId: UUID

	/// The title goes up through the pane's process delegate, which `TerminalViewStore` builds
	/// from these same events.
	private let events: TerminalPaneEvents

	/// Built on first use, since it reads this view's process and `self` isn't available until
	/// `super.init` has run.
	private lazy var detector = ProgramStatusDetector(
		label: repositoryPath,
		foreground: { [weak self] in
			self?.withPtyDescriptor { shell, descriptor in
				PtyForegroundProcess.foreground(ofShell: shell, ptyDescriptor: descriptor)
			}
		},
		onStatusChange: { [weak self] status, report in
			guard let self else {
				return
			}

			hasReportedStatus = true
			events.onStatusChange(sessionId, status, report)
		}
	)

	/// Whether the pane's program has reported a status yet. The store reports a new pane as
	/// `.active` a turn of the main queue after creating it, and must not do so over a report
	/// that got there first.
	private(set) var hasReportedStatus = false

	/// - Parameter readsImageFiles: Whether Kitty graphics images may be loaded from a file the
	///   program names (`t=f`), not only from bytes it sends. Fixed for the pane's life: SwiftTerm
	///   reads its options only when it creates the terminal.
	public init(
		repositoryPath: String,
		sessionId: UUID,
		readsImageFiles: Bool = false,
		events: TerminalPaneEvents
	) {
		self.repositoryPath = repositoryPath
		self.sessionId = sessionId
		self.events = events
		super.init(frame: .zero, options: Self.startupOptions(readsImageFiles: readsImageFiles))
		// Default to AltGr mode so European keyboards (e.g. Czech Option+4 = $) work correctly.
		// Users can toggle back to Meta mode with Option+Command+O if needed.
		optionAsMetaKey = false
		// Option stays Meta on the keys no layout composes anything for (arrows, Backspace,
		// Enter, Escape, Tab, Home/End, function keys): ⌥← moves a word, ⌥⌫ deletes one, ⌥↩ is
		// Meta-Enter (a newline in Claude Code), under the kitty protocol as well.
		optionAsMetaKeyForFunctionalKeys = true
		changeScrollback(3000)
		registerForDraggedTypes([.fileURL])
		observeProcessOutput()
	}

	/// SwiftTerm's defaults, which `init(frame:)` uses, plus permission to read regular image files
	/// when asked. Temporary files and shared memory stay off: Claude Code sends either a path or
	/// the bytes, and asks separately whether the terminal reads files.
	nonisolated static func startupOptions(readsImageFiles: Bool) -> TerminalOptions {
		var options = TerminalOptions.default
		if readsImageFiles {
			options.kittyGraphics.localMediaPolicy.insert(.regularFiles)
		}
		return options
	}

	/// Unsupported: a pane is only ever built in code, for the session it belongs to.
	public required init?(coder: NSCoder) {
		nil
	}

	/// A pane that goes away for any reason takes its shell with it. `TerminalViewStore` hangs up
	/// explicitly when it kills a session; this covers the store itself being released, as it is
	/// when the window closes.
	isolated deinit {
		hangUp()
	}

	/// Picks up a focus request made before the pane had a window.
	override public func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		takePendingFocus()
	}

	// MARK: - Notifications

	/// OSC 7501 reports, as SwiftTerm stores them: all of the pane's current records, on the main
	/// thread, possibly several updates folded into one call. SwiftTerm answers a program's
	/// `OSC 7501 ; ?` probe itself, which is what makes Claude Code report at all.
	override public func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
		super.programStatusChanged(source: source, records: records)
		detector.statusReported(TerminalProgramReport(records: records))
	}

	/// A desktop notification the program asked for with OSC 9 or OSC 777, on the main thread. An
	/// OSC 9 one has no title. ConEmu's numbered OSC 9 commands, `9;4` progress among them, do not
	/// come here.
	///
	/// Passed up, unless the pane's session is being killed, marked with whether the program reports
	/// its status. The pane's status is left to the program's reports: a notification alone does not
	/// say the program is waiting.
	override public func notification(source: TerminalView, title: String, body: String) {
		super.notification(source: source, title: title, body: body)
		guard !detector.isStopped, !title.isEmpty || !body.isEmpty else {
			return
		}

		events.onNotification(
			sessionId,
			TerminalNotification(
				title: title.isEmpty ? nil : title,
				body: body,
				isFromStatusReportingProgram: detector.isReportStanding
			)
		)
	}

	// MARK: - Links

	/// Opens a ⌘-clicked link. A file goes up as an `onOpenFile` event, to open in the repository's
	/// IDE; a relative path is looked up in the shell's current directory, where the program that
	/// printed it was started, then at the repository root (a git diff's path the other way
	/// round). Other URLs go to SwiftTerm's checked default opener, and a link that names nothing
	/// beeps rather than doing nothing — see `TerminalLinkTarget`.
	///
	/// `request.link` is the text as printed, `:line` included. SwiftTerm's check runs only in
	/// `openDefault()`, so a file sent up here is not checked by it: ToolsIntegration's
	/// `FileOpener` keeps executables, scripts and applications from running instead.
	override public func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
		switch linkTarget(of: request.link) {
		case let .file(file):
			events.onOpenFile(sessionId, file)
		case .url:
			request.openDefault()
		case nil:
			NSSound.beep()
		}
	}

	/// Whether the pointer turns into a hand over a link, and whether the preview of an OSC 8 link
	/// leaves out "(blocked)": for what `requestOpenLink` opens. SwiftTerm's own answer is about its
	/// default opener, which looks a relative path up only in a directory the shell reported with
	/// OSC 7 (zsh does not by default) and refuses files that `FileOpener` handles. Called on every
	/// pointer move over a link.
	override public func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
		switch linkTarget(of: link) {
		case .file:
			true
		case .url:
			super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
		case nil:
			false
		}
	}

	private func linkTarget(of link: String) -> TerminalLinkTarget? {
		TerminalLinkTarget(link: link, relativeTo: [currentDirectory, repositoryPath].compactMap(\.self))
	}

	// MARK: - Focus

	/// Called when the pane is clicked, before the click is handled. A split panel shows several
	/// panes, and the one clicked becomes the active one. A click is the hook because SwiftTerm's
	/// `becomeFirstResponder` is `public`, not `open`.
	public var onMouseDown: (() -> Void)?

	override public func mouseDown(with event: NSEvent) {
		onMouseDown?()
		super.mouseDown(with: event)
	}

	/// Set when the pane was asked to take keyboard focus before it had a window to take it in.
	private var wantsFocusOnceInWindow = false

	/// Makes this pane the window's first responder, now if it is in a window, otherwise as soon
	/// as it lands in one.
	///
	/// Opening a terminal from the repository list mounts the whole terminal overlay cold, so the
	/// representable's first update adds the pane to a container that SwiftUI has not put in the
	/// window yet — and it is not there one run loop later either, which is all a single deferred
	/// `makeFirstResponder` waited for. Nothing asked again afterwards, so the new terminal came up
	/// without the caret until clicked. Waiting for `viewDidMoveToWindow` needs no guess at when.
	///
	/// Focus already inside the pane is left where it is. The representable asks on every update
	/// pass, and a Claude status change is one, so taking focus unconditionally pulled it out of
	/// SwiftTerm's find bar a moment after ⌘F opened it, and the search text went to the shell.
	public func requestFocus() {
		if let window {
			wantsFocusOnceInWindow = false
			if !holdsFocus(in: window) {
				window.makeFirstResponder(self)
			}
		}
		else {
			wantsFocusOnceInWindow = true
		}
	}

	/// Whether the window's first responder is this pane or a control inside it. A text field
	/// being edited is not itself the first responder: the window's shared field editor is, with
	/// the field as its delegate.
	private func holdsFocus(in window: NSWindow) -> Bool {
		var responder = window.firstResponder
		if let editor = responder as? NSTextView, editor.isFieldEditor {
			responder = editor.delegate as? NSView
		}
		guard let view = responder as? NSView else {
			return false
		}

		return view.isDescendant(of: self)
	}

	/// Drops a focus request that has not been met yet, for a pane that stopped being the active
	/// one before it reached a window.
	public func cancelPendingFocus() {
		wantsFocusOnceInWindow = false
	}

	/// Deferred one turn: SwiftUI is still inserting the hosting hierarchy when this fires, and a
	/// first responder set in the middle of that can be reset by the insertion finishing.
	private func takePendingFocus() {
		guard wantsFocusOnceInWindow, window != nil else {
			return
		}

		DispatchQueue.main.async { [weak self] in
			guard let self, wantsFocusOnceInWindow, let window, !isHidden else {
				return
			}

			wantsFocusOnceInWindow = false
			window.makeFirstResponder(self)
		}
	}

	/// Stops the pane reporting Claude's status. Called when its session is killed, before the
	/// shell is hung up: the exit writes a last frame, and the session it would be judged for is
	/// already gone. Left running, that judgement could land after the terminal panel has closed.
	public func stopReportingStatus() {
		detector.stop()
	}

	/// Ends the shell the way closing a terminal window does: it gets SIGHUP, exits, and passes the
	/// signal on to its jobs, so a Claude Code session running in the pane goes down with it.
	///
	/// SwiftTerm's own ways are worse here. `terminate()` sends SIGTERM, which interactive zsh
	/// ignores. Its teardown of a released view, since 1.99, does the same and follows with SIGKILL
	/// half a second later, which would kill zsh before it can hang up its jobs itself; hence the
	/// hangup in `deinit` as well.
	///
	/// Safe to call more than once and after the shell has already exited: `running` goes false
	/// as soon as SwiftTerm reaps the child, and a pid that was never assigned is refused so the
	/// signal can never go to this process's own group.
	public func hangUp() {
		// Read once: SwiftTerm zeroes the pid on another thread when the shell exits, and signalling
		// pid 0 would hang up this process's own group.
		guard let process, process.running, case let shell = process.shellPid, shell > 0 else {
			return
		}

		kill(shell, SIGHUP)
	}

	/// The directory the pane's shell is in now, or `nil` once it has exited.
	public var currentDirectory: String? {
		guard let process, process.running else {
			return nil
		}

		return ProcessWorkingDirectory.of(processId: process.shellPid)
	}

	/// The Claude Code conversation in the pane's foreground, or `nil` when Claude is not running
	/// there.
	public var claudeSessionId: String? {
		withPtyDescriptor { _, descriptor in
			ClaudeSession.id(inForegroundOf: descriptor)
		}
	}

	/// Whether Claude Code is in the pane's foreground and takes a paste as one: until it turns
	/// bracketed paste on (still starting, say), a line break in the text would act as Return.
	var isClaudeTakingPastes: Bool {
		let isClaude = withPtyDescriptor { _, descriptor in
			ClaudeSession.isRunning(inForegroundOf: descriptor)
		}
		return isClaude == true && terminalStateSnapshot().bracketedPasteMode
	}

	/// Whether the program in the pane has a dialog up, by its own report.
	var isBlockedOnDialog: Bool {
		detector.isBlocked
	}

	/// Runs `body` with the shell's pid and a descriptor of the pane's pseudo-terminal, or returns
	/// `nil` once that has closed.
	///
	/// The descriptor is a duplicate, closed again right after. SwiftTerm closes its own (`childfd`)
	/// on another thread when the shell exits, and the system may hand the number to a different
	/// file, another pane's pseudo-terminal included, before a call made with it runs.
	private func withPtyDescriptor<Value>(_ body: (_ shell: pid_t, _ descriptor: Int32) -> Value?) -> Value? {
		guard let process, case let .success(descriptor?) = process.duplicatePrimaryDescriptor() else {
			return nil
		}
		defer { close(descriptor) }

		return body(process.shellPid, descriptor)
	}

	/// Whether highlighting text copies it to the pasteboard without a ⌘C.
	///
	/// Off unless the user turns it on in Settings: every highlight replaces whatever they copied
	/// elsewhere, which is a surprise for anyone who selects text just to read it. The pane is
	/// reused across changes to the setting, so this is a var the view layer keeps in sync rather
	/// than an init parameter.
	public var copiesSelectionAutomatically = false

	/// Where copy-on-select writes. The general pasteboard in the app; tests hand it a private one
	/// so they don't clobber the clipboard of whoever is running them.
	var selectionPasteboard: NSPasteboard = .general

	/// Copies whatever the user just highlighted, the way X11 and most terminal emulators do.
	///
	/// SwiftTerm calls this at the end of a gesture that changed the selection and left one: a drag,
	/// a double or triple click, a ⇧-click, Select All. A selection made by the find bar or through
	/// the view's API does not come here. SwiftTerm's own `copyOnSelect` stays off, since it copies
	/// the cells as they are, Claude Code's quote gutter included.
	override public func selectionFinished(source: TerminalView) {
		super.selectionFinished(source: source)

		guard copiesSelectionAutomatically, let selectedText = getSelection() else {
			return
		}

		let text = ClaudeQuoteGutter.strip(selectedText)
		// A selection of nothing but whitespace is how an accidental drag across blank screen ends,
		// and copying it would wipe whatever the user meant to paste.
		guard !text.allSatisfy(\.isWhitespace) else {
			return
		}

		selectionPasteboard.clearContents()
		selectionPasteboard.setString(text, forType: .string)
	}

	/// ⌘C. SwiftTerm's own copies the selected cells as they are; this drops Claude Code's quote
	/// gutter from them first (`ClaudeQuoteGutter`).
	override public func copy(_ sender: Any) {
		// `nil` while no selection is active.
		guard let selectedText = getSelection() else {
			return
		}

		let pasteboard = NSPasteboard.general
		pasteboard.clearContents()
		pasteboard.setString(ClaudeQuoteGutter.strip(selectedText), forType: .string)
	}

	/// A command to type into the shell, held until the shell first writes something.
	///
	/// Sent on first output rather than straight after launch: bytes written before the shell has
	/// its line editor up are echoed by the tty as raw typeahead, and then echoed again by the
	/// line editor at the prompt, so the command would show twice. The first output is usually
	/// the prompt; a startup file that prints something first costs at most that stray echo.
	var pendingStartupCommand: String?

	/// Has the main thread told about the child's output.
	///
	/// SwiftTerm parses the child's output on its IO thread and calls the handler there after
	/// each batch, with no bytes (since 1.99 `dataReceived(slice:)` is no longer called). A burst
	/// of output is many batches, so a hop already queued is not queued again.
	private func observeProcessOutput() {
		let hop = PendingMainHop()
		setProcessOutputHandler { [weak self] in
			guard hop.claim() else {
				return
			}

			DispatchQueue.main.async {
				hop.release()
				self?.processOutputReceived()
			}
		}
	}

	/// Internal so a test can stand in for the child writing output, which it cannot do once killed.
	func processOutputReceived() {
		detector.outputReceived()
		if let command = pendingStartupCommand {
			pendingStartupCommand = nil
			send(txt: command + "\r")
		}
	}
}

/// Whether a hop to the main thread is already queued, claimed from SwiftTerm's IO thread and
/// released on the main thread. Internal for its tests.
final class PendingMainHop: Sendable {
	private let isPending = Atomic(false)

	/// Whether the caller should queue the hop: `false` while one is already queued.
	func claim() -> Bool {
		isPending.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged
	}

	/// Released before the hop does its work, so output that arrives meanwhile queues another.
	func release() {
		isPending.store(false, ordering: .releasing)
	}
}
