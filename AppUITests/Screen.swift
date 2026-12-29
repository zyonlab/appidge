import AppKit
import SwiftUI
import Testing

/// A view in a window that is never ordered in. Finds things the way VoiceOver does and presses them.
@MainActor
final class Screen {
    let window: NSWindow
    private let host: NSView
    /// After one timeout the rest of the test can only fail; don't wait for each of it.
    private var hasTimedOut = false

    init(_ view: some View, size: NSSize = NSSize(width: 900, height: 640)) {
        let host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        self.host = host
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // SwiftUI builds its accessibility tree only once an assistive client asks for it.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
    }

    /// Everything readable, in reading order.
    var texts: [String] { elements.flatMap(\.words) }

    func shows(_ text: String) -> Bool { texts.contains { $0.contains(text) } }

    /// Waits for async work (saving, checking) to show up.
    func wait(for text: String, _ location: SourceLocation = #_sourceLocation) async {
        await wait("“\(text)” in \(texts)", location) { self.shows(text) }
    }

    func wait(_ what: @autoclosure () -> String, _ location: SourceLocation = #_sourceLocation, until isDone: () -> Bool) async {
        for _ in 0..<(hasTimedOut ? 1 : 100) {
            if isDone() { return }
            await settle()
        }
        hasTimedOut = true
        Issue.record("Timed out waiting for \(what())", sourceLocation: location)
    }

    func settle() async {
        try? await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
    }

    func button(_ name: String) -> Element? {
        let pressable: Set<NSAccessibility.Role> = [.button, .checkBox, .menuButton, .popUpButton, .radioButton]
        return elements.first { element in element.role.map { pressable.contains($0) } == true && element.words.contains(name) }
    }

    func isEnabled(_ name: String) -> Bool { button(name)?.isEnabled ?? false }

    func press(_ name: String, _ location: SourceLocation = #_sourceLocation) async {
        guard let button = button(name) else {
            Issue.record("No button “\(name)” in \(texts)", sourceLocation: location)
            return
        }
        #expect(button.isEnabled, "“\(name)” is disabled", sourceLocation: location)
        button.press()
        await settle()
    }

    /// Replaces the text of a field, as typing does.
    func type(_ text: String, into index: Int = 0, _ location: SourceLocation = #_sourceLocation) async {
        let fields = views(NSView.self).filter { ($0 as? NSTextField)?.isEditable == true || ($0 is NSTextView && !(($0 as? NSTextView)?.isFieldEditor ?? true)) }
        guard fields.indices.contains(index) else {
            Issue.record("No text field \(index)", sourceLocation: location)
            return
        }
        window.makeFirstResponder(fields[index])
        let editor = fields[index] as? NSTextView ?? (fields[index] as? NSTextField)?.currentEditor() as? NSTextView
        editor?.selectAll(nil)
        editor?.insertText(text, replacementRange: editor?.selectedRange() ?? NSRange())
        await settle()
    }

    func views<T: NSView>(_ type: T.Type) -> [T] {
        func find(_ view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(find) }
        return find(host)
    }

    private var elements: [Element] {
        var found: [Element] = [], seen = Set<ObjectIdentifier>()
        func visit(_ object: AnyObject) {
            guard seen.insert(ObjectIdentifier(object)).inserted else { return }
            let element = Element(object: object)
            found.append(element)
            element.children.forEach(visit)
        }
        visit(host)
        return found
    }
}

/// SwiftUI's accessibility nodes answer the methods but don't declare the protocol, so ask dynamically.
@MainActor
struct Element {
    let object: AnyObject

    /// Plus the subviews: a table hands out its rows only in a window that is on screen.
    var children: [AnyObject] {
        (object.accessibilityChildren?() ?? []).map { $0 as AnyObject } + ((object as? NSView)?.subviews.filter { !$0.isHidden } ?? [])
    }
    var role: NSAccessibility.Role? { object.accessibilityRole?() }
    var isEnabled: Bool { object.isAccessibilityEnabled?() ?? false }
    var words: [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { name in
            let selector = Selector(name)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue() as? String
        }.filter { !$0.isEmpty }
    }

    func press() { _ = object.accessibilityPerformPress?() }
}
