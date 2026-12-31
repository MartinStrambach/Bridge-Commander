import ComposableArchitecture
import Foundation
import GitHosting
import Testing
@testable import PullRequestMenu

@Suite("Merge when ready")
@MainActor
struct MergeWhenReadyTests {
	private typealias Change = (isOn: Bool, autoMerge: AutoMerge)

	private func makeStore(
		_ menu: PullRequestMenuReducer.State,
		changes: LockIsolated<[Change]> = LockIsolated([]),
		error: GitHostingError? = nil
	) -> TestStoreOf<PullRequestMenuReducer> {
		let store = TestStore(initialState: menu) {
			PullRequestMenuReducer()
		} withDependencies: {
			$0[PullRequestClient.self].setAutoMerge = { isOn, autoMerge in
				changes.withValue { $0.append((isOn, autoMerge)) }
				if let error {
					throw error
				}
			}
		}
		store.exhaustivity = .off
		return store
	}

	@Test("turning it on asks first, naming the branch, the host and what it does")
	func asksFirst() async throws {
		let changes = LockIsolated<[Change]>([])
		let store = makeStore(menu(), changes: changes)

		await store.send(.mergeWhenReadyToggled(true))
		let alert = try #require(store.state.alert)
		#expect(String(state: alert.title).contains("fix"))
		let message = try #require(alert.message.map { String(state: $0) })
		#expect(message.contains("GitHub squashes and merges it"))
		#expect(!message.contains("not all pushed"))
		#expect(changes.value.isEmpty)

		await store.send(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl))))
		#expect(store.state.isChangingAutoMerge)
		await store.receive(\.mergeWhenReadyChanged)
		#expect(!store.state.isChangingAutoMerge)
		#expect(store.state.pullRequest?.openDetails?.autoMerge?.isOn == true)
		#expect(changes.value.map(\.isOn) == [true])
		#expect(changes.value.first?.autoMerge == autoMerge)
		await store.finish()
	}

	@Test("the question says when work here is not part of it, and when Claude may push to it")
	func warns() async throws {
		var menu = menu().remembering(fixes())
		menu.checkout.headCommit = "bbb"
		let store = makeStore(menu)

		await store.send(.mergeWhenReadyToggled(true))
		let message = try #require(store.state.alert?.message.map { String(state: $0) })
		#expect(message.contains("not all pushed"))
		#expect(message.contains("before you have seen it"))
	}

	@Test("a refusal is shown with its reason, and the state stays")
	func refusal() async {
		let store = makeStore(menu(), error: .refused(reason: "Head sha didn't match"))
		await store.send(.mergeWhenReadyToggled(true))
		await store.send(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl))))
		await store.receive(\.mergeWhenReadyChanged)
		#expect(store.state.pullRequest?.openDetails?.autoMerge?.isOn == false)
		await store.receive { action in
			guard case let .delegate(.changeFailed(_, message)) = action else {
				return false
			}
			return message.contains("Head sha didn't match")
		}
		await store.skipReceivedActions(strict: false)
	}

	@Test("turning it off needs no question, except on a merge train")
	func turningOff() async {
		let changes = LockIsolated<[Change]>([])
		var isOn = autoMerge
		isOn.isOn = true
		let store = makeStore(menu(details(autoMerge: isOn)), changes: changes)
		await store.send(.mergeWhenReadyToggled(false))
		await store.receive(\.mergeWhenReadyChanged)
		#expect(changes.value.map(\.isOn) == [false])
		await store.finish()

		let trainMerge = AutoMerge(
			isOn: true,
			method: .mergeTrain,
			headCommit: "aaa",
			target: .gitLab(projectPath: "g/p", iid: "7", strategy: "MERGE_TRAIN", squash: false)
		)
		let train = makeStore(menu(details(autoMerge: trainMerge)), changes: changes)
		await train.send(.mergeWhenReadyToggled(false))
		#expect(train.state.alert != nil)
		#expect(changes.value.count == 1)
	}

	@Test("an answer to the question changes nothing once the branch has another PR, or it is merged", arguments: [
		details(url: "https://github.com/owner/app/pull/8"),
		details(state: .merged),
	])
	func answeredTooLate(fetched: PullRequestDetails) async throws {
		let changes = LockIsolated<[Change]>([])
		var menu = menu()
		menu.alert = .mergeWhenReady(true, autoMerge, for: try #require(menu.pullRequest), in: menu)
		menu.show(fetched, of: "fix")
		#expect(menu.alert != nil)
		let store = makeStore(menu, changes: changes)

		await store.send(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl))))
		#expect(changes.value.isEmpty)
		#expect(!store.state.isChangingAutoMerge)
		#expect(store.state.alert.map { String(state: $0.title) } == "Nothing Was Changed")
	}


	@Test("one the host does not offer cannot be switched")
	func unavailable() async {
		let draft = AutoMerge(isOn: false, unavailableReason: "It is a draft.", method: .squash, headCommit: "aaa", target: autoMerge.target)
		let store = makeStore(menu(details(autoMerge: draft)))
		await store.send(.mergeWhenReadyToggled(true))
		#expect(store.state.alert == nil)
	}

	@Test("the PR is fetched again after a change, and after a refusal")
	func fetchedAgain() async {
		for error in [nil, GitHostingError.refused(reason: "Head sha didn't match")] {
			let store = makeStore(menu(), error: error)
			await store.send(.mergeWhenReadyToggled(true))
			await store.send(.alert(.presented(.mergeWhenReady(true, autoMerge, prUrl: prUrl))))
			await store.receive(\.delegate.pullRequestOutdated)
			await store.finish()
			await store.skipReceivedActions(strict: false)
		}
	}


	@Test("a refusal that comes once the folder has left the PR is still reported, naming the PR")
	func refusalAfterLeaving() async {
		var menu = menu()
		menu.autoMergeChanges = [prUrl]
		menu.show(nil, of: nil)
		#expect(!menu.isChangingAutoMerge)
		let store = makeStore(menu)

		await store.send(.mergeWhenReadyChanged(
			isOn: true, prUrl: prUrl, provider: .github, .failure(GitHostingError.refused(reason: "Head sha didn't match"))
		))
		#expect(store.state.autoMergeChanges.isEmpty)
		await store.receive { action in
			guard case let .delegate(.changeFailed(_, message)) = action else {
				return false
			}
			return message.contains("Head sha didn't match") && message.contains(prUrl)
		}
		await store.finish()
	}


	@Test("an answer about another PR leaves the switch under way here alone")
	func answerAboutAnotherPullRequest() async {
		let other = "https://github.com/owner/app/pull/6"
		var menu = menu()
		menu.autoMergeChanges = [prUrl, other]
		let store = makeStore(menu)
		await store.send(.mergeWhenReadyChanged(isOn: true, prUrl: other, provider: .github, .success(())))
		#expect(store.state.isChangingAutoMerge)
		#expect(store.state.pullRequest?.openDetails?.autoMerge?.isOn == false)
		#expect(store.state.alert == nil)
	}
}
