#!/usr/bin/env bash
# 生成 NextFramePlayer 本地 QA 夹具：全部为 FFmpeg 合成的无声画面，不含任何用户素材。
#
#   bash Scripts/make-fixtures.sh                 # 生成七种兼容夹具到 .build/qa-fixtures
#   bash Scripts/make-fixtures.sh primary vfr     # 只生成指定夹具
#   bash Scripts/make-fixtures.sh --force         # 覆盖已存在的夹具
#   bash Scripts/make-fixtures.sh --out .build/seek-fixtures flash # 生成寻帧短场景夹具
#   bash Scripts/make-fixtures.sh --list          # 列出可用夹具
#
# 输出目录默认在 .build/ 下（已被 .gitignore 忽略），夹具不进版本库。
# 兼容 macOS 自带的 bash 3.2，不使用关联数组等 bash 4 语法。
set -euo pipefail
cd "$(dirname "$0")/.."

fixture_order="primary vfr longgop hevc uhd portrait rotated"

fixture_file() {
    case "$1" in
        primary)  echo "h264-640x360-30fps-12s.mp4" ;;
        vfr)      echo "h264-vfr-640x360-8s.mp4" ;;
        longgop)  echo "h264-longgop-1280x720-30fps-20s.mp4" ;;
        hevc)     echo "hevc-1280x720-30fps-8s.mp4" ;;
        uhd)      echo "h264-uhd-3840x2160-30fps-4s.mp4" ;;
        portrait) echo "h264-portrait-360x640-8s.mp4" ;;
        rotated)  echo "h264-rotation90-640x360-8s.mp4" ;;
        flash)    echo "h264-flash-320x180-120s.mp4" ;;
        quality)  echo "h264-filmstrip-quality-320x180-6s.mp4" ;;
        subtitles) echo "h264-subtitles-640x360-30fps-12s.mp4" ;;
        *)        return 1 ;;
    esac
}

fixture_note() {
    case "$1" in
        primary) echo "测试基准：30fps 定帧率，1.0s/3.5s/4.5s 均落在帧边界，供精确 seek 断言" ;;
        vfr)     echo "可变帧时长（每 4 帧插入 40ms 偏移），检验逐帧与长距离定位的容错" ;;
        longgop) echo "10 秒关键帧间隔 + B 帧，检验非关键帧定位耗时与逐帧可用性" ;;
        hevc)    echo "HEVC（hvc1 标签，AVFoundation 必需），检验硬解与缩略图生成" ;;
        uhd)     echo "4K 30fps，检验大画面解码、胶片条缩略图耗时与内存峰值" ;;
        portrait) echo "360×640 竖屏，检验窗口贴合和窄窗口控件" ;;
        rotated)  echo "640×360 编码、90° 显示旋转，检验实际显示比例" ;;
        flash)    echo "可选寻帧夹具：120 秒中只有 42.2–43.2 秒出现黄色画面" ;;
        quality)  echo "可选胶片夹具：每秒中心为黑帧，两侧为有细节画面" ;;
        subtitles) echo "可选字幕夹具：12 秒视频内嵌英文 mov_text 轨" ;;
    esac
}

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }

out_dir=".build/qa-fixtures"
force=0
requested=""

while (( $# )); do
    case "$1" in
        --out)
            [[ $# -ge 2 ]] || { echo "--out 需要目录参数" >&2; exit 2; }
            out_dir="$2"; shift 2 ;;
        --force) force=1; shift ;;
        --list)
            for name in $fixture_order flash quality subtitles; do printf '%-8s %s\n' "$name" "$(fixture_note "$name")"; done
            exit 0 ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "未知选项: $1" >&2; exit 2 ;;
        *)
            fixture_file "$1" >/dev/null || { echo "未知夹具: $1（可用: $fixture_order flash quality subtitles）" >&2; exit 2; }
            requested="$requested $1"; shift ;;
    esac
done

