#!/usr/bin/env python3
"""Basılabilir ArUco markerları (DICT_4X4_50) -> markers/mdp-markers.pdf (A4, 300 dpi).

Boyutlar App/Sources/Vision/MarkerConfig.swift ile AYNI olmalı (siyah karenin dış kenarı):
  robot ID 0 = 8 cm, kutu ID 1 = 5 cm, istasyon ID 2 = 8 cm, zemin ID 10 = 18 cm.

Kullanım:  python3 -m venv v && v/bin/pip install opencv-python-headless pillow
           v/bin/python scripts/make_markers.py
Yazdırırken ÖLÇEKLEME KAPALI (%100 / "Gerçek boyut"). Her sayfadaki 10 cm çubuğu cetvelle doğrula.
"""
import pathlib

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

DPI = 300
A4 = (2480, 3508)  # 210 x 297 mm @ 300 dpi
ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "markers" / "mdp-markers.pdf"
DICT = cv2.aruco.getPredefinedDictionary(cv2.aruco.DICT_4X4_50)

FONT_PATHS = [
    "/usr/share/fonts/google-droid-sans-fonts/DroidSans.ttf",
    "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/System/Library/Fonts/Supplemental/Arial.ttf",
]


def font(size):
    for p in FONT_PATHS:
        if pathlib.Path(p).exists():
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def px(cm):
    return cm * DPI / 2.54


def marker_image(marker_id, size_cm):
    """Kenarı tam size_cm olan marker (hücre sınırları yuvarlanarak; hata < 0.1 mm)."""
    cells = cv2.aruco.generateImageMarker(DICT, marker_id, 6)  # 4x4 veri + 1 hücre siyah çerçeve
    total = round(px(size_cm))
    edges = [round(i * total / 6) for i in range(7)]
    img = np.zeros((total, total), np.uint8)
    for r in range(6):
        for c in range(6):
            img[edges[r]:edges[r + 1], edges[c]:edges[c + 1]] = cells[r, c]
    return Image.fromarray(img)


def scale_bar(draw, x, y):
    w = round(px(10))
    draw.rectangle([x, y, x + w, y + 12], fill=0)
    for i in range(11):
        tx = x + round(px(i))
        draw.line([tx, y - 18, tx, y + 12], fill=0, width=3)
    draw.text((x, y + 24), "10 cm — cetvelle ölç / measure with a ruler", font=font(40), fill=0)


def place(page, draw, marker_id, size_cm, cx, top, title, front_arrow=False):
    m = marker_image(marker_id, size_cm)
    x = round(cx - m.width / 2)
    if front_arrow:
        # Marker'ın ÜST kenarı robotun ÖNÜNE bakmalı (MotionTracker yön kuralı).
        ax = round(cx)
        draw.polygon([(ax, top), (ax - 40, top + 60), (ax + 40, top + 60)], fill=0)
        draw.text((ax + 60, top + 5), "ÖN / FRONT", font=font(48), fill=0)
        top += 110
    page.paste(m, (x, top))
    draw.text((x, top + m.height + 20), title, font=font(48), fill=0)
    draw.text((x, top + m.height + 80), f"ID {marker_id} · {size_cm:g} cm · DICT_4X4_50", font=font(36), fill=0)
    return top + m.height + 150


def new_page(header):
    page = Image.new("L", A4, 255)
    d = ImageDraw.Draw(page)
    d.text((150, 120), header, font=font(64), fill=0)
    d.text((150, 210), "Ölçeklemeden yazdır (%100) · Print at actual size (100%)", font=font(40), fill=0)
    return page, d


def main():
    pages = []

    p, d = new_page("MDP · Zemin referansı / Floor reference")
    y = place(p, d, 10, 18, A4[0] / 2, 420, "ZEMİN / FLOOR — telefonun gördüğü alanda yere düz koy")
    d.text((150, y), "Test boyunca yerinden oynatma. Telefon yer değiştirirse uygulamada 'Zemini yeniden öğren'.",
           font=font(36), fill=0)
    scale_bar(d, 150, A4[1] - 300)
    pages.append(p)

    p, d = new_page("MDP · Robot + İstasyon / Robot + Station")
    y = place(p, d, 0, 8, A4[0] / 2, 380, "ROBOT — üst yüzeye düz yapıştır", front_arrow=True)
    place(p, d, 2, 8, A4[0] / 2, y + 120, "İSTASYON / STATION — kameraya dönük")
    scale_bar(d, 150, A4[1] - 300)
    pages.append(p)

    p, d = new_page("MDP · İlaç kutusu / Medicine box")
    y = place(p, d, 1, 5, A4[0] / 2, 420, "KUTU / BOX — kapağa yapıştır")
    place(p, d, 1, 5, A4[0] / 2, y + 120, "KUTU (yedek) / BOX (spare)")
    scale_bar(d, 150, A4[1] - 300)
    pages.append(p)

    OUT.parent.mkdir(exist_ok=True)
    pages[0].save(OUT, save_all=True, append_images=pages[1:], resolution=DPI)
    print(f"yazıldı: {OUT}")


if __name__ == "__main__":
    main()
