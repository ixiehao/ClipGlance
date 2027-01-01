import AppKit
import ImageIO

// Finder can render the native icon labels in black or white. Check both at
// multiple points across the backing beneath each fixed icon position.
func linear(_ channel: CGFloat) -> CGFloat {
    channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: swift verify-dmg-label-contrast.swift background.png\n", stderr)
    exit(2)
}
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let data = try? Data(contentsOf: url), let bitmap = NSBitmapImageRep(data: data),
      bitmap.pixelsWide == 960, bitmap.pixelsHigh == 600,
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let profile = properties[kCGImagePropertyProfileName] as? String, profile.contains("sRGB") else {
    fputs("Expected a 960 × 600 sRGB installation background\n", stderr)
    exit(1)
}

var minimumBlack = CGFloat.infinity
var minimumWhite = CGFloat.infinity
for centerX in [260, 700] {
    for x in [centerX - 80, centerX, centerX + 80] {
        for y in [370, 382, 394] {
            var pixel = [Int](repeating: 0, count: bitmap.samplesPerPixel)
            bitmap.getPixel(&pixel, atX: x, y: y)
            let luminance = 0.2126 * linear(CGFloat(pixel[0]) / 255)
                + 0.7152 * linear(CGFloat(pixel[1]) / 255)
                + 0.0722 * linear(CGFloat(pixel[2]) / 255)
            let black = (luminance + 0.05) / 0.05
            let white = 1.05 / (luminance + 0.05)
            minimumBlack = min(minimumBlack, black)
            minimumWhite = min(minimumWhite, white)
        }
    }
}
print(String(format: "Finder label contrast: black %.2f:1, white %.2f:1", minimumBlack, minimumWhite))
if min(minimumBlack, minimumWhite) < 4.5 {
    fputs("Finder label contrast is below 4.5:1\n", stderr)
    exit(1)
}
