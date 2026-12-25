#!/usr/bin/env bash
# preview-lib.sh — shared by build-preview.sh and build-mashup-preview.sh; sourced, not run.

# Browser channel passed to playwright-cli. Edge ships with Windows and is rare elsewhere, so
# Linux defaults to Chrome. Override with PREVIEW_BROWSER (chrome, msedge, firefox, webkit).
if [[ -z "${PREVIEW_BROWSER:-}" ]]; then
  case "$(uname -s)" in
    Linux) PREVIEW_BROWSER=chrome ;;
    *)     PREVIEW_BROWSER=msedge ;;
  esac
fi

# Convert a PNG in place to 1-bit black/white (no dithering).
convert_to_1bit() {
  local png="$1" im=""
  if command -v magick &>/dev/null; then
    im=magick
  # ImageMagick 6, which Debian and Ubuntu package, has no `magick`. Check what `convert` is
  # first: on Windows it is a filesystem tool.
  elif convert -version 2>/dev/null | grep -q ImageMagick; then
    im=convert
  else
    echo "ImageMagick not found — skipping 1-bit conversion"
    return 0
  fi
  "$im" "$png" -colorspace Gray -threshold 60% -type Bilevel "$png"
  echo "Converted to 1-bit (no dithering): $png"
}
