#!/usr/bin/env python3
"""Resolve Debian snapshot locks for debian/{bookworm,forky-build,forky-runtime,runtime1}.

Usage:
  python3 -I scripts/update_lock.py [--all]
"""

import json
import lzma
from pathlib import Path
import re
import sys
import urllib.request

SNAPSHOT_URL = "https://snapshot.debian.org/archive/debian/{snapshot}/"
PROJECT_DIR = Path(__file__).resolve().parent.parent
DEBIAN_DIR = PROJECT_DIR / "debian"


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "gizlet-runtime-gmloader-lock/1.0"})
    with urllib.request.urlopen(req, timeout=300) as response:
        return response.read()


def parse_paragraphs(text: str):
    for block in text.split("\n\n"):
        fields, key = {}, None
        for line in block.splitlines():
            if line[:1] in (" ", "\t") and key:
                fields[key] += "\n" + line
            elif ":" in line:
                key, value = line.split(":", 1)
                fields[key] = value.strip()
        if "Package" in fields:
            yield fields


def relations(value: str):
    groups = []
    for group in value.split(","):
        names = [re.sub(r"[\s(\[<].*", "", alt.strip()).split(":")[0] for alt in group.split("|")]
        names = [name for name in names if name]
        if names:
            groups.append(names)
    return groups


def load_binary_index(snapshot: str, suite: str, arch: str):
    base = SNAPSHOT_URL.format(snapshot=snapshot)
    url = f"{base}dists/{suite}/main/binary-{arch}/Packages.xz"
    packages = {}
    providers = {}
    for fields in parse_paragraphs(lzma.decompress(fetch(url)).decode("utf-8")):
        name = fields["Package"]
        packages.setdefault(name, fields)
        for virtual in relations(fields.get("Provides", "")):
            providers.setdefault(virtual[0], []).append(name)
    return packages, providers


def resolve_spec(spec_path: Path, packages, providers):
    spec = json.loads(spec_path.read_text(encoding="utf-8"))
    prefer = spec.get("prefer", {})
    exclude = set(spec.get("exclude", []))

    def choose(alternatives, selected):
        for name in alternatives:
            if name in selected:
                return name
        for name in alternatives:
            if name in prefer:
                return prefer[name]
            if name in packages and name not in exclude:
                return name
            candidates = [p for p in providers.get(name, []) if p not in exclude]
            if candidates:
                return next((p for p in candidates if p in selected), sorted(candidates)[0])
        raise SystemExit(f"Unresolvable dependency in {spec_path}: {' | '.join(alternatives)}")

    roots = []
    if spec.get("required", True):
        roots = [n for n, f in packages.items() if f.get("Priority") == "required" and n not in exclude]
    roots += spec["packages"]
    selected, queue = set(), list(roots)
    while queue:
        name = choose([queue.pop()], selected)
        if name in selected:
            continue
        selected.add(name)
        fields = packages[name]
        for key in ("Pre-Depends", "Depends"):
            for alternatives in relations(fields.get(key, "")):
                if any(alt in exclude for alt in alternatives):
                    continue
                queue.append(choose(alternatives, selected))

    lock = {
        "snapshot": spec["snapshot"],
        "suite": spec["suite"],
        "architecture": spec["architecture"],
        "packages": [
            {
                "name": name,
                "version": packages[name]["Version"],
                "path": packages[name]["Filename"],
                "sha256": packages[name]["SHA256"],
                "size": int(packages[name]["Size"]),
            }
            for name in sorted(selected)
        ],
    }
    out = spec_path.with_name("packages.lock.json")
    out.write_text(json.dumps(lock, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    total = sum(p["size"] for p in lock["packages"])
    print(f"{len(lock['packages'])} packages, {total / 1e6:.1f} MB -> {out}")
    return lock


def main() -> None:
    if "--all" in sys.argv[1:]:
        bw_spec = json.loads((DEBIAN_DIR / "bookworm/packages.json").read_text(encoding="utf-8"))
        bw_pkgs, bw_prov = load_binary_index(bw_spec["snapshot"], bw_spec["suite"], bw_spec["architecture"])
        resolve_spec(DEBIAN_DIR / "bookworm/packages.json", bw_pkgs, bw_prov)

    build_spec = json.loads((DEBIAN_DIR / "forky-build/packages.json").read_text(encoding="utf-8"))
    packages, providers = load_binary_index(
        build_spec["snapshot"], build_spec["suite"], build_spec["architecture"]
    )
    resolve_spec(DEBIAN_DIR / "forky-build/packages.json", packages, providers)
    resolve_spec(DEBIAN_DIR / "forky-runtime/packages.json", packages, providers)
    resolve_spec(DEBIAN_DIR / "runtime1/packages.json", packages, providers)


if __name__ == "__main__":
    main()
