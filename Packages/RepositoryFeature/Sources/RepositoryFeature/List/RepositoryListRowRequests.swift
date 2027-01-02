import ComposableArchitecture
import Foundation
import PullRequestMenu
import StagingFeature
import TerminalFeature

// What the list does for its rows: open terminals, paste notes, rescan, sort.

extension RepositoryListReducer {
	/// Does what a row asked for (`RepositoryRowReducer.Action.Delegate`).
	func handle(
		_ action: RepositoryRowReducer.Action.Delegate,
		fromRowAt path: String,
		in groupId: String,
		state: inout State
	) -> EffectOf<RepositoryListReducer> {
		switch action {
		case .openTerminal:
			return openTerminal(for: path, in: &state)

		case let .runInNewTerminalTab(command):
			openOneTimeTab(for: path, command: command, in: &state)
			return .none

		case let .automaticFixDue(fix):
			return checkPanesBefore(fix, for: path, in: state)

		case let .sendNotesToClaude(messages):
			let isHeader = state.repositoryGroups[id: groupId]?.header.path == path
			return pasteDiffNotes(messages, for: path, in: state) {
				let reply = RepositoryRowReducer.Action.repositoryDetail(.presented($0))
				return .repositoryGroups(.element(
					id: groupId,
					action: isHeader ? .header(reply) : .worktrees(.element(id: path, action: reply))
				))
			}

		case let .pullRequestChangeFailed(title, message):
			state.alert = AlertState {
				TextState(title)
			} message: {
				TextState(message)
			}
			return .none

		case .gitStatusRead:
			return syncTerminalGitMenu(for: path, in: &state)

		case .ticketFetched:
			guard state.sortMode == .state else {
				return .none
			}

			@Dependency(\.continuousClock)
			var clock

			// Debounce: many rows fetch in parallel — sort once after the burst settles
			return .run { send in
				try await clock.sleep(for: .milliseconds(300))
				await send(.performDebouncedSort)
			}
			.cancellable(id: CancellableId.sortAfterFetch, cancelInFlight: true)

		case let .worktreeCreated(worktreePath, launch):
			if let launch {
				state.awaitRow(at: worktreePath, toStart: launch)
			}
			return rescanGroup(groupId, in: &state)

		// Its shells do not wait for the warning to be dismissed.
		case .worktreeDeletedWithWarning:
			closeTerminalSessions(ofRemovedWorktree: path, in: &state)
			return .none

		case .worktreeDeleted:
			closeTerminalSessions(ofRemovedWorktree: path, in: &state)
			return rescanGroup(groupId, in: &state)
		}
	}

	/// Asks the panes whether a program in the folder waits on a dialog, such as a Claude in the
	/// middle of its work asking for a permission. A session's status says only that it waits, as
	/// after a finished turn.
	private func checkPanesBefore(
		_ fix: DueFix,
		for path: String,
		in state: State
	) -> EffectOf<RepositoryListReducer> {
		let sessionIds = state.terminalSessions.filter { $0.repositoryPath == path }.map(\.id)
		return .run { [claudePaneClient] send in
			guard await !claudePaneClient.isBlockedOnDialog(sessionIds) else {
				return
			}

			await send(.automaticFixPanesChecked(path: path, fix))
		}
	}

	/// Pastes the notes into the repository's Claude, then brings that tab up. `reply` wraps the
	/// answer for the staging panel that sent them, which keeps the notes when nothing took them.
	func pasteDiffNotes(
		_ messages: [String],
		for repositoryPath: String,
		in state: State,
		reply: @escaping @Sendable (RepositoryDetail.Action) -> Action
	) -> EffectOf<RepositoryListReducer> {
		let sessionIds = sessionIdsByLastUse(for: repositoryPath, in: state)
		return .run { [claudePaneClient] send in
			switch await claudePaneClient.paste(messages, sessionIds) {
			case let .pasted(sessionId):
				await send(reply(.notesDelivered(.sent)))
				await send(.diffNotesPasted(sessionId: sessionId))
			case .blocked:
				await send(reply(.notesDelivered(.claudeBlocked)))
			case .notRunning:
				await send(reply(.notesDelivered(.claudeNotRunning)))
			}
		}
	}
}

/// The repository's tabs, the one the user was in last first.
private func sessionIdsByLastUse(
	for repositoryPath: String,
	in state: RepositoryListReducer.State
) -> [UUID] {
	let memory = state.terminalLayout?.tabMemory ?? state.hiddenTerminalTabMemory
	let all = state.terminalSessions.filter { $0.repositoryPath == repositoryPath }.map(\.id)
	let byLastUse = [memory?.lastActiveSessionByRepo[repositoryPath]].compactMap(\.self)
		+ (memory?.recentSessionIds.reversed() ?? [])
		+ all
	var seen: Set<UUID> = []
	return byLastUse.filter { all.contains($0) && seen.insert($0).inserted }
}
