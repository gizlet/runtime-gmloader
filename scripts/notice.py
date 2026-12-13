#!/usr/bin/env python3
"""Writes NOTICE.md for io.gizlet.runtime-gmloader from gizlet.toml, engine/upstream.bzl, and Debian locks."""

import json
import re
import sys
import tomllib
from pathlib import Path


DEBIAN_ABI_PKGS = (
    "libc6-dev",
    "libbsd-dev",
    "libmd-dev",
    "nlohmann-json3-dev",
    "zlib1g-dev",
    "libasound2-dev",
    "libdrm-dev",
    "libegl-dev",
    "libgles-dev",
    "libwayland-dev",
    "libudev-dev",
)


def parse_upstream(path: Path) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    out: dict[str, str] = {}
    for key in (
        "GMLOADER_VERSION",
        "GMLOADER_COMMIT",
        "GMLOADER_ARCHIVE",
        "GMLOADER_SHA256",
        "SDL2_VERSION",
        "SDL2_ARCHIVE",
        "SDL2_SHA256",
    ):
        match = re.search(rf'^{key}\s*=\s*"([^"]+)"', text, re.M)
        if not match:
            raise ValueError(f"{path}: missing {key}")
        out[key] = match.group(1)
    out["GMLOADER_URL"] = (
        f"https://github.com/JohnnyonFlame/gmloader-next/archive/{out['GMLOADER_COMMIT']}.tar.gz"
    )
    out["SDL2_URL"] = (
        f"https://github.com/libsdl-org/SDL/releases/download/release-{out['SDL2_VERSION']}/{out['SDL2_ARCHIVE']}"
    )
    return out


