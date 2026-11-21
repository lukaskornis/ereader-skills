"""Generates the Shelf icon set (style B: fine line 1.25 with small solid accents).

Run: python3 build_icons.py <out_dir>. Writes shelf.<name>.svg plus white, slightly heavier .on variants.
Only path/circle/rect/line elements with plain stroke/fill attributes, so NanoSVG and lunasvg both draw them.
"""
import math
import sys

STROKE = 1.25
STROKE_ON = 1.5
INK = "#000000"
INK_ON = "#ffffff"
ON_VARIANTS = ["apps", "books", "grid-dots", "layout-grid", "list"]


def f(v):
    s = f"{v:.2f}".rstrip("0").rstrip(".")
    return "0" if s == "-0" else s


def arc(cx, cy, r, a0, a1):
    """Arc from angle a0 to a1 (degrees, 0 = straight up, clockwise positive)."""
    p0 = (cx + r * math.sin(math.radians(a0)), cy - r * math.cos(math.radians(a0)))
    p1 = (cx + r * math.sin(math.radians(a1)), cy - r * math.cos(math.radians(a1)))
    large = 1 if abs(a1 - a0) > 180 else 0
    sweep = 1 if a1 > a0 else 0
    return f'<path d="M{f(p0[0])} {f(p0[1])}A{f(r)} {f(r)} 0 {large} {sweep} {f(p1[0])} {f(p1[1])}"/>'


def star4(cx, cy, r, waist=0.28):
    """Solid four-point sparkle."""
    w = r * waist
    pts = [(cx, cy - r), (cx + w, cy - w), (cx + r, cy), (cx + w, cy + w),
           (cx, cy + r), (cx - w, cy + w), (cx - r, cy), (cx - w, cy - w)]
    d = "M" + "L".join(f"{f(x)} {f(y)}" for x, y in pts) + "Z"
    return f'<path d="{d}" fill="{{ink}}" stroke="none"/>'


def dot(cx, cy, r):
    return f'<circle cx="{f(cx)}" cy="{f(cy)}" r="{f(r)}" fill="{{ink}}" stroke="none"/>'


def solid(d):
    return f'<path d="{d}" fill="{{ink}}" stroke="none"/>'


def battery(level=None, charging=False):
    parts = ['<rect x="2.75" y="7" width="16.5" height="10" rx="2.25"/>',
             solid("M20.5 10h.25a1 1 0 0 1 1 1v2a1 1 0 0 1 -1 1h-.25z")]
    for i in range(level or 0):
        x = 4.75 + i * 3.25
        parts.append(f'<rect x="{f(x)}" y="9" width="2.5" height="6" rx=".6" fill="{{ink}}" stroke="none"/>')
    if charging:
        parts.append(solid("M12.6 8.4L7.9 12.7h3.2l-1.7 2.9l4.7 -4.3h-3.2z"))
    return parts


def wifi(off=False):
    cx, cy = 12, 19
    parts = [dot(cx, cy, 1.5)]
    if not off:
        for r in (4, 7.5, 11):
            parts.append(arc(cx, cy, r, -45, 45))
        return parts
    parts.append(arc(cx, cy, 4, -45, 45))
    parts.append(arc(cx, cy, 7.5, -45, -12))
    parts.append(arc(cx, cy, 7.5, 12, 45))
    parts.append(arc(cx, cy, 11, -45, -26))
    parts.append(arc(cx, cy, 11, -7, 45))
    parts.append('<path d="M3.5 3.5l17 17"/>')
    return parts


def sun():
    parts = ['<circle cx="12" cy="12" r="3.75"/>', dot(12, 12, 1.25)]
    for i in range(8):
        a = math.radians(i * 45)
        r0, r1 = (6.25, 9.25) if i % 2 == 0 else (6.25, 8)
        parts.append(f'<path d="M{f(12 + r0 * math.sin(a))} {f(12 - r0 * math.cos(a))}'
                     f'L{f(12 + r1 * math.sin(a))} {f(12 - r1 * math.cos(a))}"/>')
    return parts


def history():
    parts = ['<path d="M3.55 11a8.5 8.5 0 1 1 .55 4.2"/>',
             '<path d="M3.6 18.6v-3.6h3.6"/>',
             '<path d="M12 7.5v4.5l2.75 2.75"/>',
             dot(12, 12, 1)]
    for a in (0, 90, 180):
        r = math.radians(a)
        parts.append(f'<path d="M{f(12 + 6.75 * math.sin(r))} {f(12 - 6.75 * math.cos(r))}'
                     f'L{f(12 + 7.6 * math.sin(r))} {f(12 - 7.6 * math.cos(r))}"/>')
    return parts


