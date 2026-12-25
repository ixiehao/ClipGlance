#!/usr/bin/env swift
//
// make-icon.swift — NextFramePlayer 应用图标生成器
//
// 用 CoreGraphics 直接按几何参数绘制，不依赖 AI 位图或外部工具。
// 几何与配色都以代码形式存在，改参数即可重出全套尺寸，产物可复现、可 diff。
//
// 配色取自 docs/VI-颜色体系.md 定义的三色核心：
//   墨 Ink #12161C / 纸白 Paper #F3F4F6 / 琥珀 Amber #E6A64E
// 任何颜色改动都应先改那份规范，再改这里的 Colorway。
//
// 用法：
//   swift Scripts/make-icon.swift                              # 默认构图，出到 .build/icon
//   swift Scripts/make-icon.swift --concept held --out /tmp/x  # 指定方向
//   swift Scripts/make-icon.swift --colorway azure             # 旧配色，仅作对照
//   swift Scripts/make-icon.swift --install                    # 写入 Packaging/AppIcon.icns
//
// 设计依据：Apple App Icon 指南的 macOS 规范——1024×1024 画布，
// 824×824 圆角方形（圆角 185.4）居中留白 100，图形占方形的 ~78%。

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Foundation

// MARK: - 画布

enum Canvas {
    static let size: CGFloat = 1024
    static let tileInset: CGFloat = 100
    static let tileSide: CGFloat = 824
    static let tileRadius: CGFloat = 185.4
    static var tileRect: CGRect {
        CGRect(x: tileInset, y: tileInset, width: tileSide, height: tileSide)
    }
}

// MARK: - 配色

/// 配色套。vi 是规范色，azure 是已停用的旧方案，保留仅为对照取证。
enum Colorway: String {
    case vi
    case azure

    /// 品牌底色，承载大面积。
    var tile: CGColor {
        switch self {
        case .vi:    return CGColor(srgbRed: 0x12 / 255, green: 0x16 / 255, blue: 0x1C / 255, alpha: 1)
        case .azure: return CGColor(srgbRed: 14 / 255, green: 21 / 255, blue: 31 / 255, alpha: 1)
        }
    }

    /// 前景主色。深底上的对比度 16.49:1。
    var paper: CGColor {
        CGColor(srgbRed: 0xF3 / 255, green: 0xF4 / 255, blue: 0xF6 / 255, alpha: 1)
    }

    /// 唯一强调色。深底上 8.58:1；浅底只有 1.92:1，故浅底一律禁用。
    var accent: CGColor {
        switch self {
        case .vi:    return CGColor(srgbRed: 0xE6 / 255, green: 0xA6 / 255, blue: 0x4E / 255, alpha: 1)
        case .azure: return CGColor(srgbRed: 0x06 / 255, green: 0xAF / 255, blue: 0xEA / 255, alpha: 1)
        }
    }
}

// MARK: - 构图方向

/// forward 是已定稿的双帧叠放；held 与 step 保留供设计对照。
enum Concept: String {
    /// 双帧叠放 + 斜色带 + 圆角播放三角。
    case forward
    /// 定格：一个画框，一条时间轴游标落在框中。语义"找到这一帧"。
    case held
    /// 逐格：一个画框，右下角切出阶梯。语义"格与格之间的推进"。
    case step

    /// 画框尺寸。宽高比约 1.55，比 16:9 饱满，又比 4:3 更像视频画幅。
    var frameSize: CGSize {
        switch self {
        case .forward: return CGSize(width: 528, height: 372)
        case .held:    return CGSize(width: 566, height: 366)
        case .step:    return CGSize(width: 566, height: 366)
        }
    }

    var frameRadius: CGFloat { frameSize.height * 0.150 }

    /// 实际占据的整体尺寸。forward 是两格错位叠放，比单格宽出一截、高出一截，
    /// 透明标志按 96% 画布缩放时必须用这个值，否则会被画布裁掉边缘。
    var compositeSize: CGSize {
        switch self {
        case .forward:
            return CGSize(width: frameSize.width * 1.220,
                          height: frameSize.height * 1.230)
        case .held, .step:
            return frameSize
        }
    }
}

