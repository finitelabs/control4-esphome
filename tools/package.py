#!/usr/bin/env python3
"""Packaging helpers that replace external CLI tools with stdlib Python.

Subcommands:
  package.py xml-get-name <driver.xml>
      Print /devicedata/name. (replaces: xmlstarlet sel)

  package.py c4z-filename <driver.c4zproj>
      Print the packed archive filename declared in the project.

  package.py xml-set <driver.xml> <version|modified> <value>
      Set /devicedata/<version|modified> text in place, preserving the rest of
      the file byte-for-byte. (replaces: xmlstarlet edit --inplace)

  package.py zip <output.zip> <path>...
      Create a zip of the given paths. Files are stored flat by basename;
      directories are added recursively, preserving their relative paths.
      (replaces: the `zip` CLI)

  package.py check-encrypted <build> [<c4z folder>]
      Exit 1 unless every .c4z in dist/<build>/c4z, or the folder given, holds
      its Lua encrypted: driver.lua.encrypted and no driver.lua, with a
      driver.xml that asks for encryption="2". Checks a DriverCentral build, or
      any build preprocess.py encrypted (build/<build>/.encrypted); passes any
      other build unchecked.

  package.py check-license <build>
      Exit 1 unless every .c4z in dist/<build>/c4z carries the license its
      edition is under. An oss package holds LICENSE at its root, and its
      driver.xml <copyright> names the AGPL. Any other build's package holds no
      LICENSE and no text file that names the AGPL.

  package.py tag-version <tag>
      Print DRIVER_VERSION=YYYYMMDD from a vYYYYMMDD or vYYYYMMDD-suffix tag,
      for CI's $GITHUB_ENV. Exit 1 on any other tag.

  package.py next-tag [--pre-release]
      Read the repo's tags, one a line, and print the next release tag: today's
      vYYYYMMDD, or the day after the highest tag when that is today or later.
      The updater orders by the number alone, so every tag, pre-release or not,
      takes a new one. With --pre-release the tag ends -rcN, N counting the
      pre-releases since the last final.

  package.py check-pdfs <build>
      Exit 1 unless dist/<build>/docs holds at least one PDF.

  package.py check-size <build>
      Exit 1 if any .c4z in dist/<build>/c4z is larger than 4 MiB. A released
      GitHub updater downloads with a plain transfer that fails past 4 MiB.

  package.py check-version <build> <version>
      Exit 1 unless dist/<build>/c4z holds a .c4z and every one's driver.xml
      says <version>.

  package.py check-sort-order <driver.xml>...
      Exit 1 unless every <conditional> in each driver.xml has a whole-number
      <sort_order> of at most 1000 no other conditional in it shares. From 1001
      up is lib.conditionals', for the ones GetConditionals adds.
"""

import re
import sys
import zipfile
from datetime import date, timedelta
from pathlib import Path
from xml.etree import ElementTree


def xml_get_name(xml_path: Path) -> None:
    root = ElementTree.parse(xml_path).getroot()
    name = root.findtext("name")
    if name is None:
        raise SystemExit(f"no /devicedata/name in {xml_path}")
    sys.stdout.write(name)


def c4z_filename(project: Path) -> str:
    root = ElementTree.parse(project).getroot()
    name = root.get("name", "")
    if (
        root.tag != "Driver"
        or root.get("type") != "c4z"
        or not re.fullmatch(r"[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*", name)
    ):
        raise SystemExit(f"invalid driver archive name in {project}")
    return f"{name}.c4z"


def xml_set(xml_path: Path, tag: str, value: str) -> None:
    if tag not in ("version", "modified"):
        raise SystemExit(f"xml-set only supports version|modified, got {tag!r}")
    text = xml_path.read_text(encoding="utf-8")
    # Handle both the empty self-closing form (<version/>) and a populated form
    # (<version>...</version>); replace only the first, top-level occurrence.
    pattern = rf"<{tag}\s*/>|<{tag}>.*?</{tag}>"
    replacement = f"<{tag}>{value}</{tag}>"
    new_text, n = re.subn(pattern, replacement, text, count=1, flags=re.S)
    if n == 0:
        raise SystemExit(f"no <{tag}> element in {xml_path}")
    xml_path.write_text(new_text, encoding="utf-8")


def make_zip(output_path: Path, inputs: list[str]) -> None:
    with zipfile.ZipFile(output_path, "w", zipfile.ZIP_DEFLATED) as zf:
        for item in inputs:
            p = Path(item)
            if p.is_dir():
                for f in sorted(p.rglob("*")):
                    if f.is_file():
                        zf.write(f, arcname=f.as_posix())
            elif p.is_file():
                zf.write(p, arcname=p.name)
            else:
                raise FileNotFoundError(f"zip: no such file or directory: {item}")


def asks_for_encryption(xml: bytes) -> bool:
    """The packager's own test: a <config><script> with encryption="2"."""
    try:
        root = ElementTree.fromstring(xml)
    except ElementTree.ParseError:
        return False
    return root.find('config/script[@encryption="2"]') is not None


