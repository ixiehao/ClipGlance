import AppKit
import Foundation

// NextFramePlayer installer background.
//
// The surface stays deliberately quiet: the real app icon and the Applications
// alias that Finder draws at fixed coordinates are the visual focus. Neutral
// label backings complement the amber drag arrow and installation instructions
// using the project VI (ink #12161C, paper #F3F4F6, amber #E6A64E).

enum InstallerBackgroundError: Error {
    case invalidArguments
    case missingGraphicsContext
    case unableToWrite(String)
}

let arguments = CommandLine.arguments
guard (2...4).contains(arguments.count) else {
    throw InstallerBackgroundError.invalidArguments
}

let architecture = arguments.count >= 3 ? arguments[2] : "universal"
let signing = arguments.count == 4 && arguments[3] == "notarized" ? "Developer ID · notarized" : "ad-hoc signed, not notarized"
let compatibility: String
switch architecture {
case "arm64": compatibility = "Apple Silicon · macOS 13 or later"
case "x86_64": compatibility = "Intel · macOS 13 or later"
case "universal": compatibility = "Apple Silicon / Intel · macOS 13 or later"
default: throw InstallerBackgroundError.invalidArguments
}

let outputURL = URL(fileURLWithPath: arguments[1])
let canvasSize = NSSize(width: 960, height: 600)
let canvasRect = NSRect(origin: .zero, size: canvasSize)

guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(canvasSize.width),
    pixelsHigh: Int(canvasSize.height),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
    throw InstallerBackgroundError.missingGraphicsContext
}

bitmap.size = canvasSize
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
graphics.imageInterpolation = .high

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: red, green: green, blue: blue, alpha: alpha)
}

func drawText(
    _ value: String,
    in rect: NSRect,
    font: NSFont,
    color textColor: NSColor,
    alignment: NSTextAlignment = .center
) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = .byTruncatingTail
    NSAttributedString(
        string: value,
        attributes: [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]
    ).draw(in: rect)
}

let ink = color(0.071, 0.086, 0.110)
let paper = color(0.953, 0.957, 0.965)
let amber = color(0.902, 0.651, 0.306)

ink.setFill()
NSBezierPath(rect: canvasRect).fill()

// A single low-opacity amber bloom keeps the flat ink surface from reading as
// a dead rectangle without competing with the two Finder icons.
let bloom = NSGradient(colors: [
    color(0.902, 0.651, 0.306, 0.14),
    color(0.902, 0.651, 0.306, 0.04),
    .clear
])!
bloom.draw(
    fromCenter: NSPoint(x: 480, y: 470),
    radius: 0,
    toCenter: NSPoint(x: 480, y: 470),
    radius: 360,
    options: [.drawsAfterEndingLocation]
)

// Finder draws its own native file labels, in black or white according to
// system appearance. A neutral sRGB #767676 plate gives both foregrounds
// at least 4.5:1 contrast without changing the icon or the Finder text.
let labelBacking = NSColor(srgbRed: 118.0 / 255, green: 118.0 / 255, blue: 118.0 / 255, alpha: 1)
labelBacking.setFill()
for centerX: CGFloat in [260, 700] {
    NSBezierPath(roundedRect: NSRect(x: centerX - 108, y: 197, width: 216, height: 45), xRadius: 7, yRadius: 7).fill()
}

amber.setFill()
NSBezierPath(roundedRect: NSRect(x: 452, y: 548, width: 56, height: 3), xRadius: 1.5, yRadius: 1.5).fill()

drawText(
    "ClipGlance",
    in: NSRect(x: 120, y: 498, width: 720, height: 42),
    font: .systemFont(ofSize: 30, weight: .semibold),
    color: paper
)
drawText(
    "Frame-accurate video browsing on macOS",
    in: NSRect(x: 120, y: 468, width: 720, height: 22),
    font: .systemFont(ofSize: 14, weight: .medium),
    color: color(0.953, 0.957, 0.965, 0.62)
)

// Finder draws the app at x=260 and the Applications alias at x=700. The arrow
// is the only instructional graphic between them, so the drag gesture reads
// before anyone parses the footer.
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 448, y: 302))
arrow.line(to: NSPoint(x: 514, y: 302))
arrow.lineWidth = 4
arrow.lineCapStyle = .round
amber.setStroke()
arrow.stroke()

let arrowHead = NSBezierPath()
arrowHead.move(to: NSPoint(x: 498, y: 318))
arrowHead.line(to: NSPoint(x: 514, y: 302))
arrowHead.line(to: NSPoint(x: 498, y: 286))
arrowHead.lineWidth = 4
arrowHead.lineCapStyle = .round
arrowHead.lineJoinStyle = .round
amber.setStroke()
arrowHead.stroke()

drawText(
    "Drag ClipGlance into Applications",
    in: NSRect(x: 90, y: 156, width: 780, height: 24),
    font: .systemFont(ofSize: 15, weight: .medium),
    color: color(0.953, 0.957, 0.965, 0.90)
)
drawText(
    "把 ClipGlance 拖到「应用程序」文件夹",
    in: NSRect(x: 90, y: 128, width: 780, height: 22),
    font: .systemFont(ofSize: 14, weight: .regular),
    color: color(0.953, 0.957, 0.965, 0.72)
)
drawText(
    "ClipGlance を「アプリケーション」にドラッグ",
    in: NSRect(x: 90, y: 102, width: 780, height: 22),
    font: .systemFont(ofSize: 13, weight: .regular),
    color: color(0.953, 0.957, 0.965, 0.60)
)
drawText(
    compatibility + " · " + signing,
    in: NSRect(x: 90, y: 64, width: 780, height: 20),
    font: .systemFont(ofSize: 12, weight: .regular),
    color: color(0.953, 0.957, 0.965, 0.42)
)

NSGraphicsContext.restoreGraphicsState()

// Tag the pixel values explicitly so Finder and image viewers agree on sRGB.
guard let taggedBitmap = bitmap.retagging(with: .sRGB),
      let pngData = taggedBitmap.representation(using: .png, properties: [:]) else {
    throw InstallerBackgroundError.unableToWrite(outputURL.path)
}
try pngData.write(to: outputURL, options: .atomic)
