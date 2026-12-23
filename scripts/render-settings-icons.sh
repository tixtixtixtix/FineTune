#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
ICONS_SRC="$ROOT/Design/SettingsIcons"
CATALOG_DIR="$ROOT/FineTune/Assets.xcassets/SettingsIcons"
DROPLET_ICONS_DIR="$ROOT/Droplet/advanced-audio-control/Assets/SettingsIcons"

if [ ! -x "$ICTOOL" ]; then
    echo "warning: ictool not found at $ICTOOL — skipping Icon Composer PNG rendering (SF Symbol fallback will be used)." >&2
    exit 0
fi

if [ ! -d "$ICONS_SRC" ]; then
    echo "Generating .icon bundles first..."
    /usr/bin/python3 "$ROOT/scripts/generate-settings-icons.py"
fi

mkdir -p "$CATALOG_DIR"
cat > "$CATALOG_DIR/Contents.json" <<'JSON'
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

mkdir -p "$DROPLET_ICONS_DIR"

PANES=(General OutputPerApp PreferredDevices EqualizerBoost Shortcuts About)

for pane in "${PANES[@]}"; do
    icon_doc="$ICONS_SRC/${pane}.icon"
    if [ ! -d "$icon_doc" ]; then
        echo "error: missing $icon_doc" >&2
        exit 1
    fi

    imageset="$CATALOG_DIR/SettingsIcon${pane}.imageset"
    mkdir -p "$imageset"

    "$ICTOOL" "$icon_doc" \
        --export-image \
        --output-file "$imageset/${pane}@1x.png" \
        --platform macOS \
        --rendition Default \
        --width 64 \
        --height 64 \
        --scale 1

    "$ICTOOL" "$icon_doc" \
        --export-image \
        --output-file "$imageset/${pane}@2x.png" \
        --platform macOS \
        --rendition Default \
        --width 64 \
        --height 64 \
        --scale 2

    cat > "$imageset/Contents.json" <<JSON
{
  "images" : [
    {
      "filename" : "${pane}@1x.png",
      "idiom" : "mac",
      "scale" : "1x"
    },
    {
      "filename" : "${pane}@2x.png",
      "idiom" : "mac",
      "scale" : "2x"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON

    cp "$imageset/${pane}@2x.png" "$DROPLET_ICONS_DIR/${pane}.png"
    echo "Rendered SettingsIcon${pane} (64x64 @1x, 128x128 @2x)"
done

echo "All Settings icons rendered cleanly."
