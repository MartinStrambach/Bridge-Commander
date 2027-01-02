import ComposableArchitecture
import Foundation
import GitCore
import GitHosting

/// The open PR/MR whose discussions the panel shows, as far as the presenting feature knows it.
public struct ReviewedPullRequest: Equatable, Sendable {
	let url: String
	/// Nil when the host did not say.
	let unresolvedDiscussionsCount: Int?

	public init(url: String, unresolvedDiscussionsCount: Int?) {
		self.url = url
		self.unresolvedDiscussionsCount = unresolvedDiscussionsCount
	}
}

/// Reads the PR's/MR's unresolved discussions and finds their lines in the branch's diff.
@Reducer
public struct ReviewDiscussions: Sendable {
	@ObservableState
	public struct State: Equatable {
		let repositoryPath: String
		let pullRequest: ReviewedPullRequest?
		/// Nil until they were read once.
		var discussions: [ReviewDiscussion]?
		/// The same with their lines found. Nil until both they and the branch were read.
		var placed: [PlacedDiscussion]?
		/// What the branch is compared with.
		var mergeBase: String?
		var isLoading = false
		/// Why the last attempt to read them failed; what was read before it stays.
		var failure: String?

		/// Nil when it is not known.
		var count: Int? {
			discussions?.count ?? pullRequest?.unresolvedDiscussionsCount
		}

		init(repositoryPath: String, pullRequest: ReviewedPullRequest?) {
			self.repositoryPath = repositoryPath
			self.pullRequest = pullRequest
		}
	}

	public enum Action {
		case load
		case loadResponse([ReviewDiscussion])
		case loadFailed(String)
		/// The branch's files, or the diff of one, were read, so lines may have moved.
		case branchRead(mergeBase: String)
		/// Names the merge base the places belong to.
		case located([ReviewDiscussion], places: [GitLinePosition: GitLinePlace], mergeBase: String)
	}

	private nonisolated enum CancellableId: Hashable {
		case load
		case locate
	}

	@Dependency(PullRequestClient.self)
	private var pullRequestClient

	@Dependency(GitBranchReviewClient.self)
	private var gitBranchReviewClient

	@Dependency(\.continuousClock)
	private var clock

	public var body: some Reducer<State, Action> {
		Reduce { state, action in
			switch action {
			case .load:
				guard let url = state.pullRequest?.url else {
					return .none
				}

				state.isLoading = true
				return .run { send in
					await send(.loadResponse(try pullRequestClient.unresolvedDiscussions(url)))
				} catch: { error, send in
					let host = URL(string: url)?.host() ?? ""
					await send(.loadFailed(GitHostingError.fetchFailureMessage(for: error, host: host)))
				}
				.cancellable(id: CancellableId.load, cancelInFlight: true)

			case let .loadResponse(discussions):
				state.isLoading = false
				state.failure = nil
				state.discussions = discussions
				return locate(state)

			case let .loadFailed(message):
				state.isLoading = false
				state.failure = message
				return .none

			case let .branchRead(mergeBase):
				state.mergeBase = mergeBase
				return locate(state)

			case let .located(discussions, places, mergeBase):
				guard mergeBase == state.mergeBase else {
					return .none
				}

				state.placed = discussions.map { discussion in
					guard case let .lines(lines) = discussion.position?.subject else {
						return PlacedDiscussion(discussion: discussion, place: nil)
					}
					return PlacedDiscussion(discussion: discussion, place: places[lines] ?? .unknown)
				}
				return .none
			}
		}
	}

	/// Once both the discussions and the branch are known; again whenever either was read anew.
	private func locate(_ state: State) -> EffectOf<Self> {
		guard let discussions = state.discussions, let mergeBase = state.mergeBase else {
			return .none
		}

		let positions = discussions.compactMap { discussion -> GitLinePosition? in
			if case let .lines(lines) = discussion.position?.subject { lines } else { nil }
		}
		return .run { [path = state.repositoryPath] send in
			// It takes several gits per commit commented on. Reading the branch is followed at once by
			// its first diff, and ↓ held in the file list by many, each of which starts this anew.
			try await clock.sleep(for: .milliseconds(100))
			let places = positions.isEmpty
				? [:]
				: await gitBranchReviewClient.locateLines(path, positions, mergeBase)
			await send(.located(discussions, places: places, mergeBase: mergeBase))
		}
		.cancellable(id: CancellableId.locate, cancelInFlight: true)
	}
}
