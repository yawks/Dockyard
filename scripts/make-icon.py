#!/usr/bin/env python3
# Draws Resources/AppIcon.icns. Needs: pip3 install cairocffi pillow
#   python3 scripts/make-icon.py && ./scripts/build-app.sh --install
"""Dockyard app icon: a glass bar holding two app tiles and a widget card with a
green contribution grid, on a deep blue squircle. Drawn at 1024 px with cairo."""
import math
import sys
import cairocffi as cairo

S = 1024


def squircle(ctx, x, y, w, h, r):
    """Apple-like continuous corner (approximated with a superellipse-ish curve)."""
    k = 0.62  # how far the curve's handles reach; > 0.5523 gives a softer, squircle-like corner
    ctx.new_sub_path()
    ctx.move_to(x + r, y)
    ctx.line_to(x + w - r, y)
    ctx.curve_to(x + w - r * (1 - k), y, x + w, y + r * (1 - k), x + w, y + r)
    ctx.line_to(x + w, y + h - r)
    ctx.curve_to(x + w, y + h - r * (1 - k), x + w - r * (1 - k), y + h, x + w - r, y + h)
    ctx.line_to(x + r, y + h)
    ctx.curve_to(x + r * (1 - k), y + h, x, y + h - r * (1 - k), x, y + h - r)
    ctx.line_to(x, y + r)
    ctx.curve_to(x, y + r * (1 - k), x + r * (1 - k), y, x + r, y)
    ctx.close_path()


def rrect(ctx, x, y, w, h, r):
    squircle(ctx, x, y, w, h, r)


def lin(x0, y0, x1, y1, stops):
    g = cairo.LinearGradient(x0, y0, x1, y1)
    for off, c in stops:
        g.add_color_stop_rgba(off, *c)
    return g


def hexc(h, a=1.0):
    h = h.lstrip('#')
    return (int(h[0:2], 16) / 255, int(h[2:4], 16) / 255, int(h[4:6], 16) / 255, a)


