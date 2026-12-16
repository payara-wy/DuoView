"""Rebuild the Duo View logo files and Support/AppIcon.icns.

Follows the Lucky family: the -24 degree orbit, 9-unit line, 5-unit transparent gaps,
single color, 200 x 200 canvas. Three rising signal bars stand inside the orbit, and the
front of the orbit turns into dots, like the volume dots in the menu bar icon.

Run:  python3 Design/build_logo.py      (needs Google Chrome)
"""
import math
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent
ICNS = ROOT.parent / "Support" / "AppIcon.icns"
BLACK, WHITE = "#0A0A0A", "#FFFFFF"


def mask():
    ring, gap, dot, dots = 9, 5, 8, 5
    width, space, tops = 24, 9, (78, 48, 18)
    point = lambda d: (100 + 90 * math.cos(math.radians(d)), 100 + 30 * math.sin(math.radians(d)))
    at = lambda d: "{:.2f} {:.2f}".format(*point(d))
    tilt = 'transform="rotate(-24 100 100)"'
    left = 100 - (3 * width + 2 * space) / 2
    right = 200 - left
    # Back of the orbit, broken where the bars stand in front of it.
    s = f'<path {tilt} d="M{at(180)}A90 30 0 0 1 {at(360)}" fill="none" stroke="#fff" stroke-width="{ring}"/>'
    s += f'<rect x="{left-gap}" y="0" width="{right-left+2*gap}" height="200" fill="#000"/>'
    for i, top in enumerate(tops):
        s += f'<rect x="{left+i*(width+space)}" y="{top}" width="{width}" height="{190-top}" fill="#fff"/>'
    # Cut the bars along the front of the orbit, one gap above the dots.
    s += (f'<path {tilt} d="M{at(172)}A90 30 0 0 0 {at(8)}V260H{point(172)[0]:.2f}Z" fill="#000" stroke="#000" '
          f'stroke-width="{2*(dot+gap)}"/>')
    # The wide cut also clips the ends of the orbit, so draw those again.
    s += (f'<path {tilt} d="M{at(180)}A90 30 0 0 1 {at(205)}M{at(335)}A90 30 0 0 1 {at(360)}" fill="none" '
          f'stroke="#fff" stroke-width="{ring}"/>')
    # Dots, evenly spaced along the front.
    steps = [point(152 - 124 * i / 2000) for i in range(2001)]
    length = [0.0]
    for p, q in zip(steps, steps[1:]):
        length.append(length[-1] + math.dist(p, q))
    for k in range(dots):
        goal = length[-1] * k / (dots - 1)
        x, y = steps[min(range(2001), key=lambda i: abs(length[i] - goal))]
        s += f'<circle {tilt} cx="{x:.2f}" cy="{y:.2f}" r="{dot}" fill="#fff"/>'
    # Everything sits above the middle, so move it down to center it on the canvas.
    return (f'<mask id="m" maskUnits="userSpaceOnUse" x="0" y="0" width="200" height="200">'
            f'<g transform="translate(0 14.5)">{s}</g></mask>')


def mark(color):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200"><title>DuoView</title><defs>{mask()}</defs>'
            f'<rect width="200" height="200" fill="{color}" mask="url(#m)"/></svg>\n')


def icon(size=620):
    """macOS icon grid: an 824-unit tile centered on a 1024 canvas. `size` is the mark's width."""
    at = (1024 - size) / 2
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><title>DuoView app icon</title>'
            f'<defs>{mask()}</defs><rect x="100" y="100" width="824" height="824" rx="185" fill="{BLACK}"/>'
            f'<svg x="{at}" y="{at}" width="{size}" height="{size}" viewBox="0 0 200 200">'
            f'<rect width="200" height="200" fill="{WHITE}" mask="url(#m)"/></svg></svg>\n')


def run_checked(command, **kwargs):
    try:
        subprocess.run(command, check=True, **kwargs)
    except subprocess.CalledProcessError as exc:
        if exc.stderr:
            if isinstance(exc.stderr, bytes):
                print(exc.stderr.decode(errors="replace"), end="", file=sys.stderr)
            else:
                print(exc.stderr, end="", file=sys.stderr)
        raise


def png(svg, out, px, tmp, chrome):
    page = tmp / "page.html"
    page.write_text('<!doctype html><style>body{margin:0}body>svg{display:block}</style>'
                    + svg.replace("<svg ", '<svg width="1024" height="1024" ', 1), encoding="utf-8")
    big = tmp / "big.png"
    big.unlink(missing_ok=True)
    profile = tmp / "chrome-profile"
    run_checked([chrome, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
                 f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check",
                 "--default-background-color=00000000", "--window-size=1024,1024", f"--screenshot={big}",
                 page.as_uri()], timeout=60, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    if not big.is_file():
        raise RuntimeError(f"Chrome did not produce {big}")
    run_checked(["sips", "-z", str(px), str(px), str(big), "--out", str(out)],
                timeout=60, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)


def main():
    ICNS.parent.mkdir(parents=True, exist_ok=True)
    chrome_input = os.environ.get("CHROME_BIN") or "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    chrome = shutil.which(chrome_input)
    if not chrome:
        raise SystemExit(f"Executable Google Chrome not found at {chrome_input}")
    if shutil.which("sips") is None:
        raise SystemExit("sips not found in PATH")
    if shutil.which("iconutil") is None:
        raise SystemExit("iconutil not found in PATH")
    with tempfile.TemporaryDirectory() as tmp_dir:
        tmp = pathlib.Path(tmp_dir)
        for name, svg in (("mark-black", mark(BLACK)), ("mark-white", mark(WHITE)), ("app-icon", icon())):
            (ROOT / f"duoview-{name}.svg").write_text(svg, encoding="utf-8")
            png(svg, ROOT / f"duoview-{name}-1024.png", 1024, tmp, chrome)
        iconset = tmp / "AppIcon.iconset"
        iconset.mkdir()
        for points in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                px = points * scale
                # Tiny sizes get a larger mark so the dots survive.
                svg = icon(780 if px <= 32 else 700 if px <= 64 else 620)
                png(svg, iconset / f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png", px, tmp, chrome)
        run_checked(["iconutil", "-c", "icns", str(iconset), "-o", str(ICNS)], timeout=60)


if __name__ == "__main__":
    main()
