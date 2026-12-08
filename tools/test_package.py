#!/usr/bin/env python3
"""Tests for tools/package.py's checks: check-encrypted, which `make package` runs on
every build that must ship its Lua encrypted, check-license, which it runs on every
build, check-sort-order, which `make check`
runs on every driver.xml, and the tag version and post-build checks CI runs.
"""

import contextlib
import io
import os
import sys
import tempfile
import unittest
import zipfile
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from package import (  # noqa: E402
    c4z_filename,
    check_encrypted,
    check_license,
    check_pdfs,
    check_size,
    check_sort_order,
    check_version,
    next_tag,
    tag_version,
)

ENCRYPTED_XML = '<devicedata><config><script encryption="2" file="driver.lua" jit="1"/></config></devicedata>'
PLAIN_XML = (
    '<devicedata><config><script file="driver.lua" jit="1"/></config></devicedata>'
)


class InTempDir(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        cwd = os.getcwd()
        os.chdir(tmp.name)
        self.addCleanup(os.chdir, cwd)

    def _package(self, build, members, name="probe.c4z"):
        c4z = Path("dist") / build / "c4z"
        c4z.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(c4z / name, "w") as zf:
            for member, text in members.items():
                zf.writestr(member, text)

    def _run(self, fn, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = fn(*args)
        return code, out.getvalue(), err.getvalue()


class C4zFilenameTest(InTempDir):
    def test_project_name_selects_the_archive(self):
        project = Path("example_companion") / "driver.c4zproj"
        project.parent.mkdir()
        project.write_text('<Driver type="c4z" name="Example.Companion"/>')
        self.assertEqual(c4z_filename(project), "Example.Companion.c4z")

    def test_invalid_archive_paths_are_rejected(self):
        project = Path("driver.c4zproj")
        for name, package_type in (
            ("", "c4z"),
            ("../fixture", "c4z"),
            ("fixture..child", "c4z"),
            ("fixture/child", "c4z"),
            ("fixture", "c4i"),
        ):
            with self.subTest(name=name, package_type=package_type):
                project.write_text(f'<Driver type="{package_type}" name="{name}"/>')
                with self.assertRaises(SystemExit):
                    c4z_filename(project)


class CheckEncryptedTest(InTempDir):
    def _check(self, build):
        code, _, err = self._run(check_encrypted, build)
        return code, err

    def test_an_encrypted_driverCentral_package_passes(self):
        self._package(
            "drivercentral", {"driver.xml": ENCRYPTED_XML, "driver.lua.encrypted": "x"}
        )
        self.assertEqual(self._check("drivercentral"), (0, ""))

    def test_a_driverCentral_package_with_plain_lua_fails(self):
        self._package(
            "drivercentral", {"driver.xml": ENCRYPTED_XML, "driver.lua": "print(1)"}
        )
        code, err = self._check("drivercentral")
        self.assertEqual(code, 1)
        self.assertIn("no driver.lua.encrypted", err)
        self.assertIn("holds driver.lua in plain text", err)

    def test_a_driver_xml_that_does_not_ask_for_encryption_fails(self):
        self._package(
            "drivercentral", {"driver.xml": PLAIN_XML, "driver.lua.encrypted": "x"}
        )
        code, err = self._check("drivercentral")
        self.assertEqual(code, 1)
        self.assertIn("does not ask for encryption", err)

    def test_a_script_tag_inside_a_comment_does_not_count(self):
        xml = '<devicedata><config><!-- <script encryption="2" file="driver.lua"/> --><script file="driver.lua"/></config></devicedata>'
        self._package("drivercentral", {"driver.xml": xml, "driver.lua.encrypted": "x"})
        code, err = self._check("drivercentral")
        self.assertEqual(code, 1)
        self.assertIn("does not ask for encryption", err)

    def test_a_driverCentral_build_with_no_package_fails(self):
        (Path("dist") / "drivercentral" / "c4z").mkdir(parents=True)
        code, err = self._check("drivercentral")
        self.assertEqual(code, 1)
        self.assertIn("no package to check", err)

    def test_an_oss_build_preprocess_encrypted_is_checked(self):
        (Path("build") / "oss").mkdir(parents=True)
        (Path("build") / "oss" / ".encrypted").write_text(
            "Encrypted: build secrets were substituted.\n"
        )
        self._package("oss", {"driver.xml": PLAIN_XML, "driver.lua": "print(1)"})
        self.assertEqual(self._check("oss")[0], 1)

    def test_a_plain_oss_build_is_left_alone(self):
        self._package("oss", {"driver.xml": PLAIN_XML, "driver.lua": "print(1)"})
        self.assertEqual(self._check("oss"), (0, ""))

    def test_a_folder_given_is_checked_in_place_of_dist(self):
        self._package(
            "drivercentral", {"driver.xml": ENCRYPTED_XML, "driver.lua.encrypted": "x"}
        )
        release = Path("release") / "c4z"
        release.mkdir(parents=True)
        with zipfile.ZipFile(release / "probe.c4z", "w") as zf:
            zf.writestr("driver.xml", ENCRYPTED_XML)
            zf.writestr("driver.lua.encrypted", "x")
            zf.writestr("driver.lua", "print(1)")
        code, _, err = self._run(check_encrypted, "drivercentral", str(release))
        self.assertEqual(code, 1)
        self.assertIn("holds driver.lua in plain text", err)

    def test_an_empty_folder_given_fails(self):
        Path("release").mkdir()
        code, _, err = self._run(check_encrypted, "drivercentral", "release")
        self.assertEqual(code, 1)
        self.assertIn("release has no package to check", err)


AGPL_LICENSE = "GNU AFFERO GENERAL PUBLIC LICENSE\n"


def copyright_xml(notice):
    return f"<devicedata><copyright>Copyright 2026 Probe. {notice}</copyright></devicedata>"


AGPL_XML = copyright_xml("Licensed under the GNU AGPL-3.0.")
RESERVED_XML = copyright_xml("All rights reserved.")


class CheckLicenseTest(InTempDir):
    def _check(self, build):
        code, _, err = self._run(check_license, build)
        return code, err

    def test_an_oss_package_with_the_agpl_and_its_license_passes(self):
        self._package("oss", {"driver.xml": AGPL_XML, "LICENSE": AGPL_LICENSE})
        self.assertEqual(self._check("oss"), (0, ""))

    def test_an_oss_package_without_its_license_fails(self):
        self._package("oss", {"driver.xml": AGPL_XML})
        code, err = self._check("oss")
        self.assertEqual(code, 1)
        self.assertIn("probe.c4z has no LICENSE", err)

    def test_an_oss_package_whose_copyright_reserves_all_rights_fails(self):
        self._package("oss", {"driver.xml": RESERVED_XML, "LICENSE": AGPL_LICENSE})
        code, err = self._check("oss")
        self.assertEqual(code, 1)
        self.assertIn("<copyright> does not name the GNU AGPL-3.0", err)
        self.assertIn(
            'put "Licensed under the GNU AGPL-3.0." in place of "All rights reserved."',
            err,
        )

    def test_an_oss_package_that_words_the_agpl_its_own_way_passes(self):
        for notice in (
            "Licensed under the GNU AGPL v3.",
            "Licensed under the AGPLv3.",
            "Licensed under the GNU Affero General Public License, version 3.",
        ):
            with self.subTest(notice=notice):
                self._package(
                    "oss",
                    {"driver.xml": copyright_xml(notice), "LICENSE": AGPL_LICENSE},
                )
                self.assertEqual(self._check("oss"), (0, ""))

    def test_a_driverCentral_package_that_reserves_all_rights_passes(self):
        self._package(
            "drivercentral",
            {"driver.xml": RESERVED_XML, "www/documentation/index.md": "# Probe\n"},
        )
        self.assertEqual(self._check("drivercentral"), (0, ""))

    def test_a_driverCentral_package_with_a_license_fails(self):
        self._package(
            "drivercentral", {"driver.xml": RESERVED_XML, "LICENSE": AGPL_LICENSE}
        )
        code, err = self._check("drivercentral")
        self.assertEqual(code, 1)
        self.assertIn("probe.c4z holds a LICENSE", err)

    def test_a_driverCentral_package_whose_copyright_names_the_agpl_fails(self):
        self._package("drivercentral", {"driver.xml": AGPL_XML})
        code, err = self._check("drivercentral")
        self.assertEqual(code, 1)
        self.assertIn("probe.c4z's driver.xml names the AGPL", err)

    def test_a_driverCentral_package_whose_docs_name_the_agpl_fails(self):
        self._package(
            "drivercentral",
            {
                "driver.xml": RESERVED_XML,
                "www/documentation/index.html": "<!-- Copyright 2026 Probe. Licensed under the GNU AGPL-3.0. -->",
            },
        )
        code, err = self._check("drivercentral")
        self.assertEqual(code, 1)
        self.assertIn("www/documentation/index.html names the AGPL", err)
        self.assertIn("keep any other mention of the AGPL inside #ifdef OSS", err)

    def test_a_driverCentral_package_with_agpl_in_binary_files_passes(self):
        self._package(
            "drivercentral",
            {
                "driver.xml": RESERVED_XML,
                "driver.lua.encrypted": b"\xff\xfeAGPL\x80",
                "www/icons/device_sm.png": b"\x89PNG\r\n\x1a\nagpl\xff",
            },
        )
        self.assertEqual(self._check("drivercentral"), (0, ""))

    def test_a_build_with_no_package_fails(self):
        (Path("dist") / "oss" / "c4z").mkdir(parents=True)
        code, err = self._check("oss")
        self.assertEqual(code, 1)
        self.assertIn("no package to check", err)


class TagVersionTest(InTempDir):
    def test_a_date_tag_gives_its_date(self):
        self.assertEqual(
            self._run(tag_version, "v20261101")[:2], (0, "DRIVER_VERSION=20261101\n")
        )

    def test_a_suffixed_tag_gives_its_date(self):
        self.assertEqual(
            self._run(tag_version, "v20260918-rc1")[:2],
            (0, "DRIVER_VERSION=20260918\n"),
        )

    def test_a_tag_that_is_not_a_date_fails(self):
        for tag in (
            "20261101",
            "v2026110",
            "v202611011",
            "v2026110102",
            "v20261301",
            "v20261100",
            "v20261132",
            "v20261101-",
            "v20261101rc1",
            "release-v20261101",
        ):
            with self.subTest(tag=tag):
                code, out, err = self._run(tag_version, tag)
                self.assertEqual((code, out), (1, ""))
                self.assertIn("is not vYYYYMMDD", err)


class NextTagTest(InTempDir):
    TODAY = date(2026, 12, 7)

    def test_the_first_release_on_a_date_is_the_date(self):
        tags = ["v20261204", "v20261130-rc1", "not-a-tag"]
        self.assertEqual(self._run(next_tag, tags, self.TODAY)[:2], (0, "v20261207\n"))

    def test_a_second_release_on_the_date_takes_the_next_day(self):
        tags = ["v20261207", "v20261204"]
        self.assertEqual(self._run(next_tag, tags, self.TODAY)[:2], (0, "v20261208\n"))

    def test_a_pre_release_counts(self):
        tags = ["v20261207-rc1"]
        self.assertEqual(self._run(next_tag, tags, self.TODAY)[:2], (0, "v20261208\n"))

    def test_a_pre_release_takes_the_next_date_and_rc1(self):
        tags = ["v20261204"]
        self.assertEqual(
            self._run(next_tag, tags, self.TODAY, True)[:2], (0, "v20261207-rc1\n")
        )

    def test_each_pre_release_takes_a_new_date_and_the_next_rc(self):
        tags = ["v20261204", "v20261207-rc1"]
        self.assertEqual(
            self._run(next_tag, tags, self.TODAY, True)[:2], (0, "v20261208-rc2\n")
        )

    def test_a_final_starts_the_rc_count_again(self):
        tags = ["v20261206-rc1", "v20261207"]
        self.assertEqual(
            self._run(next_tag, tags, self.TODAY, True)[:2], (0, "v20261208-rc1\n")
        )

    def test_the_next_day_crosses_a_month(self):
        tags = ["v20261231"]
        self.assertEqual(
            self._run(next_tag, tags, date(2026, 12, 31))[:2], (0, "v20270101\n")
        )


class CheckPdfsTest(InTempDir):
    def test_a_pdf_passes(self):
        docs = Path("dist") / "oss" / "docs"
        docs.mkdir(parents=True)
        (docs / "Example Documentation.pdf").write_bytes(b"%PDF")
        self.assertEqual(self._run(check_pdfs, "oss")[0], 0)

    def test_no_pdf_fails(self):
        docs = Path("dist") / "oss" / "docs"
        docs.mkdir(parents=True)
        (docs / "index.html").write_text("")
        code, _, err = self._run(check_pdfs, "oss")
        self.assertEqual(code, 1)
        self.assertIn("dist/oss/docs has no PDF", err)

    def test_no_docs_folder_fails(self):
        self.assertEqual(self._run(check_pdfs, "oss")[0], 1)


class CheckSizeTest(InTempDir):
    def _sized(self, name, size):
        c4z = Path("dist") / "oss" / "c4z"
        c4z.mkdir(parents=True, exist_ok=True)
        (c4z / name).write_bytes(b"\0" * size)

    def test_a_package_at_the_limit_passes(self):
        self._sized("a.c4z", 4_194_304)
        self.assertEqual(self._run(check_size, "oss")[0], 0)

    def test_a_package_past_the_limit_fails(self):
        self._sized("a.c4z", 4_194_304)
        self._sized("b.c4z", 4_194_305)
        code, _, err = self._run(check_size, "oss")
        self.assertEqual(code, 1)
        self.assertIn("b.c4z is 4,194,305 bytes", err)
        self.assertNotIn("a.c4z", err)


def version_xml(version):
    return f"<devicedata><version>{version}</version></devicedata>"


class CheckVersionTest(InTempDir):
    def test_every_package_at_the_version_passes(self):
        self._package("oss", {"driver.xml": version_xml("20261101")}, "a.c4z")
        self._package("oss", {"driver.xml": version_xml("20261101")}, "b.c4z")
        self.assertEqual(self._run(check_version, "oss", "20261101")[0], 0)

    def test_a_package_at_another_version_fails(self):
        self._package("oss", {"driver.xml": version_xml("20261101")}, "a.c4z")
        self._package("oss", {"driver.xml": version_xml("20261031")}, "b.c4z")
        code, _, err = self._run(check_version, "oss", "20261101")
        self.assertEqual(code, 1)
        self.assertIn("b.c4z has driver version '20261031', expected '20261101'", err)
        self.assertNotIn("a.c4z", err)

    def test_a_package_with_no_version_fails(self):
        self._package("oss", {"driver.xml": "<devicedata><version/></devicedata>"})
        self.assertEqual(self._run(check_version, "oss", "20261101")[0], 1)

    def test_a_package_with_no_driver_xml_fails(self):
        self._package("oss", {"driver.lua": "print(1)"})
        self.assertEqual(self._run(check_version, "oss", "20261101")[0], 1)

    def test_no_package_fails(self):
        (Path("dist") / "oss" / "c4z").mkdir(parents=True)
        self.assertEqual(self._run(check_version, "oss", "20261101")[0], 1)


class CheckSortOrderTest(InTempDir):
    def _xml(self, *orders, name="driver.xml"):
        body = "".join(
            f"<conditional><id>{i}</id><name>C{i}</name>{order}</conditional>"
            for i, order in enumerate(orders, 1)
        )
        Path(name).write_text(
            f"<devicedata><!-- #ifdef DRIVERCENTRAL --><conditionals>{body}</conditionals>"
            "<!-- #endif --></devicedata>"
        )
        return name

    def _check(self, *paths):
        code, _, err = self._run(check_sort_order, list(paths))
        return code, err

    def test_every_conditional_with_its_own_sort_order_passes(self):
        path = self._xml("<sort_order>2</sort_order>", "<sort_order> 1 </sort_order>")
        self.assertEqual(self._check(path), (0, ""))

    def test_a_driver_xml_with_no_conditionals_passes(self):
        Path("driver.xml").write_text("<devicedata><name>x</name></devicedata>")
        self.assertEqual(self._check("driver.xml"), (0, ""))

    def test_a_conditional_without_a_sort_order_fails(self):
        code, err = self._check(self._xml("<sort_order>1</sort_order>", ""))
        self.assertEqual(code, 1)
        self.assertIn("conditional C2 has no whole-number <sort_order>", err)

    def test_a_sort_order_that_is_not_a_whole_number_fails(self):
        code, err = self._check(self._xml("<sort_order>first</sort_order>"))
        self.assertEqual(code, 1)
        self.assertIn("conditional C1 has no whole-number <sort_order>", err)

    def test_two_conditionals_sharing_a_sort_order_fail(self):
        path = self._xml("<sort_order>1</sort_order>", "<sort_order>1</sort_order>")
        code, err = self._check(path)
        self.assertEqual(code, 1)
        self.assertIn("conditional C2 has <sort_order>1, as C1 does", err)

    def test_a_sort_order_up_to_1000_passes(self):
        path = self._xml("<sort_order>1000</sort_order>")
        self.assertEqual(self._check(path), (0, ""))

    def test_a_sort_order_above_1000_fails(self):
        code, err = self._check(self._xml("<sort_order>1001</sort_order>"))
        self.assertEqual(code, 1)
        self.assertIn("conditional C1 has <sort_order>1001, above 1000", err)

    def test_each_driver_xml_is_checked_on_its_own(self):
        a = self._xml("<sort_order>1</sort_order>", name="a.xml")
        b = self._xml("<sort_order>1</sort_order>", "", name="b.xml")
        code, err = self._check(a, b)
        self.assertEqual(code, 1)
        self.assertNotIn("a.xml", err)
        self.assertIn("b.xml: conditional C2", err)


if __name__ == "__main__":
    unittest.main(verbosity=2)