// MARK: - 三角参数

/// 播放三角的几何。默认值即定稿值；`--tri-*` 只用于调参比稿，正常生成不要传。
///
/// 为什么要有这几个旋钮：三角是标志里唯一带**尖角**的元素，
/// 尖角在 64px 以下会被抗锯齿削成一团灰，越尖越糊。圆角不是装饰，
/// 是把"顶点"换成"有面积的钝头"，让它在小尺寸仍然指向明确。
struct TriSpec {
    /// 高 / 前框高。确认的 Packaging/AppIcon.sketch 将 0.46 版三角等比放大 35%。
    var h: CGFloat = 0.460 * 1.35
    /// 宽 / 高
    var w: CGFloat = 0.880
    /// 圆角半径 / 高
    var r: CGFloat = 0.150
    /// 中心 x / 前框宽。以原三角面积重心为缩放锚点，并按定稿向右移动 8pt。
    /// 实际圆角外接框约为 (313.66, 464.28, 167.41, 181.01)。
    var x: CGFloat = 0.42687153419642615
    /// 中心 y / 前框高
    var y: CGFloat = 0.500
}

var triSpec = TriSpec()

/// 三顶点带圆角的三角。
/// CoreGraphics 没有现成的圆角多边形，用三次 `addArc(tangent1End:tangent2End:)`
/// 在每个顶点内切一段圆弧，圆弧之间自然是相切直线，接缝处不会露出折角。
func roundedTriangle(tip: CGPoint, baseA: CGPoint, baseB: CGPoint,
                     radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    // 从一条边的中点起步，之后每个顶点都交给切线弧处理。
    p.move(to: CGPoint(x: (tip.x + baseA.x) / 2, y: (tip.y + baseA.y) / 2))
    p.addArc(tangent1End: baseA, tangent2End: baseB, radius: radius)
    p.addArc(tangent1End: baseB, tangent2End: tip, radius: radius)
    p.addArc(tangent1End: tip, tangent2End: baseA, radius: radius)
    p.closeSubpath()
    return p
}

// MARK: - 绘制

func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// 把一块区域挖空：带底色时填底色，透明标志时真正清除像素。
func knockOut(_ path: CGPath, in ctx: CGContext, colorway: Colorway, withTile: Bool) {
    ctx.addPath(path)
    if withTile {
        ctx.setFillColor(colorway.tile)
        ctx.fillPath()
    } else {
        ctx.setBlendMode(.clear)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fillPath()
        ctx.setBlendMode(.normal)
    }
}

func draw(in ctx: CGContext, concept: Concept, colorway: Colorway,
          withTile: Bool = true, invert: Bool = false) {
    let tile = Canvas.tileRect
    let size = concept.frameSize
    // 反相只用于透明标志：深底上用纸白框，浅底上改用墨框。
    let frameColor = invert ? colorway.tile : colorway.accent

    if withTile {
        ctx.addPath(roundedRect(tile, radius: Canvas.tileRadius))
        ctx.setFillColor(colorway.tile)
        ctx.fillPath()
    } else {
        // 透明标志放大到 96% 画布，便于直接放进标题栏。
        // 缩放必须按"整体包围盒"算：forward 是两格错位，整体比单格宽出一截，
        // 按单格宽度算会让整体溢出画布、左边被裁掉。
        let box = concept.compositeSize
        let factor = (Canvas.size * 0.96) / max(box.width, box.height)
        ctx.translateBy(x: Canvas.size / 2, y: Canvas.size / 2)
        ctx.scaleBy(x: factor, y: factor)
        ctx.translateBy(x: -Canvas.size / 2, y: -Canvas.size / 2)
    }

    switch concept {
    case .held:
        drawHeld(in: ctx, size: size, radius: concept.frameRadius,
                 frameColor: frameColor, colorway: colorway, withTile: withTile)
    case .step:
        drawStep(in: ctx, size: size, radius: concept.frameRadius,
                 frameColor: frameColor, colorway: colorway, withTile: withTile)
    case .forward:
        // forward 的画框用纸白；反相（浅底透明标志）时改用墨。
        // held / step 是"整块琥珀画框"，语义不同，不走这里。
        let frameFill = invert ? colorway.tile : colorway.paper
        drawForward(in: ctx, size: size, radius: concept.frameRadius,
                    frameFill: frameFill, colorway: colorway, withTile: withTile)
    }
}