def must_be_encrypted(build: str) -> bool:
    return build == "drivercentral" or (Path("build") / build / ".encrypted").exists()


def check_encrypted(build: str, folder: str = "") -> int:
    if not must_be_encrypted(build):
        return 0
    c4z_dir = Path(folder) if folder else Path("dist") / build / "c4z"
    packages = sorted(c4z_dir.glob("*.c4z"))
    if not packages:
        print(f"Error: {c4z_dir} has no package to check", file=sys.stderr)
        return 1
    problems = []
    for c4z in packages:
        with zipfile.ZipFile(c4z) as zf:
            names = set(zf.namelist())
            xml = zf.read("driver.xml") if "driver.xml" in names else b""
        if "driver.lua.encrypted" not in names:
            problems.append(f"{c4z} has no driver.lua.encrypted")
        if "driver.lua" in names:
            problems.append(f"{c4z} holds driver.lua in plain text")
        if not asks_for_encryption(xml):
            problems.append(f"{c4z}'s driver.xml does not ask for encryption")
    for problem in problems:
        print(f"Error: {problem}", file=sys.stderr)
    if problems:
        return 1
    print(f"{build}: {len(packages)} packages, each encrypted")
    return 0


AGPL_NAME = "GNU AGPL-3.0"
# However a notice words it: GNU AGPL-3.0, AGPL v3, AGPLv3, GNU Affero General Public License.
NAMES_AGPL = re.compile(r"\bAGPL|Affero General Public License", re.IGNORECASE)
OSS_FIX = (
    "The oss build is under the GNU AGPL-3.0, as the repo's LICENSE is. In each"
    " drivers/*/driver.xml <copyright>, and in the copyright comment that starts each"
    ' driver\'s www/documentation/index.md, put "Licensed under the GNU AGPL-3.0." in'
    ' place of "All rights reserved." (CONTRIBUTING.md, Distributions).'
)
RESERVED_FIX = (
    'A DriverCentral build turns "Licensed under the GNU AGPL-3.0." after "Copyright"'
    ' into "All rights reserved.". Word each copyright notice that way, and keep any'
    " other mention of the AGPL inside #ifdef OSS (CONTRIBUTING.md, Distributions)."
)


def agpl_problems(c4z: Path, zf: zipfile.ZipFile) -> list[str]:
    problems = []
    names = zf.namelist()
    if "LICENSE" not in names:
        problems.append(f"{c4z} has no LICENSE")
    try:
        xml = zf.read("driver.xml") if "driver.xml" in names else b""
        notice = ElementTree.fromstring(xml).findtext("copyright") or ""
    except ElementTree.ParseError:
        notice = ""
    if not NAMES_AGPL.search(notice):
        problems.append(
            f"{c4z}'s driver.xml <copyright> does not name the {AGPL_NAME}: {notice!r}"
        )
    return problems


def reserved_problems(c4z: Path, zf: zipfile.ZipFile) -> list[str]:
    """A LICENSE, or a text file that names the AGPL. Images and encrypted Lua aren't text."""
    problems = []
    for name in zf.namelist():
        if name == "LICENSE":
            problems.append(f"{c4z} holds a LICENSE")
            continue
        try:
            text = zf.read(name).decode("utf-8")
        except UnicodeDecodeError:
            continue
        if NAMES_AGPL.search(text):
            problems.append(f"{c4z}'s {name} names the AGPL")
    return problems


def check_license(build: str) -> int:
    c4z_dir = Path("dist") / build / "c4z"
    packages = sorted(c4z_dir.glob("*.c4z"))
    if not packages:
        print(f"Error: {c4z_dir} has no package to check", file=sys.stderr)
        return 1
    problems = []
    for c4z in packages:
        with zipfile.ZipFile(c4z) as zf:
            if build == "oss":
                problems += agpl_problems(c4z, zf)
            else:
                problems += reserved_problems(c4z, zf)
    for problem in problems:
        print(f"Error: {problem}", file=sys.stderr)
    if problems:
        print(OSS_FIX if build == "oss" else RESERVED_FIX, file=sys.stderr)
        return 1
    if build == "oss":
        print(
            f"{build}: {len(packages)} packages, each under the {AGPL_NAME} with its LICENSE"
        )
    else:
        print(f"{build}: {len(packages)} packages, none naming the AGPL")
    return 0


TAG_VERSION = re.compile(
    r"v([0-9]{4}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01]))(?:-.+)?"
)


def tag_version(tag: str) -> int:
    match = TAG_VERSION.fullmatch(tag)
    if not match:
        print(
            f"Error: tag {tag} is not vYYYYMMDD or vYYYYMMDD-suffix, so it cannot give the driver version",
            file=sys.stderr,
        )
        return 1
    print(f"DRIVER_VERSION={match.group(1)}")
    print(f"Stamping driver version {match.group(1)} from tag {tag}", file=sys.stderr)
    return 0


