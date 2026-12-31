#!/usr/bin/env python3

# Keeps PEP 604 annotations (`list[str] | None`) readable on the documented 3.9
# floor, where they would otherwise raise TypeError at import.
from __future__ import annotations

import argparse
import itertools
import json
import os
import shutil
import re
import subprocess
import sys
from pathlib import Path

# Where process_file removed a directive line, until close_directive_gaps resolves it.
REMOVED = object()
LIST_ITEM = re.compile(r"^\s*([-*+]|\d{1,9}[.)])(\s|$)")


def _in_list(line: str) -> bool:
    """Whether `line` is a list item, or an indented line that continues one."""
    if LIST_ITEM.match(line):
        return True
    return line[:1] in (" ", "\t") and not line.lstrip().startswith(
        ("<", "|", ">", "```", "~~~")
    )


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip())


def _blank_before(lines: list, item: int) -> bool | None:
    """
    Whether a blank line separates the list item at `item` from the item before
    it, or None when it is the first item or a removed directive sits there.
    """
    j = item - 1
    if j >= 0 and lines[j] is not REMOVED and lines[j].strip():
        return False
    while j >= 0 and lines[j] is not REMOVED and not lines[j].strip():
        j -= 1
    if j < 0 or lines[j] is REMOVED or not _in_list(lines[j]):
        return None
    return True


def _sibling(lines: list, start: int, step: int, indent: int) -> int | None:
    """The nearest item of the same list from `start`, walking by `step`."""
    i = start
    while 0 <= i < len(lines) and lines[i] is not REMOVED:
        line = lines[i]
        if line.strip():
            if not _in_list(line) or _indent(line) < indent:
                return None
            if LIST_ITEM.match(line) and _indent(line) == indent:
                return i
        i += step
    return None


def _loose(out: list[str], lines: list, after: int, indent: int) -> bool:
    """
    Whether the list a directive sat in separates its items with blank lines,
    as its items on either side of the directive show; tight when none do.
    """
    before = _sibling(out, len(out) - 1, -1, indent)
    if before is not None and (gap := _blank_before(out, before)) is not None:
        return gap
    following = _sibling(lines, after + 1, 1, indent)
    if following is not None and (gap := _blank_before(lines, following)) is not None:
        return gap
    return False


def close_directive_gaps(lines: list) -> list[str]:
    """
    Resolve the blank lines around each removed directive in Markdown. mdformat
    puts one on each side of a directive, so its removal from between two list
    items leaves a gap that spaces the whole list out; there the gap becomes what
    the list's other items have. Anywhere else the blank lines collapse to one,
    which keeps the blocks on either side apart.
    """
    out: list[str] = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if line is not REMOVED and line.strip():
            out.append(line)
            i += 1
            continue
        j = i
        while j < len(lines) and (lines[j] is REMOVED or not lines[j].strip()):
            j += 1
        run = lines[i:j]
        blanks = [blank for blank in run if blank is not REMOVED]
        following = lines[j] if j < len(lines) else None
        if len(blanks) == len(run):
            out.extend(run)
        elif (
            out
            and _in_list(out[-1])
            and following is not None
            and LIST_ITEM.match(following)
        ):
            if _loose(out, lines, j, _indent(following)):
                out.extend(blanks[:1])
        else:
            out.extend(blanks[:1])
        i = j
    return out


