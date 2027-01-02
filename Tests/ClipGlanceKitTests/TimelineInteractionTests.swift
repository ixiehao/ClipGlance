import AppKit
import XCTest
@testable import ClipGlanceKit

final class TimelineInteractionTests: XCTestCase {
    func testWheelDirectionWithEitherSystemScrollingPreference() {
        for inverted in [true, false] {
            let sign = inverted ? 1.0 : -1.0
            for precise in [true, false] {
                let delta = precise ? 20.0 : 1.0
                let expected = precise ? 1.0 : 5.0
                for (x, y, direction) in [(delta, 0.0, 1.0), (-delta, 0.0, -1.0),
                                           (0.0, -delta, 1.0), (0.0, delta, -1.0)] {
                    var gesture = TimelineWheelGesture()
                    let seconds = gesture.seconds(horizontal: x * sign, vertical: y * sign, precise: precise,
                                                  invertedFromDevice: inverted, fine: false, momentum: false, span: 180)
                    XCTAssertEqual(seconds, expected * direction, accuracy: 0.000_001)
                }
            }
        }
    }

    func testSensitivityFollowsVisibleRangeAndOption() {
        for precise in [true, false] {
            let delta = precise ? 20.0 : 1.0
            var whole = TimelineWheelGesture()
            var thirty = TimelineWheelGesture()
            var ten = TimelineWheelGesture()
            var short = TimelineWheelGesture()
            let wholeStep = whole.seconds(horizontal: delta, vertical: 0, precise: precise,
                                          invertedFromDevice: true, fine: false, momentum: false, span: 120)
            let thirtyStep = thirty.seconds(horizontal: delta, vertical: 0, precise: precise,
                                            invertedFromDevice: true, fine: false, momentum: false, span: 30)
            let tenStep = ten.seconds(horizontal: delta, vertical: 0, precise: precise,
                                      invertedFromDevice: true, fine: false, momentum: false, span: 10)
            let shortStep = short.seconds(horizontal: delta, vertical: 0, precise: precise,
                                          invertedFromDevice: true, fine: false, momentum: false, span: 4)
            XCTAssertGreaterThan(wholeStep, thirtyStep)
            XCTAssertGreaterThan(thirtyStep, tenStep)
            XCTAssertGreaterThan(tenStep, shortStep)
            XCTAssertLessThan(shortStep, 0.2)
            XCTAssertEqual(ten.seconds(horizontal: delta, vertical: 0, precise: precise,
                                       invertedFromDevice: true, fine: true, momentum: false, span: 10), tenStep / 5, accuracy: 0.000_001)
        }
    }

    func testPreciseGestureLocksAxisAcrossDiagonalMotion() {
        var gesture = TimelineWheelGesture()
        func seconds(_ x: Double, _ y: Double) -> Double {
            gesture.seconds(horizontal: x, vertical: y, precise: true,
                            invertedFromDevice: true, fine: false, momentum: false, span: 120)
        }
        XCTAssertEqual(seconds(0.5, 0.4), 0, "Collect small deltas before choosing an axis")
        XCTAssertEqual(seconds(20.5, 19.6), 1.05, accuracy: 0.000_001)
        XCTAssertEqual(seconds(20, 21), 1, accuracy: 0.000_001, "Do not flip to the opposite vertical direction")
        XCTAssertEqual(seconds(-4, 20), -0.2, accuracy: 0.000_001, "Deliberate reversal on the chosen axis still works")

        gesture = TimelineWheelGesture()
        XCTAssertEqual(seconds(5, -20), 1, accuracy: 0.000_001)
        XCTAssertEqual(seconds(21, -2), 0.1, accuracy: 0.000_001)
        XCTAssertEqual(seconds(.infinity, 0), 0)
    }

