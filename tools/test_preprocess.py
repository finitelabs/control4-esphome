#!/usr/bin/env python3
"""Tests for tools/preprocess.py: its directives, the shared doc images, the
encryption a build ends with, and the check that the Build workflow passes the
declared build secrets.
"""

import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent))
import preprocess  # noqa: E402
from preprocess import (  # noqa: E402
    ENCRYPTED_MARKER,
    add_license,
    add_shared_doc_images,
    check_build_secrets,
    finish_build,
    packaged_driver_names,
    process_file,
    reserve_rights,
    resolve_build_secrets,
)


class EmbedDirectiveTest(unittest.TestCase):
    def _process(self, content, frag=None, fragname="frag.xml", conditions=None):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = Path(tmp.name)
        if frag is not None:
            (d / fragname).write_text(frag, encoding="utf-8")
        f = d / "driver.xml"
        f.write_text(content, encoding="utf-8")
        process_file(f, conditions if conditions is not None else {"OSS"})
        return f.read_text(encoding="utf-8")

    def test_embed_expands_the_fragment_inline(self):
        out = self._process(
            "<binding_keys>\n  <!-- #embed frag.xml -->\n</binding_keys>\n",
            frag="  <key>A</key>\n  <key>B</key>\n",
        )
        self.assertIn("<key>A</key>", out)
        self.assertIn("<key>B</key>", out)
        self.assertNotIn("#embed", out)

    def test_directives_inside_the_fragment_are_processed(self):
        frag = "<!-- #ifdef OSS -->\n<oss/>\n<!-- #else -->\n<dc/>\n<!-- #endif -->\n"
        out = self._process(
            "<r>\n<!-- #embed frag.xml -->\n</r>\n", frag=frag, conditions={"OSS"}
        )
        self.assertIn("<oss/>", out)
        self.assertNotIn("<dc/>", out)

    def test_missing_embed_target_is_a_hard_error(self):
        with self.assertRaises(ValueError):
            self._process("<r>\n  <!-- #embed does-not-exist.xml -->\n</r>\n")

    def test_embed_changelog_is_not_swallowed_by_the_generic_handler(self):
        # #embed-changelog is a distinct directive (no space after #embed); it must
        # still resolve against the repo CHANGELOG rather than error as a missing path.
        out = self._process("<r>\n<!-- #embed-changelog -->\n</r>\n")
        self.assertNotIn("#embed-changelog", out)
        self.assertIn("Changelog", out)


class DriverFilenamesDirectiveTest(unittest.TestCase):
    def _process(self, content, driver_names):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        f = Path(tmp.name) / "driver.lua"
        f.write_text(content, encoding="utf-8")
        process_file(f, {"OSS"}, driver_names=driver_names)
        return f.read_text(encoding="utf-8")

    def test_expands_to_one_line_per_packaged_driver(self):
        out = self._process(
            "LIST = {\n  -- #driver-filenames\n}\n", ["hub", "hub_light"]
        )
        self.assertEqual(out, 'LIST = {\n  "hub.c4z",\n  "hub_light.c4z",\n}\n')

    def test_left_in_place_while_the_drivers_are_unknown(self):
        out = self._process("LIST = {\n  -- #driver-filenames\n}\n", None)
        self.assertEqual(out, "LIST = {\n  -- #driver-filenames\n}\n")

    def test_a_leftover_variant_filenames_line_fails_the_build(self):
        with self.assertRaisesRegex(ValueError, "lib.driver-filenames"):
            self._process(
                'LIST = {\n  "hub.c4z",\n  -- #variant-filenames hub_fan\n}\n', ["hub"]
            )

    def test_dropped_with_a_branch_the_build_leaves_out(self):
        out = self._process(
            "--#ifdef DRIVERCENTRAL\nLIST = {\n  -- #driver-filenames\n}\n--#endif\n",
            ["hub"],
        )
        self.assertEqual(out, "")


