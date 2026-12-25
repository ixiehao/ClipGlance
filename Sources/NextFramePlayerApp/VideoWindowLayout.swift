import AppKit
import CoreGraphics

/// One-shot window size commands offered in the View menu.
enum VideoWindowSizeAction: String, CaseIterable {
    case half, actual, fit

    var titleKey: String {
        switch self {
        case .half: return "Half Size"
        case .actual: return "Actual Size"
        case .fit: return "Fit to Screen"
        }
    }

    var keyEquivalent: String {
        switch self {
        case .half: return "2"
        case .actual: return "1"
        case .fit: return "3"
        }
    }
}

/// Keeps the ordinary window's level in sync with the user's pin preference
/// without competing with system fullscreen or the floating PiP window.
enum WindowLevelPolicy {
    static func level(alwaysOnTop: Bool, fullscreen: Bool, pictureInPicture: Bool, transitioning: Bool) -> NSWindow.Level {
        alwaysOnTop && !fullscreen && !pictureInPicture && !transitioning ? .floating : .normal
    }
}

/// Sizes the video surface independently of the window's surrounding controls.
struct VideoWindowLayout {
    let videoSize: CGSize
    let sidebarWidth: CGFloat
    let controlsHeight: CGFloat
    let available: CGSize
    var minimumVideoHeight: CGFloat = 100

    private var aspect: CGFloat { videoSize.width / videoSize.height }

    var minimumContentSize: CGSize {
        CGSize(width: min(available.width, sidebarWidth + 260),
               height: min(available.height, controlsHeight + minimumVideoHeight))
    }

    func videoSize(in content: CGSize) -> CGSize {
        CGSize(width: max(1, content.width - sidebarWidth), height: max(1, content.height - controlsHeight))
    }

    func fittedContentSize(longEdge: CGFloat) -> CGSize {
        let limit = videoSize(in: available)
        let minimum = videoSize(in: minimumContentSize)
        let largestWidth = min(limit.width, limit.height * aspect)
        let smallestWidth = max(minimum.width, minimum.height * aspect)
        let preferredWidth = longEdge * min(1, aspect)
        let width = min(largestWidth, max(smallestWidth, preferredWidth))
        // A very tall or very wide video may be smaller than the controls need
        // to be. Keep the full frame visible and the controls usable in that case.
        return CGSize(width: max(minimum.width, width) + sidebarWidth,
                      height: max(minimum.height, width / aspect) + controlsHeight)
    }

    /// Largest video long edge that still fits the available area without cropping.
    func fittingLongEdge() -> CGFloat {
        let limit = videoSize(in: available)
        let width = min(limit.width, limit.height * aspect)
        guard width.isFinite, width > 0 else { return 0 }
        return aspect >= 1 ? width : width / aspect
    }

    /// Video long edge in points for a size action. Actual size maps one source
    /// display pixel to one backing pixel of the window's current screen; half
    /// size halves that edge and relies on the usual screen clamping.
    func longEdge(for action: VideoWindowSizeAction, displayLongEdge: CGFloat, backingScale: CGFloat) -> CGFloat {
        let scale = max(1, backingScale)
        switch action {
        case .actual: return displayLongEdge / scale
        case .half: return displayLongEdge / (2 * scale)
        case .fit: return fittingLongEdge()
        }
    }

    func longEdge(forResizeFrom current: CGSize, to proposed: CGSize) -> CGFloat {
        let oldVideo = videoSize(in: current)
        let newVideo = videoSize(in: proposed)
        let widthChange = abs(newVideo.width - oldVideo.width)
        let heightChange = abs(newVideo.height - oldVideo.height) * aspect
        let width = widthChange >= heightChange ? newVideo.width : newVideo.height * aspect
        return width / min(1, aspect)
    }
}
