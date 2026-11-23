"""Mock generator matching the paper kit (glow/glow.koplugin/kit.lua): same grid, sizes and line weight.
A mock is a few calls on a Screen, in units of a 351 x 468 screen (Aura One / 4):

    from paperkit_mock import Screen, render
    s = Screen("Glow")
    s.stepper(194, 0.25, "25")
    s.toggle_row(334, "Follow the room", True)
    render([s], "glow/mock.svg", png="/tmp/m.png")   # png at 900 px for one cheap look

Change only numbers and calls between review rounds; never hand-edit the SVG.
"""
import subprocess

# Kept equal to kit.lua: G, BUTTON, BAR_H, SHADOW, TOPBAR, SIZES, line weight 1.5.
G, BUTTON, BAR_H, SHADOW, TOPBAR, LINE = 12, 40, 24, 4, 46, 1.5
SIZES = {"title": 22, "subtitle": 16, "normal": 14, "small": 11}
W, H = 351, 468
PATTERNS = ["blank", "dots", "hatch", "solid"]
DEFS = f"""<defs>
<pattern id="dots" width="{3*LINE}" height="{3*LINE}" patternUnits="userSpaceOnUse"><rect width="{3*LINE}" height="{3*LINE}" fill="#fff"/><rect x="{LINE}" y="{LINE}" width="{LINE}" height="{LINE}" fill="#000"/></pattern>
<pattern id="hatch" width="{2.5*LINE}" height="{2.5*LINE}" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><rect width="{2.5*LINE}" height="{2.5*LINE}" fill="#fff"/><rect width="{LINE}" height="{2.5*LINE}" fill="#000"/></pattern>
</defs>"""
# Tabler-style icons (24 box, stroke 1.5), the same files the kit paints.
ICONS = {
    "chevron-left": '<path d="M15 6l-6 6l6 6"/>',
    "chevron-right": '<path d="M9 6l6 6l-6 6"/>',
    "moon": '<path d="M12 3c.132 0 .263 0 .393 0a7.5 7.5 0 0 0 7.92 12.446a9 9 0 1 1 -8.313 -12.454z"/>',
    "sun": '<circle cx="12" cy="12" r="4"/><path d="M3 12h1m8 -9v1m8 8h1m-9 8v1m-6.4 -15.4l.7 .7m12.1 -.7l-.7 .7m0 11.4l.7 .7m-12.1 -.7l-.7 .7"/>',
    "lamp": '<path d="M9 20h6M12 20v-8M5 12h14l-4 -8h-6z"/>',
    "bulb": '<path d="M3 12h1m8 -9v1m8 8h1m-15.4 -6.4l.7 .7m12.1 -.7l-.7 .7"/><path d="M9 16a5 5 0 1 1 6 0a3.5 3.5 0 0 0 -1 3a2 2 0 0 1 -4 0a3.5 3.5 0 0 0 -1 -3"/><path d="M9.7 17l4.6 0"/>',
    "adjustments": '<circle cx="14" cy="6" r="2"/><path d="M4 6h8m4 0h4"/><circle cx="8" cy="12" r="2"/><path d="M4 12h2m4 0h10"/><circle cx="17" cy="18" r="2"/><path d="M4 18h11m4 0h1"/>',
    "restore": '<path d="M3.06 13a9 9 0 1 0 .49 -4.087"/><path d="M3 4.001v5h5"/>',
    "wifi": '<path d="M12 18l.01 0M9.172 15.172a4 4 0 0 1 5.656 0M6.343 12.343a8 8 0 0 1 11.314 0M3.515 9.515c4.686 -4.687 12.284 -4.687 17 0"/>',
    "battery": '<rect x="2.75" y="7" width="16.5" height="10"/><path d="M21 10v4"/><rect x="4.75" y="9" width="9" height="6" fill="#000" stroke="none"/>',
}