[[ -n "$requested" ]] || requested=" $fixture_order"
set -- $requested

command -v ffmpeg >/dev/null || { echo "缺少 ffmpeg。安装后重试：brew install ffmpeg" >&2; exit 1; }
command -v ffprobe >/dev/null || { echo "缺少 ffprobe。安装 FFmpeg 后重试。" >&2; exit 1; }

has_encoder() { ffmpeg -hide_banner -encoders 2>/dev/null | grep " $1 " >/dev/null; }

# 优先硬件 HEVC 编码器；都没有时该夹具跳过，不影响其余夹具。
hevc_encoder() {
    if has_encoder hevc_videotoolbox; then echo hevc_videotoolbox
    elif has_encoder libx265; then echo libx265
    fi
}

mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd)"

generate() {
    local name="$1" target stage_dir stage encoder status=0
    target="$out_dir/$(fixture_file "$name")"
    if [[ -f "$target" && $force -eq 0 ]]; then
        echo "跳过（已存在）: $target"
        return 0
    fi
    stage_dir="$(mktemp -d "$out_dir/.fixture.XXXXXX")" || return 1
    stage="$stage_dir/$(fixture_file "$name")"
    case "$name" in
        primary)
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i "testsrc2=size=640x360:rate=30:duration=12" -an \
                -c:v libx264 -preset veryfast -crf 23 -g 30 -keyint_min 30 -sc_threshold 0 \
                -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        vfr)
            # 每 4 帧给 PTS 加 40ms 偏移，再以 vfr 模式封装，得到真实的可变帧时长。
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i "testsrc2=size=640x360:rate=30:duration=8" -an \
                -vf "setpts='N/30/TB+if(eq(mod(N,4),0),0.040,0)/TB'" -fps_mode vfr \
                -c:v libx264 -preset veryfast -crf 23 -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        longgop)
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i "testsrc2=size=1280x720:rate=30:duration=20" -an \
                -c:v libx264 -preset veryfast -crf 24 -g 300 -keyint_min 300 -sc_threshold 0 -bf 3 \
                -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        hevc)
            encoder="$(hevc_encoder)"
            if [[ -z "$encoder" ]]; then
                echo "跳过（无 HEVC 编码器）: hevc" >&2
                rmdir "$stage_dir"
                return 1
            fi
            if [[ "$encoder" == "libx265" ]]; then
                ffmpeg -n -hide_banner -loglevel error \
                    -f lavfi -i "testsrc2=size=1280x720:rate=30:duration=8" -an \
                    -c:v libx265 -crf 26 -preset veryfast -x265-params log-level=error \
                    -pix_fmt yuv420p -tag:v hvc1 -movflags +faststart "$stage" || status=$?
            else
                # -tag:v hvc1 不可省略：缺失时 AVFoundation 会拒绝播放 hev1 标签的 HEVC。
                ffmpeg -n -hide_banner -loglevel error \
                    -f lavfi -i "testsrc2=size=1280x720:rate=30:duration=8" -an \
                    -c:v hevc_videotoolbox -b:v 2M -allow_sw 1 \
                    -pix_fmt yuv420p -tag:v hvc1 -movflags +faststart "$stage" || status=$?
            fi ;;
        uhd)
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i "testsrc2=size=3840x2160:rate=30:duration=4" -an \
                -c:v libx264 -preset ultrafast -crf 32 -g 30 -keyint_min 30 -sc_threshold 0 \
                -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        portrait)
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i "testsrc2=size=360x640:rate=30:duration=8" -an \
                -c:v libx264 -preset veryfast -crf 23 -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        rotated)
            ffmpeg -n -hide_banner -loglevel error \
                -display_rotation:v:0 90 -noautorotate \
                -f lavfi -i "testsrc2=size=640x360:rate=30:duration=8" -an \
                -c:v libx264 -preset veryfast -crf 23 -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        flash)
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i 'color=c=0x24354f:s=320x180:r=30:d=120' \
                -vf "drawbox=x=0:y=0:w=iw:h=ih:color=0xffcc00:t=fill:enable='between(t,42.2,43.2)'" -an \
                -c:v libx264 -preset ultrafast -crf 28 -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        quality)
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i 'testsrc2=size=320x180:rate=30:duration=6' \
                -vf "drawbox=x=0:y=0:w=iw:h=ih:color=black:t=fill:enable='between(mod(t,1),0.34,0.66)'" -an \
                -c:v libx264 -preset ultrafast -g 1 -crf 23 -pix_fmt yuv420p -movflags +faststart "$stage" || status=$? ;;
        subtitles)
            printf '1\n00:00:01,000 --> 00:00:04,000\nSample caption one\n\n2\n00:00:05,000 --> 00:00:08,000\nSample caption two\n' > "$stage_dir/cues.srt"
            ffmpeg -n -hide_banner -loglevel error \
                -f lavfi -i "testsrc2=size=640x360:rate=30:duration=12" -i "$stage_dir/cues.srt" -an \
                -c:v libx264 -preset veryfast -crf 23 -pix_fmt yuv420p -c:s mov_text \
                -metadata:s:s:0 language=eng -movflags +faststart "$stage" || status=$?
            rm -f "$stage_dir/cues.srt" ;;
    esac
    if (( status != 0 )) || [[ ! -s "$stage" ]]; then
        rm -f "$stage"
        rmdir "$stage_dir"
        return 1
    fi
    if (( force )); then
        mv -f "$stage" "$target" || status=$?
    else
        mv -n "$stage" "$target" || status=$?
    fi
    if (( status != 0 )); then
        rm -f "$stage"
        rmdir "$stage_dir"
        return 1
    fi
    if [[ -f "$stage" ]]; then
        rm -f "$stage"
        echo "跳过（另一任务已生成）: $target"
    else
        echo "已生成: $target"
    fi
    rmdir "$stage_dir"
}

