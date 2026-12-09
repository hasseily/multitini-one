#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Standby splash artwork: HDL table generator and independent reference model.

The logo bitmap lives in hdl/common/multitini_standby_logo.pbm (ASCII PBM,
672x189: MULTItini in rows 0-95, ONE in rows 96-188). This script

  --write-hdl   regenerates the table block inside multitini_video_test.sv
  --check       fails if that block is not what this script would write
  --preview F   writes one reference frame as a PNG (needs Pillow)
  --expected D  writes one $readmemh frame per display mode for the testbenches

The reference model computes each physical pixel directly from its position.
It shares only the constants below with the HDL, not the pipeline.
"""
from __future__ import annotations

import argparse
import math
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
PBM = ROOT / "hdl/common/multitini_standby_logo.pbm"
HDL = ROOT / "hdl/board/multitini_video_test.sv"
BEGIN = "    // BEGIN GENERATED STANDBY ART (scripts/standby_art.py --write-hdl)\n"
END = "    // END GENERATED STANDBY ART\n"

# Display modes in multitini_display_pkg order: width, height.
MODES = ((1920, 1080), (1024, 768), (1200, 800), (1280, 1024), (1360, 768), (1680, 1050))

# Geometry on the 960x540 art canvas (half of 1080p).
ROM_WIDTH, ROM_ROWS, ROM_WORDS = 672, 189, 21
LOGO_X, LOGO_Y = 148, 118          # top-left of MULTItini
TOP_ROWS, ONE_GAP = 96, 48         # ONE starts ONE_GAP rows below MULTItini
ONE_Y = TOP_ROWS + ONE_GAP         # 144, relative to LOGO_Y
ONE_ROWS = ROM_ROWS - TOP_ROWS     # 93
TINI_X = 457                       # first "tini" column, relative to LOGO_X
HUE_SHIFT = 54                     # (148 + 441 - 23) mod 512: red lands on the I
SHADOW = 4
HINT_TEXT = "PRESS F12 OR CONTROLLER HOME BUTTON"
HINT_X, HINT_Y, HINT_SHADOW = 203, 424, 2

GLYPHS = {
    "1": "00100,01100,00100,00100,00100,00100,01110",
    "2": "01110,10001,00001,00010,00100,01000,11111",
    "B": "11110,10001,10001,11110,10001,10001,11110",
    "C": "01110,10001,10000,10000,10000,10001,01110",
    "E": "11111,10000,10000,11110,10000,10000,11111",
    "F": "11111,10000,10000,11110,10000,10000,10000",
    "H": "10001,10001,10001,11111,10001,10001,10001",
    "L": "10000,10000,10000,10000,10000,10000,11111",
    "M": "10001,11011,10101,10101,10001,10001,10001",
    "N": "10001,11001,10101,10011,10001,10001,10001",
    "O": "01110,10001,10001,10001,10001,10001,01110",
    "P": "11110,10001,10001,11110,10000,10000,10000",
    "R": "11110,10001,10001,11110,10100,10010,10001",
    "S": "01111,10000,10000,01110,00001,00001,11110",
    "T": "11111,00100,00100,00100,00100,00100,00100",
    "U": "10001,10001,10001,10001,10001,10001,01110",
}


def rgb565(color) -> int:
    """Quantise an 8-bit-per-channel colour the way the design mock-up did."""
    r, g, b = (max(0, min(255, int(c))) for c in color)
    return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3)


def hue(degrees: float, saturation: float, value: float):
    h = degrees % 360
    c = value * saturation
    hp = h / 60
    x = c * (1 - abs(hp % 2 - 1))
    m = value - c
    r, g, b = ((c, x, 0), (x, c, 0), (0, c, x), (0, x, c), (x, 0, c), (c, 0, x))[min(5, int(hp))]
    return ((r + m) * 255, (g + m) * 255, (b + m) * 255)


def mix(a, b, f):
    return tuple(a[i] + (b[i] - a[i]) * f for i in range(3))


def dim(color):
    """The frameless design shows the board at a quarter strength."""
    return tuple(int(c) >> 2 for c in color)


def half_white(color):
    return tuple((int(c + 255)) >> 1 for c in color)


def board_hash(n: int) -> int:
    return ((n * 73 + 11) ^ ((n * 29) >> 2)) & 15


TRACE_RGB, PAD_RGB, GROUND_RGB = (10, 48, 26), (150, 118, 36), (4, 12, 8)
PULSE_H_RGB, PULSE_V_RGB = (255, 214, 96), (255, 240, 170)
GOLD_RGB = (255, 160, 14)

GROUND = rgb565(dim(GROUND_RGB))
TRACE = rgb565(dim(TRACE_RGB))
PAD = rgb565(dim(PAD_RGB))
SHADOW_COLOR = rgb565((2, 4, 4))
HINT_COLOR = rgb565((200, 204, 214))
GOLD = rgb565(GOLD_RGB)
GOLD_HALF = rgb565(half_white(GOLD_RGB))
HUES = [hue(i * 360 / 64, 0.85, 1) for i in range(64)]
HUE = [rgb565(c) for c in HUES]
HUE_HALF = [rgb565(half_white(c)) for c in HUES]
# Pulse tails brighten toward the head in steps: 12 steps of 8 pixels along a
# row, 16 steps of 4 pixels down a column.
TAIL_H = [rgb565(dim(mix(TRACE_RGB, PULSE_H_RGB, ((8 * i + 4) / 96) ** 2))) for i in range(12)]
TAIL_V = [rgb565(dim(mix(TRACE_RGB, PULSE_V_RGB, ((4 * i + 2) / 64) ** 2))) for i in range(16)]
ROW_HAS = [board_hash(n) & 1 for n in range(32)]
ROW_OFF = [(board_hash(n) * 57) & 511 for n in range(32)]
COL_HAS = [1 if (board_hash(n + 7) & 3) == 1 else 0 for n in range(32)]
COL_OFF = [(board_hash(n) * 43) & 255 for n in range(32)]


def load_logo() -> np.ndarray:
    tokens = [t for line in PBM.read_text(encoding="ascii").splitlines()
              if not line.startswith("#") for t in line.split()]
    if tokens[:3] != ["P1", str(ROM_WIDTH), str(ROM_ROWS)]:
        raise ValueError(f"{PBM.name} must be a P1 PBM of {ROM_WIDTH}x{ROM_ROWS}")
    bits = "".join(tokens[3:])
    if len(bits) != ROM_WIDTH * ROM_ROWS or set(bits) - {"0", "1"}:
        raise ValueError(f"{PBM.name} has the wrong number of pixels")
    return np.array([int(b) for b in bits], dtype=np.uint8).reshape(ROM_ROWS, ROM_WIDTH)


def rom_words(logo: np.ndarray) -> list[int]:
    """Row r, word w holds columns 32w..32w+31; bit 0 is the leftmost column."""
    words = []
    for row in logo:
        for w in range(ROM_WORDS):
            words.append(sum(int(row[32 * w + b]) << b for b in range(32)))
    return words


def glyph_word(character: str) -> int:
    """35 bits, top row first, leftmost column in the high bit of each row."""
    rows = GLYPHS[character].split(",")
    return int("".join(rows), 2)


# ---------------------------------------------------------------- reference

def canvas_coordinates(width: int, height: int):
    px = np.arange(width, dtype=np.int32)[None, :]
    py = np.arange(height, dtype=np.int32)[:, None]
    if width == 1920:
        return px >> 1, py >> 1
    return px - (width // 2 - 480), py - (height // 2 - 270)


def logo_ink(logo: np.ndarray, cx, cy):
    """Silhouette of the logo at canvas position (cx, cy), regardless of scan lines."""
    lx, ly = cx - LOGO_X, cy - LOGO_Y
    top = (ly >= 0) & (ly < TOP_ROWS)
    one = (ly >= ONE_Y) & (ly < ONE_Y + ONE_ROWS)
    row = np.where(top, ly, ly - ONE_GAP)
    valid = (lx >= 0) & (lx < ROM_WIDTH) & (top | one)
    shape = np.broadcast(lx, ly).shape
    lx, row, valid = (np.broadcast_to(a, shape) for a in (lx, row, valid))
    out = np.zeros(shape, dtype=bool)
    out[valid] = logo[row[valid], lx[valid]] == 1
    return out, np.broadcast_to(one, shape)


def hint_ink(cx, cy):
    dx, dy = cx - HINT_X, cy - HINT_Y
    valid = (dx >= 0) & (dx < 16 * len(HINT_TEXT)) & (dy >= 0) & (dy < 14)
    shape = np.broadcast(dx, dy).shape
    dx, dy, valid = (np.broadcast_to(a, shape) for a in (dx, dy, valid))
    table = np.zeros((len(HINT_TEXT), 7, 8), dtype=bool)
    for i, ch in enumerate(HINT_TEXT):
        if ch != " ":
            for r, bits in enumerate(GLYPHS[ch].split(",")):
                for c, bit in enumerate(bits):
                    table[i, r, c] = bit == "1"
    out = np.zeros(shape, dtype=bool)
    out[valid] = table[dx[valid] >> 4, dy[valid] >> 1, (dx[valid] & 15) >> 1]
    return out


def render(width: int, height: int, frame: int, logo: np.ndarray | None = None,
           with_logo: bool = True) -> np.ndarray:
    """RGB565 standby frame for one display mode and frame number."""
    logo = load_logo() if logo is None else logo
    cx, cy = canvas_coordinates(width, height)
    shape = (height, width)
    f = frame & 511

    # Circuit board.
    gx, gy = (cx + 16) & 31, (cy + 2) & 31
    col, row = ((cx + 16) >> 5) & 31, ((cy + 2) >> 5) & 31
    on_h, on_v = gy < 2, gx < 2
    out = np.full(shape, GROUND, dtype=np.uint16)
    out[np.broadcast_to(on_h | on_v, shape)] = TRACE
    p = (cx - f + np.array(ROW_OFF, dtype=np.int32)[row]) & 511
    head_h = on_h & (np.array(ROW_HAS)[row] == 1) & (p < 96)
    out = np.where(head_h, np.array(TAIL_H + [0] * 52, dtype=np.uint16)[np.minimum(p >> 3, 63)], out)
    q = (cy - f + np.array(COL_OFF, dtype=np.int32)[col]) & 255
    head_v = on_v & (np.array(COL_HAS)[col] == 1) & (q < 64)
    out = np.where(head_v, np.array(TAIL_V + [0] * 48, dtype=np.uint16)[np.minimum(q >> 2, 63)], out)
    pad = (((gx + 1) & 31) < 4) & (((gy + 1) & 31) < 4)
    out = np.where(pad, np.uint16(PAD), out).astype(np.uint16)

    ink = np.zeros(shape, dtype=bool)
    shadow = hint_ink(cx - HINT_SHADOW, cy - HINT_SHADOW)
    if with_logo:
        ink, is_one = logo_ink(logo, cx, cy)
        shadow = shadow | logo_ink(logo, cx - SHADOW, cy - SHADOW)[0]
    out = np.where(shadow & ~ink, np.uint16(SHADOW_COLOR), out)

    if with_logo:
        lit = np.broadcast_to((cy & 7) < 4, shape)
        gold = np.broadcast_to(is_one | (cx - LOGO_X >= TINI_X), shape)
        index = np.broadcast_to(((cx - HUE_SHIFT) >> 3) & 63, shape)
        color = np.where(gold, np.uint16(GOLD), np.array(HUE, dtype=np.uint16)[index])
        half = np.where(gold, np.uint16(GOLD_HALF), np.array(HUE_HALF, dtype=np.uint16)[index])
        band = (cx + (cy >> 1) - 8 * (frame & 255)) & 2047
        core = np.broadcast_to((band >= 8) & (band < 24), shape) & ~is_one
        edge = np.broadcast_to(band < 32, shape) & ~is_one & ~core
        color = np.where(core, np.uint16(0xFFFF), np.where(edge, half, color))
        out = np.where(ink & lit, color, out)

    out = np.where(hint_ink(cx, cy), np.uint16(HINT_COLOR), out)
    return out.astype(np.uint16)


# ---------------------------------------------------------------- HDL block

def table(name: str, values, width: int, digits: int) -> str:
    lines = [f"    function automatic logic [{width - 1}:0] {name}(input logic [{max(1, (len(values) - 1).bit_length()) - 1}:0] index);",
             "        case (index)"]
    for i, value in enumerate(values):
        lines.append(f"            {i}: {name} = {width}'h{value:0{digits}X};")
    lines += [f"            default: {name} = '0;", "        endcase", "    endfunction"]
    return "\n".join(lines) + "\n"


def hdl_block(logo: np.ndarray) -> str:
    out = [BEGIN,
           "    // Do not edit by hand. Source: hdl/common/multitini_standby_logo.pbm.\n",
           f"    localparam logic [15:0] ART_GROUND = 16'h{GROUND:04X};\n",
           f"    localparam logic [15:0] ART_TRACE = 16'h{TRACE:04X};\n",
           f"    localparam logic [15:0] ART_PAD = 16'h{PAD:04X};\n",
           f"    localparam logic [15:0] ART_SHADOW = 16'h{SHADOW_COLOR:04X};\n",
           f"    localparam logic [15:0] ART_HINT = 16'h{HINT_COLOR:04X};\n",
           f"    localparam logic [15:0] ART_GOLD = 16'h{GOLD:04X};\n",
           f"    localparam logic [15:0] ART_GOLD_HALF = 16'h{GOLD_HALF:04X};\n",
           table("art_hue", HUE, 16, 4), table("art_hue_half", HUE_HALF, 16, 4),
           table("art_tail_h", TAIL_H, 16, 4), table("art_tail_v", TAIL_V, 16, 4),
           table("art_row_off", ROW_OFF, 9, 3), table("art_col_off", COL_OFF, 8, 2),
           f"    localparam logic [31:0] ART_ROW_HAS = 32'h{sum(b << i for i, b in enumerate(ROW_HAS)):08X};\n",
           f"    localparam logic [31:0] ART_COL_HAS = 32'h{sum(b << i for i, b in enumerate(COL_HAS)):08X};\n",
           "    function automatic logic [6:0] art_hint_character(input logic [5:0] index);\n",
           "        case (index)\n"]
    for i, ch in enumerate(HINT_TEXT):
        if ch != " ":
            out.append(f"            {i}: art_hint_character = 7'h{ord(ch):02X};\n")
    out += ["            default: art_hint_character = 7'h20;\n", "        endcase\n", "    endfunction\n",
            "    function automatic logic [34:0] art_glyph(input logic [6:0] character);\n",
            "        case (character)\n"]
    for ch in sorted(GLYPHS):
        out.append(f"            7'h{ord(ch):02X}: art_glyph = 35'h{glyph_word(ch):09X};\n")
    out += ["            default: art_glyph = 35'd0;\n", "        endcase\n", "    endfunction\n",
            "    // Logo bitmap: 21 words per row, bit 0 of each word is its leftmost column.\n",
            "    (* rom_style = \"block\" *) logic [31:0] art_logo [0:4095];\n",
            "    initial begin\n",
            "        for (int i = 0; i < 4096; i++) art_logo[i] = 32'd0;\n"]
    for address, word in enumerate(rom_words(logo)):
        if word:
            out.append(f"        art_logo[{address}] = 32'h{word:08X};\n")
    out += ["    end\n", END]
    return "".join(out)


def split_hdl(text: str):
    start, stop = text.index(BEGIN), text.index(END) + len(END)
    return text[:start], text[start:stop], text[stop:]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--write-hdl", action="store_true")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--preview", type=Path)
    parser.add_argument("--mode", type=int, default=0, choices=range(len(MODES)))
    parser.add_argument("--frame", type=int, default=1)
    parser.add_argument("--no-logo", action="store_true", help="Model a machine image, which carries no logo")
    parser.add_argument("--expected", type=Path, help="Directory for per-mode $readmemh frames")
    args = parser.parse_args()
    logo = load_logo()
    block = hdl_block(logo)
    if args.write_hdl:
        before, _, after = split_hdl(HDL.read_text(encoding="utf-8"))
        HDL.write_text(before + block + after, encoding="utf-8", newline="\n")
        print(f"wrote standby art tables to {HDL.relative_to(ROOT)}")
    if args.check:
        if split_hdl(HDL.read_text(encoding="utf-8"))[1] != block:
            raise SystemExit("standby art tables are stale: run scripts/standby_art.py --write-hdl")
        print("standby art tables are current")
    if args.preview:
        from PIL import Image
        width, height = MODES[args.mode]
        frame = render(width, height, args.frame, logo, not args.no_logo).astype(np.uint32)
        rgb = np.stack([(frame >> 11) << 3, ((frame >> 5) & 63) << 2, (frame & 31) << 3], axis=-1).astype(np.uint8)
        args.preview.parent.mkdir(parents=True, exist_ok=True)
        Image.fromarray(rgb, "RGB").save(args.preview)
        print(f"wrote {args.preview}")
    if args.expected:
        args.expected.mkdir(parents=True, exist_ok=True)
        for mode, (width, height) in enumerate(MODES):
            frame = render(width, height, args.frame, logo, not args.no_logo)
            path = args.expected / f"standby_mode{mode}.txt"
            path.write_text("\n".join(f"{v:04x}" for v in frame.reshape(-1)) + "\n", encoding="ascii")
        print(f"wrote {len(MODES)} expected frames (frame {args.frame}) to {args.expected}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
