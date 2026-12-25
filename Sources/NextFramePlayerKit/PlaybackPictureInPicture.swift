import AVFoundation
import AVKit
import Combine
import Foundation

/// Owns the native Picture in Picture controller for the visible AVPlayerLayer.
/// The inline player and the floating system window share the same AVPlayer.
@MainActor
public final class PlaybackPictureInPicture: NSObject, ObservableObject {
    public let isSupported = AVPictureInPictureController.isPictureInPictureSupported()
    @Published public private(set) var isPossible = false
    @Published public private(set) var isActive = false
    @Published public private(set) var isTransitioning = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var unavailabilityReason: String?
    @Published public private(set) var subtitleNotice: String?
    /// Restore the app's existing player window when the system requests it.
    public var onRestoreInterface: (() -> Bool)?

    public var canToggle: Bool { !isTransitioning && (isActive || isPossible) }

    private enum Transition { case starting, stopping }
    private weak var session: PlaybackSession?
    private weak var surfaceLayer: AVPlayerLayer?
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var sessionObservation: AnyCancellable?
    private var transition: Transition?
    private var stopRequested = false
    private var activeMediaID: UUID?
    private var mediaID: UUID
    private var playbackState: PlaybackState
    private var rotation: Int

    public init(session: PlaybackSession) {
        self.session = session
        mediaID = session.mediaID
        playbackState = session.state
        rotation = session.rotationQuarterTurns
        super.init()
        sessionObservation = session.$mediaID.combineLatest(session.$state, session.$rotationQuarterTurns,
                                                            session.$subtitleSelection)
            .sink { [weak self] media, state, turns, subtitles in
                self?.receiveSession(media: media, state: state, rotation: turns, subtitles: subtitles)
            }
    }

    /// Attach lazily, after the player view has created its real presentation layer.
    func attach(to layer: AVPlayerLayer) {
        guard surfaceLayer !== layer else { return }
        surfaceLayer = layer
        reconcileLayer()
    }

    func detach(from layer: AVPlayerLayer) {
        guard surfaceLayer === layer else { return }
        surfaceLayer = nil
        reconcileLayer()
    }

    @discardableResult
    public func toggle() -> Bool {
        guard !isTransitioning, let controller else { return false }
        if isActive || controller.isPictureInPictureActive {
            stop()
            return true
        }
        guard isPossible, controller.isPictureInPicturePossible else { return false }
        lastError = nil
        stopRequested = false
        activeMediaID = mediaID
        setTransition(.starting)
        controller.startPictureInPicture()
        return true
    }

    /// Also safe during an in-flight start, when stopping must wait for native activation.
    public func stop() {
        guard let controller else { return }
        if transition == .starting && !controller.isPictureInPictureActive {
            stopRequested = true
            return
        }
        guard transition != .stopping, isActive || controller.isPictureInPictureActive else { return }
        stopRequested = true
        setTransition(.stopping)
        controller.stopPictureInPicture()
    }

    private func receiveSession(media: UUID, state: PlaybackState, rotation: Int, subtitles: SubtitleSelection) {
        mediaID = media
        playbackState = state
        self.rotation = rotation
        let subtitleMessage = subtitles == .external ? "External subtitles are not displayed in Picture in Picture." : nil
        if subtitleNotice != subtitleMessage { subtitleNotice = subtitleMessage }
        if state != .ready || rotation != 0 || (activeMediaID != nil && activeMediaID != media) {
            stop()
        }
        refreshAvailability()
    }

    private func setTransition(_ next: Transition?) {
        transition = next
        let transitioning = next != nil
        if isTransitioning != transitioning { isTransitioning = transitioning }
    }

