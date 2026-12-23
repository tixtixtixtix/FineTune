#!/usr/bin/env python3
"""Generate Apple Icon Composer (.icon) bundles for Audio Control Settings panes.

Produces Design/SettingsIcons/<Pane>.icon documents on a 1024x1024 canvas with:
- Shared obsidian-charcoal squircle tile gradient fill
- Layered bold geometric SVGs (frontmost group first in `groups`)
- Liquid Glass specular + neutral shadow + translucency parameters
- Distinct vibrant vertical gradients per Settings pane
"""

from __future__ import annotations

import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "Design" / "SettingsIcons"

TILE_FILL = {
    "linear-gradient": [
        "srgb:0.13500,0.14000,0.16000,1.00000",
        "srgb:0.04000,0.04200,0.05200,1.00000",
    ]
}


def hex_to_srgb(hex_color: str) -> str:
    h = hex_color.lstrip("#")
    r = int(h[0:2], 16) / 255.0
    g = int(h[2:4], 16) / 255.0
    b = int(h[4:6], 16) / 255.0
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},1.00000"


def svg_doc(body: str) -> str:
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" '
        'width="1024" height="1024">\n'
        f"{body}\n"
        "</svg>\n"
    )


def make_group(
    name: str,
    svg_filename: str,
    top_hex: str,
    bottom_hex: str,
    translucency: float = 0.32,
    shadow_opacity: float = 0.45,
) -> dict:
    return {
        "name": name,
        "layers": [
            {
                "name": name,
                "image-name": svg_filename,
                "glass": True,
                "specular": True,
                "fill": {
                    "linear-gradient": [
                        hex_to_srgb(top_hex),
                        hex_to_srgb(bottom_hex),
                    ]
                },
            }
        ],
        "shadow": {
            "kind": "neutral",
            "opacity": shadow_opacity,
        },
        "translucency": {
            "enabled": True,
            "value": translucency,
        },
    }


def general_svgs() -> dict[str, str]:
    # Precision 8-tooth gear with a center ring (front hub + back toothed wheel)
    cx, cy = 512.0, 512.0
    teeth = 8
    outer_r = 340.0
    inner_r = 256.0
    pts: list[str] = []
    for i in range(teeth):
        a0 = (i / teeth) * 2 * math.pi
        a1 = ((i + 0.22) / teeth) * 2 * math.pi
        a2 = ((i + 0.34) / teeth) * 2 * math.pi
        a3 = ((i + 0.66) / teeth) * 2 * math.pi
        a4 = ((i + 0.78) / teeth) * 2 * math.pi
        for angle, radius in (
            (a0, inner_r),
            (a1, inner_r),
            (a2, outer_r),
            (a3, outer_r),
            (a4, inner_r),
        ):
            x = cx + radius * math.cos(angle)
            y = cy + radius * math.sin(angle)
            pts.append(f"{x:.1f},{y:.1f}")
    gear_path = f"M {' L '.join(pts)} Z"
    gear_body = (
        f'  <path fill="#FFFFFF" fill-rule="evenodd" d="{gear_path} '
        'M 512,352 A 160,160 0 1,0 512,672 A 160,160 0 1,0 512,352 Z"/>'
    )
    center_ring = (
        '  <circle cx="512" cy="512" r="98" fill="#FFFFFF"/>'
    )
    return {
        "gear-hub.svg": svg_doc(center_ring),
        "gear-body.svg": svg_doc(gear_body),
    }


def output_per_app_svgs() -> dict[str, str]:
    # Dual studio monitor speakers (front silver/white right speaker, back warm orange left speaker)
    front_speaker = (
        '  <path fill="#FFFFFF" fill-rule="evenodd" d="'
        'M 514,264 H 758 Q 814,264 814,320 V 744 Q 814,800 758,800 '
        'H 514 Q 458,800 458,744 V 320 Q 458,264 514,264 Z '
        'M 636,348 A 48,48 0 1,0 636,444 A 48,48 0 1,0 636,348 Z '
        'M 636,512 A 104,104 0 1,0 636,720 A 104,104 0 1,0 636,512 Z"/>'
        '\n  <circle cx="636" cy="616" r="40" fill="#FFFFFF"/>'
    )
    back_speaker = (
        '  <path fill="#FFFFFF" fill-rule="evenodd" d="'
        'M 266,224 H 494 Q 546,224 546,276 V 672 Q 546,724 494,724 '
        'H 266 Q 214,724 214,672 V 276 Q 214,224 266,224 Z '
        'M 380,300 A 44,44 0 1,0 380,388 A 44,44 0 1,0 380,300 Z '
        'M 380,456 A 94,94 0 1,0 380,644 A 94,94 0 1,0 380,456 Z"/>'
        '\n  <circle cx="380" cy="550" r="34" fill="#FFFFFF"/>'
    )
    return {
        "speaker-front.svg": svg_doc(front_speaker),
        "speaker-back.svg": svg_doc(back_speaker),
    }


