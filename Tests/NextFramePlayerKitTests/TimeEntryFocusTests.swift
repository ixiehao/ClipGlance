import AppKit
import SwiftUI
import XCTest
@testable import NextFramePlayerKit

final class TimeEntryFocusTests: XCTestCase {
    @MainActor
    func testPopoverFocusesAndSelectsTimecodeOnPresentation() async throws {
        let app = NSApplication.shared
        let previousPolicy = app.activationPolicy()
        app.setActivationPolicy(.accessory)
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

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView:
            TimeEntryField(value: .constant("00:00:03.500"), label: "Time",
                           onSubmit: { _ in }, onCancel: {})
                .frame(width: 136, height: 28)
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

        for presentation in 0..<2 {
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
        }
    }
}
