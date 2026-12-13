#!/usr/bin/env bash
# Convert movies (e.g. iPhone .mov exports) to small, web-ready MP4 files.
#
# Usage: ./movie_to_mp4.sh [-f] [--no-audio] MOVIE...
#
#   -f          overwrite existing .mp4 outputs
#   --no-audio  drop the audio track (for silent, GIF-style loops)
#
# Writes MOVIE's name with a .mp4 extension next to each input, and prints
# the <video> tag to paste into the post's README.md.
#
# Each movie is:
#   - converted from HDR to SDR if needed (iPhones record HDR by default, which
#     browsers display inconsistently), using macOS's avconvert,
#   - scaled down so its longer side is at most MAX_SIZE (never enlarged),
#   - limited to MAX_FPS frames per second,
#   - encoded as H.264 (plays in every browser) with AAC audio if kept,
#   - stripped of all metadata (GPS location, device model, dates).
set -euo pipefail

# Longer side in pixels: 1280x720 landscape fills the ~690 CSS px text column
# sharply on 2x displays; 720x1280 portrait is sharp shown 360px wide.
MAX_SIZE=1280
MAX_FPS=30
CRF=22          # x264 quality: lower is better and bigger; 18-28 is sensible

usage() {
  echo "usage: $0 [-f] [--no-audio] MOVIE..." >&2
  exit 2
}

force=0
keep_audio=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    -f) force=1; shift ;;
    --no-audio) keep_audio=0; shift ;;
    --) shift; break ;;
    -*) echo "error: unknown option $1" >&2; usage ;;
    *) break ;;
  esac
done
[[ $# -gt 0 ]] || usage

for tool in ffmpeg ffprobe avconvert; do
  command -v "$tool" >/dev/null || { echo "error: '$tool' not found (ffmpeg: brew install ffmpeg)" >&2; exit 1; }
done

# Print one property of the first video (v) or audio (a) stream.
probe() {
  ffprobe -v error -select_streams "$1:0" -show_entries "stream=$2" -of default=nw=1:nk=1 "$3" 2>/dev/null | head -1
}

# Validate every input before converting anything.
errors=0
for src in "$@"; do
  dst="${src%.*}.mp4"
  if [[ ! -f "$src" ]]; then
    echo "error: $src: no such file" >&2; errors=1
  elif [[ -z "$(probe v codec_type "$src")" ]]; then
    echo "error: $src: no video stream found" >&2; errors=1
  elif [[ "$(ffprobe -v error -show_entries format=format_name -of default=nw=1:nk=1 "$src")" =~ ^image2$|_pipe$ ]]; then
    # ffprobe reports still images (JPEG, PNG, WebP, ...) as one-frame video.
    echo "error: $src: is a still image (use photos_to_webp.sh)" >&2; errors=1
  elif [[ -e "$dst" && "$src" -ef "$dst" ]]; then
    # Also catches IMG.MP4 -> IMG.mp4 on case-insensitive file systems.
    echo "error: $src: output would overwrite the input; rename or move it first" >&2; errors=1
  elif [[ -e "$dst" && $force -eq 0 ]]; then
    echo "error: $dst already exists (use -f to overwrite)" >&2; errors=1
  fi
done
[[ $errors -eq 0 ]] || exit 1

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for src in "$@"; do
  dst="${src%.*}.mp4"
  input="$src"

  # HLG (arib-std-b67) and PQ (smpte2084) are HDR. ffmpeg here can't tone-map
  # them properly, but avconvert's H.264 presets convert to SDR. The 4K preset
  # is only a size limit (it doesn't enlarge), so no detail is lost here.
  transfer=$(probe v color_transfer "$src")
  if [[ "$transfer" == "arib-std-b67" || "$transfer" == "smpte2084" ]]; then
    if ! out=$(avconvert --source "$src" --preset Preset3840x2160 --output "$tmp/sdr.mov" --replace 2>&1) \
       || [[ ! -s "$tmp/sdr.mov" ]]; then
      echo "error: $src: avconvert failed:" >&2; echo "$out" >&2; exit 1
    fi
    input="$tmp/sdr.mov"
  fi

  audio_args=(-an)
  has_audio=0
  if [[ $keep_audio -eq 1 && -n "$(probe a codec_type "$input")" ]]; then
    audio_args=(-map 0:a:0 -c:a aac -b:a 128k)
    has_audio=1
  fi

  # Scale the longer side down to MAX_SIZE (-2 keeps dimensions even, as H.264
  # needs), and drop the frame rate to MAX_FPS only if it is higher.
  scale="scale='if(gte(iw,ih),min($MAX_SIZE,iw),-2)':'if(gte(iw,ih),-2,min($MAX_SIZE,ih))'"
  fps_filter="fps='min(source_fps,$MAX_FPS)'"
  ffmpeg -v error -y -i "$input" \
    -map 0:v:0 "${audio_args[@]}" -sn -dn -map_metadata -1 -map_chapters -1 \
    -vf "$scale,$fps_filter" \
    -c:v libx264 -preset veryslow -crf "$CRF" -pix_fmt yuv420p -profile:v high \
    -movflags +faststart "$tmp/out.mp4"
  mv "$tmp/out.mp4" "$dst"

  width=$(probe v width "$dst")
  height=$(probe v height "$dst")
  size_kb=$(( $(stat -f %z "$dst") / 1000 ))
  name=$(basename "$dst")
  echo "$src -> $dst (${width}x${height}, $( [[ $has_audio -eq 1 ]] && echo "with audio" || echo "no audio" ), ${size_kb} KB)"

  # Suggested markup: shown at its own width, but at most 360px for
  # portrait/square (and never wider than the text column), centered.
  display=$width
  if [[ $width -le $height && $width -gt 360 ]]; then
    display=360
  fi
  size_attrs="width=\"$display\" style=\"display:block; margin: auto; max-width: 100%;\""
  if [[ $has_audio -eq 1 ]]; then
    play_attrs='controls playsinline preload="metadata"'
  else
    play_attrs='autoplay loop muted playsinline'
  fi
  echo "  <video src=\"${name// /%20}\" $play_attrs data-external=\"1\" $size_attrs></video>"
done