def gear():
    """Eight rounded teeth; built from polar points so every tooth is identical."""
    teeth, r_out, r_in = 8, 9.25, 7
    d = []
    step = 360 / teeth
    for i in range(teeth):
        base = i * step
        for ang, r in ((base - step * 0.27, r_in), (base - step * 0.12, r_out),
                       (base + step * 0.12, r_out), (base + step * 0.27, r_in)):
            a = math.radians(ang)
            d.append((12 + r * math.sin(a), 12 - r * math.cos(a)))
    path = "M" + f"{f(d[0][0])} {f(d[0][1])}"
    for i in range(1, len(d)):
        x, y = d[i]
        if i % 4 == 0:  # valley between teeth follows the inner circle
            path += f"A{f(r_in)} {f(r_in)} 0 0 1 {f(x)} {f(y)}"
        elif i % 4 == 2:  # tooth top follows the outer circle
            path += f"A{f(r_out)} {f(r_out)} 0 0 1 {f(x)} {f(y)}"
        else:
            path += f"L{f(x)} {f(y)}"
    x, y = d[0]
    path += f"A{f(r_in)} {f(r_in)} 0 0 1 {f(x)} {f(y)}Z"
    return [f'<path d="{path}"/>', '<circle cx="12" cy="12" r="3"/>', dot(12, 12, 1)]