class EmbeddedDriversTest(unittest.TestCase):
    """`#embedded-drivers` lists each host's embedded drivers under their package names."""

    def _tmp(self) -> Path:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        return Path(tmp.name)

    def test_expands_to_one_line_per_host(self):
        f = self._tmp() / "embedded.lua"
        f.write_text(
            "local EMBEDDED = {\n  -- #embedded-drivers\n}\n", encoding="utf-8"
        )
        process_file(f, {"OSS"}, embedded={"hub": ["hub_light", "hub_lock"]})
        self.assertEqual(
            f.read_text(encoding="utf-8"),
            'local EMBEDDED = {\n  ["hub.c4z"] = { "hub_light.c4z", "hub_lock.c4z" },\n}\n',
        )

    def test_left_in_place_while_unknown(self):
        f = self._tmp() / "embedded.lua"
        f.write_text(
            "local EMBEDDED = {\n  -- #embedded-drivers\n}\n", encoding="utf-8"
        )
        process_file(f, {"OSS"})
        self.assertEqual(
            f.read_text(encoding="utf-8"),
            "local EMBEDDED = {\n  -- #embedded-drivers\n}\n",
        )

    def test_reads_the_answer_and_each_package_name(self):
        root = self._tmp()
        (root / ".copier-answers.yml").write_text(
            "_commit: v1\nembedded_drivers: hub:hub_light,gone other:x\n",
            encoding="utf-8",
        )
        for folder, name in [("hub", "hub.main"), ("hub_light", "hub.light")]:
            (root / "drivers" / folder).mkdir(parents=True)
            (root / "drivers" / folder / "driver.c4zproj").write_text(
                f'<Driver type="c4z" name="{name}" squishLua="true">',
                encoding="utf-8",
            )
        pairs = preprocess.embedded_pairs(root / ".copier-answers.yml")
        self.assertEqual(pairs, [("hub", ["hub_light", "gone"]), ("other", ["x"])])
        self.assertEqual(
            preprocess.embedded_drivers(
                preprocess.package_names(root / "drivers", {"OSS"}), pairs
            ),
            {"hub.main": ["hub.light"]},
        )

    def test_reads_an_answer_folded_onto_more_lines_and_merges_a_host(self):
        root = self._tmp()
        (root / ".copier-answers.yml").write_text(
            "_commit: v1\nembedded_drivers: hub:hub_light other:x\n"
            "  hub:hub_lock\nfixed: true\n",
            encoding="utf-8",
        )
        self.assertEqual(
            preprocess.embedded_pairs(root / ".copier-answers.yml"),
            [("hub", ["hub_light", "hub_lock"]), ("other", ["x"])],
        )

    def test_no_answer_embeds_nothing(self):
        root = self._tmp()
        self.assertEqual(preprocess.embedded_pairs(root / ".copier-answers.yml"), [])
        (root / ".copier-answers.yml").write_text("_commit: v1\n", encoding="utf-8")
        self.assertEqual(preprocess.embedded_pairs(root / ".copier-answers.yml"), [])


