#!/usr/bin/env python3
"""Unit tests for Schema 3 gmloader-next runtime manifest, .gzl packaging, and notice generation."""

import json
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import zipfile

PROJECT = Path(__file__).resolve().parent.parent


def minimal_aarch64_elf(e_machine: int = 183) -> bytes:
    # Minimal 64-byte ELF64 little-endian ET_DYN header.
    hdr = bytearray(64)
    hdr[0:4] = b"\x7fELF"
    hdr[4] = 2  # ELFCLASS64
    hdr[5] = 1  # ELFDATA2LSB
    hdr[6] = 1  # EV_CURRENT
    struct.pack_into("<HH", hdr, 16, 3, e_machine)  # ET_DYN
    return bytes(hdr)


class PackagingTests(unittest.TestCase):
    def test_manifest_sets_schema3_entry_and_mount_names(self) -> None:
        with TemporaryDirectory() as tmp:
            out = Path(tmp) / "manifest.json"
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/manifest.py"), str(PROJECT / "gizlet.toml"), str(out)],
                check=True,
            )
            manifest = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(manifest["schema"], 3)
            self.assertEqual(manifest["kind"], "runtime")
            self.assertEqual(manifest["id"], "io.gizlet.runtime-gmloader")
            self.assertEqual(manifest["runtime"], 1)
            self.assertEqual(manifest["target"], "aarch64-unknown-linux-gnu")
            self.assertEqual(manifest["tier"], "lite")
            self.assertEqual(manifest["entry"], "bin/launch")
            self.assertEqual(manifest["rootfs"], "runtime.sqfs")
            self.assertEqual(manifest["mount_names"], ["gmloader-next.squashfs", "gmloader.squashfs"])
            self.assertNotIn("runtimes", manifest)
            self.assertNotIn("license", manifest)
            self.assertNotIn("links", manifest)

    def test_pack_creates_valid_schema3_gzl_with_aarch64_entry(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            stage = root / "stage"
            dist = root / "dist"
            (stage / "bin").mkdir(parents=True)
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/manifest.py"), str(PROJECT / "gizlet.toml"), str(stage / "manifest.json")],
                check=True,
            )
            (stage / "bin/launch").write_bytes(minimal_aarch64_elf())
            (stage / "bin/launch").chmod(0o755)
            (stage / "runtime.sqfs").write_bytes(b"hsqs" + b"\x00" * 64)
            (stage / "LICENSE").write_text("MIT\n", encoding="utf-8")
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/pack.py"), str(stage), str(dist)],
                check=True,
            )
            gzls = list(dist.glob("*.gzl"))
            self.assertEqual(len(gzls), 1)
            with zipfile.ZipFile(gzls[0]) as archive:
                names = set(archive.namelist())
                self.assertIn("manifest.json", names)
                self.assertIn("bin/launch", names)
                self.assertIn("runtime.sqfs", names)
                self.assertIn("CHECKSUMS", names)
                launch_info = archive.getinfo("bin/launch")
                self.assertEqual((launch_info.external_attr >> 16) & 0o777, 0o755)
                manifest = json.loads(archive.read("manifest.json"))
                self.assertEqual(manifest["schema"], 3)
                self.assertEqual(manifest["entry"], "bin/launch")
                self.assertNotIn("runtimes", manifest)

    def test_pack_rejects_non_elf_and_wrong_arch_entry(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            stage = root / "stage"
            dist = root / "dist"
            (stage / "bin").mkdir(parents=True)
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/manifest.py"), str(PROJECT / "gizlet.toml"), str(stage / "manifest.json")],
                check=True,
            )
            (stage / "runtime.sqfs").write_bytes(b"hsqs" + b"\x00" * 64)

            (stage / "bin/launch").write_text("#!/bin/sh\necho hi\n", encoding="utf-8")
            (stage / "bin/launch").chmod(0o755)
            res = subprocess.run(
                [sys.executable, str(PROJECT / "scripts/pack.py"), str(stage), str(dist)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("ELF", res.stderr)

            (stage / "bin/launch").write_bytes(minimal_aarch64_elf(e_machine=62))  # EM_X86_64
            (stage / "bin/launch").chmod(0o755)
            res_arch = subprocess.run(
                [sys.executable, str(PROJECT / "scripts/pack.py"), str(stage), str(dist)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res_arch.returncode, 0)
            self.assertIn("AArch64", res_arch.stderr)

    def test_notice_includes_pinned_versions_bundled_libs_and_exclusions(self) -> None:
        with TemporaryDirectory() as tmp:
            out = Path(tmp) / "NOTICE.md"
            subprocess.run(
                [sys.executable, str(PROJECT / "scripts/notice.py"), str(PROJECT), "0.1.0-dev.1", str(out)],
                check=True,
            )
            text = out.read_text(encoding="utf-8")
            self.assertIn("522d964025e8", text)
            self.assertIn("2.32.10", text)
            self.assertIn("20261208T000000Z", text)
            self.assertIn("libopenal1", text)
            self.assertIn("libzip5", text)
            self.assertIn("liblzma5", text)
            self.assertIn("libpng16-16t64", text)
            self.assertIn("io.gizlet.runtime-gmloader-0.1.0-dev.1-source.tar", text)

    def test_forky_runtime_lock_has_no_runtime1_overlap(self) -> None:
        rt_lock = json.loads((PROJECT / "debian/forky-runtime/packages.lock.json").read_text(encoding="utf-8"))
        rt1_lock = json.loads((PROJECT / "debian/runtime1/packages.lock.json").read_text(encoding="utf-8"))
        rt_names = {p["name"] for p in rt_lock["packages"]}
        rt1_names = {p["name"] for p in rt1_lock["packages"]}
        self.assertEqual(rt_names & rt1_names, set())
        self.assertTrue({"libzip5", "liblzma5"}.issubset(rt_names))
        self.assertTrue({"libpng16-16t64", "libopenal1", "libopenal-data"}.issubset(rt1_names))


if __name__ == "__main__":
    unittest.main()
