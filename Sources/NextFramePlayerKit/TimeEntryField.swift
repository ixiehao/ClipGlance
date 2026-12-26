import AppKit
import SwiftUI

struct TimeEntryFeedback: View {
    enum Issue: String, CaseIterable {
        case format = "Enter a time such as 00:01:23.500."
        case beyondEnd = "Time is beyond the end of the video."
    }

    let issue: Issue?
    let duration: Double
    let language: PlayerLanguage

    // Measure every localized state from the first layout. Resizing an open
    // popover can otherwise move its arrow down over the current time.
    var body: some View {
        ZStack(alignment: .leading) {
            Text(verbatim: "\(PlayerTime.code(0)) – \(PlayerTime.code(duration))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .opacity(issue == nil ? 1 : 0)
                .accessibilityHidden(issue != nil)
            ForEach(Issue.allCases, id: \.self) { item in
                Text(PlayerText.string(item.rawValue, language: language))
                    .foregroundStyle(.red)
                    .opacity(issue == item ? 1 : 0)
                    .accessibilityHidden(issue != item)
            }
        }
        .font(.caption)
        .frame(maxWidth: 220, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The native editor owns the current text. SwiftUI receives a copy for the
/// validation hint, but never supplies the value for a button press.
@MainActor
struct TimeEntryField: NSViewRepresentable {
    @Binding var value: String
    let label: String
    var goTitle = "Go"
    var duration = Double.greatestFiniteMagnitude
    let onSubmit: (String) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSStackView {
        let field = FocusedTimeEntryField()
        let cell = TimeEntryCell(textCell: "")
        cell.editor.onCompositionChange = { [weak coordinator = context.coordinator] in
            coordinator?.inputChanged()
        }
        field.cell = cell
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
        field.widthAnchor.constraint(equalToConstant: 132).isActive = true
        let button = TimeEntryButton(title: goTitle, target: context.coordinator, action: #selector(Coordinator.submit))
        button.onAccessibilityPress = { [weak coordinator = context.coordinator] in
            coordinator?.queueAccessibilityPress()
        }
        button.bezelStyle = .rounded
        button.setAccessibilityIdentifier("player-time-go")
        context.coordinator.field = field
        context.coordinator.button = button
        context.coordinator.updateButton()
        let row = NSStackView(views: [field, button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    func updateNSView(_ row: NSStackView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.field?.setAccessibilityLabel(label)
        coordinator.button?.title = goTitle
        coordinator.updateButton()
    }

    static func dismantleNSView(_ row: NSStackView, coordinator: Coordinator) {
        coordinator.cancelAccessibilityPress()
        coordinator.field?.delegate = nil
        coordinator.field = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TimeEntryField
        weak var field: FocusedTimeEntryField?
        weak var button: NSButton?
        private var accessibilityPress: Task<Void, Never>?
        init(_ parent: TimeEntryField) { self.parent = parent }

        private var currentInput: String? {
            guard let field else { return nil }
            guard let editor = field.currentEditor() as? NSTextView else { return field.stringValue }
            // Do not jump to the previous valid value while an IME owns a candidate.
            return editor.hasMarkedText() ? nil : editor.string
        }

        func updateButton() {
            button?.isEnabled = currentInput.flatMap { PlayerView.validatedTime($0, duration: parent.duration) } != nil
        }

        func controlTextDidChange(_ notification: Notification) { inputChanged() }

        func inputChanged() {
            updateButton()
            if let input = currentInput, input != parent.value { parent.value = input }
            if accessibilityPress != nil { queueAccessibilityPress() }
        }

        // AXPress can overtake keystrokes already sent by an assistive client.
        // Coalesce only this out-of-band action until the editor is quiet.
        // Native mouse and Return actions submit synchronously.
        func queueAccessibilityPress() {
            cancelAccessibilityPress()
            guard currentInput != nil else { return }
            accessibilityPress = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                // A newer edit can cancel us after the sleep finishes but
                // before this continuation gets the main actor back.
                guard !Task.isCancelled, let self else { return }
                self.accessibilityPress = nil
                guard self.field?.window?.isVisible == true else { return }
                self.submit()
            }
        }

        func cancelAccessibilityPress() {
            accessibilityPress?.cancel()
            accessibilityPress = nil
        }

        @objc func submit() {
            cancelAccessibilityPress()
            guard let input = currentInput,
                  PlayerView.validatedTime(input, duration: parent.duration) != nil else { return }
            parent.onSubmit(input)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                submit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                cancelAccessibilityPress()
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }
}

@MainActor
private final class TimeEntryButton: NSButton {
    var onAccessibilityPress: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onAccessibilityPress else { return false }
        onAccessibilityPress()
        return true
    }
}

/// Only the time field gets this editor. Other text fields and the system input
/// source keep their normal behavior, including candidate selection and shortcuts.
@MainActor
private final class TimeEntryCell: NSTextFieldCell {
    let editor: TimeEntryEditor = {
        let editor = TimeEntryEditor()
        editor.isFieldEditor = true
        editor.isRichText = false
        return editor
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}

@MainActor
final class TimeEntryEditor: NSTextView {
    var onCompositionChange: (() -> Void)?

    // AppKit can begin or end a composition without a text-change notification.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onCompositionChange?()
    }

    override func unmarkText() {
        super.unmarkText()
        onCompositionChange?()
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let characters = event.characters, characters.unicodeScalars.count == 1,
           let scalar = characters.unicodeScalars.first, let token = TimeEntrySyntax.token(scalar) {
            insertText(String(token), replacementRange: selectedRange())
        } else {
            super.keyDown(with: event)
        }
    }
}

enum TimeEntrySyntax {
    static func token(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar {
        case "0"..."9": return scalar
        case "０"..."９": return Unicode.Scalar(scalar.value - 0xFEE0)
        case ":", "：": return ":"
        case ".", "．", "。", ",", "，": return "."
        default: return nil
        }
    }

    static func normalized(_ input: String) -> String? {
        var result = ""
        for scalar in input.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            guard let token = token(scalar) else { return nil }
            result.unicodeScalars.append(token)
        }
        return result
    }
}

@MainActor
final class FocusedTimeEntryField: NSTextField {
    private var needsInitialFocus = false
    private var hasEdited = false

    override func textDidChange(_ notification: Notification) {
        hasEdited = true
        super.textDidChange(notification)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSPopover.didShowNotification, object: nil)
        needsInitialFocus = window != nil
        hasEdited = false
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
        // Menu tracking may have reclaimed the key window after attachment.
        // Recheck once the popover has finished activating, without selecting
        // over an edit that started during the presentation animation.
        guard !hasEdited else { return }
        needsInitialFocus = true
        focusWhenPresented()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.hasEdited, self.window?.isVisible == true,
                  self.currentEditor() == nil || self.window?.isKeyWindow == false else { return }
            self.needsInitialFocus = true
            self.focusWhenPresented()
        }
    }

    private func focusWhenPresented() {
        guard needsInitialFocus, !hasEdited, let window, window.isVisible, NSApp.isActive else { return }
        // The transient popover belongs to the user-initiated playback command.
        // It can become key after the parent menu releases keyboard tracking.
        if !window.isKeyWindow, window.canBecomeKey { window.makeKey() }
        guard needsInitialFocus, window.makeFirstResponder(self),
              let editor = currentEditor(), window.firstResponder === editor else { return }
        needsInitialFocus = false
        selectText(nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSPopover.didShowNotification, object: nil)
    }
}
