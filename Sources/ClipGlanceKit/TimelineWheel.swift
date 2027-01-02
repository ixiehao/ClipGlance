import AppKit
import SwiftUI

/// Everything that decides how far one gesture travels and how quickly it
/// reaches the picture lives here, so the feel can be reviewed in one place
/// instead of being spread across the gesture and the event router.
enum TimelineWheelTuning {
    /// Seconds of video per point of trackpad travel, before capping.
    static let preciseScale = 0.05
    /// Trackpad travel follows the visible interval, but the divisor keeps the
    /// step small on long videos until the cap takes over.
    static let preciseScaleDivisor = 1_200.0
    /// Line-based wheels report small integer deltas, so they need a bigger multiplier.
    static let wheelScale = 5.0
    static let wheelScaleDivisor = 30.0
    /// A single event can never jump further than this, whatever the interval.
    static let preciseLimit = 8.0
    static let preciseLimitShare = 0.15
    static let wheelLimit = 15.0
    static let wheelLimitShare = 0.20
    /// Option travels one fifth as far for the same hand movement.
    static let fineDivisor = 5.0
    /// Axis intent is only trusted after this many points of travel, so a
    /// diagonal swipe does not lock onto whichever axis arrived first.
    static let axisLockThreshold = 3.0
    /// Momentum keeps this share of the last direct step, bounded per gesture.
    static let momentumFactor = 0.45
    static let momentumCap = 1.5
    static let momentumCapShare = 0.08
    /// The picture follows the trackpad at display refresh instead of at the
    /// seek preview cadence, which removes the visible stair-step while dragging.
    static let deliveryInterval = Duration.milliseconds(16)
    /// A lifted gesture commits quickly, while still merging the momentum burst
    /// a trackpad sends right after the fingers leave the surface.
    static let liftCommitDelay = Duration.milliseconds(80)
    /// A line-based wheel has no phases, so its tail is only ended by silence.
    static let wheelIdleLimit = Duration.milliseconds(160)
    /// While the fingers are still moving, a pause this long means the gesture
    /// is over even though no end phase arrived.
    static let gestureIdleLimit = Duration.milliseconds(1_200)

    static func idleLimit(phase: NSEvent.Phase, momentum: Bool) -> Duration {
        if momentum { return liftCommitDelay }
        if phase.isEmpty { return wheelIdleLimit }
        return phase.contains(.began) || phase.contains(.changed) ? gestureIdleLimit : liftCommitDelay
    }
}

/// Scroll sensitivity and momentum are derived from the visible interval. The
/// initial dominant axis remains fixed for a continuous gesture.
struct TimelineWheelGesture {
    private enum Axis { case horizontal, vertical }
    private var lockedAxis: Axis?
    private var pendingX = 0.0
    private var pendingY = 0.0
    private var lastDirectDirection = 0.0
    private var lastFine = false
    private var momentumTravel = 0.0

    mutating func seconds(horizontal: Double, vertical: Double, precise: Bool,
                          invertedFromDevice: Bool, fine: Bool, momentum: Bool, span: Double) -> Double {
        guard horizontal.isFinite, vertical.isFinite, span.isFinite, span > 0 else { return 0 }
        // Keep the natural-scroll direction used by the player regardless of
        // the system scrolling preference (right/up advances the video).
        let direction = invertedFromDevice ? 1.0 : -1.0
        var x = horizontal * direction
        var y = vertical * direction

        if precise, lockedAxis == nil {
            guard !momentum else { return 0 }
            pendingX += x
            pendingY += y
            guard max(abs(pendingX), abs(pendingY)) >= TimelineWheelTuning.axisLockThreshold else { return 0 }
            x = pendingX
            y = pendingY
            lockedAxis = abs(x) >= abs(y) ? .horizontal : .vertical
            pendingX = 0
            pendingY = 0
        }

        let axis = precise ? lockedAxis : (abs(x) >= abs(y) ? Axis.horizontal : .vertical)
        let delta = axis == .horizontal ? x : -y
        let scale = precise
            ? min(TimelineWheelTuning.preciseScale, span / TimelineWheelTuning.preciseScaleDivisor)
            : min(TimelineWheelTuning.wheelScale, span / TimelineWheelTuning.wheelScaleDivisor)
        let limit = precise
            ? min(TimelineWheelTuning.preciseLimit, span * TimelineWheelTuning.preciseLimitShare)
            : min(TimelineWheelTuning.wheelLimit, span * TimelineWheelTuning.wheelLimitShare)
        let seconds = min(limit, max(-limit, delta * scale))

        if !momentum {
            lastFine = fine
            if seconds != 0 { lastDirectDirection = seconds.sign == .minus ? -1 : 1 }
            return fine ? seconds / TimelineWheelTuning.fineDivisor : seconds
        }

        // A flick gives a little continued travel, with a strict cumulative
        // cap and no direction reversal. Option retains precision after lift.
        guard precise, lastDirectDirection * seconds > 0, !lastFine else { return 0 }
        let remaining = max(0, momentumLimit(span: span) - momentumTravel)
        let movement = min(remaining, abs(seconds) * TimelineWheelTuning.momentumFactor)
        momentumTravel += movement
        return movement * lastDirectDirection
    }