def process_file(
    file_path: Path,
    conditions: set[str],
    passthrough_unknown: bool = False,
    driver_names: list[str] | None = None,
    embedded: dict[str, list[str]] | None = None,
) -> None:
    """
    Process a file for conditional directives.

    Args:
        file_path: Path to the file to process
        conditions: Set of conditions to check against, e.g., {"DRIVERCENTRAL"} or {"OSS"}
        passthrough_unknown: If True, directives referencing conditions not in
            the conditions set are passed through unchanged (directive lines and
            content preserved). Used during variant expansion so that
            distribution-level conditions survive for the next processing pass.
        driver_names: Every driver the build packages, which `#driver-filenames`
            expands to; None leaves the directive in place for a later pass.
        embedded: Each host's package name and the package names of the drivers
            it embeds, which `#embedded-drivers` expands to; None leaves the
            directive in place.
    """
    # Stack to track nested conditions: (condition, parent_including, transparent)
    # transparent=True means this condition is unknown and should be passed through
    condition_stack = []
    # Whether we're currently including lines
    including = True
    # Lines to keep
    output_lines = []

    try:
        with open(file_path, "tr", encoding="utf-8") as f:
            lines = f.readlines()
    except Exception:
        return

    # Regular expressions for different file types
    xml_ifdef_pattern = re.compile(r"^\s*<!--\s*#ifdef\s+(\w+)\s*-->\s*$")
    xml_ifndef_pattern = re.compile(r"^\s*<!--\s*#ifndef\s+(\w+)\s*-->\s*$")
    xml_else_pattern = re.compile(r"^\s*<!--\s*#else\s*-->\s*$")
    xml_endif_pattern = re.compile(r"^\s*<!--\s*#endif\s*-->\s*$")

    lua_ifdef_pattern = re.compile(r"^\s*--\s*#ifdef\s+(\w+)\s*$")
    lua_ifndef_pattern = re.compile(r"^\s*--\s*#ifndef\s+(\w+)\s*$")
    lua_else_pattern = re.compile(r"^\s*--\s*#else\s*$")
    lua_endif_pattern = re.compile(r"^\s*--\s*#endif\s*$")

    slash_ifdef_pattern = re.compile(r"^\s*//\s*#ifdef\s+(\w+)\s*$")
    slash_ifndef_pattern = re.compile(r"^\s*//\s*#ifndef\s+(\w+)\s*$")
    slash_else_pattern = re.compile(r"^\s*//\s*#else\s*$")
    slash_endif_pattern = re.compile(r"^\s*//\s*#endif\s*$")

    # Generic patterns (for other file types)
    generic_ifdef_pattern = re.compile(r"^\s*#ifdef\s+(\w+)\s*$")
    generic_ifndef_pattern = re.compile(r"^\s*#ifndef\s+(\w+)\s*$")
    generic_else_pattern = re.compile(r"^\s*#else\s*$")
    generic_endif_pattern = re.compile(r"^\s*#endif\s*$")

    # Embed changelog pattern, resolved in a pre-pass so that directives
    # inside the changelog are handled by the main processing loop.
    changelog_pattern = re.compile(r"^\s*<!--\s*#embed-changelog\s*-->\s*$")

    # Embed a generated fragment by path (relative to this file's directory),
    # e.g. `<!-- #embed generated/binding_keys.xml -->`. Resolved in the same
    # pre-pass so directives inside the fragment are handled by the main loop.
    embed_pattern = re.compile(r"^\s*<!--\s*#embed\s+(\S+)\s*-->\s*$")

    # One "<driver>.c4z", line per packaged driver (Lua comment style)
    driver_filenames_pattern = re.compile(r"^(\s*)--\s*#driver-filenames\s*$")
    # One `["<host>.c4z"] = { "<driver>.c4z", ... },` line per host (Lua comment style)
    embedded_drivers_pattern = re.compile(r"^(\s*)--\s*#embedded-drivers\s*$")
    # Retired #variant-filenames (Lua comment style)
    variant_filenames_pattern = re.compile(r"^\s*--\s*#variant-filenames\b")

    ifdef_patterns = [
        xml_ifdef_pattern,
        lua_ifdef_pattern,
        slash_ifdef_pattern,
        generic_ifdef_pattern,
    ]
    ifndef_patterns = [
        xml_ifndef_pattern,
        lua_ifndef_pattern,
        slash_ifndef_pattern,
        generic_ifndef_pattern,
    ]
    else_patterns = [
        xml_else_pattern,
        lua_else_pattern,
        slash_else_pattern,
        generic_else_pattern,
    ]
    endif_patterns = [
        xml_endif_pattern,
        lua_endif_pattern,
        slash_endif_pattern,
        generic_endif_pattern,
    ]

    # Pre-pass: expand #embed-changelog directives inline so that any
    # conditional directives inside the changelog are processed by the
    # main loop below (no duplicated ifdef/ifndef logic needed).
    expanded_lines = []
    for line in lines:
        embed_match = embed_pattern.match(line)
        if changelog_pattern.match(line):
            try:
                changelog_path = Path(__file__).parent.parent / "CHANGELOG.md"
                with open(changelog_path, "r", encoding="utf-8") as cf:
                    expanded_lines.extend(cf.readlines())
            except Exception as e:
                print(f"Error embedding changelog in {file_path}: {e}")
        elif embed_match:
            rel_path = embed_match.group(1)
            embed_path = file_path.parent / rel_path
            try:
                with open(embed_path, "r", encoding="utf-8") as ef:
                    expanded_lines.extend(ef.readlines())
            except Exception as e:
                raise ValueError(f"Error embedding {rel_path} in {file_path}: {e}")
        else:
            expanded_lines.append(line)
    lines = expanded_lines

    # The pre-pass doesn't recurse, so an #embed inside an embedded fragment is never
    # expanded. Raise rather than pass it through as a literal comment, matching the
    # missing-fragment raise above.
    for line in lines:
        if embed_pattern.match(line):
            raise ValueError(
                f"Nested #embed is not supported (in a fragment embedded into {file_path})"
            )

    for line in lines:
        # Check for conditional directives
        ifdef_match = next(
            (m for pattern in ifdef_patterns if (m := pattern.match(line))), None
        )
        ifndef_match = next(
            (m for pattern in ifndef_patterns if (m := pattern.match(line))), None
        )
        else_match = next(
            (m for pattern in else_patterns if (m := pattern.match(line))), None
        )
        endif_match = next(
            (m for pattern in endif_patterns if (m := pattern.match(line))), None
        )
        driver_filenames_match = driver_filenames_pattern.match(line)

        # Check for #ifdef
        if ifdef_match:
            line_condition = ifdef_match.group(1)
            transparent = passthrough_unknown and line_condition not in conditions
            condition_stack.append((line_condition, including, transparent))
            if transparent:
                if including:
                    output_lines.append(line)
            else:
                output_lines.append(REMOVED)
                including = including and line_condition in conditions
            continue

        # Check for #ifndef
        if ifndef_match:
            line_condition = ifndef_match.group(1)
            transparent = passthrough_unknown and line_condition not in conditions
            condition_stack.append((line_condition, including, transparent))
            if transparent:
                if including:
                    output_lines.append(line)
            else:
                output_lines.append(REMOVED)
                including = including and line_condition not in conditions
            continue

        # Check for #else
        if else_match:
            if not condition_stack:
                print(f"Error: #else without matching #ifdef/#ifndef in {file_path}")
                continue
            line_condition, parent_including, transparent = condition_stack[-1]
            if transparent:
                if including:
                    output_lines.append(line)
            else:
                output_lines.append(REMOVED)
                including = parent_including and not including
            continue

        # Check for #endif
        if endif_match:
            if not condition_stack:
                print(f"Error: #endif without matching #ifdef/#ifndef in {file_path}")
                continue
            _, parent_including, transparent = condition_stack.pop()
            if transparent:
                if including:
                    output_lines.append(line)
            else:
                output_lines.append(REMOVED)
                including = parent_including if condition_stack else True
            continue

        if including and variant_filenames_pattern.match(line):
            raise ValueError(
                f"{file_path}: #variant-filenames is retired; list the repo's"
                ' drivers with require("lib.driver-filenames"), which the build'
                " writes with every variant in it"
            )

        # #driver-filenames: one line per driver the build packages
        if driver_filenames_match and including and driver_names is not None:
            indent = driver_filenames_match.group(1)
            for name in driver_names:
                output_lines.append(f'{indent}"{name}.c4z",\n')
            continue

        # #embedded-drivers: one line per host and the drivers it embeds
        embedded_match = embedded_drivers_pattern.match(line)
        if embedded_match and including and embedded is not None:
            indent = embedded_match.group(1)
            for host, names in sorted(embedded.items()):
                files = ", ".join(f'"{name}.c4z"' for name in names)
                output_lines.append(f'{indent}["{host}.c4z"] = {{ {files} }},\n')
            continue

        # If we're including this line, add it to the output
        if including:
            output_lines.append(line)

    # Check if we have unmatched conditionals
    if condition_stack:
        print(
            f"Warning: Unmatched conditional directives in {file_path}: {condition_stack}"
        )

    if file_path.suffix == ".md":
        output_lines = close_directive_gaps(output_lines)
    else:
        output_lines = [line for line in output_lines if line is not REMOVED]

    # Write the processed content back to the file
    with open(file_path, "w", encoding="utf-8") as f:
        f.writelines(output_lines)