def main() -> None:
    if len(sys.argv) != 4:
        sys.exit(f"usage: {sys.argv[0]} PROJECT_DIR VERSION OUTPUT_MD")

    project = Path(sys.argv[1]).resolve()
    version = sys.argv[2]
    output = Path(sys.argv[3])

    spec = tomllib.loads((project / "gizlet.toml").read_text(encoding="utf-8"))
    up = parse_upstream(project / "engine/upstream.bzl")
    build_lock = json.loads((project / "debian/forky-build/packages.lock.json").read_text(encoding="utf-8"))
    runtime_lock = json.loads((project / "debian/forky-runtime/packages.lock.json").read_text(encoding="utf-8"))
    rt1_lock = json.loads((project / "debian/runtime1/packages.lock.json").read_text(encoding="utf-8"))

    pkg = spec["packages"][0]
    mount_names = ", ".join(f"`{name}`" for name in pkg.get("mount_names", []))
    release = f"https://github.com/gizlet/runtime-gmloader/releases/tag/v{version}"

    abi_pkgs = [p for p in build_lock["packages"] if p["name"] in DEBIAN_ABI_PKGS]

    lines = [
        f"# {spec['name']} ({spec['id']}) {version}: notices",
        "",
        f"This package provides the Gizlet Schema 3 engine runtime `{spec['id']}`",
        f"(mount aliases: {mount_names}), compiled for `aarch64-unknown-linux-gnu` inside",
        f"Debian `{build_lock['suite']}` snapshot `{build_lock['snapshot']}`",
        f"(`https://snapshot.debian.org/archive/debian/{build_lock['snapshot']}/`).",
        "",
        "## Runtime 1 alignment & excluded libraries",
        "",
        "Runtime 1 supplies `libpng16-16t64`.",
        "",
        "`runtime.sqfs` ships the compiled `libexec/gmloadernext.aarch64` ELF binary,",
        "a Runtime 1 dynamic-loader wrapper at `bin/gmloadernext.aarch64` (routing",
        "execution through `${GIZLET_RUNTIME_1:-/data/device/runtime/1}/lib/ld-linux-aarch64.so.1`),",
        "PortMaster compatibility symlinks (`bin/gmloader`, top-level `gmloadernext.aarch64`",
        "and `gmloader`), non-Runtime-1 runtime libraries under `lib/`",
        "(`libopenal`, `libzip`, `liblzma`), OpenAL Soft configuration, and",
        "copyright notices. It excludes `libc6`, `ld-linux-aarch64.so.1`, `libstdc++6`,",
        "`libgcc_s`, Mesa (`libEGL*`, `libGLES*`, `libgbm*`, `libdrm*`, `dri/*`), ALSA",
        "(`libasound*`), `libSDL2*`, `zlib1g`, `libbz2-1.0`, `libssl3t64`, and `libzstd1`,",
        "reusing Gizlet OS `Runtime 1` at run time.",
        "Full license texts for upstream, statically/header-compiled (`libbsd-dev`,",
        "`libmd-dev`, `nlohmann-json3-dev`), and bundled runtime components are embedded",
        "inside `runtime.sqfs` under `/usr/share/doc/` and included under `licenses/` in the `.gzl`.",
        "",
        "## Upstream compiled components",
        "",
        f"- **gmloader-next (JohnnyonFlame/gmloader-next)** (commit `{up['GMLOADER_COMMIT'][:12]}`): GPL-2.0-or-later / GPL-3.0 (`loader/so_util.cpp`)",
        f"  - Source: `{up['GMLOADER_URL']}`",
        f"  - SHA-256: `{up['GMLOADER_SHA256']}`",
        f"- **SDL2 ABI headers** (`{up['SDL2_VERSION']}`): zlib License (dynamically links Runtime 1 `libSDL2-2.0.so.0`)",
        f"  - Source: `{up['SDL2_URL']}`",
        f"  - SHA-256: `{up['SDL2_SHA256']}`",
        "- **Statically / header-compiled Debian dependencies**:",
        "  - `libbsd-dev` (BSD-2-Clause / BSD-3-Clause / ISC / Beerware; notice at `/usr/share/doc/libbsd-dev/copyright`)",
        "  - `libmd-dev` (BSD-2-Clause / BSD-3-Clause / ISC / Public Domain; notice at `/usr/share/doc/libmd-dev/copyright`)",
        "  - `nlohmann-json3-dev` (MIT License; notice at `/usr/share/doc/nlohmann-json3-dev/copyright`)",
        "- **Gizlet packaging & Bazel rules**: MIT License (`https://github.com/gizlet/runtime-gmloader`)",
        "",
        "## Bundled non-Runtime-1 Debian packages (corresponding sources included in `-source.tar`)",
        "",
        "| Package | Version | License |",
        "| --- | --- | --- |",
    ]
    runtime_licenses = {
        "liblzma5": "0BSD / Public Domain",
        "libopenal-data": "LGPL-2.0-or-later",
        "libopenal1": "LGPL-2.0-or-later",
        "libzip5": "BSD-3-Clause",
    }
    for p in runtime_lock["packages"]:
        lines.append(f"| {p['name']} | {p['version']} | {runtime_licenses.get(p['name'], 'See /usr/share/doc/')} |")

    lines += [
        "",
        "## Corresponding source",
        "",
        f"The corresponding source archive is attached to {release} as",
        f"`{spec['id']}-{version}-source.tar`, containing the pinned upstream tarballs,",
        "all bundled Debian runtime source packages, pinned Debian ABI/static-linked",
        "build source packages listed below, and this repository's Bazel rules, patches,",
        "and build scripts.",
        "",
        "### Pinned Debian ABI & build-linked packages (corresponding sources included in `-source.tar`)",
        "",
        "| Package | Version |",
        "| --- | --- |",
    ]
    for p in abi_pkgs:
        lines.append(f"| {p['name']} | {p['version']} |")

    lines += [
        "",
        "### Runtime 1 ABI baseline packages (not bundled in `runtime.sqfs`)",
        "",
        "| Package | Version |",
        "| --- | --- |",
    ]
    for p in rt1_lock["packages"]:
        if p["name"] in (
            "libc6",
            "libasound2t64",
            "libbz2-1.0",
            "libdrm2",
            "libegl1",
            "libegl-mesa0",
            "libgbm1",
            "libgles2",
            "libssl3t64",
            "libstdc++6",
            "libpng16-16t64",
            "libwayland-client0",
            "libzstd1",
            "zlib1g",
        ):
            lines.append(f"| {p['name']} | {p['version']} |")

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
