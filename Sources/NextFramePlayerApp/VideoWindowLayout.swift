import CoreGraphics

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

    func longEdge(forResizeFrom current: CGSize, to proposed: CGSize) -> CGFloat {
        let oldVideo = videoSize(in: current)
        let newVideo = videoSize(in: proposed)
        let widthChange = abs(newVideo.width - oldVideo.width)
        let heightChange = abs(newVideo.height - oldVideo.height) * aspect
        let width = widthChange >= heightChange ? newVideo.width : newVideo.height * aspect
        return width / min(1, aspect)
    }
}