def replace_template_variables(file_path: Path, variables: dict) -> None:
    """
    Replace __VAR_NAME__ placeholders in a file with variant-specific values.

    Args:
        file_path: Path to the file to process
        variables: Dict of variable name -> value (e.g., {"FAN_SPEED_COUNT": "3"})
    """
    try:
        with open(file_path, "tr", encoding="utf-8") as f:
            content = f.read()
    except Exception:
        return

    for var_name, var_value in variables.items():
        content = content.replace(f"__{var_name}__", var_value)
        # Also replace %%VAR%% syntax (for use in markdown files where __X__
        # is interpreted as bold by markdown formatters)
        content = content.replace(f"%%{var_name}%%", var_value)

    with open(file_path, "w", encoding="utf-8") as f:
        f.write(content)


def compute_cross_product(dimensions: list[list[dict]]) -> list[dict]:
    """
    Compute the cross-product of multiple variant dimensions.

    Each dimension is a list of partial variant definitions. The cross-product
    concatenates suffixes, merges variables, and unions conditions.

    Args:
        dimensions: List of dimension arrays, each containing partial variant dicts

    Returns:
        List of fully-merged variant dicts
    """
    variants = []
    for combo in itertools.product(*dimensions):
        merged = {"suffix": "", "conditions": []}
        for part in combo:
            part = dict(part)  # avoid mutating original
            merged["suffix"] += part.pop("suffix", "")
            merged["conditions"] += part.pop("conditions", [])
            merged.update(part)
        variants.append(merged)
    return variants


