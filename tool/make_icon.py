"""Draws the app icon for Windows and Android from one set of curves.

    python tool/make_icon.py

Needs Pillow. Writes the .ico, the .png files for old Android versions, and the
vector drawing for Android 8 and later.
"""

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
GREEN = "#17694F"
WHITE = "#FFFFFF"

# On a field of 108 by 108, of which Android may cut off all but the middle 66.
TIP, BASE = (77, 31), (41, 67)
LEAF = [(TIP, (50, 28), (33, 42), BASE), (BASE, (66, 75), (80, 58), TIP)]
VEIN = (BASE, (49, 58), (57, 50), (64, 44))
TAIL = (BASE, (38, 70), (35, 73), (32, 75))
WIDTH = 4.2


def curve(points, steps=600):
    (ax, ay), (bx, by), (cx, cy), (dx, dy) = points
    for i in range(steps + 1):
        t = i / steps
        u = 1 - t
        yield (
            u**3 * ax + 3 * u * u * t * bx + 3 * u * t * t * cx + t**3 * dx,
            u**3 * ay + 3 * u * u * t * by + 3 * u * t * t * cy + t**3 * dy,
        )


def draw(size, crop, corner):
    """`crop` is how much of the 108 wide field shows; `corner` is a share of it."""
    big = size * 8
    scale = big / crop
    offset = (108 - crop) / 2
    image = Image.new("RGBA", (big, big))
    pen = ImageDraw.Draw(image)
    pen.rounded_rectangle((0, 0, big - 1, big - 1), big * corner, GREEN)

    def place(points):
        return [((x - offset) * scale, (y - offset) * scale) for x, y in points]

    def line(points, colour):
        width = WIDTH * scale
        for x, y in place(points):
            pen.ellipse((x - width / 2, y - width / 2, x + width / 2, y + width / 2), colour)

    line(curve(TAIL), WHITE)
    pen.polygon(place([p for part in LEAF for p in curve(part)]), WHITE)
    line(curve(VEIN), GREEN)
    return image.resize((size, size), Image.LANCZOS)


def path(*parts):
    text = "M%g,%g" % parts[0][0]
    for _, b, c, d in parts:
        text += " C%g,%g %g,%g %g,%g" % (*b, *c, *d)
    return text


def main():
    sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
    icons = [draw(s, 62 if s < 32 else 68, 0.2) for s in sizes]
    icons[-1].save(
        ROOT / "windows/runner/resources/app_icon.ico",
        sizes=[(s, s) for s in sizes],
        append_images=icons[:-1],
    )
    res = ROOT / "android/app/src/main/res"
    for name, size in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        draw(size, 72, 0.5).save(res / f"mipmap-{name}/ic_launcher.png")

    stroke = (
        'android:strokeWidth="%g" android:strokeLineCap="round" android:strokeColor="%s"'
    )
    (res / "drawable/ic_launcher_foreground.xml").write_text(
        f"""<?xml version="1.0" encoding="utf-8"?>
<!-- Made by tool/make_icon.py -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp" android:height="108dp"
    android:viewportWidth="108" android:viewportHeight="108">
    <path android:pathData="{path(TAIL)}" {stroke % (WIDTH, WHITE)} />
    <path android:pathData="{path(*LEAF)}Z" android:fillColor="{WHITE}" />
    <path android:pathData="{path(VEIN)}" {stroke % (WIDTH, GREEN)} />
</vector>
""",
        newline="\n",
    )
    (res / "values/colors.xml").write_text(
        f"""<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="icon">{GREEN}</color>
    <color name="start">#F1F4F1</color>
</resources>
""",
        newline="\n",
    )
    (res / "values-night/colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="start">#1B211E</color>
</resources>
""",
        newline="\n",
    )
    folder = res / "mipmap-anydpi-v26"
    folder.mkdir(exist_ok=True)
    (folder / "ic_launcher.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/icon"/>
    <foreground android:drawable="@drawable/ic_launcher_foreground"/>
    <monochrome android:drawable="@drawable/ic_launcher_foreground"/>
</adaptive-icon>
""",
        newline="\n",
    )


if __name__ == "__main__":
    main()
