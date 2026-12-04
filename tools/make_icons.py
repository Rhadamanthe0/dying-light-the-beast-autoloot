"""Developer tool: draw the notification-area icons (needs Pillow; not packaged).

    python tools/make_icons.py

Writes tools/tray-idle.ico, tray-active.ico and tray-warning.ico. A loot sack on a
dark tile; a coloured badge gives the state so it stays readable at 16 px.
"""
from pathlib import Path

from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parent
SIZE = 256
SIZES = [(16, 16), (20, 20), (24, 24), (32, 32), (40, 40), (48, 48), (64, 64), (256, 256)]
TILE = (32, 36, 44, 255)
SACK = (226, 170, 76, 255)
SACK_SHADE = (176, 122, 48, 255)
TIE = (110, 70, 30, 255)
BADGES = {'idle': None, 'active': (64, 196, 108, 255), 'warning': (236, 84, 64, 255)}


def draw(badge):
    image = Image.new('RGBA', (SIZE, SIZE), (0, 0, 0, 0))
    pen = ImageDraw.Draw(image)
    pen.rounded_rectangle((8, 8, 248, 248), radius=56, fill=TILE)
    # Sack body, neck and tie.
    pen.ellipse((44, 92, 212, 236), fill=SACK)
    pen.ellipse((60, 150, 196, 236), fill=SACK_SHADE)
    pen.ellipse((60, 140, 196, 226), fill=SACK)
    pen.polygon([(92, 100), (164, 100), (150, 70), (106, 70)], fill=SACK)
    pen.polygon([(98, 64), (128, 30), (158, 64)], fill=SACK)
    pen.rounded_rectangle((86, 70, 170, 92), radius=10, fill=TIE)
    if badge:
        pen.ellipse((128, 128, 254, 254), fill=TILE)
        pen.ellipse((140, 140, 242, 242), fill=badge)
        if badge == BADGES['warning']:
            pen.rounded_rectangle((182, 156, 200, 204), radius=8, fill=(255, 255, 255, 255))
            pen.ellipse((180, 210, 202, 232), fill=(255, 255, 255, 255))
    return image


def main():
    for name, badge in BADGES.items():
        draw(badge).save(OUT / ('tray-' + name + '.ico'), sizes=SIZES)
    draw(None).resize((128, 128), Image.LANCZOS).save(OUT / 'tray-preview.png')


if __name__ == '__main__':
    main()
