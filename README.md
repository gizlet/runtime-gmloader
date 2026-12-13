# Gizlet GMLoader-Next Runtime (`runtime-gmloader`)

Package ID: `io.gizlet.runtime-gmloader` (`kind = "runtime"`, Schema 3)

Shared GameMaker ARM64 compatibility runtime (`JohnnyonFlame/gmloader-next`, commit `522d964025e8`) for Gizlet OS PortMaster ports (`mount_names = ["gmloader-next.squashfs", "gmloader.squashfs"]`), built against Gizlet OS `Runtime 1` (`20261208T000000Z` Debian `forky` arm64 snapshot) with zero duplicate `libc6`, Mesa, ALSA, or `libSDL2*`.

This revision requires Runtime 1 from Gizlet OS v0.11.9 or later, providing `libpng16.so.16` ([Gizlet OS #217](https://github.com/gizlet/os/pull/217)). Update the system runtime before installing this revision on an older card. The ARM64 smoke test loads the shared libraries from the Runtime 1 fixture.

## How PortMaster games use it

`runtime-gmloader` is a pure engine runtime mounted alongside `io.gizlet.runtime-pm` (`runner = "github.com/gizlet/runtime-pm"`). Game packages declare:

```toml
[[packages]]
target = "aarch64-unknown-linux-gnu"
tier = "lite"
runner = "github.com/gizlet/runtime-pm"
runtimes = ["github.com/gizlet/runtime-gmloader"]
entry = "MyGame.sh"
```

At launch, `pm` mounts `runtime-gmloader` at `/run/pm/runtimes/gmloader-next.squashfs` and `/run/pm/runtimes/gmloader.squashfs` (with `/opt/tools/PortMaster/libs/` markers) so PortMaster scripts mounting `gmloader-next.squashfs` or `gmloader.squashfs` find `bin/gmloadernext.aarch64`, `bin/gmloader`, top-level `gmloadernext.aarch64` / `gmloader`, and non-Runtime-1 shared libraries (`libopenal.so.1`, `libzip.so.5`, `liblzma.so.5`) under `lib/`.

`bin/gmloadernext.aarch64` is a POSIX wrapper that executes `libexec/gmloadernext.aarch64` through Gizlet OS `Runtime 1`'s dynamic loader (`${GIZLET_RUNTIME_1:-/data/device/runtime/1}/lib/ld-linux-aarch64.so.1 --inhibit-cache`) with `$rt1/lib` prioritized ahead of `$LD_LIBRARY_PATH` and `$runtime/lib`. In addition, `libexec/gmloadernext.aarch64` sets `DT_RUNPATH=$ORIGIN/../lib` (and `lib/libzip.so.5.*` sets `DT_RUNPATH=$ORIGIN`) so bundled non-Runtime-1 libraries resolve cleanly while `Runtime 1` in `LD_LIBRARY_PATH` always takes precedence.

## Build architecture (Bazel + `gizlet_os`)

The build uses **Bazel 9.3.3** and `gizlet_os` (`debian_packages`, `debian_rootfs`, `krun_action`) so Apple Silicon macOS (`libkrun`) and ARM64 Linux (`ubuntu-24.04-arm` namespaces) execute the exact same hermetic ARM64 build with zero network access inside build actions:

- `debian/bookworm/` (`20261120T000000Z`): minimal bootstrap VM root image (`mmdebstrap`, `apt-utils`, `squashfs-tools`).
- `debian/forky-build/` (`20261208T000000Z`): Debian `forky` arm64 compile sysroot matching `Runtime 1` (`gcc`, `g++`, `python3-clang`, `libzip-dev`, `libbsd-dev`, `libmd-dev`, `libopenal-dev`, `libpng-dev`, `nlohmann-json3-dev`, `zlib1g-dev`, Mesa/ALSA/Wayland/udev dev headers).
- `debian/forky-runtime/` (`20261208T000000Z`): non-Runtime-1 runtime libraries (`libopenal1`, `libopenal-data`, `libzip5`, `liblzma5`) extracted into `runtime.sqfs` under `lib/`.
- `debian/runtime1/` (`20261208T000000Z`): `Runtime 1` ABI fixture for dynamic-link and non-root UID `20001` CLI smoke testing (never bundled in `runtime.sqfs`).
- `bazel/runtime.bzl`: reusable Starlark rules (`forky_sysroot`, `sdl2_sysroot`, `engine_build`, `engine_runtime_sqfs`, `runtime1_fixture`, `krun_vm_test`).
- `engine/upstream.bzl`: SHA-256 pinned `JohnnyonFlame/gmloader-next` (`522d964025e8`) and `SDL2-2.32.10.tar.gz`.
- `engine/gmloader-gizlet.patch`: adds `USE_SYSTEM_DEPS=1` Makefile support for pinned Debian `forky` dependencies, deterministic `BUILD_DATE`, and clean `--help` / `--version` / argument handling.

## Commands

Requires Bazel 9.3.3 and Python 3.11+.

```sh
./scripts/dev.sh build     # Build compiled gmloader-next payload
./scripts/dev.sh test      # Run packaging unit tests, runtime.sqfs checks, and UID 20001 smoke test
./scripts/dev.sh package   # Build dist/io.gizlet.runtime-gmloader-<version>-aarch64-unknown-linux-gnu-lite.gzl
./scripts/dev.sh smoke     # Verify CHECKSUMS, Schema 3 manifest, and Bazel smoke suite
./scripts/dev.sh sources   # Generate dist/sources/*-NOTICE.md and *-source.tar
./scripts/ci.sh            # Full CI pipeline
```