/// 定格：单画框 + 一条游标。
/// 游标是产品里真实存在的元素（时间轴上的当前位置），不是凭空发明的装饰。
func drawHeld(in ctx: CGContext, size: CGSize, radius: CGFloat,
              frameColor: CGColor, colorway: Colorway, withTile: Bool) {
    let frame = CGRect(x: Canvas.size / 2 - size.width / 2,
                       y: Canvas.size / 2 - size.height / 2,
                       width: size.width, height: size.height)
    ctx.addPath(roundedRect(frame, radius: radius))
    ctx.setFillColor(frameColor)
    ctx.fillPath()

    // 游标宽 12% 框宽，上下各留 14.5% 框高，让画框保持一整块而不是裂成两半。
    let slotW = size.width * 0.120
    let slotTop = frame.minY + size.height * 0.145
    let slotBottom = frame.maxY - size.height * 0.145
    let slot = CGRect(x: frame.minX + size.width * 0.300,
                      y: slotTop, width: slotW, height: slotBottom - slotTop)
    knockOut(roundedRect(slot, radius: slotW / 2), in: ctx, colorway: colorway, withTile: withTile)
}

/// 逐格：单画框，右下角切出阶梯缺口。
/// 缺口破的是轮廓而不是内部细节，这是它能活到 32px 的原因。
func drawStep(in ctx: CGContext, size: CGSize, radius: CGFloat,
              frameColor: CGColor, colorway: Colorway, withTile: Bool) {
    let frame = CGRect(x: Canvas.size / 2 - size.width / 2,
                       y: Canvas.size / 2 - size.height / 2,
                       width: size.width, height: size.height)
    ctx.addPath(roundedRect(frame, radius: radius))
    ctx.setFillColor(frameColor)
    ctx.fillPath()

    // 阶梯缺口：从右下角切入，向右下各溢出一点，保证切口干净不留圆角残边。
    let notch = CGRect(x: frame.maxX - size.width * 0.280,
                       y: frame.maxY - size.height * 0.360,
                       width: size.width * 0.280 + 8,
                       height: size.height * 0.360 + 8)
    knockOut(CGPath(rect: notch, transform: nil), in: ctx, colorway: colorway, withTile: withTile)

    // 播放三角只作为"这是视频"的辅助提示，刻意做小，不当主角。
    let triH = size.height * 0.400
    let triW = triH * 0.860
    let cx = frame.minX + size.width * 0.335
    let cy = frame.minY + size.height * 0.420
    let tri = CGMutablePath()
    tri.move(to: CGPoint(x: cx + triW / 2, y: cy))
    tri.addLine(to: CGPoint(x: cx - triW / 2, y: cy - triH / 2))
    tri.addLine(to: CGPoint(x: cx - triW / 2, y: cy + triH / 2))
    tri.closeSubpath()
    knockOut(tri, in: ctx, colorway: colorway, withTile: withTile)
}

