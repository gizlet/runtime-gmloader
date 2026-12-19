# Gizlet GMLoader-Next Runtime (`runtime-gmloader`)

Package ID: `io.gizlet.runtime-gmloader` (`kind = "runtime"`, Schema 3)

Shared 64-bit GameMaker runtime (`JohnnyonFlame/gmloader-next`, commit `522d964025e8`) for Gizlet OS. Apps use it as a Schema 3 `runner` through `bin/launch`. It links glibc, SDL2, Mesa EGL/GLES, ALSA, OpenAL Soft and libpng16 from Gizlet OS `Runtime 1` and bundles only `libzip` and `liblzma`.

It requires Runtime 1 from Gizlet OS 0.12.3 or later (for OpenAL Soft, `libopenal.so.1`). Update the system runtime before you install it on an older card.

Invariants for contributors: [AGENTS.md](AGENTS.md). The cross-repo runtime contract is in the gizlet/skill [runtimes guide](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/runtimes.md), and the engine runner flags are in the [porting guide](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/porting.md#direct-runner-engine-table).

## Direct Runner Usage

A GameMaker game sets this runtime as its `runner` in `gizlet.toml`:

```toml
[[packages]]
target = "aarch64-unknown-linux-gnu"
tier = "lite"
runner = "github.com/gizlet/runtime-gmloader"
entry = "game.apk" # or "gmloader.json", "gamedata/game.port", a directory, etc.
args = ["--gptk=controls.gptk"] # omit for native gamepad games
```

- **Entry binary**: `bin/launch`, a static `aarch64-unknown-linux-musl` Rust binary stored next to `runtime.sqfs` in the `.gzl`.
- **Runner CLI**: `bin/launch run --dir=<dir> --entry=<relpath> --save=<save_dir> [--gptk=<relpath>] [-- [--gptk=<relpath>] <gmloader_args...>]`. `--flag value` works as well as `--flag=value`. `--dir` falls back to `GIZLET_PAYLOAD_ROOT`, then `GIZLET_APP_DIR`, and `--save` falls back to `GIZLET_SAVE_DIR`. `--gptk` is also read as a leading option after `--`, up to a second `--` or the first other argument. Everything after that goes to gmloader-next unchanged.
- **Engine invocation**: the working directory is the canonical `--dir`. `bin/launch` runs `<runner_root>/libexec/gmloadernext.aarch64` through Runtime 1 `bin/gizlet-run`, which sets up PipeWire, ALSA, EGL, DRI and locale. If `gizlet-run` is missing, it falls back to `lib/ld-linux-aarch64.so.1 --inhibit-cache --library-path <rt1>/lib:…`. `<runner_root>/lib` goes at the front of `LD_LIBRARY_PATH`. The patched `gmloadernext.aarch64` accepts `[-c config.json] [-a game.apk] [game.apk]` and opens the archive with `libzip`. `bin/launch` maps `--entry` to engine arguments as follows:
  - a regular file ending in `.json` (case-insensitive) becomes `-c <entry> [args...]`
  - any other regular file (`.apk`, `.port`, `.zip`, …) becomes `<entry> [args...]`. gmloader-next expects a ZIP/APK containing `libyoyo.so` unless `-a` overrides it.
  - a directory passes `[args...]` only, so `-c gmloader.json` or `-a gamedata/game.apk` work. With no `args`, gmloader-next opens `game.apk` in `--dir`.
- **Writable directories and saves**: `bin/launch` creates `home`, `tmp`, `cache`, `cache/mesa`, `config`, `data` and `savedata` under `--save`, and points `HOME`, `TMPDIR`, the XDG directories and the Mesa shader cache at them. It also sets `GMLOADER_SAVEDIR=<save>/savedata/`, which `engine/gmloader-gizlet.patch` makes gmloader-next honor even over `save_dir` from a `-c` config. That keeps game saves separate from `home/`, `cache/` and the other directories. The full list of variables and how Runtime 1 is located are in [AGENTS.md](AGENTS.md#runner-contract).
- **`--gptk=<relpath>`**: starts Runtime 1 `bin/gptokeyb2 gmloadernext.aarch64 -c <file>` next to the engine, with `lib/libinterpose.aarch64.so` preloaded into `gptokeyb2` only. The file is resolved under `--dir`, or under `GIZLET_APP_DIR` when that directory is separate. `bin/launch` forwards `SIGTERM`/`SIGINT`/`SIGHUP` to both processes and stops `gptokeyb2` when the engine exits (`SIGTERM`, then `SIGKILL` after 1 s). Without `--gptk`, `bin/launch` `exec`s the engine.

## Legacy `runtime-pm` Compatibility

`io.gizlet.runtime-pm` is **frozen**. It stays only for existing installs, and new ports must not depend on it ([porting guide](https://github.com/gizlet/skill/blob/main/skills/gizlet-dev/references/porting.md)). This package keeps `mount_names = ["gmloader-next.squashfs", "gmloader.squashfs"]` so existing `runtime-pm` ports that list it still work:

```toml
[[packages]]
target = "aarch64-unknown-linux-gnu"
tier = "lite"
runner = "github.com/gizlet/runtime-pm"
runtimes = ["github.com/gizlet/runtime-gmloader"]
entry = "MyGame.sh"
```

`pm` mounts the runtime as `/run/pm/runtimes/gmloader-next.squashfs` and `/run/pm/runtimes/gmloader.squashfs`, with markers in `/opt/tools/PortMaster/libs/`. PortMaster scripts that mount either name find `bin/gmloadernext.aarch64`, `bin/gmloader`, top-level `gmloadernext.aarch64` / `gmloader`, and the bundled `libzip.so.5` / `liblzma.so.5` under `lib/`.

## `runtime.sqfs` Contents

- `libexec/gmloadernext.aarch64`: the engine ELF, with `DT_RUNPATH=$ORIGIN/../lib`.
- `bin/gmloadernext.aarch64`: a POSIX wrapper that runs the ELF through `${GIZLET_RUNTIME_1:-/data/device/runtime/1}/lib/ld-linux-aarch64.so.1 --inhibit-cache`. Its library path is `$rt1/lib`, then `$LD_LIBRARY_PATH`, then `$runtime/lib`. `bin/gmloader`, `bin/gmloadernext`, `bin/gmloader.aarch64`, the top-level `gmloadernext.aarch64` / `gmloadernext` / `gmloader` / `gmloader.aarch64` and `usr/bin/{gmloadernext.aarch64,gmloader}` are symlinks to it.
- `lib/`: `libzip.so.5` (with `DT_RUNPATH=$ORIGIN`) and `liblzma.so.5`. Nothing that Runtime 1 provides is bundled. `engine/package_gmloader.sh` and `engine/smoke_gmloader.sh` enforce this (see [AGENTS.md](AGENTS.md#invariants)).
- `usr/share/doc/`: copyright notices.

## Build Architecture (Bazel + `gizlet_os`)

The build uses Bazel 9.3.3 and `gizlet_os` (`debian_packages`, `debian_rootfs`, `krun_action`). Apple Silicon macOS (`libkrun`) and ARM64 Linux (`ubuntu-24.04-arm`) run the same hermetic ARM64 build, and build actions have no network access. The Debian `forky` snapshots in `debian/{forky-build,forky-runtime,runtime1}/packages.json` follow gizlet/os `runtime/packages.json`.

- `debian/bookworm/`: minimal bootstrap VM root image (`mmdebstrap`, `apt-utils`, `squashfs-tools`).
- `debian/forky-build/`: Debian `forky` arm64 compile sysroot matching Runtime 1 (`gcc`, `g++`, `python3-clang`, `libzip-dev`, `libbsd-dev`, `libmd-dev`, `libopenal-dev`, `libpng-dev`, `nlohmann-json3-dev`, `zlib1g-dev`, plus Mesa/ALSA/Wayland/udev dev headers).
- `debian/forky-runtime/`: the non-Runtime-1 libraries (`libzip5`, `liblzma5`), extracted into `runtime.sqfs` under `lib/`.
- `debian/runtime1/`: Runtime 1 ABI fixture for the dynamic-link check and the non-root UID `20001` smoke test. It is never bundled in `runtime.sqfs`.
- `bazel/runtime.bzl`: Starlark rules (`rust_runner_binary`, `forky_sysroot`, `sdl2_sysroot`, `engine_build`, `engine_runtime_sqfs`, `runtime1_fixture`, `krun_vm_test`).
- `engine/upstream.bzl`: SHA-256 pins for `JohnnyonFlame/gmloader-next` (`522d964025e8`) and `SDL2-2.32.10.tar.gz`.
- `engine/gmloader-gizlet.patch`: adds `USE_SYSTEM_DEPS=1` Makefile support for the pinned Debian `forky` dependencies, a deterministic `BUILD_DATE`, the `GMLOADER_SAVEDIR` override, and `--help` / `--version` / argument handling.

## Commands

Requires Bazel 9.3.3 and Python 3.11+.

```sh
./scripts/dev.sh build     # Build bin/launch and the compiled gmloader-next payload
./scripts/dev.sh test      # Packaging tests, launch unit tests, runtime.sqfs build and UID 20001 smoke test
./scripts/dev.sh package   # Build dist/io.gizlet.runtime-gmloader-<version>-aarch64-unknown-linux-gnu-lite.gzl
./scripts/dev.sh smoke     # Verify CHECKSUMS, the Schema 3 manifest and the Bazel smoke test
./scripts/dev.sh sources   # Generate dist/sources/*-NOTICE.md and *-source.tar
./scripts/ci.sh            # Full CI pipeline (test, package, smoke, sources)
```