def expand_variants(drivers_dir: Path) -> None:
    """
    Expand driver template directories that contain a variants.json file.

    For each variant defined in variants.json (either as a flat "variants" list
    or a "dimensions" cross-product), copies the template directory to
    {driver_name}_{suffix}/ and replaces __VAR_NAME__ placeholders with
    variant-specific values. Variant-level conditions are processed via #ifdef
    directives. The original template directory is then removed.

    If variants.json contains a "pdf" key, a .variant_pdf marker file is
    written to each variant directory for downstream PDF consolidation.

    Args:
        drivers_dir: Path to the drivers directory in the build output
    """

    for driver_dir in sorted(drivers_dir.iterdir()):
        if not driver_dir.is_dir():
            continue
        variants_file = driver_dir / "variants.json"
        if not variants_file.exists():
            continue

        with open(variants_file, "r", encoding="utf-8") as f:
            variants_config = json.load(f)

        # Support "dimensions" (cross-product) or flat "variants" list
        dimensions = variants_config.get("dimensions")
        if dimensions:
            variants = compute_cross_product(dimensions)
        else:
            variants = variants_config.get("variants", [])

        if not variants:
            continue

        pdf_name = variants_config.get("pdf")
        driver_name = driver_dir.name
        print(f"Expanding {len(variants)} variants for {driver_name}")

        # Separate empty-suffix variant from the rest. Non-empty suffixes must
        # be processed first (they copy from unmodified source). An empty-suffix
        # variant is processed last, in place.
        empty_suffix_variant = None
        suffixed_variants = []
        for variant in variants:
            if variant.get("suffix"):
                suffixed_variants.append(variant)
            else:
                empty_suffix_variant = variant

        # Process non-empty suffixes first (copy from clean source)
        for variant in suffixed_variants:
            suffix = variant.pop("suffix")
            conditions = set(variant.pop("conditions", []))
            variant_name = f"{driver_name}_{suffix}"
            variant_dir = drivers_dir / variant_name

            # Copy the template directory to the variant directory
            shutil.copytree(driver_dir, variant_dir)

            # Remove the variants.json from the copy
            (variant_dir / "variants.json").unlink()

            # Replace template variables and process variant conditions
            for root, _, files in os.walk(variant_dir):
                for filename in files:
                    file_path = Path(root) / filename
                    replace_template_variables(file_path, variant)
                    if conditions:
                        process_file(file_path, conditions, passthrough_unknown=True)

            # Write PDF marker if configured
            if pdf_name:
                (variant_dir / ".variant_pdf").write_text(pdf_name, encoding="utf-8")

            print(f"  Generated {variant_dir.name}")

        # Process empty-suffix variant last (in place) or remove original
        if empty_suffix_variant is not None:
            empty_suffix_variant.pop("suffix")
            conditions = set(empty_suffix_variant.pop("conditions", []))
            (driver_dir / "variants.json").unlink(missing_ok=True)

            for root, _, files in os.walk(driver_dir):
                for filename in files:
                    file_path = Path(root) / filename
                    replace_template_variables(file_path, empty_suffix_variant)
                    if conditions:
                        process_file(file_path, conditions, passthrough_unknown=True)

            if pdf_name:
                (driver_dir / ".variant_pdf").write_text(pdf_name, encoding="utf-8")

            print(f"  Generated {driver_dir.name}")
        else:
            shutil.rmtree(driver_dir)