class Screen:
    def __init__(self, title, back=True, time="11:58", battery="80"):
        self.o = [f'<rect width="{W}" height="{H}" fill="#fff"/>']
        self.topbar(title, back, time, battery)

    def add(self, s):
        self.o.append(s)

    def text(self, x, y, s, role="normal", fill="#000", anchor="start"):
        self.add(f'<text x="{x}" y="{y}" font-size="{SIZES[role]}" font-weight="bold" fill="{fill}" '
                 f'text-anchor="{anchor}">{s}</text>')

    def icon(self, name, x, y, size=20, color="#000"):
        k = size / 24
        self.add(f'<g transform="translate({x},{y}) scale({k})" fill="none" stroke="{color}" stroke-width="{LINE / k:.2f}" '
                 f'stroke-linecap="round" stroke-linejoin="round">{ICONS[name]}</g>')

    def box(self, x, y, w, h, fill="#fff"):
        self.add(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" fill="{fill}" stroke="#000" stroke-width="{LINE}"/>')

    def raised(self, x, y, w, h, fill="#fff"):
        self.add(f'<rect x="{x - LINE / 2}" y="{y + h}" width="{w + LINE}" height="{SHADOW}" fill="#000"/>')
        self.box(x, y, w, h, fill)

    def pattern(self, x, y, w, h, kind):
        fill = {"blank": "#fff", "dots": "url(#dots)", "hatch": "url(#hatch)", "solid": "#000"}[kind]
        self.add(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" fill="{fill}"/>')

    def topbar(self, title, back, time, battery):
        base = 31
        if back:
            self.icon("chevron-left", G, base - 17)
        self.text(G + 28 if back else G, base, title, "title")
        x = W - G
        self.text(x, base, battery, anchor="end")
        x -= 8 * len(battery) + 4 + 20
        self.icon("battery", x, base - 17)
        x -= 8 + 20
        self.icon("wifi", x, base - 17)
        self.text(x - 8, base, time, anchor="end")
        self.add(f'<path d="M0 {TOPBAR - LINE / 2}h{W}" stroke="#000" stroke-width="{LINE}"/>')

    def bar(self, x, y, w, frac, ticks=10):
        self.box(x, y, w, BAR_H)
        fe = x + w * frac
        if frac:
            self.add(f'<rect x="{x}" y="{y}" width="{w * frac}" height="{BAR_H}" fill="#000"/>')
        for k in range(1, ticks):
            tx = x + w * k / ticks
            c = "#fff" if tx < fe else "#000"
            self.add(f'<path d="M{tx} {y + 2 * LINE}v{BAR_H - 4 * LINE}" stroke="{c}" stroke-width="{LINE}" '
                     f'stroke-dasharray="{LINE} {LINE}"/>')

    def plusminus(self, x, y, plus):
        self.raised(x, y, BUTTON, BUTTON)
        c = BUTTON / 2
        d = f"M{x + c - 8} {y + c}h16" + (f"M{x + c} {y + c - 8}v16" if plus else "")
        self.add(f'<path d="{d}" stroke="#000" stroke-width="{LINE}"/>')

    def stepper(self, y, frac, value=None, x=G, bar_x=62, bar_w=190):
        """− bar value +, a full-width row of BUTTON height."""
        self.plusminus(x, y, False)
        if frac is not None:
            self.bar(bar_x, y + (BUTTON - BAR_H) / 2, bar_w, frac)
        if value is not None:
            self.text(W - G - BUTTON - 6, y + 27, value, "subtitle", anchor="end")
        self.plusminus(W - G - BUTTON, y, True)

    def toggle(self, x, y, on):
        w, h, k, p = 52, 26, 18, 4
        self.box(x, y, w, h, "#000" if on else "#fff")
        if on:
            self.add(f'<rect x="{x + w - p - k}" y="{y + p}" width="{k}" height="{k}" fill="#fff"/>'
                     f'<path d="M{x + p + k / 2} {y + p + 3}v{k - 6}" stroke="#fff" stroke-width="{LINE}"/>')
        else:
            self.add(f'<rect x="{x + p}" y="{y + p}" width="{k}" height="{k}" fill="#000"/>'
                     f'<circle cx="{x + w - p - k / 2}" cy="{y + h / 2}" r="{k / 2 - 2}" stroke="#000" stroke-width="{LINE}" fill="none"/>')

    def toggle_row(self, y, label, on):
        self.text(G, y + 20, label)
        self.toggle(W - G - 52, y, on)

    def tile(self, x, y, w, h, icon, label, sub=None, band=None, active=False):
        fg = "#fff" if active else "#000"
        self.raised(x, y, w, h, "#000" if active else "#fff")
        self.icon(icon, x + w / 2 - 13, y + 6, 26, fg)
        self.text(x + w / 2, y + 48, label, "subtitle", fg, "middle")
        if sub:
            self.text(x + w / 2, y + 66, sub, "normal", fg, "middle")
        if band:
            self.pattern(x, y + h - 16, w, 16, band)
            self.box(x, y + h - 16, w, 16, "none")
            self.box(x, y, w, h, "none")

    def button(self, x, y, w, label, icon=None, chevron=False):
        self.raised(x, y, w, BUTTON)
        tx = x + G
        if icon:
            self.icon(icon, x + G, y + 10)
            tx = x + G + 32
        self.text(tx, y + 26, label)
        if chevron:
            self.icon("chevron-right", x + w - G - 20, y + 10)

    def svg(self, ox):
        return f'<g transform="translate({ox},0)" font-family="Georgia, serif">{"".join(self.o)}</g>'


def render(screens, path, png=None, width=900):
    """Screens side by side, G apart; one PNG at `width` px for a single cheap look."""
    total = len(screens) * W + (len(screens) - 1) * G
    body = "".join(s.svg(i * (W + G)) for i, s in enumerate(screens))
    with open(path, "w") as f:
        f.write(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {total} {H}">{DEFS}{body}</svg>')
    if png:
        subprocess.run(["rsvg-convert", "-w", str(width), path, "-o", png], check=True)
    return path