skipped=""
for name in "$@"; do
    generate "$name" || skipped="$skipped $name"
done

# 用 ffprobe 复核实际产物，避免"生成了但参数不对"。
echo
echo "== 夹具摘要（ffprobe 实测）=="
echo "列依次为：文件 / 编码 / 标签 / 编码分辨率 / 显示旋转 / 帧率 r/avg（不相等即为变帧率）/ 时长 / 体积"
for name in "$@"; do
    target="$out_dir/$(fixture_file "$name")"
    [[ -f "$target" ]] || continue
    ffprobe -v error -select_streams v:0 \
        -show_entries stream=codec_name,codec_tag_string,width,height,r_frame_rate,avg_frame_rate \
        -show_entries stream_side_data=rotation \
        -show_entries format=duration,size -of default=nw=1 "$target" |
        awk -v f="$(basename "$target")" -F= '
            $1=="codec_name"{c=$2} $1=="codec_tag_string"{t=$2} $1=="width"{w=$2}
            $1=="height"{h=$2} $1=="r_frame_rate"{r=$2} $1=="avg_frame_rate"{a=$2}
            $1=="rotation"{rot=$2}
            $1=="duration"{d=$2} $1=="size"{s=$2}
            END{printf "%-38s %-6s %-6s %-11s %6d° %-15s %6.1fs %7.1fM\n", f, c, t, w"x"h, rot, r" / "a, d, s/1048576}'
done

if [[ -n "$skipped" ]]; then
    echo
    echo "未生成:${skipped}（缺少编码器或生成失败，其余夹具不受影响）"
fi

primary="$out_dir/$(fixture_file primary)"
if [[ -f "$primary" ]]; then
    echo
    echo "== 运行含真实解码的用例 =="
    echo "NEXTFRAMEPLAYER_TEST_VIDEO=\"$primary\" swift test --disable-sandbox"
    echo
    echo "== 兼容矩阵 =="
    echo "bash Scripts/check-compatibility.sh --fixtures \"$out_dir\""
fi
