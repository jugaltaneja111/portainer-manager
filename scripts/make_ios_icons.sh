#!/bin/sh
# Renders assets/icon/app_icon.svg into every iOS AppIcon size (opaque PNGs,
# as iOS requires). Needs only Docker: ./scripts/make_ios_icons.sh
set -e
cd "$(dirname "$0")/.."
docker run --rm -v "$PWD":/w -w /w alpine:3.20 sh -c '
  set -e
  apk add --no-cache rsvg-convert imagemagick >/dev/null
  dir=ios/Runner/Assets.xcassets/AppIcon.appiconset
  for spec in 20x1 20x2 20x3 29x1 29x2 29x3 40x1 40x2 40x3 60x2 60x3 76x1 76x2 83.5x2 1024x1; do
    size=${spec%x*}; scale=${spec#*x}
    px=$(awk "BEGIN{printf \"%d\", $size*$scale}")
    rsvg-convert -w "$px" -h "$px" assets/icon/app_icon.svg |
      magick - -background "#0E2A47" -alpha remove -alpha off "PNG24:$dir/Icon-App-${size}x${size}@${scale}x.png"
  done
  chown -R '"$(id -u):$(id -g)"' "$dir"
'