def embedded_pairs(answers: Path) -> list[tuple[str, list[str]]]:
    """
    The `embedded_drivers` answer in `.copier-answers.yml`: each host's driver
    folder and the folders of the drivers it embeds, a host named twice once;
    none without an answers file or an answer. A long answer is folded onto
    indented lines, which are part of it.
    """
    if not answers.is_file():
        return []
    value, found = [], False
    for line in answers.read_text().splitlines():
        if found and line[:1] in (" ", "\t") and line.strip():
            value.append(line.strip())
        elif found:
            break
        elif line.startswith("embedded_drivers:"):
            found = True
            value.append(line[len("embedded_drivers:") :].strip())
    pairs: dict[str, list[str]] = {}
    for pair in " ".join(value).strip("'\"").split():
        host, _, names = pair.partition(":")
        pairs.setdefault(host, []).extend(n for n in names.split(",") if n)
    return list(pairs.items())


def embedded_drivers(
    packages: dict[str, str], pairs: list[tuple[str, list[str]]]
) -> dict[str, list[str]]:
    """
    Each host's package name and the package names of the drivers it embeds.

    Args:
        packages: Each driver folder's package name, as `package_names` reads them
        pairs: Each host folder and the folders it embeds, as `embedded_pairs`
            reads them; a folder this build has no driver for is left out
    """
    embedded = {}
    for host, names in pairs:
        found = [packages[name] for name in names if name in packages]
        if host in packages and found:
            embedded[packages[host]] = found
    return embedded


def package_names(drivers_dir: Path, conditions: set[str]) -> dict[str, str]:
    """
    Each driver folder's package name: its `driver.c4zproj`, its directives
    resolved for this build, names its package in `<Driver name>`.

    Args:
        drivers_dir: The build's drivers directory, after variant expansion
        conditions: Set of enabled conditions
    """
    names = {}
    for driver_dir in sorted(drivers_dir.iterdir()):
        project = driver_dir / "driver.c4zproj"
        if not project.is_file():
            continue
        process_file(project, conditions)
        match = re.search(r'<Driver\b[^>]*\bname="([^"]+)"', project.read_text())
        if not match:
            raise ValueError(f"{project} names no <Driver name>")
        names[driver_dir.name] = match.group(1)
    return names


def packaged_driver_names(drivers_dir: Path, conditions: set[str]) -> list[str]:
    """
    The `.c4z` names a build packages, as `package_names` reads them.

    Args:
        drivers_dir: The build's drivers directory, after variant expansion
        conditions: Set of enabled conditions
    """
    return sorted(package_names(drivers_dir, conditions).values())


def process_directory(
    build_dir: Path,
    conditions: set[str],
    driver_names: list[str] | None = None,
    embedded: dict[str, list[str]] | None = None,
):
    """
    Copy a directory and process all files for conditional directives.

    Args:
        build_dir: Build directory
        conditions: Set of enabled conditions
        driver_names: Every driver the build packages, for `#driver-filenames`
        embedded: Each host and the drivers it embeds, for `#embedded-drivers`
    """
    # Copy and process all files and subdirectories
    for item in os.listdir(build_dir):
        build_item_path = build_dir / item

        if build_item_path.is_dir():
            # Recursively copy and process subdirectories
            process_directory(build_item_path, conditions, driver_names, embedded)
        else:
            # Process the file for conditional directives
            process_file(
                build_item_path,
                conditions,
                driver_names=driver_names,
                embedded=embedded,
            )