ICONS = {
    "apps": ['<rect x="4" y="4" width="6.5" height="6.5" rx="1.5"/>',
             '<rect x="4" y="13.5" width="6.5" height="6.5" rx="1.5"/>',
             '<rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.5"/>',
             '<path d="M16.75 4v6.5M13.5 7.25h6.5"/>'],
    "battery": battery(0),
    "battery-1": battery(1),
    "battery-2": battery(2),
    "battery-3": battery(3),
    "battery-4": battery(4),
    "battery-charging": battery(0, charging=True),
    "bomb": ['<circle cx="10" cy="14" r="7"/>',
             '<path d="M6.4 13.4a3.8 3.8 0 0 1 3 -3"/>',
             '<rect x="13.4" y="7.3" width="3.6" height="2.6" rx=".6" fill="{ink}" stroke="none" transform="rotate(45 15.2 8.6)"/>',
             '<path d="M16.6 7.2c.9 -.9 .9 -2.2 2.1 -2.9"/>',
             star4(20.2, 3.6, 2)],
    "book-download": ['<path d="M12 20h-6a2 2 0 0 1 -2 -2v-12a2 2 0 0 1 2 -2h12v5.5"/>',
                      '<path d="M12.5 16.5h-6.5a2 2 0 0 0 -2 2"/>',
                      solid("M8 4h3v5l-1.5 -1.1l-1.5 1.1z"),
                      '<path d="M15 19l3 3l3 -3M18 22v-8.5"/>'],
    "books": ['<rect x="4.5" y="4" width="4.5" height="16" rx="1"/>',
              '<rect x="9" y="4" width="4.5" height="16" rx="1"/>',
              f'<rect x="4.5" y="7" width="4.5" height="1.5" fill="{{ink}}" stroke="none"/>',
              f'<rect x="9" y="15.5" width="4.5" height="1.5" fill="{{ink}}" stroke="none"/>',
              '<rect x="15.6" y="4.3" width="4.5" height="15.6" rx="1" transform="rotate(-14 17.85 12.1)"/>',
              '<path d="M15.6 8.9l3.8 -.95M17.5 16.5l3.8 -.95"/>'],
    "check": ['<path d="M5 12.5l4.5 4.5l9.5 -10"/>'],
    "chevron-right": ['<path d="M9.5 6l6 6l-6 6"/>'],
    "claude": ['<path d="M18 4.5a3 3 0 0 1 3 3v7.5a3 3 0 0 1 -3 3h-5l-4.5 3v-3h-2.5a3 3 0 0 1 -3 -3v-7.5a3 3 0 0 1 3 -3z"/>',
               dot(9.25, 9.75, 1.05), dot(14.75, 9.75, 1.05),
               '<path d="M9.25 13.25a3.9 3.9 0 0 0 5.5 0"/>'],
    "folder": ['<path d="M3.5 17.5v-11a2 2 0 0 1 2 -2h3.6l2.4 2.5h7a2 2 0 0 1 2 2v8.5a2 2 0 0 1 -2 2h-13a2 2 0 0 1 -2 -2z"/>',
               '<path d="M3.5 10h17"/>'],
    "grid-dots": [dot(x, y, 1.5) for y in (5, 12, 19) for x in (5, 12, 19)],
    "history": history(),
    "layout-grid": ['<rect x="4" y="4" width="6.5" height="6.5" rx="1.5"/>',
                    '<rect x="13.5" y="4" width="6.5" height="6.5" rx="1.5"/>',
                    '<rect x="4" y="13.5" width="6.5" height="6.5" rx="1.5"/>',
                    '<rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.5"/>'],
    "leaf": ['<path d="M5 21c.5 -4.5 2.5 -8 7 -10"/>',
             '<path d="M9 18c6.2 0 10.5 -3.3 11 -12v-2h-4c-9 0 -12 4 -12 9c0 1 0 3 2 5h3z"/>'],
    "list": ['<path d="M9 6h11M9 12h11M9 18h11"/>', dot(5, 6, 1.25), dot(5, 12, 1.25), dot(5, 18, 1.25)],
    "moon": ['<path d="M12 3.5a6.5 6.5 0 0 0 8.5 8.5a8.6 8.6 0 1 1 -8.5 -8.5z"/>',
             star4(18, 4.5, 2.1), star4(21, 8.5, 1.2)],
    "refresh": ['<path d="M19.5 11a7.8 7.8 0 0 0 -14.9 -2"/>',
                '<path d="M4.2 4.75v4.25h4.25"/>',
                '<path d="M4.5 13a7.8 7.8 0 0 0 14.9 2"/>',
                '<path d="M19.8 19.25v-4.25h-4.25"/>'],
    "search": ['<circle cx="10.5" cy="10.5" r="6.5"/>',
               '<path d="M7.4 9.2a3.4 3.4 0 0 1 2.1 -2"/>',
               '<path d="M15.2 15.2l1.3 1.3"/>',
               '<path d="M17 17l3.5 3.5" stroke-width="2.5"/>'],
    "settings": gear(),
    "sparkles": ['<path d="M9 19a6.5 6.5 0 0 1 6.5 -6.5a6.5 6.5 0 0 1 -6.5 -6.5a6.5 6.5 0 0 1 -6.5 6.5a6.5 6.5 0 0 1 6.5 6.5z"/>',
                 star4(18, 18.5, 2.6), star4(18, 5.5, 2.6)],
    "sun": sun(),
    "temperature": ['<path d="M10 13.6a4 4 0 1 0 4 0v-8.6a2 2 0 0 0 -4 0z"/>',
                    dot(12, 17, 1.8), '<path d="M12 16v-6.5"/>',
                    '<path d="M16.5 6h1.5M16.5 9h1.5M16.5 12h1.5"/>'],
    "typography": ['<path d="M3.5 20h4M13.5 20h7M7 15h7"/>',
                   '<path d="M10.2 6.3l5.8 13.7"/>',
                   '<path d="M5.5 20l6 -16h1.75l6.75 16"/>'],
    "wifi": wifi(),
    "wifi-off": wifi(off=True),
    "wordsearch": ['<rect x="1.5" y="9" width="21" height="6" rx="3" transform="rotate(45 12 12)"/>']
                  + [dot(x, y, 1.25) for y in (6, 12, 18) for x in (6, 12, 18)],
    "x": ['<path d="M18 6l-12 12M6 6l12 12"/>'],
}


def svg(name, on=False):
    ink = INK_ON if on else INK
    width = STROKE_ON if on else STROKE
    body = "\n".join("  " + p.replace("{ink}", ink) for p in ICONS[name])
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" '
            f'stroke="{ink}" stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round">\n{body}\n</svg>\n')


def main(out):
    for name in ICONS:
        with open(f"{out}/shelf.{name}.svg", "w") as fh:
            fh.write(svg(name))
    for name in ON_VARIANTS:
        with open(f"{out}/shelf.{name}.on.svg", "w") as fh:
            fh.write(svg(name, on=True))


if __name__ == "__main__":
    main(sys.argv[1])