def preferred_devices_svgs() -> dict[str, str]:
    # Ranked priority list (1, 2, 3 silver badges on left + warm orange priority bars on right)
    # Drawn as pure crisp geometric paths (no system font dependency in SVG rendering)
    rank_markers = (
        # Rank 1 badge + bold "1" shape
        '  <rect x="208" y="252" width="128" height="128" rx="44" fill="#FFFFFF"/>\n'
        # Rank 2 badge
        '  <rect x="208" y="448" width="128" height="128" rx="44" fill="#FFFFFF"/>\n'
        # Rank 3 badge
        '  <rect x="208" y="644" width="128" height="128" rx="44" fill="#FFFFFF"/>'
    )
    priority_bars = (
        '  <rect x="386" y="272" width="430" height="88" rx="44" fill="#FFFFFF"/>\n'
        '  <rect x="386" y="468" width="356" height="88" rx="44" fill="#FFFFFF"/>\n'
        '  <rect x="386" y="664" width="282" height="88" rx="44" fill="#FFFFFF"/>'
    )
    return {
        "priority-bars.svg": svg_doc(priority_bars),
        "rank-markers.svg": svg_doc(rank_markers),
    }


def equalizer_boost_svgs() -> dict[str, str]:
    # Three vertical EQ slider tracks (back) + three bold circular fader knobs (front)
    tracks = (
        '  <rect x="268" y="210" width="64" height="604" rx="32" fill="#FFFFFF"/>\n'
        '  <rect x="480" y="210" width="64" height="604" rx="32" fill="#FFFFFF"/>\n'
        '  <rect x="692" y="210" width="64" height="604" rx="32" fill="#FFFFFF"/>'
    )
    knobs = (
        '  <circle cx="300" cy="368" r="82" fill="#FFFFFF"/>\n'
        '  <circle cx="512" cy="612" r="82" fill="#FFFFFF"/>\n'
        '  <circle cx="724" cy="422" r="82" fill="#FFFFFF"/>'
    )
    return {
        "eq-knobs.svg": svg_doc(knobs),
        "eq-tracks.svg": svg_doc(tracks),
    }


def shortcuts_svgs() -> dict[str, str]:
    # Bold Apple Command (⌘) glyph: central square + 4 rounded corner loops
    sw = 68
    command_mark = (
        f'  <g fill="none" stroke="#FFFFFF" stroke-width="{sw}" '
        'stroke-linecap="round" stroke-linejoin="round">\n'
        '    <path d="M 380,380 V 644 M 644,380 V 644 M 380,380 H 644 M 380,644 H 644"/>\n'
        '    <path d="M 380,380 V 286 A 76,76 0 1,0 304,380 H 380"/>\n'
        '    <path d="M 644,380 V 286 A 76,76 0 1,1 720,380 H 644"/>\n'
        '    <path d="M 380,644 V 738 A 76,76 0 1,1 304,644 H 380"/>\n'
        '    <path d="M 644,644 V 738 A 76,76 0 1,0 720,644 H 644"/>\n'
        '  </g>'
    )
    keycap_frame = (
        '  <rect x="196" y="196" width="632" height="632" rx="156" fill="#FFFFFF"/>'
    )
    return {
        "command-glyph.svg": svg_doc(command_mark),
        "keycap-base.svg": svg_doc(keycap_frame),
    }


