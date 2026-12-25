#!/usr/bin/env bash
# Generate a synthetic video with two language-tagged AAC alternatives using
# quiet, constant 440 Hz and 880 Hz test tones for audible verification.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v ffmpeg >/dev/null || { echo 'FFmpeg is required.' >&2; exit 1; }
output=".build/qa-fixtures/h264-audio-tracks-640x360-30fps-12s.mp4"
mkdir -p "$(dirname "$output")"
if [[ ! -s "$output" || "${1:-}" == "--force" ]]; then
    temporary="${output%.mp4}.tmp.$$.mp4"
    trap 'rm -f "$temporary"' EXIT
    ffmpeg -hide_banner -loglevel error -y \
        -f lavfi -i 'testsrc2=size=640x360:rate=30' \
        -f lavfi -i 'sine=frequency=440:sample_rate=48000,volume=0.25' \
        -f lavfi -i 'sine=frequency=880:sample_rate=48000,volume=0.25' \
        -map 0:v -map 1:a -map 2:a -t 12 -c:v libx264 -pix_fmt yuv420p -preset fast \
        -c:a aac -b:a 96k -metadata:s:a:0 language=eng -metadata:s:a:0 title='English' \
        -metadata:s:a:1 language=jpn -metadata:s:a:1 title='Japanese' \
        -disposition:a:0 default -disposition:a:1 0 -movflags +faststart "$temporary"
    mv "$temporary" "$output"
fi
printf '%s\n' "$PWD/$output"
