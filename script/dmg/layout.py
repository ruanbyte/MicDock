"""Build the Finder layout without automating Finder or changing its preferences."""
import sys
from pathlib import Path

from dmgbuild import build_dmg

APP = "MicDock.app"
POSITIONS = {APP: (152, 171), "Applications": (448, 171)}
ICON_SIZE = 116
WINDOW = ((180, 150), (600, 388))


def build(bundle, background, destination):
    if bundle.name != APP or not bundle.is_dir() or bundle.is_symlink():
        raise SystemExit("Expected a staged MicDock.app")
    build_dmg(str(destination), "MicDock", lookForHiDPI=False, settings={
        "format": "UDZO",
        "filesystem": "HFS+",
        "files": [str(bundle)],
        "symlinks": {"Applications": "/Applications"},
        "icon": str(bundle / "Contents/Resources/MicDock.icns"),
        # Do not use hide_extensions: SetFile writes com.apple.FinderInfo
        # on the signed app, invalidating strict verification on the mounted DMG.
        "window_rect": WINDOW,
        "icon_locations": POSITIONS,
        "icon_size": ICON_SIZE,
        "text_size": 14,
        "background": str(background),
    })


if __name__ == "__main__":
    build(*map(Path, sys.argv[1:]))
