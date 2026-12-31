#!/usr/bin/env python3
"""The photo wallpapers' art: the volume's EMOWALL2 files, generated
from the JPGs beside this tool.

The photo candidates cannot ride the volume's RLE format the machine's
own picture uses (`gen-wallpaper.py`'s render): a photograph's row
splits into runs one and two pixels long, so the same file weighs
several mebibytes and the shell's scratch cannot hold it. The photos
ride their own format instead — `EMOWALL2`: the header's magic, the
display mode's word (`(h << 32) | w`, the same verdict the v1 boot
check keeps), a word packing the decode's scale above the palette's
count, the palette's words (u32, `0x00RRGGBB`), then one palette
index per source pixel — the source at half the display's width and
height, the decode expanding each source pixel to a scale-by-scale
block. The indices are dithered against the palette at encode time
(a Bayer 8x8 ordered spread), so the quantization bands wash into
texture.

The conversion's road: Pillow when it is installed (resize, median-cut
quantize); otherwise the host's `sips` renders each JPG to a BMP the
tool parses itself, the palette a pure-Python median cut over the
sampled pixels. Both roads are deterministic: the same JPG yields the
same bytes.

Each source also gets a second pass — `<name>.thumb.rle` — for the
picker's 320x180 cells: a smaller EMOWALL2 with the same display mode
and palette count, a scale of 6 (a tenth of the full-size source, one
thumbnail pixel per sampled pixel), so the dialog paints it 1:1 from
the original instead of nearest-sampling the 960x540 source.

Regenerate after touching the sources or the tool (the metal build
embeds the files — `user.S` — and start.sh regenerates them when
missing or older than this tool):

    python3 gen-photo-wallpapers.py --width 1920 --height 1080
"""

import argparse
import os
import struct
import subprocess
import sys
import tempfile

MAGIC = b"EMOWALL2"
SCALE = 2
THUMB_SCALE = 6

# The Bayer 8x8 ordered-dither matrix, normalized to (-1, 1) — the
# threshold the per-channel spread multiplies.
BAYER = [
    [0, 32, 8, 40, 2, 34, 10, 42],
    [48, 16, 56, 24, 50, 18, 58, 26],
    [12, 44, 4, 36, 14, 46, 6, 38],
    [60, 28, 52, 20, 62, 30, 54, 22],
    [3, 35, 11, 43, 1, 33, 9, 41],
    [51, 19, 59, 27, 49, 17, 57, 25],
    [15, 47, 7, 39, 13, 45, 5, 37],
    [63, 31, 55, 23, 53, 21, 61, 29],
]

DITHER_SPREAD = 16  # half the per-channel swing the matrix scales


def load_with_pillow(path, sw, sh):
    from PIL import Image

    img = Image.open(path).convert("RGB").resize((sw, sh), Image.LANCZOS)
    return list(img.getdata())