def next_tag(tags: list[str], today: date, pre_release: bool = False) -> int:
    parsed = [
        (int(m.group(1)), "-" in tag)
        for tag, m in zip(tags, map(TAG_VERSION.fullmatch, tags))
        if m
    ]
    taken = [number for number, _ in parsed]
    version = int(today.strftime("%Y%m%d"))
    if taken and max(taken) >= version:
        latest = date(max(taken) // 10000, max(taken) // 100 % 100, max(taken) % 100)
        version = int((latest + timedelta(days=1)).strftime("%Y%m%d"))
    if pre_release:
        final = max((number for number, pre in parsed if not pre), default=0)
        candidates = sum(1 for number, pre in parsed if pre and number > final)
        print(f"v{version}-rc{candidates + 1}")
    else:
        print(f"v{version}")
    return 0


def check_pdfs(build: str) -> int:
    docs = Path("dist") / build / "docs"
    pdfs = list(docs.rglob("*.pdf"))
    if not pdfs:
        print(f"Error: {docs} has no PDF", file=sys.stderr)
        return 1
    print(f"{build}: {len(pdfs)} PDFs")
    return 0


# The most a released GitHub updater can download: its plain transfer fails past 4 MiB.
MAX_C4Z_BYTES = 4_194_304


def check_size(build: str) -> int:
    problems = []
    for c4z in sorted((Path("dist") / build / "c4z").glob("*.c4z")):
        size = c4z.stat().st_size
        if size > MAX_C4Z_BYTES:
            problems.append(f"{c4z} is {size:,} bytes, over {MAX_C4Z_BYTES:,}")
    for problem in problems:
        print(f"Error: {problem}", file=sys.stderr)
    if problems:
        print("make images compresses the committed PNGs.", file=sys.stderr)
        return 1
    return 0


def c4z_version(c4z: Path) -> str:
    with zipfile.ZipFile(c4z) as zf:
        xml = zf.read("driver.xml") if "driver.xml" in zf.namelist() else b""
    try:
        return ElementTree.fromstring(xml).findtext("version") or ""
    except ElementTree.ParseError:
        return ""


def check_version(build: str, version: str) -> int:
    packages = sorted((Path("dist") / build / "c4z").glob("*.c4z"))
    if not packages:
        print(f"Error: dist/{build}/c4z has no package to check", file=sys.stderr)
        return 1
    problems = []
    for c4z in packages:
        got = c4z_version(c4z)
        if got != version:
            problems.append(f"{c4z} has driver version {got!r}, expected {version!r}")
    for problem in problems:
        print(f"Error: {problem}", file=sys.stderr)
    if problems:
        return 1
    print(f"{build}: {len(packages)} packages, each at version {version}")
    return 0


# lib/conditionals.lua's SORT_ORDER_START: GetConditionals numbers its own from just above it.
SORT_ORDER_START = 1000


def check_sort_order(xml_paths: list[str]) -> int:
    problems = []
    for path in xml_paths:
        seen = {}
        for conditional in ElementTree.parse(path).getroot().iter("conditional"):
            name = conditional.findtext("name") or conditional.findtext("id") or "?"
            try:
                order = int((conditional.findtext("sort_order") or "").strip())
            except ValueError:
                problems.append(
                    f"{path}: conditional {name} has no whole-number <sort_order>"
                )
                continue
            if order > SORT_ORDER_START:
                problems.append(
                    f"{path}: conditional {name} has <sort_order>{order}, above"
                    f" {SORT_ORDER_START}, where GetConditionals numbers its own"
                )
            if order in seen:
                problems.append(
                    f"{path}: conditional {name} has <sort_order>{order}, as {seen[order]} does"
                )
            seen.setdefault(order, name)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        print(
            "Composer lists a device's conditionals in order only when every one has a sort_order.",
            file=sys.stderr,
        )
    return 1 if problems else 0


def main() -> int:
    args = sys.argv[1:]
    cmd, rest = (args[0], args[1:]) if args else ("", [])
    if cmd == "xml-get-name" and len(rest) == 1:
        xml_get_name(Path(rest[0]).resolve())
    elif cmd == "c4z-filename" and len(rest) == 1:
        print(c4z_filename(Path(rest[0])))
    elif cmd == "xml-set" and len(rest) == 3:
        xml_set(Path(rest[0]).resolve(), rest[1], rest[2])
    elif cmd == "zip" and len(rest) >= 2:
        make_zip(Path(rest[0]).resolve(), rest[1:])
    elif cmd == "check-encrypted" and len(rest) in (1, 2):
        return check_encrypted(*rest)
    elif cmd == "check-license" and len(rest) == 1:
        return check_license(rest[0])
    elif cmd == "tag-version" and len(rest) == 1:
        return tag_version(rest[0])
    elif cmd == "next-tag" and rest in ([], ["--pre-release"]):
        return next_tag(
            sys.stdin.read().split(), date.today(), rest == ["--pre-release"]
        )
    elif cmd == "check-pdfs" and len(rest) == 1:
        return check_pdfs(rest[0])
    elif cmd == "check-size" and len(rest) == 1:
        return check_size(rest[0])
    elif cmd == "check-version" and len(rest) == 2:
        return check_version(rest[0], rest[1])
    elif cmd == "check-sort-order" and rest:
        return check_sort_order(rest)
    else:
        print(__doc__, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
