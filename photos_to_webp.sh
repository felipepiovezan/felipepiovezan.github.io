#!/usr/bin/env bash
# Convert photos (HEIC, JPEG, PNG, TIFF, ...) to web-ready WebP files.
#
# Usage: ./photos_to_webp.sh [-f] PHOTO...
#
# Writes PHOTO's name with a .webp extension next to each input. Existing
# .webp files are not overwritten unless -f is given.
#
# Each photo is:
#   - converted to sRGB (exports can be Adobe RGB, Display P3, ...),
#   - scaled down to MAX_WIDTH pixels wide if it is wider (never enlarged),
#   - encoded as WebP at QUALITY, with all metadata (EXIF, GPS) stripped.
#
# Export from Photos.app with File > Export > Export N Photos (not "Export
# Unmodified Original", which drops your edits), as TIFF or maximum-quality
# JPEG, at full size, with location information turned off.
set -euo pipefail

# Text column is ~690 CSS px; 1400px keeps photos sharp on 2x displays.
MAX_WIDTH=1400
QUALITY=95
SRGB_PROFILE="/System/Library/ColorSync/Profiles/sRGB Profile.icc"

usage() {
  echo "usage: $0 [-f] PHOTO..." >&2
  exit 2
}

force=0
if [[ $# -gt 0 && "$1" == "-f" ]]; then
  force=1
  shift
fi
[[ $# -gt 0 ]] || usage

for tool in sips cwebp; do
  command -v "$tool" >/dev/null || { echo "error: '$tool' not found (cwebp: brew install webp)" >&2; exit 1; }
done
[[ -f "$SRGB_PROFILE" ]] || { echo "error: sRGB profile not found at $SRGB_PROFILE" >&2; exit 1; }

# Read one sips property (e.g. pixelWidth) from a file.
sips_prop() {
  sips -g "$1" "$2" | awk -v p="$1:" '$1 == p { print $2 }'
}

# Validate every input before converting anything, so a bad argument doesn't
# leave a half-converted batch behind.
errors=0
for src in "$@"; do
  dst="${src%.*}.webp"
  if [[ ! -f "$src" ]]; then
    echo "error: $src: no such file" >&2; errors=1
  elif [[ "$src" == *.webp || "$src" == *.WEBP ]]; then
    echo "error: $src: already a WebP file" >&2; errors=1
  elif [[ -e "$dst" && $force -eq 0 ]]; then
    echo "error: $dst already exists (use -f to overwrite)" >&2; errors=1
  elif ! [[ "$(sips_prop pixelWidth "$src" 2>/dev/null)" =~ ^[0-9]+$ ]]; then
    echo "error: $src: not an image sips can read" >&2; errors=1
  else
    # A rotation tag would need applying to the pixels, and the conversion
    # doesn't guarantee that; refuse rather than risk a sideways photo.
    orientation=$(sips_prop orientation "$src")
    if [[ -n "$orientation" && "$orientation" != "<nil>" && "$orientation" != "1" ]]; then
      echo "error: $src: has an EXIF rotation tag ($orientation); re-export it from Photos.app" >&2; errors=1
    fi
  fi
done
[[ $errors -eq 0 ]] || exit 1

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for src in "$@"; do
  dst="${src%.*}.webp"
  width=$(sips_prop pixelWidth "$src")
  resize=()
  if [[ "$width" -gt $MAX_WIDTH ]]; then
    resize=(--resampleWidth "$MAX_WIDTH")
  fi

  # ${arr[@]+"${arr[@]}"} expands an empty array safely under `set -u` in bash 3.2.
  sips -s format png --matchTo "$SRGB_PROFILE" ${resize[@]+"${resize[@]}"} \
       "$src" --out "$tmp/photo.png" >/dev/null
  # -sharp_yuv reduces colour smearing at fine edges; -m 6 is the slowest,
  # best compression. cwebp strips all metadata by default.
  cwebp -quiet -q "$QUALITY" -sharp_yuv -m 6 "$tmp/photo.png" -o "$dst"

  out_w=$(sips_prop pixelWidth "$dst")
  out_h=$(sips_prop pixelHeight "$dst")
  size_kb=$(( $(stat -f %z "$dst") / 1000 ))
  echo "$src -> $dst (${out_w}x${out_h}, ${size_kb} KB)"
done
