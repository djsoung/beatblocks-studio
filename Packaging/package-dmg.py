# /// script
# requires-python = ">=3.11"
# dependencies = ["dmgbuild==2.0.0"]
# ///
"""Build a Finder installer from an already-built BeatBlocks Studio app."""

import argparse
import base64
import html
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import tempfile

from dmgbuild import build_dmg


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    arguments = parser.parse_args()
    app = arguments.app.resolve()
    output = arguments.output.resolve()
    if output.suffix != ".dmg" or output.exists():
        parser.error("Choose a new output path ending in .dmg.")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    product = info["CFBundleDisplayName"]
    version = info["CFBundleShortVersionString"]
    installed_app = shlex.quote(str(Path("/Applications") / app.name))
    command = "sudo xattr -d com.apple.quarantine " + installed_app
    icon = app / "Contents/Resources/AppIcon.icns"
    source = Path(__file__).resolve().parent
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="BeatBlocks-dmg-") as temporary:
        stage = Path(temporary)
        subprocess.run(
            ["/usr/bin/swift", source / "DrawInstallBackground.swift", product, stage], check=True
        )
        icon_png = stage / "AppIcon.png"
        subprocess.run(
            ["/usr/bin/sips", "-s", "format", "png", "-Z", "160", icon, "--out", icon_png],
            check=True, stdout=subprocess.DEVNULL,
        )
        guide = stage / "首次開啟助手.html"
        guide.write_text(
            (source / "FirstLaunchHelp.html").read_text(encoding="utf-8")
            .replace("{{APP}}", html.escape(product))
            .replace("{{VERSION}}", html.escape(version))
            .replace("{{QUARANTINE_COMMAND}}", html.escape(command))
            .replace("{{ICON}}", base64.b64encode(icon_png.read_bytes()).decode("ascii")),
            encoding="utf-8",
        )
        image = stage / output.name
        build_dmg(str(image), product, settings={
            "format": "ULMO" if product.endswith(" Lite") else "UDZO",
            "files": [str(app), str(guide)],
            "symlinks": {"Applications": "/Applications"},
            "icon": str(icon),
            "background": str(stage / "install.png"),
            "window_rect": ((140, 120), (720, 430)),
            "icon_size": 86.0,
            "text_size": 12.0,
            "grid_spacing": 40.0,
            "icon_locations": {
                app.name: (184, 176),
                "Applications": (536, 176),
                guide.name: (360, 350),
            },
            "hide_extensions": [guide.name],
        })
        subprocess.run(["/usr/bin/hdiutil", "verify", image, "-quiet"], check=True)
        shutil.move(str(image), output)
    print(output)


if __name__ == "__main__":
    main()
