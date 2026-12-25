import AppKit
import SwiftUI

/// A native text editor for the timecode popover. SwiftUI focus state can be
/// applied before a transient popover has become key, especially when it is
/// opened from a menu command. Request focus after AppKit attaches and shows it.
@MainActor
struct TimeEntryField: NSViewRepresentable {
    @Binding var value: String
    let label: String
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FocusedTimeEntryField {
        let field = FocusedTimeEntryField()
        field.stringValue = value
        field.placeholderString = "00:00:00.000"
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("player-time-entry")
        field.setAccessibilityLabel(label)
        return field
    }

    func updateNSView(_ field: FocusedTimeEntryField, context: Context) {
        context.coordinator.parent = self
        field.setAccessibilityLabel(label)
        // Preserve the field editor and its selection while SwiftUI redraws an
        // error hint or the underlying playback clock changes.
        if field.currentEditor() == nil, field.stringValue != value {
            field.stringValue = value
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TimeEntryField
        init(_ parent: TimeEntryField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.value = field.currentEditor()?.string ?? field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.value = textView.string
                parent.onSubmit(textView.string)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }
}

@MainActor
final class FocusedTimeEntryField: NSTextField {
    private var needsInitialFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSPopover.didShowNotification, object: nil)
        needsInitialFocus = window != nil
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(popoverDidShow(_:)),
                                               name: NSPopover.didShowNotification, object: nil)
        // The field may attach before the popover has completed presentation.
        // Its show or key-window notification will retry the same one-time request.
        DispatchQueue.main.async { [weak self] in self?.focusWhenPresented() }
    }

    @objc private func windowBecameKey() { focusWhenPresented() }

    @objc private func popoverDidShow(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover,
              popover.contentViewController?.view.window === window else { return }
        needsInitialFocus = true
        focusWhenPresented()
    }

    private func focusWhenPresented() {
        guard needsInitialFocus, let window, window.isVisible, NSApp.isActive else { return }
        // The transient popover belongs to the user-initiated playback command.
        // It can become key after the parent menu releases keyboard tracking.
        if !window.isKeyWindow, window.canBecomeKey { window.makeKey() }
        guard needsInitialFocus, window.makeFirstResponder(self) else { return }
        needsInitialFocus = false
        selectText(nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSPopover.didShowNotification, object: nil)
    }
}