class DirectiveGapsTest(unittest.TestCase):
    # How mdformat writes a top-level DriverCentral-only entry in a docs Index.
    INDEX = (
        "- [Setup](#setup)\n"
        "  - [Connections](#connections)\n"
        "\n<!-- #ifdef DRIVERCENTRAL -->\n\n"
        "- [Developer Information](#developer-information)\n"
        "\n<!-- #endif -->\n\n"
        "- [Support](#support)\n"
    )

    def _process(self, content, conditions, name="index.md"):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        f = Path(tmp.name) / name
        f.write_text(content, encoding="utf-8")
        process_file(f, conditions)
        return f.read_text(encoding="utf-8")

    def test_a_list_without_the_entry_stays_tight(self):
        self.assertEqual(
            self._process(self.INDEX, {"OSS"}),
            "- [Setup](#setup)\n  - [Connections](#connections)\n- [Support](#support)\n",
        )

    def test_a_list_with_the_entry_stays_tight(self):
        self.assertEqual(
            self._process(self.INDEX, {"DRIVERCENTRAL"}),
            "- [Setup](#setup)\n"
            "  - [Connections](#connections)\n"
            "- [Developer Information](#developer-information)\n"
            "- [Support](#support)\n",
        )

    def test_a_loose_list_keeps_its_blank_line_between_items(self):
        doc = "1. One\n\n1. Two\n\n<!-- #ifdef DRIVERCENTRAL -->\n\n1. Three\n\n<!-- #endif -->\n\n1. Four\n"
        self.assertEqual(self._process(doc, {"OSS"}), "1. One\n\n1. Two\n\n1. Four\n")

    def test_paragraphs_stay_apart(self):
        doc = "One.\n\n<!-- #ifdef DRIVERCENTRAL -->\n\nTwo.\n\n<!-- #else -->\n\nThree.\n\n<!-- #endif -->\n\nFour.\n"
        self.assertEqual(self._process(doc, {"OSS"}), "One.\n\nThree.\n\nFour.\n")
        self.assertEqual(
            self._process(doc, {"DRIVERCENTRAL"}), "One.\n\nTwo.\n\nFour.\n"
        )

    def test_a_paragraph_after_a_list_stays_out_of_it(self):
        doc = "- One\n\n<!-- #ifdef DRIVERCENTRAL -->\n\n- Two\n\n<!-- #endif -->\n\nAfter.\n"
        self.assertEqual(self._process(doc, {"OSS"}), "- One\n\nAfter.\n")

    def test_a_directive_inside_an_item_leaves_no_blank_line(self):
        doc = (
            "  - [Properties](#properties)\n"
            "    <!-- #ifdef DRIVERCENTRAL -->\n"
            "    - [Cloud](#cloud)\n"
            "    <!-- #endif -->\n"
            "    - [Settings](#settings)\n"
        )
        self.assertEqual(
            self._process(doc, {"OSS"}),
            "  - [Properties](#properties)\n    - [Settings](#settings)\n",
        )

    def test_other_files_keep_their_blank_lines(self):
        doc = (
            "<a/>\n\n<!-- #ifdef DRIVERCENTRAL -->\n\n<b/>\n\n<!-- #endif -->\n\n<c/>\n"
        )
        self.assertEqual(
            self._process(doc, {"OSS"}, name="driver.xml"), "<a/>\n\n\n<c/>\n"
        )


class PackagedDriverNamesTest(unittest.TestCase):
    def _drivers(self, projects):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = Path(tmp.name)
        for name, project in projects.items():
            (d / name).mkdir()
            if project is not None:
                (d / name / "driver.c4zproj").write_text(project, encoding="utf-8")
        return d

    def test_names_come_from_the_project_resolved_for_the_build(self):
        dev = (
            "<!-- #ifdef OSS -->\n"
            '<Driver type="c4z" name="hc_oss">\n'
            "<!-- #else -->\n"
            '<Driver type="c4z" name="hc">\n'
            "<!-- #endif -->\n"
            "</Driver>\n"
        )
        plain = '<Driver type="c4z" name="hc_light" squishLua="true">\n</Driver>\n'
        projects = {"hc": dev, "hc_light": plain, "notes": None}
        self.assertEqual(
            packaged_driver_names(self._drivers(projects), {"DRIVERCENTRAL"}),
            ["hc", "hc_light"],
        )
        self.assertEqual(
            packaged_driver_names(self._drivers(projects), {"OSS"}),
            ["hc_light", "hc_oss"],
        )

    def test_a_project_without_a_name_is_a_hard_error(self):
        d = self._drivers({"hc": '<Driver type="c4z">\n</Driver>\n'})
        with self.assertRaises(ValueError):
            packaged_driver_names(d, {"OSS"})


