#!/usr/bin/env python3
"""Compile every panel's install firmware and lay out the install page beside it.

Each panel gets a folder with its images and one manifest, which the page installs from and an installed panel
checks for updates.
"""

import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import urllib.request

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
PANELS = {
    "waveshare-touch-lcd-4b": ("waveshare-panel", "Navigator for Waveshare Touch LCD 4B"),
    "elecrow-crowpanel-advance-7": ("crowpanel", 'Navigator for CrowPanel Advance 7.0"'),
}

# The page's installer, served from the page itself and checked against the sum npm publishes for it.
WEB_TOOLS = "https://registry.npmjs.org/esp-web-tools/-/esp-web-tools-10.5.2.tgz"
WEB_TOOLS_SHA512 = "i5qsHv1bnrb/9gmKEN7qIaDTMOMy6OctrgFVXStrU2s79erY2Z7IKydveNk0eDhQTarfwyR4eXspOUIF6kYawg=="

LICENSES = """The panel firmware and this page are open source, under the GNU AGPL-3.0:
https://github.com/finitelabs/control4-esphome

The firmware is built with:

- ESPHome {esphome}, GPL-3.0 (its firmware code) and MIT: https://github.com/esphome/esphome/tree/{esphome}
- ESP-IDF, Apache-2.0: https://github.com/espressif/esp-idf
  and what it includes: https://docs.espressif.com/projects/esp-idf/en/stable/esp32s3/COPYRIGHT.html
- Montserrat and Roboto, SIL Open Font License 1.1: https://fonts.google.com
- Material Design Icons, Apache-2.0: https://github.com/Templarian/MaterialDesign
- The libraries below, with their licenses

This page installs it with ESP Web Tools, Apache-2.0: https://github.com/esphome/esp-web-tools
"""


def firmware_version():
    """When what the firmware is built from last changed, so a release that leaves it alone offers no update."""
    inputs = ["components", "panels", ":!panels/README.md", ":!panels/installer/page", ":!panels/installer/build.py"]
    command = ["git", "log", "-1", "--format=%cd", "--date=format-local:%Y%m%d.%H%M", "--", *inputs]
    env = {**os.environ, "TZ": "UTC"}
    return subprocess.run(command, cwd=REPO, env=env, check=True, capture_output=True, text=True).stdout.strip()


def fetch_web_tools(folder):
    with urllib.request.urlopen(WEB_TOOLS, timeout=60) as response:
        package = response.read()
    if base64.b64encode(hashlib.sha512(package).digest()).decode() != WEB_TOOLS_SHA512:
        raise SystemExit("ESP Web Tools isn't the release this page was written for")
    folder.mkdir(parents=True, exist_ok=True)
    with tarfile.open(fileobj=io.BytesIO(package)) as archive:
        for member in archive.getmembers():
            path = Path(member.name)
            if member.isfile() and (path.parent == Path("package/dist/web") or member.name == "package/LICENSE"):
                (folder / path.name).write_bytes(archive.extractfile(member).read())


def write_licenses(output, data_dir):
    libraries = {}
    for device, _ in PANELS.values():
        for library in (data_dir / "build" / device / "managed_components").iterdir():
            libraries[library.name.split("__")[-1]] = library
    for package in (data_dir / "pio_components").rglob("library.json"):
        libraries[package.parent.name] = package.parent
    texts = {}
    for name, library in libraries.items():
        for path in library.iterdir():
            if path.is_file() and path.name.lower().startswith(("license", "licence", "copying", "notice")):
                texts[f"{name}: {path.name}"] = path.read_text(errors="replace").strip()
    esphome = (HERE / "requirements.txt").read_text().strip().split("==")[1]
    parts = [LICENSES.format(esphome=esphome)]
    parts += [f"{'=' * 80}\n{name}\n{'=' * 80}\n\n{text}\n" for name, text in sorted(texts.items())]
    (output / "licenses.txt").write_text("\n".join(parts))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", default=firmware_version())
    parser.add_argument("--url", required=True, help="where the page is published")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--data-dir", required=True, type=Path, help="ESPHome's build folder")
    parser.add_argument("--no-compile", action="store_true", help="use the images already in the build folder")
    args = parser.parse_args()

    shutil.copytree(HERE / "page", args.output, dirs_exist_ok=True)
    fetch_web_tools(args.output / "esp-web-tools")
    env = {**os.environ, "ESPHOME_DATA_DIR": str(args.data_dir.resolve())}
    for slug, (device, title) in PANELS.items():
        if not args.no_compile:
            settings = ["-s", "firmware_version", args.version, "-s", "installer_url", args.url.rstrip("/")]
            subprocess.run(["esphome", *settings, "compile", str(HERE / f"{slug}.yaml")], check=True, env=env)
        built = args.data_dir / "build" / device / "build"
        folder = args.output / slug
        folder.mkdir(parents=True, exist_ok=True)
        for kind in ("factory", "ota"):
            shutil.copyfile(built / f"firmware.{kind}.bin", folder / f"{kind}.bin")
        md5 = hashlib.md5((folder / "ota.bin").read_bytes()).hexdigest()
        manifest = {
            "name": title,
            "version": args.version,
            "new_install_prompt_erase": True,
            "new_install_improv_wait_time": 20,
            "builds": [
                {
                    "chipFamily": "ESP32-S3",
                    "parts": [{"path": "factory.bin", "offset": 0}],
                    "ota": {"path": "ota.bin", "md5": md5},
                }
            ],
        }
        (folder / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    write_licenses(args.output, args.data_dir)


if __name__ == "__main__":
    main()
