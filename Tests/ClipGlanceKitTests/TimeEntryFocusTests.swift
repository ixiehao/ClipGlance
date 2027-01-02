import AppKit
import SwiftUI
import XCTest
@testable import ClipGlanceKit

final class TimeEntryFocusTests: XCTestCase {
    @MainActor
    func testTimeFeedbackKeepsPopoverSizeAcrossEdits() {
        _ = NSApplication.shared
        for language in [PlayerLanguage.simplifiedChinese, .english] {
            func size(for issue: TimeEntryFeedback.Issue?) -> NSSize {
                let feedback = TimeEntryFeedback(issue: issue, duration: 12, language: language)
                return NSHostingView(rootView: feedback.fixedSize()).fittingSize
            }
            let initial = size(for: nil)
            XCTAssertGreaterThan(initial.height, 0)
            for issue in TimeEntryFeedback.Issue.allCases {
                XCTAssertEqual(size(for: issue), initial, "\(language) – \(issue)")
            }
        }
    }

    @MainActor
    func testChineseTimecodesAndIncompleteEdits() {
        for text in ["3.5", "３。５", "3．５", "３，5", "3,5", " ００：０３。５００ ", "0:００：03.5"] {
            XCTAssertEqual(PlayerView.validatedTime(text, duration: 12), 3.5, text)
        }
        XCTAssertEqual(PlayerView.parseTime("０１：２３：４５．６７８"), 5025.678)
        for text in ["。５", "2.", "3。．5", "：3", "1::2", "00:60", "３。５：２", "1e1",
                     "0x1", "+2", "-0", "二秒", "12。1", "1 2", "3.5秒"] {
            XCTAssertNil(PlayerView.validatedTime(text, duration: 12), text)
        }
    }