def live_activity_svgs() -> dict[str, str]:
    # Dynamic Island / notch live-activity pill (back) + live acoustic waveform pulse bars (front)
    island_pill = (
        '  <rect x="148" y="344" width="728" height="336" rx="168" fill="#FFFFFF"/>'
    )
    pulse_bars = (
        '  <rect x="272" y="456" width="56" height="112" rx="28" fill="#FFFFFF"/>\n'
        '  <rect x="372" y="396" width="56" height="232" rx="28" fill="#FFFFFF"/>\n'
        '  <rect x="484" y="432" width="56" height="160" rx="28" fill="#FFFFFF"/>\n'
        '  <rect x="596" y="380" width="56" height="264" rx="28" fill="#FFFFFF"/>\n'
        '  <rect x="696" y="468" width="56" height="88" rx="28" fill="#FFFFFF"/>'
    )
    return {
        "live-pulse.svg": svg_doc(pulse_bars),
        "live-pill.svg": svg_doc(island_pill),
    }


def about_svgs() -> dict[str, str]:
    # Clean Apple Info badge: front "i" stem+dot over a bold circular glass disc
    info_glyph = (
        '  <circle cx="512" cy="340" r="54" fill="#FFFFFF"/>\n'
        '  <rect x="462" y="446" width="100" height="278" rx="50" fill="#FFFFFF"/>'
    )
    ring_base = (
        '  <path fill="#FFFFFF" fill-rule="evenodd" d="'
        'M 512,172 A 340,340 0 1,0 512,852 A 340,340 0 1,0 512,172 Z '
        'M 512,248 A 264,264 0 1,1 512,776 A 264,264 0 1,1 512,248 Z"/>'
    )
    return {
        "info-glyph.svg": svg_doc(info_glyph),
        "info-ring.svg": svg_doc(ring_base),
    }


PANES = [
    (
        "General",
        general_svgs,
        [
            make_group("GearHub", "gear-hub.svg", "#F5F7FB", "#C7D2E5", translucency=0.26),
            make_group("GearBody", "gear-body.svg", "#64B5FF", "#2575FF", translucency=0.40),
        ],
    ),
    (
        "OutputPerApp",
        output_per_app_svgs,
        [
            make_group("SpeakerFront", "speaker-front.svg", "#F5F7FB", "#B8C0CE", translucency=0.28),
            make_group("SpeakerBack", "speaker-back.svg", "#FFA14E", "#FF3B30", translucency=0.42),
        ],
    ),
    (
        "PreferredDevices",
        preferred_devices_svgs,
        [
            make_group("PriorityBars", "priority-bars.svg", "#FFA14E", "#FF3B30", translucency=0.36),
            make_group("RankMarkers", "rank-markers.svg", "#F5F7FB", "#B8C0CE", translucency=0.26),
        ],
    ),
    (
        "EqualizerBoost",
        equalizer_boost_svgs,
        [
            make_group("EQKnobs", "eq-knobs.svg", "#F5F7FB", "#D8CCF8", translucency=0.24),
            make_group("EQTracks", "eq-tracks.svg", "#C4A8FF", "#7652FF", translucency=0.44),
        ],
    ),
    (
        "LiveActivity",
        live_activity_svgs,
        [
            make_group("LivePulse", "live-pulse.svg", "#FFFFFF", "#FFD2D2", translucency=0.22),
            make_group("LivePill", "live-pill.svg", "#FF6B6B", "#FF3B30", translucency=0.42),
        ],
    ),
    (
        "Shortcuts",
        shortcuts_svgs,
        [
            make_group("CommandGlyph", "command-glyph.svg", "#5AF2E0", "#0EA8B8", translucency=0.34),
            make_group("KeycapBase", "keycap-base.svg", "#2B3746", "#161E29", translucency=0.46),
        ],
    ),
    (
        "About",
        about_svgs,
        [
            make_group("InfoGlyph", "info-glyph.svg", "#FFFFFF", "#D8DEE9", translucency=0.22),
            make_group("InfoRing", "info-ring.svg", "#F5F7FB", "#B2BAC9", translucency=0.38),
        ],
    ),
]


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for pane_name, svg_factory, groups in PANES:
        bundle = OUT_DIR / f"{pane_name}.icon"
        assets_dir = bundle / "Assets"
        assets_dir.mkdir(parents=True, exist_ok=True)

        for filename, content in svg_factory().items():
            (assets_dir / filename).write_text(content, encoding="utf-8")

        document = {
            "fill": TILE_FILL,
            "groups": groups,
            "supported-platforms": {
                "circles": ["watchOS"],
                "squares": "shared",
            },
        }
        (bundle / "icon.json").write_text(
            json.dumps(document, indent=2) + "\n", encoding="utf-8"
        )
        print(f"Generated {bundle.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
