"""Generate the Shikishaa PWA icon set as PNGs with no external libraries."""
import struct, zlib, math

def px(w, h, fn):
    rows = []
    for y in range(h):
        row = bytearray(b'\x00')
        for x in range(w):
            row += bytes(fn(x, y))
        rows.append(bytes(row))
    return b''.join(rows)

def png(w, h, fn):
    raw = px(w, h, fn)
    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9))
            + chunk(b'IEND', b''))

BG = (7, 10, 18)
GREEN = (57, 255, 20)
PURPLE = (176, 38, 255)
CYAN = (0, 229, 255)

def mix(a, b, t):
    t = max(0.0, min(1.0, t))
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

def over(dst, src, a):
    return tuple(int(dst[i] * (1 - a) + src[i] * a) for i in range(3))

def rounded_alpha(x, y, w, h, r):
    """1 inside a rounded rect, 0 outside, soft edge."""
    cx = min(max(x + 0.5, r), w - r)
    cy = min(max(y + 0.5, r), h - r)
    d = math.hypot(x + 0.5 - cx, y + 0.5 - cy)
    return max(0.0, min(1.0, r - d + 0.5))

def bars(x, y, S, safe):
    """The mark: four equaliser bars climbing, one purple, plus a cyan cap."""
    s = S / 512.0
    cx, cy = S / 2.0, S / 2.0
    col = (BG[0], BG[1], BG[2])
    alpha = 0.0
    widths = 30 * s
    gap = 26 * s
    heights = [96, 150, 204, 128]
    cols = [GREEN, GREEN, PURPLE, CYAN]
    total = 4 * widths + 3 * gap
    left = cx - total / 2
    base = cy + 110 * s
    for i, (hh, cc) in enumerate(zip(heights, cols)):
        bx = left + i * (widths + gap)
        bh = hh * s
        rr = widths / 2
        ax = max(bx, min(x + 0.5, bx + widths))
        ay = max(base - bh + rr, min(y + 0.5, base - rr))
        d = math.hypot(x + 0.5 - ax, y + 0.5 - (ay if (base - bh + rr) <= y + 0.5 <= (base - rr) else (base - bh + rr if y + 0.5 < base - bh + rr else base - rr)))
        # rounded bar: capsule
        top, bot = base - bh, base
        yy = min(max(y + 0.5, top + rr), bot - rr)
        dd = math.hypot(x + 0.5 - (bx + rr), y + 0.5 - yy) if (y + 0.5 < top + rr or y + 0.5 > bot - rr) else 0
        if (bx <= x + 0.5 <= bx + widths and top <= y + 0.5 <= bot):
            a = max(0.0, min(1.0, rr - dd + 0.5))
            if a > alpha:
                col = cc
                alpha = a
    return col, alpha

def make(S, maskable=False, opaque=False):
    def fn(x, y):
        if opaque:
            base_a = 1.0
        elif maskable:
            base_a = 1.0
        else:
            r = S * 0.22
            base_a = rounded_alpha(x, y, S, S, r)
        if base_a <= 0:
            return (0, 0, 0, 0)
        c = BG
        # subtle diagonal sheen
        t = (x / S) * 0.35 + (y / S) * 0.25
        c = mix(c, (16, 22, 40), t)
        if not maskable:
            # neon rim
            r = S * 0.22
            edge = abs(rounded_alpha(x, y, S, S, r) - 1.0)
            if edge < 0.02:
                c = over(c, GREEN, 0.10)
        scale = 0.78 if maskable else 1.0
        bc, ba = bars(x * scale + S * (1 - scale) / 2, y * scale + S * (1 - scale) / 2, S * scale, maskable)
        if ba > 0:
            c = over(c, bc, ba)
        a = int(round(255 * base_a))
        return (c[0], c[1], c[2], a)
    return png(S, S, fn)

for name, S, kw in [
    ('icon-192.png', 192, {}),
    ('icon-512.png', 512, {}),
    ('icon-maskable-512.png', 512, {'maskable': True}),
    ('apple-touch-icon.png', 180, {'opaque': True}),
    ('favicon-64.png', 64, {}),
]:
    open(name, 'wb').write(make(S, **kw))
    print('wrote', name)