    @MainActor
    func testImmediateClickAndReturnReadTheLiveEditor() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 50),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // Freeze the SwiftUI binding at a different, valid time. An action
        // consulting that snapshot would silently submit 9 seconds every time.
        var submissions: [Double] = []
        var cancelled = false
        let host = NSHostingView(rootView: TimeEntryField(
            value: .constant("00:00:09.000"), label: "Time", goTitle: "Go", duration: 12,
            onSubmit: { if let time = PlayerView.parseTime($0) { submissions.append(time) } },
            onCancel: { cancelled = true }))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let match = view as? T { return match }
            for child in view.subviews {
                if let match = find(type, in: child) { return match }
            }
            return nil
        }
        let field = try XCTUnwrap(find(FocusedTimeEntryField.self, in: host))
        let go = try XCTUnwrap(find(NSButton.self, in: host))
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? TimeEntryEditor)
        func replace(_ input: String) {
            editor.selectAll(nil)
            editor.insertText(input, replacementRange: editor.selectedRange())
        }
        replace("２。")
        XCTAssertFalse(go.isEnabled)
        editor.insertText("５", replacementRange: editor.selectedRange())
        XCTAssertTrue(go.isEnabled)
        XCTAssertTrue(go.sendAction(go.action, to: go.target))
        XCTAssertEqual(submissions, [2.5])
        replace("００：０４．１２５")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(submissions, [2.5, 4.125])
        editor.selectAll(nil)
        editor.setMarkedText("３", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(go.isEnabled)
        _ = go.sendAction(go.action, to: go.target)
        XCTAssertEqual(submissions, [2.5, 4.125])
        editor.insertText("３。７５", replacementRange: editor.markedRange())
        XCTAssertTrue(go.isEnabled)
        XCTAssertTrue(go.sendAction(go.action, to: go.target))
        replace("13")
        XCTAssertFalse(go.isEnabled)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(cancelled)
        XCTAssertEqual(submissions, [2.5, 4.125, 3.75])
    }

    @MainActor
    func testPopoverFocusesAndSelectsTimecodeOnPresentation() async throws {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        if previousPolicy != .regular { app.setActivationPolicy(.accessory) }
        defer { app.setActivationPolicy(previousPolicy) }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 160),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let anchor = NSButton(title: "Time", target: nil, action: nil)
        anchor.frame = NSRect(x: 80, y: 60, width: 100, height: 30)
        window.contentView?.addSubview(anchor)
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        defer { window.close() }

        var submitted: [Double] = []
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView:
            TimeEntryField(value: .constant("00:00:03.500"), label: "Time",
                           onSubmit: { if let time = PlayerView.parseTime($0) { submitted.append(time) } },
                           onCancel: {})
                .fixedSize()
                .padding(8))
        defer { popover.close() }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)

        func findField(in view: NSView) -> FocusedTimeEntryField? {
            if let field = view as? FocusedTimeEntryField { return field }
            for child in view.subviews {
                if let field = findField(in: child) { return field }
            }
            return nil
        }

        for presentation in 0..<8 {
            if presentation > 0 {
                popover.close()
                for _ in 0..<40 {
                    if !popover.isShown { break }
                    try await Task.sleep(for: .milliseconds(25))
                }
                popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
            }
            var focusedField: FocusedTimeEntryField?
            for _ in 0..<80 {
                if let content = popover.contentViewController?.view,
                   let field = findField(in: content),
                   let editor = field.currentEditor(),
                   field.window?.firstResponder === editor {
                    focusedField = field
                    break
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            let field = try XCTUnwrap(focusedField, "Presenting the popover should activate its native field editor")
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            XCTAssertEqual(editor.string, "00:00:03.500")
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 12))
            if presentation == 0 {
                // A hosting update can reset a previously established
                // responder after the initial presentation has completed.
                try await Task.sleep(for: .milliseconds(100))
                let popoverWindow = try XCTUnwrap(field.window)
                if app.isActive, popoverWindow.isKeyWindow {
                    XCTAssertTrue(popoverWindow.makeFirstResponder(popoverWindow.contentView))
                    XCTAssertFalse(popoverWindow.firstResponder === editor)
                    for _ in 0..<40 {
                        if !app.isActive || (popoverWindow.firstResponder === field.currentEditor() && field.currentEditor() != nil) { break }
                        try await Task.sleep(for: .milliseconds(25))
                    }
                    if app.isActive {
                        let recovered = try XCTUnwrap(field.currentEditor() as? NSTextView)
                        XCTAssertTrue(popoverWindow.firstResponder === recovered)
                        XCTAssertEqual(recovered.selectedRange(), NSRange(location: 0, length: 12))
                    } else {
                        print("Foreground focus recovery interrupted: another application activated.")
                    }
                } else {
                    // XCTest can run with an accessory window while another
                    // app is active. The product must not steal its focus.
                    // The isolated focus-recovery probe covers this reset
                    // deterministically with an active-window simulation.
                    print("Foreground focus reset not exercised: XCTest does not own the key window.")
                }
            }
            if presentation == 7 {
                // Accessibility actions and posted keys can arrive in reverse order.
                let row = try XCTUnwrap(field.superview as? NSStackView)
                let go = try XCTUnwrap(row.arrangedSubviews.compactMap { $0 as? NSButton }.first)
                XCTAssertTrue(go.accessibilityPerformPress())
                editor.insertText("８。５", replacementRange: editor.selectedRange())
                for _ in 0..<50 where submitted.isEmpty {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertEqual(submitted, [8.5])
                XCTAssertTrue(go.accessibilityPerformPress())
                editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                try await Task.sleep(for: .milliseconds(250))
                XCTAssertEqual(submitted, [8.5])
                // Once typing has started, a deliberate focus move must
                // not be undone by an outstanding presentation request.
                let popoverWindow = try XCTUnwrap(field.window)
                XCTAssertTrue(popoverWindow.makeFirstResponder(go))
                try await Task.sleep(for: .milliseconds(150))
                XCTAssertTrue(popoverWindow.firstResponder === go)
                XCTAssertEqual(field.stringValue, "８。５")
            }
        }
    }
}