def read_bmp(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:2] != b"BM":
        raise ValueError("not a BMP")
    off = struct.unpack_from("<I", data, 10)[0]
    w, h, planes, bpp = struct.unpack_from("<iiHH", data, 18)
    comp = struct.unpack_from("<I", data, 30)[0]
    if comp != 0 or bpp not in (24, 32):
        raise ValueError("unsupported BMP (compression %d, bpp %d)" %
                         (comp, bpp))
    top_down = h < 0
    h = abs(h)
    stride = ((bpp * w + 31) // 32) * 4
    step = stride if top_down else -stride
    start = off + (0 if top_down else stride * (h - 1))
    nch = bpp // 8
    px = []
    for y in range(h):
        row = start + y * step
        base = row
        for x in range(w):
            i = base + x * nch
            px.append((data[i + 2], data[i + 1], data[i]))
    return w, h, px


def load_with_sips(path, sw, sh):
    with tempfile.NamedTemporaryFile(suffix=".bmp", delete=False) as tmp:
        tmp_path = tmp.name
    try:
        subprocess.run(["sips", "-z", str(sh), str(sw), "-s", "format",
                        "bmp", path, "--out", tmp_path],
                       check=True, capture_output=True)
        w, h, px = read_bmp(tmp_path)
        if (w, h) != (sw, sh):
            raise ValueError("sips rendered %dx%d, wanted %dx%d" %
                             (w, h, sw, sh))
        return px
    finally:
        os.unlink(tmp_path)


def load_pixels(path, sw, sh):
    try:
        import PIL  # noqa: F401
    except ImportError:
        return load_with_sips(path, sw, sh)
    return load_with_pillow(path, sw, sh)


def median_cut(samples, want):
    """The palette's boxes: the widest channel's median split, until
    `want` boxes or nothing left to split; each box's average its ink."""
    boxes = [samples]
    while len(boxes) < want:
        best = None
        best_range = 0
        best_ch = 0
        for b in boxes:
            if len(b) < 2:
                continue
            for ch in range(3):
                vals = [p[ch] for p in b]
                r = max(vals) - min(vals)
                if r > best_range:
                    best_range = r
                    best = b
                    best_ch = ch
        if best is None or best_range == 0:
            break
        best.sort(key=lambda p: p[best_ch])
        mid = len(best) // 2
        boxes.remove(best)
        boxes.append(best[:mid])
        boxes.append(best[mid:])
    palette = []
    for b in boxes:
        if not b:
            continue
        n = len(b)
        palette.append((sum(p[0] for p in b) // n,
                        sum(p[1] for p in b) // n,
                        sum(p[2] for p in b) // n))
    return palette


def nearest_table(palette):
    """The perturbed pixel's palette index, keyed on the color with the
    low three bits of each channel dropped — the dither's noise walks
    inside that grain, so one entry serves a pixel and its neighbors
    and the search runs once per distinct key, not once per pixel."""
    table = {}

    def key_of(r, g, b):
        return ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3)

    def nearest(r, g, b):
        best = 0
        best_d = 1 << 30
        for i, (pr, pg, pb) in enumerate(palette):
            d = (r - pr) * (r - pr) + (g - pg) * (g - pg) + \
                (b - pb) * (b - pb)
            if d < best_d:
                best_d = d
                best = i
        return best

    def lookup(r, g, b):
        k = key_of(r, g, b)
        idx = table.get(k)
        if idx is None:
            idx = nearest((k >> 10) << 3, ((k >> 5) & 31) << 3,
                          (k & 31) << 3)
            table[k] = idx
        return idx

    return lookup


def encode(pixels, sw, sh, want):
    palette = median_cut(pixels[::4], want)
    lookup = nearest_table(palette)
    body = bytearray(sw * sh)
    at = 0
    for y in range(sh):
        brow = BAYER[y & 7]
        for x in range(sw):
            r, g, b = pixels[at]
            d = (brow[x & 7] / 64.0 - 0.5) * (DITHER_SPREAD * 2)
            body[at] = lookup(clamp8(r + d), clamp8(g + d), clamp8(b + d))
            at += 1
    return palette, bytes(body)


def clamp8(v):
    if v < 0:
        return 0
    if v > 255:
        return 255
    return int(v)


def write_file(path, w, h, palette, body, scale=SCALE):
    with open(path, "wb") as f:
        f.write(MAGIC)
        f.write(struct.pack("<Q", (h << 32) | w))
        f.write(struct.pack("<Q", (scale << 32) | len(palette)))
        for (r, g, b) in palette:
            f.write(struct.pack("<I", (r << 16) | (g << 8) | b))
        f.write(body)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--width", type=int, default=1920,
                    help="the display's width (default: 1920)")
    ap.add_argument("--height", type=int, default=1080,
                    help="the display's height (default: 1080)")
    ap.add_argument("--colors", type=int, default=256,
                    help="the palette's bound (default: 256)")
    ap.add_argument("--dir", default=here,
                    help="the sources' and outputs' directory")
    args = ap.parse_args()

    if args.width % SCALE != 0 or args.height % SCALE != 0:
        sys.exit("the mode's width and height must divide by %d" % SCALE)
    if args.width % THUMB_SCALE != 0 or args.height % THUMB_SCALE != 0:
        sys.exit("the mode's width and height must divide by %d" % THUMB_SCALE)
    sw = args.width // SCALE
    sh = args.height // SCALE
    tsw = args.width // THUMB_SCALE
    tsh = args.height // THUMB_SCALE

    sources = sorted(name for name in os.listdir(args.dir)
                     if name.lower().endswith(".jpg"))
    if not sources:
        sys.exit("no .jpg sources in %s" % args.dir)
    for name in sources:
        src = os.path.join(args.dir, name)
        stem = os.path.splitext(name)[0]
        out = os.path.join(args.dir, stem + ".rle")
        pixels = load_pixels(src, sw, sh)
        palette, body = encode(pixels, sw, sh, args.colors)
        write_file(out, args.width, args.height, palette, body)
        size = 24 + 4 * len(palette) + len(body)
        print("wallpapers/%s %dx%d scale %d: %d colors, %d bytes" %
              (os.path.basename(out), args.width, args.height, SCALE,
               len(palette), size))
        thumb = os.path.join(args.dir, stem + ".thumb.rle")
        tpixels = load_pixels(src, tsw, tsh)
        tpalette, tbody = encode(tpixels, tsw, tsh, args.colors)
        write_file(thumb, args.width, args.height, tpalette, tbody,
                   THUMB_SCALE)
        tsize = 24 + 4 * len(tpalette) + len(tbody)
        print("wallpapers/%s %dx%d scale %d: %d colors, %d bytes" %
              (os.path.basename(thumb), tsw, tsh, THUMB_SCALE,
               len(tpalette), tsize))


if __name__ == "__main__":
    main()