    func testMomentumIsBoundedAndFineMotionStopsAtLift() {
        var gesture = TimelineWheelGesture()
        func seconds(_ x: Double, fine: Bool = false, momentum: Bool = false) -> Double {
            gesture.seconds(horizontal: x, vertical: 0, precise: true,
                            invertedFromDevice: true, fine: fine, momentum: momentum, span: 10)
        }
        XCTAssertEqual(seconds(100, momentum: true), 0, "A stale tail cannot start a gesture")
        XCTAssertGreaterThan(seconds(20), 0)
        XCTAssertEqual(seconds(-100, momentum: true), 0, "Reject an opposite-direction momentum tail")
        let total = (0..<20).reduce(0.0) { sum, _ in sum + seconds(100, momentum: true) }
        XCTAssertEqual(total, 0.8, accuracy: 0.000_001, "Momentum stops at the share allowed for a 10 second window")
        XCTAssertTrue(gesture.momentumFinished(span: 10))
        gesture = TimelineWheelGesture()
        XCTAssertGreaterThan(seconds(20, fine: true), 0)
        XCTAssertEqual(seconds(100, momentum: true), 0)
        XCTAssertTrue(gesture.momentumFinished(span: 10))
    }

    func testAxisLockWaitsForDeliberateTravel() {
        var gesture = TimelineWheelGesture()
        func seconds(_ x: Double, _ y: Double) -> Double {
            gesture.seconds(horizontal: x, vertical: y, precise: true,
                            invertedFromDevice: true, fine: false, momentum: false, span: 120)
        }
        // A few points of diagonal noise must not decide the axis.
        XCTAssertEqual(seconds(2.9, 2.8), 0)
        // The buffered travel is not lost once the intent is clear.
        XCTAssertEqual(seconds(30, 29), 32.9 * TimelineWheelTuning.preciseScale, accuracy: 0.000_001)
        // The locked axis keeps the gesture even when the other axis dominates.
        XCTAssertEqual(seconds(0, 100), 0)
        XCTAssertEqual(seconds(2, 100), 2 * TimelineWheelTuning.preciseScale, accuracy: 0.000_001)
    }

    func testWheelAndTrackpadIdleLimitsMatchEventPhases() {
        let lineWheel = TimelineWheelTuning.idleLimit(phase: [], momentum: false)
        XCTAssertEqual(lineWheel, .milliseconds(160))
        XCTAssertGreaterThan(lineWheel, .milliseconds(120), "A second wheel tick before the silent tail must stay in the same gesture")
        XCTAssertEqual(TimelineWheelTuning.idleLimit(phase: .began, momentum: false), .milliseconds(1_200))
        XCTAssertEqual(TimelineWheelTuning.idleLimit(phase: .changed, momentum: false), .milliseconds(1_200))
        XCTAssertEqual(TimelineWheelTuning.idleLimit(phase: .ended, momentum: false), .milliseconds(80))
        XCTAssertEqual(TimelineWheelTuning.idleLimit(phase: [], momentum: true), .milliseconds(80))
    }

    func testFeelTuningKeepsDeliverySnappyAndMomentumBounded() {
        XCTAssertEqual(TimelineWheelTuning.deliveryInterval, .milliseconds(16),
                       "The picture follows the trackpad at display refresh")
        XCTAssertEqual(TimelineWheelTuning.liftCommitDelay, .milliseconds(80))
        XCTAssertLessThan(TimelineWheelTuning.liftCommitDelay, TimelineWheelTuning.wheelIdleLimit,
                          "A lifted trackpad gesture commits before a silent wheel tail would")
        XCTAssertGreaterThan(TimelineWheelTuning.momentumFactor, 0.25)
        XCTAssertGreaterThan(TimelineWheelTuning.axisLockThreshold, 1)
        for span in [4.0, 10, 30, 600, 3_600] {
            var gesture = TimelineWheelGesture()
            _ = gesture.seconds(horizontal: 200, vertical: 0, precise: true,
                                invertedFromDevice: true, fine: false, momentum: false, span: span)
            let total = (0..<50).reduce(0.0) { sum, _ in
                sum + gesture.seconds(horizontal: 200, vertical: 0, precise: true,
                                      invertedFromDevice: true, fine: false, momentum: true, span: span)
            }
            XCTAssertGreaterThan(total, 0)
            XCTAssertLessThanOrEqual(total, TimelineWheelTuning.momentumCap + 0.000_001)
            XCTAssertLessThanOrEqual(total, span * TimelineWheelTuning.momentumCapShare + 0.000_001)
        }
    }

