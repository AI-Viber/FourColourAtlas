#!/bin/bash
# Downloads the country boundaries (world-atlas, from Natural Earth) into the app,
# so it works with no internet connection from the very first launch.
#
#   ./scripts/fetch-map-data.sh           newest 2.x release
#   ./scripts/fetch-map-data.sh 2.0.2     a specific release
#
# Run it again whenever you like; the app itself also downloads newer releases on its own.
set -euo pipefail
cd "$(dirname "$0")/.."

DEST="FourColourAtlas/MapData"
FALLBACK="2.0.2"
VERSION="${1:-}"

if [ -z "$VERSION" ]; then
  echo "Asking npm for the newest world-atlas release…"
  VERSION=$(curl -fsSL https://registry.npmjs.org/world-atlas/latest | grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4 || true)
  case "$VERSION" in
    2.*) ;;
    *) echo "Newest release is '${VERSION:-unknown}', which this app doesn't read; using $FALLBACK."; VERSION="$FALLBACK" ;;
  esac
fi

mkdir -p "$DEST"
for FILE in countries-50m.json countries-10m.json; do
  echo "Downloading $FILE (world-atlas $VERSION)…"
  curl -fSL --progress-bar -o "$DEST/$FILE.download" "https://cdn.jsdelivr.net/npm/world-atlas@$VERSION/$FILE"
  if ! head -c 40 "$DEST/$FILE.download" | grep -q '"Topology"'; then
    echo "That doesn't look like map data; keeping the old file." >&2
    rm -f "$DEST/$FILE.download"
    exit 1
  fi
  mv "$DEST/$FILE.download" "$DEST/$FILE"
done
printf '{"package":"world-atlas","version":"%s"}\n' "$VERSION" > "$DEST/map-data-manifest.json"
echo "Done: world-atlas $VERSION is in $DEST and will be built into the app."
