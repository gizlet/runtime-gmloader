# Gizlet GMLoader-Next Runtime (`runtime-gmloader`)

Package ID: `io.gizlet.runtime-gmloader` (`kind = "runtime"`, Schema 3)

Shared GameMaker ARM64 compatibility runtime (`JohnnyonFlame/gmloader-next`, commit `522d964025e8`) for Gizlet OS — usable directly as a Schema 3 `runner` (via `bin/launch`) or mounted as a shared runtime for legacy PortMaster ports (`mount_names = ["gmloader-next.squashfs", "gmloader.squashfs"]`), built against Gizlet OS `Runtime 1` (`20261208T000000Z` Debian `forky` arm64 snapshot) with zero duplicate `libc6`, Mesa, ALSA, or `libSDL2*`.

This revision requires Runtime 1 from Gizlet OS v0.12.3 or later for OpenAL Soft (`libopenal.so.1`, [Gizlet OS #223](https://github.com/gizlet/os/pull/223)). Runtime 1 also provides `libpng16.so.16`. Update the system runtime before installing this revision on an older card. The ARM64 smoke test loads the shared libraries from the Runtime 1 fixture.

## Direct Runner Usage

GameMaker games can target `io.gizlet.runtime-gmloader` directly in `gizlet.toml` without `runtime-pm`:

```toml
[[packages]]
runner = "github.com/gizlet/runtime-gmloader"
entry = "game.apk" # or "gmloader.json", "gamedata/game.port", etc.
args = ["--gptk=controls.gptk"]
```

- **Entry binary**: `bin/launch` (static `aarch64-unknown-linux-musl` Rust binary placed alongside `runtime.sqfs` inside the `.gzl`).
- **Runner protocol**: `bin/launch run --dir=<dir> --entry=<relpath> --save=<save_dir> [-- [--gptk=<relpath>] <gmloader_args...>]` (both `=` and space-separated forms; falls back to `GIZLET_PAYLOAD_ROOT`, `GIZLET_APP_DIR`, and `GIZLET_SAVE_DIR`). `--gptk` is accepted before `--` and as a leading option after `--` (stopping at a second `--` or the first unrecognized flag, forwarding all remaining arguments verbatim).
- **Entry handling & `gmloadernext.aarch64` CLI**: `bin/launch` sets the working directory to canonical `--dir`, launches the underlying ELF `<runner_root>/libexec/gmloadernext.aarch64` directly (so `Runtime 1`'s `bin/gizlet-run` configures PipeWire/ALSA/EGL/DRI/locale automatically; the fallback invokes `lib/ld-linux-aarch64.so.1 --inhibit-cache --library-path <rt1>/lib:<runner_root>/lib[:<LD_LIBRARY_PATH>]`), and prepends `<runner_root>/lib` to `LD_LIBRARY_PATH`. The patched `gmloadernext.aarch64` (`522d964025e8`) accepts `[-c config.json] [-a game.apk] [game.apk]` and opens the target archive via `libzip`:
  - Regular file ending in `.json` (case-insensitive): `-c <canon_entry> [args...]`
  - Other regular file (`.apk`, `.port`, `.zip`, `data.win`): `<canon_entry> [args...]` (note: `gmloader-next` expects a ZIP/APK archive containing `libyoyo.so` unless overridden with `-a`)
  - Directory: `[args...]` only (so `-c gmloader.json` or `-a gamedata/game.apk` apply without passing a directory path to `zip_open`; with no `args`, `gmloader-next` defaults to `game.apk` in `--dir`)
- **Writable directories & saves**: creates `home`, `tmp`, `cache`, `cache/mesa`, `config`, `data`, and `savedata` under canonical `--save`, sets `HOME`, `TMPDIR`, `XDG_CACHE_HOME`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `MESA_SHADER_CACHE_DIR`, `GIZLET_SAVE_DIR`, `GIZLET_RUNTIME_1`, `GIZLET_RUNNER_ROOT`, and `GMLOADER_SAVEDIR=<save_root>/savedata/` (unconditionally, with a trailing slash, keeping game saves separate from `home/`, `tmp/`, `cache/`, `config/`, and `data/`). `engine/gmloader-gizlet.patch` teaches `gmloader-next` to honor `GMLOADER_SAVEDIR` when non-empty (overriding `save_dir` from `-c` JSON configs, updating both `save_dir` and `gmloader_config.save_dir`, and keeping `config_file_path` intact across `relaunch_flag` without injecting a second `-c` flag).
- **`--gptk=<relpath>`**: optionally supervises Runtime 1's `bin/gptokeyb2 gmloadernext.aarch64 -c <file>` (resolving `<relpath>` inside `--dir`, or `GIZLET_APP_DIR` if separate, and preloading `lib/libinterpose.aarch64.so` on `gptokeyb2` only), forwarding `SIGTERM`/`SIGINT`/`SIGHUP` and cleanly terminating `gptokeyb2` (`SIGTERM`, 25ms poll up to 1s, then `SIGKILL`) when `gmloadernext.aarch64` exits. Without `--gptk`, `bin/launch` calls `exec()` directly.

## Legacy PortMaster Usage

`mount_names` (`gmloader-next.squashfs`, `gmloader.squashfs`) and `runtime.sqfs` contents remain unchanged for legacy `io.gizlet.runtime-pm` ports (`runner = "github.com/gizlet/runtime-pm"`). Those game packages declare:

```toml
[[packages]]
target = "aarch64-unknown-linux-gnu"
tier = "lite"
runner = "github.com/gizlet/runtime-pm"
runtimes = ["github.com/gizlet/runtime-gmloader"]
entry = "MyGame.sh"
```

At launch, `pm` mounts `runtime-gmloader` at `/run/pm/runtimes/gmloader-next.squashfs` and `/run/pm/runtimes/gmloader.squashfs` (with `/opt/tools/PortMaster/libs/` markers) so PortMaster scripts mounting `gmloader-next.squashfs` or `gmloader.squashfs` find `bin/gmloadernext.aarch64`, `bin/gmloader`, top-level `gmloadernext.aarch64` / `gmloader`, and non-Runtime-1 shared libraries (`libzip.so.5`, `liblzma.so.5`) under `lib/`.

`bin/gmloadernext.aarch64` is a POSIX wrapper that executes `libexec/gmloadernext.aarch64` through Gizlet OS `Runtime 1`'s dynamic loader (`${GIZLET_RUNTIME_1:-/data/device/runtime/1}/lib/ld-linux-aarch64.so.1 --inhibit-cache`) with `$rt1/lib` prioritized ahead of `$LD_LIBRARY_PATH` and `$runtime/lib`. In addition, `libexec/gmloadernext.aarch64` sets `DT_RUNPATH=$ORIGIN/../lib` (and `lib/libzip.so.5.*` sets `DT_RUNPATH=$ORIGIN`) so bundled non-Runtime-1 libraries resolve cleanly while `Runtime 1` in `LD_LIBRARY_PATH` always takes precedence.

## Build architecture (Bazel + `gizlet_os`)

The build uses **Bazel 9.3.3** and `gizlet_os` (`debian_packages`, `debian_rootfs`, `krun_action`) so Apple Silicon macOS (`libkrun`) and ARM64 Linux (`ubuntu-24.04-arm` namespaces) execute the exact same hermetic ARM64 build with zero network access inside build actions:

- `debian/bookworm/` (`20261120T000000Z`): minimal bootstrap VM root image (`mmdebstrap`, `apt-utils`, `squashfs-tools`).
- `debian/forky-build/` (`20261208T000000Z`): Debian `forky` arm64 compile sysroot matching `Runtime 1` (`gcc`, `g++`, `python3-clang`, `libzip-dev`, `libbsd-dev`, `libmd-dev`, `libopenal-dev`, `libpng-dev`, `nlohmann-json3-dev`, `zlib1g-dev`, Mesa/ALSA/Wayland/udev dev headers).
- `debian/forky-runtime/` (`20261208T000000Z`): non-Runtime-1 runtime libraries (`libzip5`, `liblzma5`) extracted into `runtime.sqfs` under `lib/`.
- `debian/runtime1/` (`20261208T000000Z`): `Runtime 1` ABI fixture for dynamic-link and non-root UID `20001` CLI smoke testing (never bundled in `runtime.sqfs`).
- `bazel/runtime.bzl`: reusable Starlark rules (`rust_runner_binary`, `forky_sysroot`, `sdl2_sysroot`, `engine_build`, `engine_runtime_sqfs`, `runtime1_fixture`, `krun_vm_test`).
- `engine/upstream.bzl`: SHA-256 pinned `JohnnyonFlame/gmloader-next` (`522d964025e8`) and `SDL2-2.32.10.tar.gz`.
- `engine/gmloader-gizlet.patch`: adds `USE_SYSTEM_DEPS=1` Makefile support for pinned Debian `forky` dependencies, deterministic `BUILD_DATE`, `GMLOADER_SAVEDIR` override support, and clean `--help` / `--version` / argument handling.

## Commands

Requires Bazel 9.3.3 and Python 3.11+.

```sh
./scripts/dev.sh build     # Build bin/launch and compiled gmloader-next payload
./scripts/dev.sh test      # Run packaging tests, launch unit tests, runtime.sqfs checks, and UID 20001 smoke test
./scripts/dev.sh package   # Build dist/io.gizlet.runtime-gmloader-<version>-aarch64-unknown-linux-gnu-lite.gzl
./scripts/dev.sh smoke     # Verify CHECKSUMS, Schema 3 manifest, and Bazel smoke suite
./scripts/dev.sh sources   # Generate dist/sources/*-NOTICE.md and *-source.tar
./scripts/ci.sh            # Full CI pipeline
```