class SharedDocImagesTest(unittest.TestCase):
    def test_a_doc_that_links_a_shared_image_without_its_own_gets_it(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = Path(tmp.name)
        shared = d / "shared"
        shared.mkdir()
        (shared / "check-drivers.png").write_bytes(b"shared")
        link = '<img src="./images/check-drivers.png"/>\n'
        for driver, doc in {
            "linked": link,
            "own": link,
            "unlinked": "# Docs\n",
        }.items():
            (d / "drivers" / driver / "www" / "documentation").mkdir(parents=True)
            (d / "drivers" / driver / "www" / "documentation" / "index.md").write_text(
                doc, encoding="utf-8"
            )
        own = d / "drivers" / "own" / "www" / "documentation" / "images"
        own.mkdir()
        (own / "check-drivers.png").write_bytes(b"own")

        add_shared_doc_images(d, shared)

        def image(driver):
            path = d / "drivers" / driver / "www/documentation/images/check-drivers.png"
            return path.read_bytes() if path.exists() else None

        self.assertEqual(image("linked"), b"shared")
        self.assertEqual(image("own"), b"own")
        self.assertIsNone(image("unlinked"))


class LicenseTest(unittest.TestCase):
    AGPL = "Copyright 2026 Probe. Licensed under the GNU AGPL-3.0."

    def _build(
        self,
        project='<Driver type="c4z" name="probe">\n  <Items>\n  </Items>\n</Driver>\n',
    ):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = Path(tmp.name)
        self.driver = d / "build" / "drivers" / "probe"
        (self.driver / "www" / "documentation").mkdir(parents=True)
        (self.driver / "driver.xml").write_text(
            f"<devicedata>\n  <copyright>{self.AGPL}</copyright>\n</devicedata>\n",
            encoding="utf-8",
        )
        (self.driver / "www" / "documentation" / "index.md").write_text(
            f"<!-- {self.AGPL} -->\n\nLicensed under the GNU AGPL-3.0.\n",
            encoding="utf-8",
        )
        (self.driver / "driver.c4zproj").write_text(project, encoding="utf-8")
        self.license = d / "LICENSE"
        self.license.write_text("GNU AFFERO GENERAL PUBLIC LICENSE\n", encoding="utf-8")
        return d / "build"

    def _read(self, name):
        return (self.driver / name).read_text(encoding="utf-8")

    def test_the_oss_build_lists_the_license_in_each_driver(self):
        build = self._build()
        add_license(build / "drivers", self.license)
        self.assertEqual(self._read("LICENSE"), "GNU AFFERO GENERAL PUBLIC LICENSE\n")
        self.assertIn(
            '<Item type="file" name="LICENSE"/>', self._read("driver.c4zproj")
        )

    def test_a_project_with_no_items_stops_the_oss_build(self):
        build = self._build('<Driver type="c4z" name="probe"/>\n')
        with self.assertRaises(SystemExit):
            add_license(build / "drivers", self.license)

    def test_another_build_reserves_all_rights_in_its_copyright_notices(self):
        build = self._build()
        reserve_rights(build)
        reserved = "Copyright 2026 Probe. All rights reserved."
        self.assertIn(f"<copyright>{reserved}</copyright>", self._read("driver.xml"))
        doc = self._read("www/documentation/index.md")
        self.assertTrue(doc.startswith(f"<!-- {reserved} -->\n"))
        self.assertIn("\nLicensed under the GNU AGPL-3.0.\n", doc)


class FinishBuildTest(unittest.TestCase):
    def _build(self, lua='print("hi")\n'):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = Path(tmp.name)
        (d / "drivers" / "probe").mkdir(parents=True)
        (d / "drivers" / "probe" / "driver.xml").write_text(
            '<devicedata>\n  <config>\n    <script file="driver.lua" jit="1"/>\n  </config>\n</devicedata>\n',
            encoding="utf-8",
        )
        (d / "drivers" / "probe" / "driver.lua").write_text(lua, encoding="utf-8")
        return d

    def _encrypted(self, d):
        xml = (d / "drivers" / "probe" / "driver.xml").read_text(encoding="utf-8")
        return 'encryption="2"' in xml, (d / ENCRYPTED_MARKER).exists()

    def test_a_driverCentral_build_is_encrypted_with_no_secret(self):
        d = self._build()
        finish_build(d, {"DRIVERCENTRAL"}, {})
        self.assertEqual(self._encrypted(d), (True, True))

    def test_an_oss_build_with_no_secret_is_not(self):
        d = self._build()
        finish_build(d, {"OSS"}, {"UNUSED_SECRET": "value"})
        self.assertEqual(self._encrypted(d), (False, False))

    def test_any_build_that_takes_a_secret_is(self):
        d = self._build('KEY = "__PROBE_SECRET__"\n')
        finish_build(d, {"OSS"}, {"PROBE_SECRET": "value"})
        self.assertEqual(self._encrypted(d), (True, True))
        self.assertIn(
            '"value"',
            (d / "drivers" / "probe" / "driver.lua").read_text(encoding="utf-8"),
        )


class ResolveBuildSecretsTest(unittest.TestCase):
    def _repo(self, lua):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        (root / ".env.default").write_text(
            "RBS_PROBE_DC=\nRBS_PROBE_OWN=\n", encoding="utf-8"
        )
        build = root / "build" / "oss"
        (build / "drivers" / "probe").mkdir(parents=True)
        (build / "drivers" / "probe" / "driver.lua").write_text(lua, encoding="utf-8")
        return root, build

    def _resolve(self, root, build):
        env = {"REQUIRE_SECRETS": "1"}
        with mock.patch.dict(os.environ, env), mock.patch.object(
            preprocess, "build_secret", return_value=""
        ), contextlib.redirect_stdout(io.StringIO()):
            return resolve_build_secrets(root, build)

    def test_a_tag_build_needs_no_secret_its_files_do_not_hold(self):
        root, build = self._repo('print("oss")\n')
        self.assertEqual(
            self._resolve(root, build), {"RBS_PROBE_DC": "", "RBS_PROBE_OWN": ""}
        )

    def test_a_tag_build_needs_each_secret_its_files_hold(self):
        root, build = self._repo('KEY = "__RBS_PROBE_OWN__"\n')
        with self.assertRaises(SystemExit) as raised:
            self._resolve(root, build)
        self.assertIn("RBS_PROBE_OWN", str(raised.exception))
        self.assertNotIn("RBS_PROBE_DC", str(raised.exception))


class CheckBuildSecretsTest(unittest.TestCase):
    def _repo(self, declared, passed):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        d = Path(tmp.name)
        (d / ".env.default").write_text(
            "# CI probe\n" + "".join(f"{name}=\n" for name in declared),
            encoding="utf-8",
        )
        workflow = d / ".github" / "workflows" / "build.yml"
        workflow.parent.mkdir(parents=True)
        env = "".join(
            f"          {name}: ${{{{ secrets.{name} }}}}\n" for name in passed
        )
        workflow.write_text(
            "      - name: Build\n        run: make build\n        env:\n" + env,
            encoding="utf-8",
        )
        return d

    def _check(self, d):
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            code = check_build_secrets(d)
        return code, err.getvalue()

    def test_the_same_names_pass(self):
        d = self._repo(
            ["SUPPORT_CODE_SECRET", "API_KEY"], ["API_KEY", "SUPPORT_CODE_SECRET"]
        )
        self.assertEqual(self._check(d), (0, ""))

    def test_no_secrets_at_all_pass(self):
        self.assertEqual(self._check(self._repo([], [])), (0, ""))

    def test_a_declared_secret_the_workflow_does_not_pass_fails(self):
        code, err = self._check(
            self._repo(["SUPPORT_CODE_SECRET", "API_KEY"], ["SUPPORT_CODE_SECRET"])
        )
        self.assertEqual(code, 1)
        self.assertIn(".env.default declares API_KEY", err)
        self.assertIn("extra_build_secrets", err)

    def test_a_passed_secret_nothing_declares_fails(self):
        code, err = self._check(
            self._repo(["SUPPORT_CODE_SECRET"], ["SUPPORT_CODE_SECRET", "GITHUB_TOKEN"])
        )
        self.assertEqual(code, 1)
        self.assertIn("build.yml passes GITHUB_TOKEN", err)

    def test_spaces_inside_the_expression_count(self):
        d = self._repo(["API_KEY"], [])
        (d / ".github" / "workflows" / "build.yml").write_text(
            "        env:\n          API_KEY: ${{secrets.API_KEY}}\n", encoding="utf-8"
        )
        self.assertEqual(self._check(d)[0], 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