def draw(path):
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S)
    ctx = cairo.Context(surf)
    ctx.set_antialias(cairo.ANTIALIAS_BEST)

    # Body: macOS icon grid, 824 px squircle centred with a little room for the shadow.
    bx, by, bw, bh, br = 100, 92, 824, 824, 186

    # Drop shadow under the body.
    for i, a in enumerate([0.05, 0.05, 0.06, 0.07]):
        o = 18 - i * 4
        rrect(ctx, bx - o / 2, by + 10 + o / 3, bw + o, bh + o / 2, br + o / 2)
        ctx.set_source_rgba(0, 0, 0, a)
        ctx.fill()

    rrect(ctx, bx, by, bw, bh, br)
    ctx.set_source(lin(0, by, 0, by + bh, [(0, hexc('#2B3A5C')), (0.55, hexc('#16203A')), (1, hexc('#0B1020'))]))
    ctx.fill_preserve()
    ctx.save()
    ctx.clip()
    # A soft dawn glow behind the bar, like light on water.
    g = cairo.RadialGradient(S / 2, 640, 20, S / 2, 640, 470)
    g.add_color_stop_rgba(0, 0.32, 0.55, 1.0, 0.36)
    g.add_color_stop_rgba(1, 0.32, 0.55, 1.0, 0.0)
    ctx.set_source(g)
    ctx.paint()
    # Calm water lines under the bar.
    for i, yy in enumerate([770, 812, 850]):
        ctx.set_source_rgba(0.55, 0.72, 1.0, 0.10 - i * 0.025)
        ctx.set_line_width(10 - i * 2)
        ctx.set_line_cap(cairo.LINE_CAP_ROUND)
        ctx.move_to(260 + i * 50, yy)
        ctx.line_to(764 - i * 50, yy)
        ctx.stroke()
    ctx.restore()

    # Inner top highlight of the body.
    rrect(ctx, bx + 3, by + 3, bw - 6, bh - 6, br - 3)
    ctx.set_source(lin(0, by, 0, by + 260, [(0, (1, 1, 1, 0.16)), (1, (1, 1, 1, 0.0))]))
    ctx.set_line_width(6)
    ctx.stroke()

    # The bar: dark glass.
    X, Y, W, H, R = 168, 470, 688, 232, 70
    for i in range(6):  # its shadow
        o = 6 + i * 6
        rrect(ctx, X - o / 2, Y + 14 + i * 2, W + o, H + o / 2, R + o / 2)
        ctx.set_source_rgba(0, 0, 0, 0.05)
        ctx.fill()
    rrect(ctx, X, Y, W, H, R)
    ctx.set_source(lin(0, Y, 0, Y + H, [(0, hexc('#2A3042', 0.96)), (1, hexc('#151925', 0.96))]))
    ctx.fill_preserve()
    ctx.set_source_rgba(1, 1, 1, 0.14)
    ctx.set_line_width(3)
    ctx.stroke()

    pad = 34
    t = H - 2 * pad          # tile size
    ty = Y + pad

    # Two app tiles.
    apps = [('#4FA3FF', '#1D5FE0'), ('#FFB547', '#F0701E')]
    x = X + pad
    for top, bottom in apps:
        rrect(ctx, x, ty, t, t, 40)
        ctx.set_source(lin(0, ty, 0, ty + t, [(0, hexc(top)), (1, hexc(bottom))]))
        ctx.fill_preserve()
        ctx.set_source_rgba(1, 1, 1, 0.22)
        ctx.set_line_width(2.5)
        ctx.stroke()
        # A simple glyph: a white rounded square outline (generic app), different per tile.
        cx, cy = x + t / 2, ty + t / 2
        ctx.set_source_rgba(1, 1, 1, 0.95)
        if top == '#4FA3FF':
            ctx.arc(cx, cy, t * 0.2, 0, 2 * math.pi)
            ctx.set_line_width(13)
            ctx.stroke()
        else:
            for k in range(3):
                ctx.rectangle(cx - t * 0.2 + k * t * 0.15, cy + t * 0.18 - (k + 1) * t * 0.11, t * 0.1, (k + 1) * t * 0.11)
            ctx.fill()
        # Running dot.
        ctx.arc(cx, Y + H - 14, 5, 0, 2 * math.pi)
        ctx.set_source_rgba(1, 1, 1, 0.75)
        ctx.fill()
        x += t + 22

    # Divider.
    dx = x + 6
    ctx.set_source_rgba(1, 1, 1, 0.22)
    ctx.set_line_width(3)
    ctx.set_line_cap(cairo.LINE_CAP_ROUND)
    ctx.move_to(dx, ty + 18)
    ctx.line_to(dx, ty + t - 18)
    ctx.stroke()

    # The widget card with a contribution grid.
    cx0 = dx + 26
    cw = X + W - pad - cx0
    rrect(ctx, cx0, ty, cw, t, 36)
    ctx.set_source(lin(0, ty, 0, ty + t, [(0, hexc('#3A4154')), (1, hexc('#262B3A'))]))
    ctx.fill_preserve()
    ctx.set_source_rgba(1, 1, 1, 0.1)
    ctx.set_line_width(2)
    ctx.stroke()

    greens = {0: (1, 1, 1, 0.10), 1: hexc('#1F5C35'), 2: hexc('#2A8A47'), 3: hexc('#39B85C'), 4: hexc('#5FE07E')}
    grid = [
        [0, 1, 2, 1, 3, 2],
        [1, 2, 0, 3, 2, 4],
        [2, 0, 3, 2, 4, 3],
        [0, 3, 2, 4, 3, 4],
    ]
    rows, cols = len(grid), len(grid[0])
    gpad = 22
    gap = 9
    cell = min((cw - 2 * gpad - gap * (cols - 1)) / cols, (t - 2 * gpad - gap * (rows - 1)) / rows)
    gw = cols * cell + (cols - 1) * gap
    gh = rows * cell + (rows - 1) * gap
    gx = cx0 + (cw - gw) / 2
    gy = ty + (t - gh) / 2
    for r in range(rows):
        for c in range(cols):
            lv = grid[r][c]
            px, py = gx + c * (cell + gap), gy + r * (cell + gap)
            if r == rows - 1 and c == cols - 1:  # today glows
                for i in range(5):
                    o = 3 + i * 3
                    rrect(ctx, px - o, py - o, cell + 2 * o, cell + 2 * o, cell * 0.3 + o)
                    ctx.set_source_rgba(0.37, 0.88, 0.5, 0.06)
                    ctx.fill()
            rrect(ctx, px, py, cell, cell, cell * 0.28)
            ctx.set_source_rgba(*greens[lv])
            ctx.fill()

    # Bar's glass sheen.
    rrect(ctx, X + 2, Y + 2, W - 4, H * 0.45, R - 2)
    ctx.set_source(lin(0, Y, 0, Y + H * 0.45, [(0, (1, 1, 1, 0.10)), (1, (1, 1, 1, 0.0))]))
    ctx.fill()

    # Three stars / lights above: a quiet night harbour.
    for (sx, sy, sr, a) in [(330, 300, 7, 0.55), (560, 250, 5, 0.4), (700, 330, 6, 0.5)]:
        g = cairo.RadialGradient(sx, sy, 0, sx, sy, sr * 4)
        g.add_color_stop_rgba(0, 1, 1, 1, a)
        g.add_color_stop_rgba(1, 1, 1, 1, 0)
        ctx.set_source(g)
        ctx.arc(sx, sy, sr * 4, 0, 2 * math.pi)
        ctx.fill()
        ctx.set_source_rgba(1, 1, 1, min(1, a + 0.35))
        ctx.arc(sx, sy, sr * 0.55, 0, 2 * math.pi)
        ctx.fill()

    surf.write_to_png(path)


if __name__ == '__main__':
    import os
    from PIL import Image
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
    png = os.path.join(root, 'build', 'AppIcon-1024.png')
    os.makedirs(os.path.dirname(png), exist_ok=True)
    draw(png)
    Image.open(png).convert('RGBA').save(os.path.join(root, 'Resources', 'AppIcon.icns'))
    print('Wrote Resources/AppIcon.icns')
