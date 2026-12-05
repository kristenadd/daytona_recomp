"""Write the skeleton of a visionOS app icon: an asset catalog holding
AppIcon.solidimagestack with a Back layer (the picture, back.png, which the
caller supplies) and a Front layer: the given PNG (the logo on transparent),
or an empty, transparent one (visionOS icons need at least two layers).

    python3 -I ios-build/make_vision_icon.py <out>/Assets.xcassets [front.png]

build_ios_app.sh (vision-sim / vision-device) then compiles it with actool.
"""
import json
import os
import shutil
import struct
import sys
import zlib

INFO = {"author": "xcode", "version": 1}
SIZE = 1024


def write_json(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        json.dump(obj, f, indent=1)


def transparent_png(size):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF))
    row = b"\0" + b"\0" * 4 * size  # filter byte + RGBA zeros
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * size, 9))
            + chunk(b"IEND", b""))


def main(catalog, front=None):
    stack = os.path.join(catalog, "AppIcon.solidimagestack")
    write_json(os.path.join(catalog, "Contents.json"), {"info": INFO})
    write_json(os.path.join(stack, "Contents.json"), {
        "info": INFO,
        "layers": [{"filename": "Front.solidimagestacklayer"},
                   {"filename": "Back.solidimagestacklayer"}],
    })
    for layer in ("Front", "Back"):
        folder = os.path.join(stack, layer + ".solidimagestacklayer")
        write_json(os.path.join(folder, "Contents.json"), {"info": INFO})
        write_json(os.path.join(folder, "Content.imageset", "Contents.json"), {
            "images": [{"filename": layer.lower() + ".png", "idiom": "vision", "scale": "2x"}],
            "info": INFO,
        })
    front_png = os.path.join(stack, "Front.solidimagestacklayer", "Content.imageset", "front.png")
    if front:
        shutil.copyfile(front, front_png)
    else:
        with open(front_png, "wb") as f:
            f.write(transparent_png(SIZE))


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit("usage: make_vision_icon.py <Assets.xcassets> [front.png]")
    main(*sys.argv[1:])
