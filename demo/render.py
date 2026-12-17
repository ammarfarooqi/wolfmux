#!/usr/bin/env python3
"""render.py: turn an asciicast v2 file into PNG frames (pyte + Pillow), a text dump of every
distinct screen (for the leak check), and a frame list for ffmpeg.

    render.py DEMO.cast OUTDIR [FPS]

OUTDIR gets frames/f00000.png ..., frames.txt (ffmpeg concat list) and screens.txt (the text of
every distinct screen). Needs: pip install pyte pillow. No other tool.
"""
import hashlib, json, os, sys

import pyte
from PIL import Image, ImageDraw, ImageFont

BG, FG = (13, 17, 23), (230, 237, 243)
PAL = {"black": (72, 79, 88), "red": (255, 123, 114), "green": (63, 185, 80), "brown": (210, 153, 34),
       "blue": (88, 166, 255), "magenta": (188, 140, 255), "cyan": (57, 197, 207), "white": (230, 237, 243),
       "default": None}
FONTS = ["/System/Library/Fonts/Menlo.ttc", "/System/Library/Fonts/Monaco.ttf",
         "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"]
BOLDS = ["/System/Library/Fonts/Menlo.ttc", None, "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"]


def load(size):
    for path, bold in zip(FONTS, BOLDS):
        if os.path.exists(path):
            idx_r, idx_b = (0, 1) if path.endswith(".ttc") else (0, 0)
            reg = ImageFont.truetype(path, size, index=idx_r)
            bp = bold if bold and os.path.exists(bold) else path
            return reg, ImageFont.truetype(bp, size, index=idx_b if bp.endswith(".ttc") else 0)
    sys.exit("render.py: no monospace font found")


def colour(name, default):
    if name in PAL:
        return PAL[name] or default
    if len(name) == 6:
        try:
            return tuple(int(name[i:i + 2], 16) for i in (0, 2, 4))
        except ValueError:
            pass
    return default


def main():
    cast, outdir = sys.argv[1], sys.argv[2]
    fps = int(sys.argv[3]) if len(sys.argv) > 3 else 10
    os.makedirs(os.path.join(outdir, "frames"), exist_ok=True)
    lines = [json.loads(l) for l in open(cast)]
    head, events = lines[0], [e for e in lines[1:] if e[1] == "o"]
    cols, rows = head["width"], head["height"]
    # waiting time cut: a silence longer than CUT seconds is shortened to 1 s, and the frames of
    # that second say so on screen. Output is never reordered or changed.
    CUT = 4.0
    cuts, shift, prev = [], 0.0, 0.0
    adj = []
    for e in events:
        gap = e[0] - prev
        if gap > CUT:
            cuts.append((e[0] - shift - gap + 0.0 + 0.0, gap))  # start in adjusted time computed below
            shift += gap - 1.0
        prev = e[0]
        adj.append([e[0] - shift, e[1], e[2]])
    events = adj
    cutwin = []
    shift, prev = 0.0, 0.0
    for e0 in [x[0] for x in lines[1:] if x[1] == "o"]:
        gap = e0 - prev
        if gap > CUT:
            cutwin.append((e0 - shift - 1.0, e0 - shift, gap))
            shift += gap - 1.0
        prev = e0
    card = [l for l in os.environ.get("DEMO_CARD", "").split("|") if l]
    reg, bold = load(15)
    cw = int(round(reg.getlength("M")))
    ch = 21
    pad = 24
    W, H = cols * cw + 2 * pad, rows * ch + 2 * pad
    W, H = W - W % 2, H - H % 2
    screen = pyte.Screen(cols, rows)
    stream = pyte.Stream(screen)
    duration = events[-1][0] + 1.0 if events else 1.0
    n = int(duration * fps) + 1
    cache, seen, ei = {}, {}, 0
    texts = open(os.path.join(outdir, "screens.txt"), "w")
    flist = open(os.path.join(outdir, "frames.txt"), "w")
    # the title card: DEMO_CARD="line|line|...", 5 s
    if card:
        img = Image.new("RGB", (W, H), BG)
        d = ImageDraw.Draw(img)
        y = H // 2 - len(card) * 16
        for i, line in enumerate(card):
            f = bold if i == 0 else reg
            d.text(((W - f.getlength(line)) // 2, y), line, font=f, fill=FG if i else (88, 166, 255))
            y += 34
        img.save(os.path.join(outdir, "frames", "card.png"))
        flist.write("file 'frames/card.png'\nduration 5\n")
        texts.write("--- card\n%s\n" % "\n".join(card))
    for k in range(n):
        t = k / fps
        while ei < len(events) and events[ei][0] <= t:
            stream.feed(events[ei][2])
            ei += 1
        text = "\n".join(screen.display)
        cutnow = [w for w in cutwin if w[0] <= t < w[1]]
        if cutnow:
            text = text + "\n[waiting time cut: %d s]" % round(cutnow[0][2])
        key = hashlib.md5((text + repr([[(c.fg, c.bg, c.bold, c.reverse) for c in (screen.buffer[y][x] for x in range(cols))]
                                          for y in range(rows)])).encode()).hexdigest()
        if key not in cache:
            img = Image.new("RGB", (W, H), BG)
            d = ImageDraw.Draw(img)
            for y in range(rows):
                for x in range(cols):
                    c = screen.buffer[y][x]
                    fg, bg = colour(c.fg, FG), colour(c.bg, BG)
                    if c.reverse:
                        fg, bg = bg, fg
                    px, py = pad + x * cw, pad + y * ch
                    if bg != BG:
                        d.rectangle([px, py, px + cw, py + ch], fill=bg)
                    if c.data.strip():
                        d.text((px, py), c.data, font=bold if c.bold else reg, fill=fg)
            if cutnow:
                msg = "... waiting time cut (%d s) ..." % round(cutnow[0][2])
                d.rectangle([pad, H - pad - 4, W - pad, H - 2], fill=(110, 60, 0))
                d.text((pad + 8, H - pad - 2), msg, font=bold, fill=(255, 255, 255))
            name = "f%05d.png" % len(cache)
            img.save(os.path.join(outdir, "frames", name))
            cache[key] = name
            texts.write("--- t=%.1fs\n%s\n" % (t, text.rstrip()))
        flist.write("file 'frames/%s'\nduration %.4f\n" % (cache[key], 1.0 / fps))
    flist.write("file 'frames/%s'\n" % cache[key])
    flist.close()
    texts.close()
    print("rendered %d samples, %d distinct frames, %dx%d, %.1f s" % (n, len(cache), W, H, duration))


if __name__ == "__main__":
    main()
