#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
ICONS_SRC="$ROOT/Design/SettingsIcons"
DROPLET_ICONS_DIR="$ROOT/Droplet/advanced-audio-control/Assets/SettingsIcons"

if [ ! -x "$ICTOOL" ]; then
    echo "warning: ictool not found at $ICTOOL — skipping Icon Composer PNG rendering (SF Symbol fallback will be used)." >&2
    exit 0
fi

if [ ! -d "$ICONS_SRC" ]; then
    echo "Generating .icon bundles first..."
    /usr/bin/python3 "$ROOT/scripts/generate-settings-icons.py"
fi

mkdir -p "$DROPLET_ICONS_DIR"

PANES=(General OutputPerApp PreferredDevices EqualizerBoost LiveActivity Shortcuts About)

for pane in "${PANES[@]}"; do
    icon_doc="$ICONS_SRC/${pane}.icon"
    if [ ! -d "$icon_doc" ]; then
        echo "error: missing $icon_doc" >&2
        exit 1
    fi

    "$ICTOOL" "$icon_doc" \
        --export-image \
        --output-file "$DROPLET_ICONS_DIR/${pane}.png" \
        --platform macOS \
        --rendition Default \
        --width 64 \
        --height 64 \
        --scale 2

    echo "Rendered ${pane}.png (128x128 @2x)"
done

echo "All Settings icons rendered cleanly."
