#!/usr/bin/env python3
"""Builds the benchmark corpus (deterministic, synthetic, no real covers).

    python3 benchmark/make_corpus.py

Writes `benchmark/corpus/`: the shapes the app really decodes — 16:9 covers,
avatars, phone screenshots, an animated GIF, lossless and lossy WebP, AVIF, BMP
and TIFF — so the numbers in BENCHMARK.md can be reproduced on any machine. The
folder is not committed (see `.gitignore`). AVIF needs `avifenc` (Debian:
`libavif-bin`) and JPEG XL needs `pillow-jxl-plugin`; those files are skipped
when the encoder is not installed.
"""

from __future__ import annotations

import os
import pathlib
import shutil
import subprocess

import numpy as np
from PIL import Image, ImageDraw


OUT = pathlib.Path(__file__).resolve().parent / "corpus"


def picture(width: int, height: int, seed: int = 7) -> Image.Image:
    """A photo-like frame: gradients, blobs, edges and film grain."""
    rng = np.random.default_rng(seed)
    y, x = np.mgrid[0:height, 0:width].astype(np.float32)
    u = x / max(width - 1, 1)
    v = y / max(height - 1, 1)
    r = 40 + 180 * u + 40 * np.sin(v * 6.0)
    g = 30 + 150 * v + 40 * np.cos(u * 5.0)
    b = 200 - 120 * (u * v) + 30 * np.sin((u + v) * 9.0)
    frame = np.stack([r, g, b], axis=-1)
    frame += rng.normal(0.0, 6.0, frame.shape)
    image = Image.fromarray(np.clip(frame, 0, 255).astype(np.uint8), "RGB")
    draw = ImageDraw.Draw(image)
    for index in range(12):
        cx = int(rng.integers(0, width))
        cy = int(rng.integers(0, height))
        radius = int(rng.integers(width // 20, width // 5))
        color = tuple(int(c) for c in rng.integers(0, 255, 3))
        draw.ellipse([cx - radius, cy - radius, cx + radius, cy + radius], outline=color, width=max(2, width // 200))
        draw.rectangle(
            [cx, cy, cx + radius, cy + radius // 2],
            fill=(color[0], color[1], color[2]),
        )
    return image


# A station-logo-shaped SVG: gradient disc, ring, two paths. Vector art, so its
# cost depends on the rendered size, not on the file.
LOGO = """<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" viewBox="0 0 512 512">
  <defs>
    <linearGradient id="g" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#1e88e5"/>
      <stop offset="1" stop-color="#8e24aa"/>
    </linearGradient>
    <radialGradient id="r" cx="0.35" cy="0.3" r="0.75">
      <stop offset="0" stop-color="#ffffff" stop-opacity="0.8"/>
      <stop offset="1" stop-color="#ffffff" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="512" height="512" fill="#101418"/>
  <circle cx="256" cy="256" r="200" fill="url(#g)"/>
  <circle cx="256" cy="256" r="200" fill="url(#r)"/>
  <circle cx="256" cy="256" r="150" fill="none" stroke="#ffffff" stroke-width="12" stroke-opacity="0.85"/>
  <path d="M180 320 L256 160 L332 320 Z" fill="#ffffff" fill-opacity="0.92"/>
  <path d="M210 300 L256 208 L302 300 Z" fill="#101418"/>
</svg>
"""


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    cover = picture(1280, 720)
    cover.save(OUT / "cover_1280x720.jpg", quality=85, subsampling=2)
    picture(1920, 1080, seed=3).save(OUT / "cover_1920x1080.jpg", quality=88)
    picture(3000, 2000, seed=11).save(OUT / "photo_3000x2000.jpg", quality=90)
    picture(3000, 2000, seed=11).convert("CMYK").save(OUT / "cmyk_1600x1067.jpg", quality=85)

    avatar = picture(256, 256, seed=5).resize((256, 256))
    avatar.putalpha(Image.fromarray(np.tile(np.linspace(0, 255, 256).astype(np.uint8), (256, 1)), "L"))
    avatar.save(OUT / "avatar_256x256.png")

    picture(1080, 2400, seed=9).save(OUT / "screenshot_1080x2400.png")

    frames = [picture(480, 270, seed=index) for index in range(24)]
    frames[0].save(OUT / "anim_480x270.gif", save_all=True, append_images=frames[1:], duration=40, loop=0)

    picture(1600, 900, seed=13).save(OUT / "photo_1600x900_lossless.webp", lossless=True)
    picture(1600, 900, seed=13).save(OUT / "photo_1600x900.webp", quality=80)

    # AVIF: encode the same 1600x900 frame with libavif's CLI, 4:4:4 so the
    # reference decoder has no chroma upsampling to argue about.
    source = OUT / "photo_1600x900.png"
    picture(1600, 900, seed=13).save(source)
    # JPEG XL: `pillow-jxl-plugin` ships libjxl through ctypes, so the same
    # 1600x900 frame is encoded to a bare codestream (no container, no alpha).
    try:
        import pillow_jxl  # noqa: F401  (registers the JXL plugin)
    except ImportError:
        print("pillow-jxl-plugin not found: skipping photo_1600x900.jxl")
    else:
        picture(1600, 900, seed=13).save(OUT / "photo_1600x900.jxl", quality=90)

    if shutil.which("avifenc"):
        subprocess.run(
            ["avifenc", "--min", "20", "--max", "24", "-y", "444", "--speed", "6",
             str(source), str(OUT / "photo_1600x900.avif")],
            check=True, capture_output=True,
        )
    else:
        print("avifenc not found: skipping photo_1600x900.avif")
    source.unlink()

    (OUT / "logo_512x512.svg").write_text(LOGO, encoding="utf-8")

    picture(800, 600, seed=17).save(OUT / "photo_800x600.bmp")
    picture(800, 600, seed=17).save(OUT / "photo_800x600.tif", compression="tiff_lzw")

    for path in sorted(OUT.iterdir()):
        print(f"{path.name:34} {os.path.getsize(path) / 1024:9.1f} KiB")


if __name__ == "__main__":
    main()