    func momentumFinished(span: Double) -> Bool {
        lastFine || momentumTravel >= momentumLimit(span: span)
    }

    private func momentumLimit(span: Double) -> Double {
        min(TimelineWheelTuning.momentumCap, span * TimelineWheelTuning.momentumCapShare)
    }
}

extension View {
    @MainActor
    func timelineWheelSeek(isEnabled: Bool, session: PlaybackSession, axis: TimeAxis, priority: Int = 0,
                           acceptsNewGesture: @escaping () -> Bool = { true },
                           onMove: @escaping (Double) -> Void, onEnd: @escaping () -> Void) -> some View {
        let identity = session.mediaID
        return overlay {
            TimelineWheelBridge(isEnabled: isEnabled, mediaID: identity, span: axis.span, priority: priority,
                                acceptsNewGesture: acceptsNewGesture, isCurrentMedia: { session.mediaID == identity && session.isReady },
                                onMove: onMove, onEnd: onEnd)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct TimelineWheelBridge: NSViewRepresentable {
    let isEnabled: Bool
    let mediaID: UUID
    let span: Double
    let priority: Int
    let acceptsNewGesture: () -> Bool
    let isCurrentMedia: () -> Bool
    let onMove: (Double) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> TimelineWheelView { TimelineWheelView() }

    func updateNSView(_ view: TimelineWheelView, context: Context) {
        view.configure(enabled: isEnabled, mediaID: mediaID, span: span, priority: priority,
                       acceptsNewGesture: acceptsNewGesture, isCurrentMedia: isCurrentMedia,
                       onMove: onMove, onEnd: onEnd)
    }

    static func dismantleNSView(_ view: TimelineWheelView, coordinator: ()) {
        TimelineWheelRouter.shared.unregister(view, commit: true)
    }
}

private final class TimelineWheelView: NSView {
    private(set) var enabled = false
    private var mediaID: UUID?
    private(set) var span = 0.0
    private(set) var priority = 0
    private var acceptsNewGesture: () -> Bool = { true }
    private(set) var isCurrentMedia: () -> Bool = { false }
    private(set) var onMove: (Double) -> Void = { _ in }
    private(set) var onEnd: () -> Void = {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if enabled, window != nil { TimelineWheelRouter.shared.register(self) }
        else { TimelineWheelRouter.shared.unregister(self, commit: true) }
    }

    func configure(enabled: Bool, mediaID: UUID, span: Double, priority: Int,
                   acceptsNewGesture: @escaping () -> Bool, isCurrentMedia: @escaping () -> Bool,
                   onMove: @escaping (Double) -> Void, onEnd: @escaping () -> Void) {
        if self.mediaID != mediaID || !enabled {
            TimelineWheelRouter.shared.unregister(self, commit: self.mediaID == mediaID)
        }
        self.enabled = enabled
        self.mediaID = mediaID
        self.span = span
        self.priority = priority
        self.acceptsNewGesture = acceptsNewGesture
        self.isCurrentMedia = isCurrentMedia
        self.onMove = onMove
        self.onEnd = onEnd
        if enabled, window != nil { TimelineWheelRouter.shared.register(self) }
    }

    func contains(_ location: NSPoint, in window: NSWindow) -> Bool {
        enabled && acceptsNewGesture() && isCurrentMedia() && span > 0 && self.window === window && !isHiddenOrHasHiddenAncestor &&
            visibleRect.contains(convert(location, from: nil))
    }
}

/// One monitor selects the active player surface. The same surface owns the
/// gesture through momentum even if the pointer moves over another surface.
@MainActor
private final class TimelineWheelRouter {
    static let shared = TimelineWheelRouter()
    private let views = NSHashTable<TimelineWheelView>.weakObjects()
    private var monitor: Any?
    private weak var owner: TimelineWheelView?
    private weak var ownerWindow: NSWindow?
    private weak var suppressedGestureWindow: NSWindow?
    private var gesture = TimelineWheelGesture()
    private var span = 0.0
    private var pendingSeconds = 0.0
    private var moved = false
    private let clock = ContinuousClock()
    private var lastInput: ContinuousClock.Instant?
    private var idleLimit = TimelineWheelTuning.wheelIdleLimit
    private var delivery: Task<Void, Never>?

    func register(_ view: TimelineWheelView) {
        views.add(view)
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.route(event) == true ? nil : event
            }
        }
    }

    func unregister(_ view: TimelineWheelView, commit: Bool) {
        if owner === view { finish(commit: commit, suppressMomentum: true) }
        views.remove(view)
        if views.allObjects.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func route(_ event: NSEvent) -> Bool {
        guard let window = NSApp.keyWindow, event.window == nil || event.window === window,
              event.modifierFlags.intersection([.command, .control]).isEmpty else { return false }
        let momentum = !event.momentumPhase.isEmpty
        if let owner, !owner.isCurrentMedia() { finish(commit: false, suppressMomentum: true) }
        if suppressedGestureWindow === window {
            // The old gesture may still deliver events while a new film is
            // opening or after the bounded momentum tail has completed.
            if !momentum && (event.phase.isEmpty || event.phase.contains(.began)) {
                suppressedGestureWindow = nil
            } else {
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    suppressedGestureWindow = nil
                }
                return true
            }
        }
        if let owner, owner.window !== window || event.phase.contains(.began) {
            finish(commit: true, suppressMomentum: false)
        }

        if owner == nil {
            let location = event.window == nil ? window.convertPoint(fromScreen: NSEvent.mouseLocation) : event.locationInWindow
            guard let view = views.allObjects.filter({ $0.contains(location, in: window) })
                .max(by: { $0.priority < $1.priority }) else { return false }
            // A tail without a captured gesture must never start a new seek.
            guard !momentum else { return true }
            guard !event.phase.contains(.mayBegin) else { return true }
            owner = view
            ownerWindow = window
            span = view.span
        }

        let seconds = gesture.seconds(horizontal: event.scrollingDeltaX, vertical: event.scrollingDeltaY,
                                      precise: event.hasPreciseScrollingDeltas, invertedFromDevice: event.isDirectionInvertedFromDevice,
                                      fine: event.modifierFlags.contains(.option), momentum: momentum, span: span)
        pendingSeconds += seconds
        lastInput = clock.now
        idleLimit = TimelineWheelTuning.idleLimit(phase: event.phase, momentum: momentum)

        if event.phase.contains(.cancelled) || event.momentumPhase.contains(.cancelled) || event.momentumPhase.contains(.ended) {
            finish(commit: true, suppressMomentum: false)
        } else if momentum, gesture.momentumFinished(span: span) {
            finish(commit: true, suppressMomentum: true)
        } else if delivery == nil {
            deliverMovement()
            delivery = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: TimelineWheelTuning.deliveryInterval)
                    guard let self, !Task.isCancelled else { return }
                    self.deliverMovement()
                    if self.owner?.isCurrentMedia() != true {
                        self.finish(commit: false, suppressMomentum: true)
                        return
                    }
                    if self.owner?.window?.isKeyWindow != true || self.lastInput.map({ self.clock.now - $0 >= self.idleLimit }) == true {
                        self.finish(commit: true, suppressMomentum: true)
                        return
                    }
                }
            }
        }
        return true
    }

    private func deliverMovement() {
        let seconds = pendingSeconds
        pendingSeconds = 0
        if seconds != 0, let owner, owner.isCurrentMedia() {
            moved = true
            owner.onMove(seconds)
        }
    }

    private func finish(commit: Bool, suppressMomentum: Bool) {
        let valid = commit && owner?.isCurrentMedia() == true
        if valid { deliverMovement() }
        let view = owner
        let notify = valid && moved
        if suppressMomentum { suppressedGestureWindow = ownerWindow }
        delivery?.cancel()
        delivery = nil
        owner = nil
        ownerWindow = nil
        gesture = TimelineWheelGesture()
        span = 0
        pendingSeconds = 0
        moved = false
        lastInput = nil
        if notify { view?.onEnd() }
    }
}