def parse_env_file(path: Path) -> dict[str, str]:
    """
    Read KEY=VALUE lines from a dotenv-style file. Blank lines and # comments are
    skipped, an optional leading `export ` is dropped, and one pair of matching
    surrounding quotes is removed from the value.
    """
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export ") :].lstrip()
        key, sep, value = line.partition("=")
        key = key.strip()
        if not sep or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            print(f"Warning: {path.name}: ignoring a line that is not KEY=VALUE")
            continue
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        values[key] = value
    return values


KEYCHAIN_SERVICE = "control4-driver-build"


def keychain_secret(name: str) -> str:
    """
    The build secret `name` from the macOS login Keychain: a generic password with
    service KEYCHAIN_SERVICE and account `name`. "" off macOS or when there is none.
    """
    if sys.platform != "darwin":
        return ""
    try:
        found = subprocess.run(
            [
                "security",
                "find-generic-password",
                "-s",
                KEYCHAIN_SERVICE,
                "-a",
                name,
                "-w",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError:
        return ""
    return found.stdout.strip() if found.returncode == 0 else ""


def build_secret(name: str, local: dict[str, str]) -> str:
    """The build secret `name` from the environment, then `.env` (`local`), then the Keychain."""
    return os.environ.get(name) or local.get(name) or keychain_secret(name)


def used_build_secrets(build_dir: Path, names: list[str]) -> set[str]:
    """The names whose __NAME__ or %%NAME%% placeholder is in a built file."""
    placeholders = {
        name: (f"__{name}__".encode(), f"%%{name}%%".encode()) for name in names
    }
    used: set[str] = set()
    for path in sorted(build_dir.rglob("*")):
        if len(used) == len(placeholders):
            break
        if not path.is_file():
            continue
        content = path.read_bytes()
        for name, marks in placeholders.items():
            if name not in used and any(mark in content for mark in marks):
                used.add(name)
    return used


def resolve_build_secrets(repo_root: Path, build_dir: Path) -> dict[str, str]:
    """
    Resolve each name `.env.default` declares from the environment, then `.env`,
    then the macOS Keychain. A missing value resolves to "" with a warning. When
    REQUIRE_SECRETS is set, a missing value exits if this build's files hold its
    placeholder: a secret only another distribution's code reads is not required.
    Only whether each name was set is printed.
    """
    declared = list(parse_env_file(repo_root / ".env.default"))
    if not declared:
        return {}

    local = parse_env_file(repo_root / ".env")
    required = os.environ.get("REQUIRE_SECRETS", "") not in ("", "0", "false")
    secrets: dict[str, str] = {}
    missing: list[str] = []
    for name in declared:
        value = build_secret(name, local)
        if value:
            print(f"Build secret {name}: set")
        else:
            print(f"Warning: build secret {name} is not set; it builds as empty")
            missing.append(name)
        secrets[name] = value

    if missing and required:
        used = used_build_secrets(build_dir, missing)
        needed = [name for name in missing if name in used]
        if needed:
            raise SystemExit(
                "Error: REQUIRE_SECRETS is set and these build secrets have no value: "
                + ", ".join(needed)
            )
    return secrets


# A secret the Build workflow passes: `NAME: ${{ ... && secrets.NAME || '' }}`.
WORKFLOW_SECRET = re.compile(
    r"\$\{\{[^}]*?\bsecrets\.([A-Za-z_][A-Za-z0-9_]*)[^}]*\}\}"
)


def check_build_secrets(repo_root: Path) -> int:
    """
    Exit 1 unless the Build workflow passes `make build` exactly the build secrets
    `.env.default` declares: one it does not pass builds empty, and one it passes
    without a declaration is a secret no build reads.
    """
    declared = set(parse_env_file(repo_root / ".env.default"))
    workflow = repo_root / ".github" / "workflows" / "build.yml"
    passed = set(WORKFLOW_SECRET.findall(workflow.read_text(encoding="utf-8")))
    problems = []
    if declared - passed:
        problems.append(
            f".env.default declares {', '.join(sorted(declared - passed))}, which"
            " build.yml does not pass: add it to extra_build_secrets and run"
            " copier update, or delete its line if no build reads it"
            " (CONTRIBUTING.md, Build Secrets)"
        )
    if passed - declared:
        problems.append(
            f"build.yml passes {', '.join(sorted(passed - declared))}, which"
            " .env.default does not declare"
        )
    for problem in problems:
        print(f"Error: {problem}", file=sys.stderr)
    if problems:
        return 1
    print(f"build.yml passes the {len(declared)} build secrets .env.default declares")
    return 0


ENCRYPTED_MARKER = ".encrypted"


def substitute_build_secrets(build_dir: Path, secrets: dict[str, str]) -> bool:
    """
    Replace __NAME__ (and %%NAME%%) for each build secret in every built file.

    Works on bytes and rewrites only a file that holds a placeholder, so binary
    files and line endings are left exactly as they are. Returns whether any file
    held one: such a build is encrypted (see encrypt_build).
    """
    pairs = []
    for name, value in secrets.items():
        encoded = value.encode("utf-8")
        pairs.append((f"__{name}__".encode(), encoded))
        pairs.append((f"%%{name}%%".encode(), encoded))
    substituted = False
    for path in sorted(build_dir.rglob("*")):
        if not path.is_file():
            continue
        content = path.read_bytes()
        replaced = content
        for placeholder, encoded in pairs:
            replaced = replaced.replace(placeholder, encoded)
        if replaced != content:
            path.write_bytes(replaced)
            substituted = True
    return substituted


def finish_build(
    build_dir: Path, conditions: set[str], secrets: dict[str, str]
) -> None:
    """
    Substitute the build secrets, then encrypt the build when any was substituted
    or it is a DriverCentral build, which always ships its Lua encrypted.
    """
    if secrets and substitute_build_secrets(build_dir, secrets):
        encrypt_build(build_dir, "build secrets were substituted")
    elif "DRIVERCENTRAL" in conditions:
        encrypt_build(build_dir, "a DriverCentral build")


def encrypt_build(build_dir: Path, why: str) -> None:
    """
    Encrypt every driver's Lua in the build (encrypt_drivers) and write
    ENCRYPTED_MARKER, which tells `make package` to delete the plain-text squished
    Lua it leaves in dist/<build>/source.
    """
    encrypt_drivers(build_dir / "drivers", why)
    (build_dir / ENCRYPTED_MARKER).write_text(f"Encrypted: {why}.\n", encoding="utf-8")


def encrypt_drivers(drivers_dir: Path, why: str) -> None:
    """
    Set encryption="2" on each driver.xml's <script> so the packager encrypts it.

    A secret can sit in a src/ module that any driver squishes in, so every driver
    in the build is encrypted, not only one whose own files held a placeholder.
    """
    script_tag = re.compile(rb"<script\b[^>]*?/?>")
    encryption_attr = re.compile(rb"""\sencryption\s*=\s*(["'])[^"']*\1""")
    for xml_path in sorted(drivers_dir.glob("*/driver.xml")):
        content = xml_path.read_bytes()

        def encrypted(match: "re.Match[bytes]") -> bytes:
            tag = match.group(0)
            if encryption_attr.search(tag):
                return encryption_attr.sub(b' encryption="2"', tag)
            return tag.replace(b"<script", b'<script encryption="2"', 1)

        replaced, count = script_tag.subn(encrypted, content)
        if count == 0:
            raise SystemExit(f"Error: {xml_path} has no <script> to encrypt, and {why}")
        if replaced != content:
            xml_path.write_bytes(replaced)
        print(f"Encrypting {xml_path.parent.name}: {why}")


AGPL_NOTICE = b"Licensed under the GNU AGPL-3.0."
RESERVED_NOTICE = b"All rights reserved."
AGPL_COPYRIGHT = re.compile(rb"(Copyright\b[^\r\n]*?)" + re.escape(AGPL_NOTICE))


def add_license(drivers_dir: Path, license_path: Path) -> None:
    """Copy LICENSE into each driver and list it in its driver.c4zproj, at the .c4z root."""
    for project in sorted(drivers_dir.glob("*/driver.c4zproj")):
        shutil.copyfile(license_path, project.parent / "LICENSE")
        listed, count = re.subn(
            r"<Items>",
            '<Items>\n    <Item type="file" name="LICENSE"/>',
            project.read_text(encoding="utf-8"),
            count=1,
        )
        if count == 0:
            raise SystemExit(f"Error: {project} has no <Items> to list LICENSE in")
        project.write_text(listed, encoding="utf-8")


def reserve_rights(build_dir: Path) -> None:
    """
    End each copyright notice in the build "All rights reserved." in place of
    the AGPL: the copyright holder licenses every edition but OSS separately.
    """
    for path in sorted(build_dir.rglob("*")):
        if not path.is_file():
            continue
        content = path.read_bytes()
        replaced = AGPL_COPYRIGHT.sub(rb"\g<1>" + RESERVED_NOTICE, content)
        if replaced != content:
            path.write_bytes(replaced)


def add_shared_doc_images(build_dir: Path, shared_dir: Path) -> None:
    """
    Copy each image in shared_dir into every driver doc's images/ that links it
    and has no copy of its own, so a driver's docs need not carry the template's
    images. A top-level documentation/ doc is left out: its README takes images
    from the source tree, not the build.

    Args:
        build_dir: Build directory, after its directives are processed
        shared_dir: The template's shared documentation images
    """
    if not shared_dir.is_dir():
        return
    images = sorted(shared_dir.glob("*.png"))
    for doc in build_dir.glob("drivers/*/www/documentation/*.md"):
        text = doc.read_text(encoding="utf-8")
        for image in images:
            dest = doc.parent / "images" / image.name
            if f"images/{image.name}" in text and not dest.exists():
                dest.parent.mkdir(exist_ok=True)
                shutil.copyfile(image, dest)


def main():
    parser = argparse.ArgumentParser(
        description="Build the project with conditional directives."
    )
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument(
        "--drivercentral", action="store_true", help="Enable DRIVERCENTRAL build"
    )
    group.add_argument("--oss", action="store_true", help="Enable OSS build")
    group.add_argument(
        "--check-secrets",
        action="store_true",
        help="Check build.yml passes the build secrets .env.default declares, then exit",
    )
    args = parser.parse_args()

    if args.check_secrets:
        sys.exit(check_build_secrets(Path(__file__).parent.parent))

    if args.drivercentral:
        distribution = "drivercentral"
        conditions = {"DRIVERCENTRAL"}
    elif args.oss:
        distribution = "oss"
        conditions = {"OSS"}
    else:
        distribution = None
        conditions = set()
    assert distribution, "No distribution specified"
    print(f"Building distribution: {distribution} (conditions: {conditions})")

    # Define source and build directories
    repo_root = Path(__file__).parent.parent
    src_dir = repo_root / "src"
    drivers_dir = repo_root / "drivers"
    vendor_dir = repo_root / "vendor"
    documentation_dir = repo_root / "documentation"
    build_dir = repo_root / "build" / distribution

    os.makedirs(build_dir, exist_ok=True)

    # Clean previous builds
    shutil.rmtree(build_dir / "src", ignore_errors=True)
    shutil.rmtree(build_dir / "drivers", ignore_errors=True)
    shutil.rmtree(build_dir / "vendor", ignore_errors=True)
    shutil.rmtree(build_dir / "documentation", ignore_errors=True)
    (build_dir / ENCRYPTED_MARKER).unlink(missing_ok=True)

    shutil.copytree(src_dir, build_dir / "src")
    shutil.copytree(drivers_dir, build_dir / "drivers")
    shutil.copytree(vendor_dir, build_dir / "vendor")

    # Copy documentation if present (optional)
    if documentation_dir.is_dir():
        shutil.copytree(documentation_dir, build_dir / "documentation")

    # Expand template variants before processing conditionals
    expand_variants(build_dir / "drivers")

    packages = package_names(build_dir / "drivers", conditions)
    driver_names = sorted(packages.values())
    embedded = embedded_drivers(
        packages, embedded_pairs(repo_root / ".copier-answers.yml")
    )

    # Copy and process src directory
    process_directory(build_dir, conditions, driver_names, embedded)

    add_shared_doc_images(
        build_dir, repo_root / "resources" / "documentation" / "images"
    )

    if "OSS" in conditions:
        add_license(build_dir / "drivers", repo_root / "LICENSE")
    else:
        reserve_rights(build_dir)

    finish_build(build_dir, conditions, resolve_build_secrets(repo_root, build_dir))

    print(f"Build completed successfully. Output in {build_dir}")


if __name__ == "__main__":
    main()
