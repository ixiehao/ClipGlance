#!/usr/bin/env bash
# 生成 Build 14 修订回归所需的第二组夹具：歌单、同名文件、损坏文件、A–B 长 GOP 片段。
# 全部为 FFmpeg 合成的纯色画面，不含任何用户素材。
#
#   bash Scripts/make-build14-fixtures.sh              # 生成到 .build/build14-fixtures
#   bash Scripts/make-build14-fixtures.sh --force      # 覆盖已存在的夹具
#   bash Scripts/make-build14-fixtures.sh --out DIR    # 指定输出目录
#
# 回归测试按以下顺序查找夹具根目录：
#   NFP14_EXTRA_FIXTURES → NEXTFRAMEPLAYER_TEST_EXTRA_FIXTURES → .build/build14-fixtures
# 输出目录在 .build/ 下，已被 .gitignore 忽略，夹具不进版本库。
# 兼容 macOS 自带的 bash 3.2。
set -euo pipefail
cd "$(dirname "$0")/.."

out_dir=".build/build14-fixtures"
force=0

usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; }

while (( $# )); do
    case "$1" in
        --out)
            [[ $# -ge 2 ]] || { echo "--out 需要目录参数" >&2; exit 2; }
            out_dir="$2"; shift 2 ;;
        --force) force=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知选项: $1" >&2; exit 2 ;;
    esac
done

for tool in ffmpeg ffprobe; do
    command -v "$tool" >/dev/null || { echo "缺少 $tool。安装后重试：brew install ffmpeg" >&2; exit 1; }
done

mkdir -p "$out_dir"
out_dir="$(cd "$out_dir" && pwd -P)"
cd "$out_dir"
mkdir -p playlist same-name-a same-name-b faults ab

# 每种颜色片尾 1 秒换色，用来肉眼与断言区分“真的播到最后”还是“停在中途”。
make_clip() {
    local file="$1" duration="$2" body="$3" tail="$4"
    [[ -f "$file" && $force -eq 0 ]] && { echo "跳过（已存在）: $file"; return 0; }
    local tail_start=$((duration - 1))
    ffmpeg -n -hide_banner -loglevel error \
        -f lavfi -i "color=c=$body:s=320x180:r=30:d=$duration" \
        -vf "drawbox=x=0:y=0:w=iw:h=ih:color=$tail:t=fill:enable='gte(t,$tail_start)'" \
        -an -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p \
        -g 30 -keyint_min 30 -sc_threshold 0 -movflags +faststart "$file"
    echo "已生成: $file"
}

make_clip playlist/01-red.mp4   3 0xFF0000 0xFF00FF
make_clip playlist/02-green.mp4 4 0x00FF00 0xFFFF00
make_clip playlist/10-blue.mp4  5 0x0000FF 0x00FFFF

# 同名不同目录的两个文件，检验路径规范化、身份与最近打开位置互不串。
[[ -f "same-name-a/Same Clip.mp4" && $force -eq 0 ]] || cp playlist/01-red.mp4 "same-name-a/Same Clip.mp4"
[[ -f "same-name-b/Same Clip.mp4" && $force -eq 0 ]] || cp playlist/02-green.mp4 "same-name-b/Same Clip.mp4"

# 容器非法但扩展名是 .mp4 的候选；Missing.mp4 永远不存在。
printf 'Synthetic invalid MP4 container for Build 14 regression only.\n' > faults/Unplayable.mp4
test ! -e faults/Missing.mp4

# 12 秒、单条长 GOP：0–2s 红、2–5s 绿、5s 之后蓝。A–B 边界正好落在 2.0/5.0，
# 用来验证区间循环只输出区间内的画面；VFR 版本每 4 帧插入一个额外 1/30s。
color_filters="drawbox=x=0:y=0:w=iw:h=ih:color=0x00FF00:t=fill:enable='gte(n,60)*lt(n,150)',drawbox=x=0:y=0:w=iw:h=ih:color=0x0000FF:t=fill:enable='gte(n,150)'"
for mode in cfr vfr; do
    file="ab/ab-$mode-longgop.mp4"
    if [[ -f "$file" && $force -eq 0 ]]; then
        echo "跳过（已存在）: $file"
        continue
    fi
    filters="$color_filters"
    if [[ "$mode" == vfr ]]; then
        filters="$filters,setpts='(N+floor(N/4))/30/TB'"
    fi
    ffmpeg -n -hide_banner -loglevel error \
        -f lavfi -i 'color=c=0xFF0000:s=320x180:r=30:d=12' \
        -vf "$filters" -fps_mode "$mode" -an \
        -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p \
        -g 300 -keyint_min 300 -sc_threshold 0 -bf 3 \
        -movflags +faststart "$file"
    echo "已生成: $file"
done

echo
echo "== 夹具摘要（ffprobe 实测）=="
for file in playlist/01-red.mp4 playlist/02-green.mp4 playlist/10-blue.mp4 \
            "same-name-a/Same Clip.mp4" "same-name-b/Same Clip.mp4" \
            ab/ab-cfr-longgop.mp4 ab/ab-vfr-longgop.mp4; do
    [[ -f "$file" ]] || continue
    ffprobe -v error -select_streams v:0 \
        -show_entries stream=codec_name,width,height,r_frame_rate,avg_frame_rate \
        -show_entries format=duration,size -of default=nw=1 "$file" |
        awk -v f="$file" -F= '
            $1=="codec_name"{c=$2} $1=="width"{w=$2} $1=="height"{h=$2}
            $1=="r_frame_rate"{r=$2} $1=="avg_frame_rate"{a=$2}
            $1=="duration"{d=$2} $1=="size"{s=$2}
            END{printf "%-28s %s %sx%s r=%s avg=%s %ss %dB\n", f, c, w, h, r, a, d, s}'
done
echo
echo "夹具根目录: $out_dir"
echo "提示：测试会自动发现该目录；也可设置 NEXTFRAMEPLAYER_TEST_EXTRA_FIXTURES 指向它。"