/// 定稿构图：双帧叠放、斜色带及圆角播放三角。
func drawForward(in ctx: CGContext, size: CGSize, radius: CGFloat,
                 frameFill: CGColor, colorway: Colorway, withTile: Bool) {
    let dx = size.width * 0.220
    let dy = -size.height * 0.230
    let compositeW = size.width + dx
    let compositeH = size.height - dy
    let front = CGRect(x: Canvas.size / 2 - compositeW / 2,
                       y: Canvas.size / 2 - compositeH / 2 - dy,
                       width: size.width, height: size.height)
    let back = CGRect(x: front.minX + dx, y: front.minY + dy,
                      width: size.width, height: size.height)
    let gap = size.width * 0.055

    ctx.addPath(roundedRect(back, radius: radius))
    ctx.setFillColor(frameFill)
    ctx.fillPath()

    ctx.saveGState()
    ctx.addPath(roundedRect(front, radius: radius))
    ctx.setLineWidth(gap * 2)
    ctx.setLineJoin(.round)
    if withTile {
        ctx.setStrokeColor(colorway.tile)
        ctx.strokePath()
    } else {
        ctx.setBlendMode(.clear)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.strokePath()
        ctx.setBlendMode(.normal)
    }
    ctx.restoreGState()

    // 前后两格都用同一个填色：图标版是纸白，浅底透明标志版是墨。
    // 这一版的层次来自错位与间隙，颜色只在斜色带上出现一次。
    let frontPath = roundedRect(front, radius: radius)
    ctx.addPath(frontPath)
    ctx.setFillColor(frameFill)
    ctx.fillPath()

    // 斜色带：贴着前格右缘，左边界从顶到底加宽，形成向右上的推进。
    // 色带与纸白之间留一道墨缝——不靠色差、靠结构分离。
    // 琥珀对纸白只有 1.92:1，是规范里判为"禁用"的关系；
    // 镀一道墨缝后两侧分别变成 8.58:1 与 16.49:1，
    // 灰度、单色 tinted、色觉异常下色带边界都不会消失。
    ctx.saveGState()
    ctx.addPath(frontPath)
    ctx.clip()

    let topX = front.maxX - size.width * 0.150
    let bottomX = front.maxX - size.width * 0.285
    let seam = size.width * 0.046
    let band = CGMutablePath()
    band.move(to: CGPoint(x: topX, y: front.minY))
    band.addLine(to: CGPoint(x: front.maxX + 4, y: front.minY))
    band.addLine(to: CGPoint(x: front.maxX + 4, y: front.maxY))
    band.addLine(to: CGPoint(x: bottomX, y: front.maxY))
    band.closeSubpath()
    ctx.addPath(band)
    ctx.setFillColor(colorway.accent)
    ctx.fillPath()

    // 沿斜边补一道缝，把色带从画框上"切"下来。
    // 图标版填墨；透明标志版必须真挖空，否则在深色背景上这道缝会消失。
    ctx.move(to: CGPoint(x: topX, y: front.minY - 2))
    ctx.addLine(to: CGPoint(x: bottomX, y: front.maxY + 2))
    if withTile {
        ctx.setStrokeColor(colorway.tile)
    } else {
        ctx.setBlendMode(.clear)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
    }
    ctx.setLineWidth(seam)
    ctx.setLineCap(.butt)
    ctx.strokePath()
    if !withTile { ctx.setBlendMode(.normal) }
    ctx.restoreGState()

    // 播放三角挖空，放大的轮廓提升 Dock 和 Finder 小尺寸的识别度。
    // 位置按"纸白区域"的光学中心定，不是前框的几何中心——右侧被琥珀色带占走，
    // 几何居中会让三角看着偏左。三角的面积重心偏左，所以中心再向右让一点。
    let triH = size.height * triSpec.h
    let triW = triH * triSpec.w
    let cx = front.minX + size.width * triSpec.x
    let cy = front.minY + size.height * triSpec.y
    let tri = roundedTriangle(
        tip: CGPoint(x: cx + triW / 2, y: cy),
        baseA: CGPoint(x: cx - triW / 2, y: cy - triH / 2),
        baseB: CGPoint(x: cx - triW / 2, y: cy + triH / 2),
        radius: triH * triSpec.r
    )
    knockOut(tri, in: ctx, colorway: colorway, withTile: withTile)
}

// MARK: - 输出

