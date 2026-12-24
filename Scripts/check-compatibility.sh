#!/usr/bin/env bash
# 用 AVFoundation 实测每个夹具的解码与定位行为，输出兼容矩阵报告。
#
#   bash Scripts/check-compatibility.sh                      # 检查 .build/qa-fixtures
#   bash Scripts/check-compatibility.sh --fixtures DIR       # 指定夹具目录
#   bash Scripts/check-compatibility.sh --out report.md      # 指定报告路径
#
# 前置：先运行 bash Scripts/make-fixtures.sh 生成夹具。
# 检查项：能否打开、编码与分辨率、帧率、是否变帧率、零容差精确定位误差与耗时、
#         是否支持逐帧、零容差缩略图提取耗时。全部通过时退出码为 0。
# 报告默认写入 .build/qa-results/（已被 .gitignore 忽略），不进入版本库。
set -euo pipefail
cd "$(dirname "$0")/.."

fixtures_dir=".build/qa-fixtures"
out_path=""
while (( $# )); do
    case "$1" in
        --fixtures) [[ $# -ge 2 ]] || { echo "--fixtures 需要目录参数" >&2; exit 2; }; fixtures_dir="$2"; shift 2 ;;
        --out) [[ $# -ge 2 ]] || { echo "--out 需要文件参数" >&2; exit 2; }; out_path="$2"; shift 2 ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "未知选项: $1" >&2; exit 2 ;;
    esac
done

command -v swift >/dev/null || { echo "缺少 swift，请先安装 Xcode 命令行工具" >&2; exit 1; }
[[ -d "$fixtures_dir" ]] || {
    echo "夹具目录不存在: $fixtures_dir" >&2
    echo "先生成夹具：bash Scripts/make-fixtures.sh" >&2
    exit 1
}
fixtures_abs="$(cd "$fixtures_dir" && pwd)"
shopt -s nullglob
fixtures=("$fixtures_abs"/*.mp4 "$fixtures_abs"/*.mov "$fixtures_abs"/*.m4v)
shopt -u nullglob
(( ${#fixtures[@]} )) || {
    echo "夹具目录内没有视频文件: $fixtures_abs" >&2
    echo "先生成夹具：bash Scripts/make-fixtures.sh" >&2
    exit 1
}

work="$(mktemp -d "${TMPDIR:-/tmp}/nfp-compat.XXXXXX")"
trap 'rm -rf "$work"' EXIT
probe="$work/probe.swift"
rows="$work/rows.md"
log="$work/probe.log"

# 探针程序：一次进程内检查全部文件，输出 Markdown 表格行。
cat > "$probe" <<'SWIFT'
import AVFoundation
import Foundation

func fourCC(_ code: FourCharCode) -> String {
    let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF),
                 UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
    return String(bytes: bytes, encoding: .ascii) ?? "----"
}

func millis(_ seconds: Double, digits: Int = 1) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "—" }
    return String(format: "%.\(digits)f ms", seconds * 1000)
}

/// 读取窗口内的原始帧时间戳（只解封装，不解码）。
/// B 帧会让解码顺序与显示顺序不一致，因此必须排序后再算相邻差值。
func frameStamps(asset: AVURLAsset, track: AVAssetTrack, window: Double) -> [Double] {
    guard let reader = try? AVAssetReader(asset: asset) else { return [] }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { return [] }
    reader.add(output)
    guard reader.startReading() else { return [] }
    defer { reader.cancelReading() }
    var stamps: [Double] = []
    while let sample = output.copyNextSampleBuffer() {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        if pts.isFinite, pts >= 0, pts <= window { stamps.append(pts) }
        if stamps.count > 4000 { break }
    }
    return stamps.sorted()
}

/// 必须用 completion 回调版本：AVPlayer 还有一个同名但"发出即返回"的非异步重载，
/// 直接 await 会得到 0ms 耗时和滞后的 currentTime()。
func preciseSeek(_ player: AVPlayer, to seconds: Double) async -> Bool {
    await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero) { finished in continuation.resume(returning: finished) }
    }
}

struct SeekResult { var worstError = -1.0; var worstCost = -1.0; var note = "" }

/// 定位到目标时间并等到该时刻的画面真正解码出来。
/// 必须挂 AVPlayerItemVideoOutput：没有输出端时 AVPlayer 不请求解码，
/// 耗时会被测成接近 0，无法反映长 GOP 素材的真实等待。
func seekCheck(player: AVPlayer, output: AVPlayerItemVideoOutput, targets: [Double]) async -> SeekResult {
    var result = SeekResult()
    for target in targets {
        let start = Date()
        guard await preciseSeek(player, to: target) else { result.note = "目标时间 \(target)s 定位失败"; continue }
        let itemTime = CMTime(seconds: target, preferredTimescale: 600)
        var decoded = false
        for _ in 0..<500 {
            if output.hasNewPixelBuffer(forItemTime: itemTime),
               output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) != nil {
                decoded = true
                break
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        guard decoded else { result.note = "目标时间 \(target)s 画面解码超时"; continue }
        let cost = Date().timeIntervalSince(start)
        let actual = player.currentTime().seconds
        guard actual.isFinite else { result.note = "时间戳无效"; continue }
        result.worstError = max(result.worstError, abs(actual - target))
        result.worstCost = max(result.worstCost, cost)
    }
    return result
}

struct ImageResult { var cost = -1.0; var error = -1.0; var ok = false }

/// 胶片条走同一条 AVAssetImageGenerator 路径。
func imageCheck(asset: AVURLAsset, at time: Double) async -> ImageResult {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let start = Date()
    do {
        let result = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
        let cost = Date().timeIntervalSince(start)
        let actual = result.actualTime.seconds
        return ImageResult(cost: cost, error: actual.isFinite ? abs(actual - time) : .infinity, ok: true)
    } catch {
        return ImageResult(cost: Date().timeIntervalSince(start), ok: false)
    }
}

let argument = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let directory = URL(fileURLWithPath: argument)
let extensions = ["mp4", "mov", "m4v"]
let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
    .filter { extensions.contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

var failures = 0
print("| 文件 | 编码 | 分辨率 | 帧率 | 时长 | 帧间隔 | 变帧率 | 定位误差 | 定位耗时 | 逐帧 | 缩略图 | 判定 |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")

for file in files {
    var notes: [String] = []
    let asset = AVURLAsset(url: file)
    var duration = 0.0
    var codec = "?"
    var resolution = "?"
    var fps = "?"
    var interval = "—"
    var vfr = "—"
    var step = "—"
    var seek = SeekResult()
    var image = ImageResult()

    do {
        duration = try await asset.load(.duration).seconds
        guard try await asset.load(.isPlayable) else { throw CocoaError(.featureUnsupported) }
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw CocoaError(.featureUnsupported) }

        if let first = try await track.load(.formatDescriptions).first {
            codec = fourCC(CMFormatDescriptionGetMediaSubType(first))
        }
        let size = try await track.load(.naturalSize)
        let oriented = size.applying(try await track.load(.preferredTransform))
        resolution = "\(Int(abs(oriented.width)))x\(Int(abs(oriented.height)))"

        let rate = try await track.load(.nominalFrameRate)
        fps = rate > 0 && rate.isFinite ? String(format: "%.2f", rate) : "—"

        let stamps = frameStamps(asset: asset, track: track, window: min(5, max(1, duration)))
        if stamps.count > 2 {
            let deltas = zip(stamps.dropFirst(), stamps).map { $0 - $1 }.filter { $0 > 0.0001 }
            if let slowest = deltas.max(), let fastest = deltas.min() {
                interval = String(format: "%.0f–%.0f ms", fastest * 1000, slowest * 1000)
                // 定帧率素材的相邻帧间隔抖动在 1ms 内；超过 5ms 即视为变帧率。
                vfr = slowest - fastest > 0.005 ? "是" : "否"
            }
        }

        // 逐帧能力必须等 item 就绪后才有意义。
        let item = AVPlayerItem(asset: asset)
        let videoOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(videoOutput)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        for _ in 0..<250 {
            if item.status != .unknown { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        guard item.status == .readyToPlay else { throw CocoaError(.featureUnsupported) }
        step = item.canStepForward ? "支持" : "不支持"

        let targets = [1.0, 3.5, 4.5].filter { $0 < duration - 0.1 }
        seek = await seekCheck(player: player, output: videoOutput,
                               targets: targets.isEmpty ? [duration / 2] : targets)
        if targets.isEmpty { notes.append("时长不足，改测中点") }
        if !seek.note.isEmpty { notes.append(seek.note) }
        if seek.worstError < 0, seek.note.isEmpty { notes.append("定位失败") }
        else if seek.worstError > 0.040 { notes.append("定位误差超限") }

        image = await imageCheck(asset: asset, at: duration / 2)
        if !image.ok { notes.append("缩略图失败") }
        else if image.error > 0.040 { notes.append("缩略图时间超限") }
        player.pause()
    } catch {
        notes.append("无法打开：\(error.localizedDescription)")
    }

    let passed = notes.isEmpty
    if !passed { failures += 1 }
    let verdict = passed ? "✅ 通过" : "❌ " + notes.joined(separator: "；")
    print("| `\(file.lastPathComponent)` | \(codec) | \(resolution) | \(fps) | "
        + "\(String(format: "%.2f", duration))s | \(interval) | \(vfr) | \(millis(seek.worstError)) | "
        + "\(millis(seek.worstCost)) | \(step) | \(image.ok ? millis(image.cost) : "失败") | \(verdict) |")
}

FileHandle.standardError.write(Data("files=\(files.count) failures=\(failures)\n".utf8))
exit(failures == 0 ? 0 : 1)
SWIFT

echo "正在检查 ${#fixtures[@]} 个夹具（AVFoundation 实测，单次进程）…"
status=0
swift "$probe" "$fixtures_abs" > "$rows" 2> "$log" || status=$?

if [[ ! -s "$rows" ]]; then
    echo "探针未产出结果，原始输出：" >&2
    cat "$log" >&2
    exit 1
fi

grep -E '^\|' "$rows" > "$work/table.md" || true
summary="$(grep -o 'files=[0-9]* failures=[0-9]*' "$log" | tail -1 || true)"
files_count="${summary#files=}"; files_count="${files_count%% *}"
failure_count="${summary##*failures=}"

stamp="$(date -u '+%Y%m%dT%H%M%SZ')"
[[ -n "$out_path" ]] || out_path=".build/qa-results/compatibility-$stamp.md"
mkdir -p "$(dirname "$out_path")"

{
    echo "# NextFramePlayer 兼容矩阵实测"
    echo
    echo "- 时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "- 主机：$(sw_vers -productName) $(sw_vers -productVersion) · $(uname -m)"
    echo "- 工具链：$(swift --version 2>/dev/null | head -1)"
    echo "- 夹具目录：${fixtures_abs#"$PWD"/}（FFmpeg 合成、无声、不含用户素材）"
    echo "- 结果：${files_count:-?} 个文件，${failure_count:-?} 个未通过"
    echo
    cat "$work/table.md"
    echo
    echo "## 判定口径"
    echo
    echo '- **定位误差**：AVPlayer 零容差定位到 1.0s / 3.5s / 4.5s，取最大偏差；超过 40ms 不通过，与 testNativePlaybackSeekAndSwitch 的 0.04s 断言一致。'
    echo '- **定位耗时**：从发起定位到读到目标时刻解码帧的耗时，取最大值；定位完成或画面解码超时均计为失败。'
    echo '- **帧间隔 / 变帧率**：解封装后按显示时间排序取相邻差值，最大与最小相差超过 5ms 判为变帧率；此类素材的逐帧步进允许不精确。'
    echo '- **缩略图**：AVAssetImageGenerator 零容差取中点帧，同时校验可解码与时间偏差不超过 40ms。'
    echo
    echo '> 本报告由 Scripts/check-compatibility.sh 生成，属本地 QA 证据，保存在 .build/ 下，不进入版本库。'
} > "$out_path"

cat "$work/table.md"
echo
echo "报告：$out_path"
if (( status != 0 )); then
    echo "存在未通过的夹具，详见报告「判定」列。" >&2
else
    echo "全部夹具通过。"
fi
exit "$status"