    private func reconcileLayer() {
        guard controller?.playerLayer !== surfaceLayer else {
            refreshAvailability()
            return
        }
        // Keep the old system controller alive until its asynchronous stop completes.
        if isActive || transition != nil || controller?.isPictureInPictureActive == true {
            stop()
            refreshAvailability()
            return
        }
        possibleObservation?.invalidate()
        possibleObservation = nil
        controller?.delegate = nil
        controller = nil
        if isSupported, let layer = surfaceLayer, let native = AVPictureInPictureController(playerLayer: layer) {
            controller = native
            native.delegate = self
            possibleObservation = native.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] observed, _ in
                let reference = PiPControllerReference(observed)
                Task { @MainActor [weak self] in
                    guard let self, let controller = self.controller, reference.matches(controller) else { return }
                    self.refreshAvailability()
                }
            }
        }
        refreshAvailability()
    }

    private func refreshAvailability() {
        let reason: String?
        if !isSupported { reason = "Picture in Picture is unavailable on this Mac." }
        else if playbackState != .ready { reason = "Open a video before entering Picture in Picture." }
        // PiP presents the native video source, so a transform applied for inline display is not reliable there.
        else if rotation != 0 { reason = "Reset video rotation to enter Picture in Picture." }
        else if surfaceLayer == nil || controller?.playerLayer !== surfaceLayer || controller?.isPictureInPicturePossible != true {
            reason = "Picture in Picture is not currently available."
        } else { reason = nil }
        if unavailabilityReason != reason { unavailabilityReason = reason }
        let possible = reason == nil
        if isPossible != possible { isPossible = possible }
    }

    private func didFinishTransition(_ native: AVPictureInPictureController) {
        guard controller === native else { return }
        session?.setExternalTransportActive(false)
        activeMediaID = nil
        stopRequested = false
        isActive = false
        setTransition(nil)
        reconcileLayer()
    }
}

// Retain the exact controller until its delegate event is handled. Only
// main-actor code inspects it; retaining the reference avoids using a possibly
// reused object address after a late callback.
private struct PiPControllerReference: @unchecked Sendable {
    private let controller: AVPictureInPictureController
    init(_ controller: AVPictureInPictureController) { self.controller = controller }
    @MainActor func matches(_ other: AVPictureInPictureController) -> Bool { controller === other }
}

// The system supplies this one-shot callback from its delegate context. It is
// invoked only by the single main-actor task restoring the player interface.
private struct PiPRestoreCallback: @unchecked Sendable {
    let handler: (Bool) -> Void
    @MainActor func finish(_ restored: Bool) { handler(restored) }
}

extension PlaybackPictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated public func pictureInPictureControllerWillStartPictureInPicture(_ native: AVPictureInPictureController) {
        let reference = PiPControllerReference(native)
        Task { @MainActor [weak self] in
            guard let self, let controller = self.controller, reference.matches(controller) else { return }
            if self.activeMediaID == nil { self.activeMediaID = self.mediaID }
            if self.transition != .stopping { self.setTransition(.starting) }
        }
    }

    nonisolated public func pictureInPictureControllerDidStartPictureInPicture(_ native: AVPictureInPictureController) {
        let reference = PiPControllerReference(native)
        Task { @MainActor [weak self] in
            guard let self, let controller = self.controller, reference.matches(controller) else { return }
            self.isActive = true
            if self.activeMediaID == self.mediaID { self.session?.setExternalTransportActive(true) }
            if self.transition == .stopping { return }
            self.setTransition(nil)
            if self.stopRequested || self.activeMediaID != self.mediaID || self.playbackState != .ready ||
                self.rotation != 0 || controller.playerLayer !== self.surfaceLayer {
                self.stop()
            }
        }
    }

    nonisolated public func pictureInPictureController(_ native: AVPictureInPictureController,
                                                       failedToStartPictureInPictureWithError error: Error) {
        let reference = PiPControllerReference(native)
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, let controller = self.controller, reference.matches(controller) else { return }
            if !self.stopRequested { self.lastError = message }
            self.didFinishTransition(controller)
        }
    }

    nonisolated public func pictureInPictureControllerWillStopPictureInPicture(_ native: AVPictureInPictureController) {
        let reference = PiPControllerReference(native)
        Task { @MainActor [weak self] in
            guard let self, let controller = self.controller, reference.matches(controller) else { return }
            self.setTransition(.stopping)
        }
    }

    nonisolated public func pictureInPictureControllerDidStopPictureInPicture(_ native: AVPictureInPictureController) {
        let reference = PiPControllerReference(native)
        Task { @MainActor [weak self] in
            guard let self, let controller = self.controller, reference.matches(controller) else { return }
            self.didFinishTransition(controller)
        }
    }

    nonisolated public func pictureInPictureController(_ native: AVPictureInPictureController,
                                                       restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        let reference = PiPControllerReference(native)
        let callback = PiPRestoreCallback(handler: completion)
        Task { @MainActor [weak self] in
            guard let self, let controller = self.controller, reference.matches(controller),
                  controller.playerLayer === self.surfaceLayer,
                  self.playbackState == .ready, self.activeMediaID == self.mediaID else {
                callback.finish(false)
                return
            }
            callback.finish(self.onRestoreInterface?() ?? false)
        }
    }
}