func makeContext(pixels: Int) -> CGContext? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    guard let ctx = CGContext(
        data: nil, width: pixels, height: pixels,
        bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high
    let scale = CGFloat(pixels) / Canvas.size
    ctx.scaleBy(x: scale, y: scale)
    // 设计坐标 y 向下，CoreGraphics 默认 y 向上，翻转一次。
    ctx.translateBy(x: 0, y: Canvas.size)
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func render(pixels: Int, concept: Concept, colorway: Colorway,
            withTile: Bool = true, invert: Bool = false) -> CGImage? {
    guard let ctx = makeContext(pixels: pixels) else { return nil }
    draw(in: ctx, concept: concept, colorway: colorway, withTile: withTile, invert: invert)
    return ctx.makeImage()
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else {
        throw NSError(domain: "make-icon", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "无法创建 \(url.lastPathComponent)"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "make-icon", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "写入失败 \(url.lastPathComponent)"])
    }
}

// MARK: - 入口

let arguments = CommandLine.arguments
func flag(_ name: String) -> Bool { arguments.contains(name) }
func value(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}

let concept = Concept(rawValue: value("--concept") ?? "forward") ?? .forward
let colorway = Colorway(rawValue: value("--colorway") ?? "vi") ?? .vi
let install = flag("--install")

// 三角调参（比稿用，不是常规入口）。不传就用 TriSpec 的定稿值。
for (name, keyPath) in [("--tri-h", \TriSpec.h), ("--tri-w", \TriSpec.w), ("--tri-r", \TriSpec.r),
                        ("--tri-x", \TriSpec.x), ("--tri-y", \TriSpec.y)] {
    if let raw = value(name), let d = Double(raw) { triSpec[keyPath: keyPath] = CGFloat(d) }
}

// 中间产物一律落在 .build/icon，不进版本库。--install 只额外把 icns 复制到 Packaging/。
let outputDir: URL = {
    if let raw = value("--out") { return URL(fileURLWithPath: raw) }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(".build/icon")
}()

let fm = FileManager.default
try? fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

let iconsetEntries: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

let iconsetDir = outputDir.appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconsetDir)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

for (name, pixels) in iconsetEntries {
    guard let image = render(pixels: pixels, concept: concept, colorway: colorway) else {
        FileHandle.standardError.write("渲染失败: \(name)\n".data(using: .utf8)!)
        exit(1)
    }
    try writePNG(image, to: iconsetDir.appendingPathComponent(name))
}

for pixels in [1024, 512, 256, 128, 64, 32, 16] {
    guard let image = render(pixels: pixels, concept: concept, colorway: colorway) else { continue }
    try writePNG(image, to: outputDir.appendingPathComponent("preview-\(pixels).png"))
}

// 透明标志：无底色，镂空处真正透出宿主背景。两种极性各出一套。
for pixels in [1024, 512, 256, 64] {
    for (suffix, inverted) in [("", false), ("-inverse", true)] {
        guard let image = render(pixels: pixels, concept: concept, colorway: colorway,
                                 withTile: false, invert: inverted) else { continue }
        try writePNG(image, to: outputDir.appendingPathComponent("mark\(suffix)-\(pixels).png"))
    }
}

let icns = outputDir.appendingPathComponent("AppIcon.icns")
if fm.fileExists(atPath: icns.path) { try? fm.removeItem(at: icns) }
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetDir.path, "-o", icns.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else {
    FileHandle.standardError.write("iconutil 失败\n".data(using: .utf8)!)
    exit(1)
}

if install {
    let packaging = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Packaging")
    try fm.createDirectory(at: packaging, withIntermediateDirectories: true)
    let target = packaging.appendingPathComponent("AppIcon.icns")
    try Data(contentsOf: icns).write(to: target, options: .atomic)
    print("已写入 \(target.path)")
}

let bytes = ((try? fm.attributesOfItem(atPath: icns.path))?[.size] as? Int) ?? 0
print("构图: \(concept.rawValue)  配色: \(colorway.rawValue)")
print("输出: \(outputDir.path)")
print("icns: \(icns.lastPathComponent) (\(bytes) 字节)")
