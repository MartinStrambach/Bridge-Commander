import AppKit
import SwiftUI

/// A review discussion: what it is about, its comments, and a checkbox that chooses it.
public struct DiffDiscussionCard: View {
	private let discussion: DiffDiscussion
	private let isChosen: Bool
	private let onChoose: (Bool) -> Void

	public init(discussion: DiffDiscussion, isChosen: Bool, onChoose: @escaping (Bool) -> Void) {
		self.discussion = discussion
		self.isChosen = isChosen
		self.onChoose = onChoose
	}

	public var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			header
			ForEach(discussion.comments) { comment in
				CommentView(comment: comment)
			}
			if discussion.hasMoreComments {
				Link("More replies on the web", destination: discussion.url)
					.scaledFont(.caption)
			}
		}
		.padding(10)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(Color.statusInfo.softFill, in: .rect(cornerRadius: CornerRadius.control))
		.overlay {
			RoundedRectangle(cornerRadius: CornerRadius.control)
				.strokeBorder(isChosen ? Color.accentColor : Color.hairline)
		}
		// A comment is a stranger's text: its links go to the web and nowhere else.
		.environment(\.openURL, OpenURLAction { url in
			guard ["http", "https"].contains(url.scheme?.lowercased()) else {
				NSSound.beep()
				return .handled
			}
			return .systemAction
		})
	}

	private var header: some View {
		HStack(alignment: .firstTextBaseline, spacing: 8) {
			Image(systemName: "bubble.left.and.bubble.right")
				.foregroundStyle(Color.statusInfo)
			Text(discussion.place)
				.fontWeight(.medium)
				.lineLimit(1)
				.truncationMode(.middle)
				.help(discussion.place)
			if let remark = discussion.remark {
				Text(remark)
					.foregroundStyle(.secondary)
			}

			Spacer()

			Link(destination: discussion.url) {
				Image(systemName: "arrow.up.right.square")
			}
			.help("Open on the web")
			.accessibilityLabel("Open on the web")

			Toggle("Send to Claude", isOn: Binding(get: { isChosen }, set: { onChoose($0) }))
				.toggleStyle(.checkbox)
				.fixedSize()
				.help("Collect this discussion below the diff, to send to this worktree's Claude")
		}
		.scaledFont(.caption)
	}
}

private struct CommentView: View {
	let comment: DiffDiscussion.Comment

	@State private var showsAll = false

	var body: some View {
		let beginning = CommentPart.beginning(of: comment.body)
		VStack(alignment: .leading, spacing: 4) {
			HStack(spacing: 6) {
				Text(comment.author)
					.fontWeight(.semibold)
				if let createdAt = comment.createdAt {
					Text(createdAt, format: .relative(presentation: .named))
						.foregroundStyle(.secondary)
						.help(createdAt.formatted(date: .long, time: .shortened))
				}
			}
			.scaledFont(.caption)

			let parts = CommentPart.parts(of: showsAll ? comment.body : beginning ?? comment.body)
			ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
				switch part {
				case let .prose(text):
					Text(Self.markdown(text))
						.scaledFont(.body)
				case let .code(text):
					Text(text)
						.scaledFont(.callout, design: .monospaced)
						.padding(6)
						.frame(maxWidth: .infinity, alignment: .leading)
						.background(Color.insetFill, in: .rect(cornerRadius: CornerRadius.small))
				}
			}
			.textSelection(.enabled)
			.fixedSize(horizontal: false, vertical: true)

			if beginning != nil {
				Button(showsAll ? "Show Less" : "Show All") { showsAll.toggle() }
					.buttonStyle(.link)
					.scaledFont(.caption)
			}
		}
	}

	private static func markdown(_ text: String) -> AttributedString {
		let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
		return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
	}
}
