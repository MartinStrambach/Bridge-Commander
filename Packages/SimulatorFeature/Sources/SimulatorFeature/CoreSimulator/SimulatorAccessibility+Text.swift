import AppKit
import Foundation

/// The text field with the keyboard's focus, as pasting into it needs to know it.
struct SimulatorFocusedField: Equatable, Sendable {
	/// Where a tap lands in the field and puts the caret at the end of its text, in the
	/// interface's space. Nil when all of the field's end is covered.
	var endPoint: CGPoint?
	/// Whether a line break in it is one, rather than submitting it.
	var isMultiline: Bool
	var text: SimulatorFieldText
}

/// What a text field holds. A password field's text is bullets.
struct SimulatorFieldText: Equatable, Sendable {
	var value: String
	/// In UTF-16 units, as the selection is.
	var length: Int
	/// Nil when the field does not say.
	var selection: NSRange?

	var isCaretAtEnd: Bool {
		selection.map { $0.location + $0.length >= length } ?? true
	}
}

extension SimulatorAccessibility {
	private static let textRoles: Set<String> = ["TextField", "TextArea", "SecureTextField", "SearchField", "ComboBox"]

	/// The process of the frontmost application, which is one of the Mac's.
	func frontmostProcess(device: ObjectBox, display: SimulatorAccessibilityDisplay) async throws -> pid_t? {
		try await withFrontmostApplication(device: device, display: display) { application in
			Self.process(of: application.element).map { pid_t($0) }
		}
	}

	/// The focused text field of the frontmost app, or of a web page or another process's view in it.
	func focusedField(device: ObjectBox, display: SimulatorAccessibilityDisplay) async throws -> SimulatorFocusedField? {
		try await withFrontmostApplication(device: device, display: display) { application in
			var nodes: [SimulatorAccessibilityNode] = []
			var elements: [NSAccessibilityElement] = []
			var outline = Outline()
			Self.collect(application.element, depth: 0, nodes: &nodes, elements: &elements, outline: &outline)
			var focused = Self.focusedField(in: elements)
			if focused == nil {
				let limit = Self.maximumNodes - nodes.count
				let remote = Self.remoteElements(in: application, beyond: outline, display: display, limit: limit).elements
				focused = Self.focusedField(in: remote)
				nodes += remote.map(Self.attributes)
			}
			guard let focused else {
				return nil
			}
			let frame = focused.accessibilityFrame().intersection(CGRect(origin: .zero, size: display.interfaceSize))
			let buttons = nodes.filter { $0.role == "Button" }.map(\.frame)
			let endPoint = Self.endPoints(of: frame, avoiding: buttons).first { point in
				application.hitTest(display.hitTestPoint(point)).flatMap(Self.focusedField(at:)) != nil
			}
			return SimulatorFocusedField(endPoint: endPoint, isMultiline: Self.role(of: focused) == "TextArea", text: Self.text(of: focused))
		}
	}

	/// What the focused field at `point` (interface space) holds now; nil when none is there.
	func focusedText(at point: CGPoint, device: ObjectBox, display: SimulatorAccessibilityDisplay) async throws -> SimulatorFieldText? {
		try await withFrontmostApplication(device: device, display: display) { application in
			application.hitTest(display.hitTestPoint(point)).flatMap(Self.focusedField(at:)).map(Self.text(of:))
		}
	}

	/// The frames of the frontmost app's elements labelled one of `titles`: the edit menu's items
	/// are the app's.
	func frames(
		labelled titles: Set<String>,
		device: ObjectBox,
		display: SimulatorAccessibilityDisplay
	) async throws -> [CGRect] {
		try await withFrontmostApplication(device: device, display: display) { application in
			var nodes: [SimulatorAccessibilityNode] = []
			var elements: [NSAccessibilityElement] = []
			var outline = Outline()
			Self.collect(application.element, depth: 0, nodes: &nodes, elements: &elements, outline: &outline)
			return nodes.filter { $0.label.map(titles.contains) == true && !$0.frame.isEmpty }.map(\.frame)
		}
	}

	/// Points near the end of a field's text, the likeliest first: in the last line, clear of the
	/// edge, then further from it for a field with a button (clear, dictate) at its end, then
	/// higher for a text view whose end is under the keyboard.
	///
	/// None is near one of `buttons`: a `UITextField`'s clear button takes touches from 20 pt
	/// outside its frame, where hit-testing still returns the field (checked live, 2026-12-28).
	static func endPoints(of frame: CGRect, avoiding buttons: [CGRect]) -> [CGPoint] {
		guard !frame.isEmpty else {
			return []
		}
		let xs = [14, 44, 74, 104].map { frame.maxX - $0 }.filter { $0 > frame.midX } + [frame.midX]
		let ys = frame.height > 60 ? Array(stride(from: frame.maxY - 12, to: frame.minY, by: -24)) : [frame.midY]
		let touched = buttons.filter { $0.intersects(frame) }.map { $0.insetBy(dx: -30, dy: -12) }
		return ys
			.flatMap { y in xs.map { CGPoint(x: $0, y: y) } }
			.filter { point in !touched.contains { $0.contains(point) } }
	}

	// MARK: - On the work queue only

	private static func focusedField(in elements: [NSAccessibilityElement]) -> NSAccessibilityElement? {
		let focused = elements.compactMap(focusedField(at:))
		return focused.first { textRoles.contains(role(of: $0)) } ?? focused.first
	}

	/// `element` if it is a text field with the focus, or the text in one: hit-testing a web page's
	/// text area where it has text returns that text, which has the focus too.
	private static func focusedField(at element: NSAccessibilityElement) -> NSAccessibilityElement? {
		let role = role(of: element)
		return (textRoles.contains(role) || role == "StaticText") && element.isAccessibilityFocused() ? element : nil
	}

	private static func role(of element: NSAccessibilityElement) -> String {
		let role = element.accessibilityRole()?.rawValue ?? ""
		return role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
	}

	private static func text(of element: NSAccessibilityElement) -> SimulatorFieldText {
		let length = element.accessibilityNumberOfCharacters()
		// An empty field's value can be its placeholder.
		let value = length == 0 ? "" : attributes(of: element).value ?? ""
		// The text in a web page's text area always has its selection at 0; the area itself knows.
		let selection = textRoles.contains(role(of: element)) ? element.accessibilitySelectedTextRange() : nil
		return SimulatorFieldText(value: value, length: length, selection: selection)
	}
}
