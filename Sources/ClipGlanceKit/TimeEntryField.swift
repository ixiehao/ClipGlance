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
        coordinator.field?.stopFocusAcquisition()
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
    private var awaitingInteraction = false
    private var selectedInitialText = false
    private var focusTask: Task<Void, Never>?
    private var monitor: KeyboardEventMonitor?
    private weak var focusWindow: NSWindow?
    private weak var previousInitialResponder: NSView?
    private weak var presentingWindow: NSWindow?

    override func textDidChange(_ notification: Notification) {
        finishInitialFocus()
        super.textDidChange(notification)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopFocusAcquisition()
        guard let window else { return }
        focusWindow = window
        previousInitialResponder = window.initialFirstResponder
        presentingWindow = NSApp.keyWindow
        window.initialFirstResponder = self
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(resumeInitialFocus),
                           name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(resumeInitialFocus),
                           name: NSMenu.didEndTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(popoverWillShow(_:)),
                           name: NSPopover.willShowNotification, object: nil)
        center.addObserver(self, selector: #selector(popoverDidShow(_:)),
                           name: NSPopover.didShowNotification, object: nil)
        center.addObserver(self, selector: #selector(popoverWillClose(_:)),
                           name: NSPopover.willCloseNotification, object: nil)
        beginInitialFocus()
    }

    private func belongsToPopover(_ notification: Notification) -> Bool {
        guard let popover = notification.object as? NSPopover, let window else { return false }
        return popover.contentViewController?.view.window === window
    }

    @objc private func popoverWillShow(_ notification: Notification) {
        if belongsToPopover(notification) { beginInitialFocus() }
    }

    @objc private func popoverDidShow(_ notification: Notification) {
        if belongsToPopover(notification) { resumeInitialFocus() }
    }

    @objc private func popoverWillClose(_ notification: Notification) {
        if belongsToPopover(notification) { finishInitialFocus() }
    }

    private func beginInitialFocus() {
        finishInitialFocus()
        awaitingInteraction = true
        selectedInitialText = false
        // The first key can arrive before SwiftUI gives the editor its final
        // responder. Repair focus before AppKit dispatches that key. A mouse
        // click or keyboard navigation ends acquisition and keeps normal focus.
        if let token = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            guard let self, self.awaitingInteraction, let window = self.window,
                  event.window === window, window.isVisible else { return event }
            if event.type == .keyDown { self.focusWhenPresented() }
            self.finishInitialFocus()
            return event
        }) {
            monitor = KeyboardEventMonitor(token)
        }
        resumeInitialFocus()
    }

    @objc private func resumeInitialFocus() {
        guard awaitingInteraction, focusTask == nil else { return }
        // SwiftUI can reset the responder after a successful early focus
        // request, including after the popover's show notification.
        focusTask = Task { @MainActor [weak self] in
            for _ in 0..<40 {
                guard !Task.isCancelled, self?.awaitingInteraction == true else { return }
                self?.focusWhenPresented()
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.focusTask = nil
        }
    }

    private func focusWhenPresented() {
        guard awaitingInteraction, let window, window.isVisible, NSApp.isActive else { return }
        if !window.isKeyWindow {
            let keyWindow = NSApp.keyWindow
            guard window.canBecomeKey,
                  keyWindow == nil || keyWindow === window.parent || keyWindow === presentingWindow else { return }
            window.makeKey()
        }
        guard window.isKeyWindow else { return }
        if let editor = currentEditor(), window.firstResponder === editor {
            if !selectedInitialText {
                selectText(nil)
                selectedInitialText = true
            }
            return
        }
        guard window.makeFirstResponder(self), let editor = currentEditor(),
              window.firstResponder === editor else { return }
        selectText(nil)
        selectedInitialText = true
    }

    private func finishInitialFocus() {
        awaitingInteraction = false
        focusTask?.cancel()
        focusTask = nil
        monitor = nil
    }

    func stopFocusAcquisition() {
        finishInitialFocus()
        removeFocusObservers()
        if focusWindow?.initialFirstResponder === self {
            focusWindow?.initialFirstResponder = previousInitialResponder
        }
        focusWindow = nil
        previousInitialResponder = nil
        presentingWindow = nil
    }

    private nonisolated func removeFocusObservers() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSMenu.didEndTrackingNotification,
                     NSPopover.willShowNotification, NSPopover.didShowNotification, NSPopover.willCloseNotification] {
            center.removeObserver(self, name: name, object: nil)
        }
    }

    deinit {
        focusTask?.cancel()
        removeFocusObservers()
    }
}