    func testLocalWindowKeepsOverlapAndRelativeDragAcrossEdges() throws {
        let axis = TimeAxis(duration: 120, window: 10, center: 42)
        XCTAssertNil(axis.followAnchor(for: 46.99, duration: 120, dragging: true))
        let anchor = try XCTUnwrap(axis.followAnchor(for: 47, duration: 120, dragging: true))
        let next = TimeAxis(duration: 120, window: 10, center: anchor)
        XCTAssertEqual(next.start, 39.5)
        XCTAssertEqual(next.end, 49.5)
        XCTAssertEqual(next.fraction(for: 47), 0.75)
        XCTAssertEqual(next.dragTime(from: 47, delta: 20, width: 100, fine: false), 49)
        XCTAssertEqual(next.dragTime(from: 47, delta: 20, width: 100, fine: true), 47.4, accuracy: 0.000_001)
        XCTAssertEqual(axis.followAnchor(for: 37, duration: 120, dragging: true), 39.5)
        XCTAssertEqual(axis.followAnchor(for: 47, duration: 120, dragging: false), 47)
        let distantAnchor = try XCTUnwrap(axis.followAnchor(for: 106, duration: 120, dragging: true))
        XCTAssertTrue(TimeAxis(duration: 120, window: 10, center: distantAnchor).contains(106))
        XCTAssertEqual(axis.followAnchor(for: 120, duration: 120, dragging: true), 115)
        XCTAssertNil(TimeAxis(duration: 120, window: 10, center: 115).followAnchor(for: 120, duration: 120, dragging: true))
    }

    @MainActor
    func testNativeWheelAcrossLocalWindowCommitsRequestedTime() async throws {
        guard let path = ProcessInfo.processInfo.environment["NEXTFRAMEPLAYER_TEST_FLASH_VIDEO"] else {
            throw XCTSkip("Set NEXTFRAMEPLAYER_TEST_FLASH_VIDEO to the locally generated short-scene sample.")
        }
        let session = PlaybackSession()
        defer { session.close() }
        session.open(URL(fileURLWithPath: path), at: 42)
        for _ in 0..<240 where !session.isReady || session.isSeeking { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(session.isReady)
        XCTAssertEqual(session.position, 42, accuracy: 0.04)
        var axis = TimeAxis(duration: session.duration, window: 10, center: 40)
        var gesture = TimelineWheelGesture()
        for _ in 0..<8 {
            let seconds = gesture.seconds(horizontal: 60, vertical: 0, precise: true,
                                          invertedFromDevice: true, fine: false, momentum: false, span: axis.span)
            session.scrubByWheel(seconds, surface: .filmstripWheel)
            if let anchor = axis.followAnchor(for: session.position, duration: session.duration, dragging: true) {
                axis = TimeAxis(duration: session.duration, window: 10, center: anchor)
            }
        }
        XCTAssertEqual(session.position, 46, accuracy: 0.04)
        XCTAssertEqual(axis.start, 37.5)
        let requested = session.position
        session.finishScrub(.filmstripWheel)
        for _ in 0..<240 where session.isSeeking { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(session.isSeeking)
        XCTAssertFalse(session.isPlaying)
        XCTAssertEqual(session.confirmedTime, requested, accuracy: 0.04)
        XCTAssertEqual(session.lastCommit?.requestedTime, requested)
    }
}
