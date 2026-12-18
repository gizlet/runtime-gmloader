#!/bin/bash
# Smoke verification for runtime.sqfs inside the forky VM/namespace:
#   1. Unpacks runtime.sqfs and asserts zero duplicate libc6 / Mesa / ALSA / SDL2 / Runtime 1 libs.
#   2. Verifies PortMaster binary & symlink layout, bundled non-Runtime-1 libs, and all copyrights.
#   3. Verifies FULL symbol relocations against the Runtime 1 fixture using:
#      - glibc rtld trace mode (LD_TRACE_LOADED_OBJECTS=1 LD_WARN=1 LD_BIND_NOW=1, equivalent to ldd -r)
#      - a C helper running under Runtime 1's loader calling dlopen(..., RTLD_NOW | RTLD_LOCAL)
#        on every bundled .so, plus a negative test proving an unresolved symbol fails both checks.
#   4. Directly invokes the installed Runtime 1 wrapper commands (bin/gmloadernext.aarch64,
#      bin/gmloader, top-level gmloadernext.aarch64, PATH lookup) with GIZLET_RUNTIME_1 set and
#      LD_BIND_NOW=1 under non-root UID 20001 with --no-new-privs, verifying clean CLI handling
#      and zero orphan processes.
set -eu

sqfs=$1
rt1_tar=$2
launch_bin=$3

work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"' EXIT
chmod 0755 "$work"

rootfs="$work/rootfs"
rt1="$work/rt1"
mkdir -p "$rt1" "$work/home/.config" "$work/home/.local/share" "$work/cache/mesa" "$work/game"

unsquashfs -q -d "$rootfs" "$sqfs"
tar -xzf "$rt1_tar" -C "$rt1"
chmod -R a+rX "$rootfs" "$rt1"
chown -R 20001:20001 "$work/home" "$work/cache" "$work/game"

# 1. Zero duplicate system / Runtime 1 libraries and zero absolute symlinks.
forbidden=$(find "$rootfs" \( \( -type f -o -type l \) \( \
    -name 'libopenal.so*' -o -name 'libpng16.so*' -o \
    -name 'libc.so*' -o -name 'ld-linux-aarch64.so*' -o \
    -name 'libm.so*' -o -name 'libmvec.so*' -o -name 'libpthread.so*' -o \
    -name 'libdl.so*' -o -name 'librt.so*' -o -name 'libresolv.so*' -o \
    -name 'libutil.so*' -o -name 'libanl.so*' -o -name 'libBrokenLocale.so*' -o \
    -name 'libnss_*.so*' -o -name 'libnsl*.so*' -o -name 'libthread_db*.so*' -o \
    -name 'libstdc++*' -o -name 'libgcc_s*' -o \
    -name 'libEGL*' -o -name 'libGLES*' -o -name 'libGLX*' -o \
    -name 'libOpenGL*' -o -name 'libGLdispatch*' -o -name 'libglvnd*' -o \
    -name 'libgbm*' -o -name 'libdrm*' -o -name 'libgallium*' -o \
    -name 'libglapi*' -o -name 'libLLVM*' -o \
    -name 'libasound*' -o -name 'libSDL2*' -o -name 'libSDL3*' -o -name 'libSDL*' -o \
    -name 'libz.so*' -o -name 'libbz2*' -o -name 'libssl*' -o -name 'libcrypto*' -o -name 'libzstd*' \
\) \) -o -type d -name 'dri' -o -type d -name 'gconv' -o -type d -name 'alsa-lib')
[ -z "$forbidden" ] || { echo "FAIL: forbidden system/Runtime 1 libraries in runtime.sqfs: $forbidden" >&2; exit 1; }

abs_links=$(find "$rootfs" -type l -lname '/*')
[ -z "$abs_links" ] || { echo "FAIL: absolute symlinks in runtime.sqfs: $abs_links" >&2; exit 1; }

# 2. Required PortMaster layout, bundled non-Runtime-1 libs, and copyrights (including statically compiled deps).
for req in \
    bin/gmloadernext.aarch64 \
    bin/gmloader \
    bin/gmloadernext \
    bin/gmloader.aarch64 \
    libexec/gmloadernext.aarch64 \
    gmloadernext.aarch64 \
    gmloadernext \
    gmloader \
    gmloader.aarch64 \
    usr/bin/gmloadernext.aarch64 \
    usr/bin/gmloader \
    lib/libzip.so.5 \
    lib/liblzma.so.5 \
    usr/share/doc/gmloader-next/copyright \
    usr/share/doc/libbsd-dev/copyright \
    usr/share/doc/libmd-dev/copyright \
    usr/share/doc/nlohmann-json3-dev/copyright \
    usr/share/doc/libzip5/copyright \
    usr/share/doc/liblzma5/copyright \
    usr/share/doc/runtime-gmloader/copyright; do
    [ -e "$rootfs/$req" ] || { echo "FAIL: missing $req in runtime.sqfs" >&2; exit 1; }
done

# 3. Full relocation verification against Runtime 1 fixture (zero unresolved symbols).
# Build a tiny helper to call dlopen(..., RTLD_NOW | RTLD_LOCAL) under Runtime 1's loader,
# plus a broken dummy library to self-test that both rtld trace and dlopen catch unresolved symbols.
cat > "$work/dlopen_check.c" <<'C'
#include <dlfcn.h>
#include <stdio.h>

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s LIB...\n", argv[0]);
        return 2;
    }
    for (int i = 1; i < argc; i++) {
        dlerror();
        void *h = dlopen(argv[i], RTLD_NOW | RTLD_LOCAL);
        if (!h) {
            fprintf(stderr, "dlopen(RTLD_NOW) failed for %s: %s\n", argv[i], dlerror());
            return 1;
        }
        printf("dlopen(RTLD_NOW) OK: %s\n", argv[i]);
        dlclose(h);
    }
    return 0;
}
C
gcc -O2 -Wall -Werror -o "$work/dlopen_check" "$work/dlopen_check.c"

cat > "$work/broken_sym.c" <<'C'
extern int gizlet_intentionally_missing_symbol(void);
int broken_entry(void) { return gizlet_intentionally_missing_symbol(); }
C
gcc -shared -fPIC -o "$work/libbroken_sym.so" "$work/broken_sym.c"
chmod 0755 "$work/dlopen_check" "$work/libbroken_sym.so"

check_relocs_trace() {
    local label=$1 libpath=$2 target=$3
    echo "=== Relocation trace check (ldd -r equivalent): $label ==="
    local out
    out=$(LD_TRACE_LOADED_OBJECTS=1 LD_WARN=1 LD_BIND_NOW=1 \
        "$rt1/lib/ld-linux-aarch64.so.1" --inhibit-cache --library-path "$libpath" "$target" 2>&1) || {
        echo "$out" >&2
        return 1
    }
    echo "$out"
    if printf '%s\n' "$out" | grep -qE 'not found|undefined symbol:'; then
        echo "FAIL: unresolved dynamic libraries or symbols in $label" >&2
        return 1
    fi
    if printf '%s\n' "$out" | grep -qE '=> /(usr/)?lib'; then
        echo "FAIL: unexpected host sysroot library fallback in $label" >&2
        return 1
    fi
    LAST_LD_OUT="$out"
    return 0
}

# Negative self-test: confirm both rtld trace mode and dlopen(RTLD_NOW) fail on an undefined symbol.
echo "=== Negative self-test: verifying undefined symbol is caught ==="
if check_relocs_trace "negative-test libbroken_sym.so" "$rt1/lib:$rootfs/lib" "$work/libbroken_sym.so" >/dev/null 2>&1; then
    echo "FAIL: rtld trace check failed to catch intentional undefined symbol" >&2
    exit 1
fi
if "$rt1/lib/ld-linux-aarch64.so.1" --inhibit-cache --library-path "$rt1/lib:$rootfs/lib" \
    "$work/dlopen_check" "$work/libbroken_sym.so" >/dev/null 2>&1; then
    echo "FAIL: dlopen(RTLD_NOW) failed to catch intentional undefined symbol" >&2
    exit 1
fi
echo "Negative self-test passed (undefined symbol properly rejected)"

# Check ELF executable relocations (with only $rt1/lib in library path so DT_RUNPATH=$ORIGIN/../lib is verified).
check_relocs_trace "libexec/gmloadernext.aarch64 (LD_LIBRARY_PATH=rt1/lib only)" "$rt1/lib" "$rootfs/libexec/gmloadernext.aarch64"
printf '%s\n' "$LAST_LD_OUT" | grep -q "libSDL2-2.0.so.0 => $rt1/lib/libSDL2-2.0.so.0"
printf '%s\n' "$LAST_LD_OUT" | grep -Eq "libzip\.so\.5 => $rootfs/(libexec/\.\./)?lib/libzip\.so\.5"
printf '%s\n' "$LAST_LD_OUT" | grep -Eq "liblzma\.so\.5 => $rootfs/(libexec/\.\./)?lib/liblzma\.so\.5"

# Check every bundled shared library with BOTH rtld relocation trace AND dlopen(RTLD_NOW | RTLD_LOCAL).
bundled_sos=()
for so in "$rootfs"/lib/*.so*; do
    [ -f "$so" ] && [ ! -L "$so" ] || continue
    check_relocs_trace "${so#"$rootfs"/}" "$rt1/lib:$rootfs/lib" "$so"
    bundled_sos+=("$so")
done
[ "${#bundled_sos[@]}" -ge 2 ] || { echo "FAIL: expected at least 2 bundled shared libraries" >&2; exit 1; }
[ -f "$rt1/lib/libpng16.so.16" ] || { echo "FAIL: missing Runtime 1 PNG library" >&2; exit 1; }

echo "=== Eager dlopen(RTLD_NOW) check for all bundled shared libraries ==="
"$rt1/lib/ld-linux-aarch64.so.1" --inhibit-cache --library-path "$rt1/lib:$rootfs/lib" \
    "$work/dlopen_check" "$rt1/lib/libpng16.so.16" "$rt1/lib/libopenal.so.1" "${bundled_sos[@]}"

# 4. Run DIRECT invocations of installed commands (through the Runtime 1 wrapper, NOT manually calling ld.so)
# under non-root UID 20001 with NoNewPrivileges and LD_BIND_NOW=1.
run_unpriv() {
    setpriv --reuid=20001 --regid=20001 --clear-groups --no-new-privs \
        env -i \
        PATH=/usr/bin:/bin \
        GIZLET_RUNTIME_1="$rt1" \
        LD_BIND_NOW=1 \
        HOME="$work/home" \
        XDG_CONFIG_HOME="$work/home/.config" \
        XDG_DATA_HOME="$work/home/.local/share" \
        XDG_CACHE_HOME="$work/cache" \
        MESA_SHADER_CACHE_DIR="$work/cache/mesa" \
        __EGL_VENDOR_LIBRARY_DIRS="$rt1/share/glvnd/egl_vendor.d" \
        LIBGL_DRIVERS_PATH="$rt1/lib/dri" \
        GBM_BACKENDS_PATH="$rt1/lib/gbm" \
        ALSA_CONFIG_DIR="$rt1/share/alsa" \
        ALSA_CONFIG_PATH="$rt1/share/alsa/alsa.conf" \
        SDL_VIDEODRIVER=dummy \
        SDL_AUDIODRIVER=dummy \
        "$@"
}

uid_check=$(run_unpriv /bin/sh -c 'id -u; grep ^NoNewPrivs: /proc/self/status')
echo "=== Unprivileged sandbox verification ==="
echo "$uid_check"
printf '%s\n' "$uid_check" | grep -qx '20001'
printf '%s\n' "$uid_check" | grep -qE '^NoNewPrivs:[[:space:]]+1$'

# Verify wrapper fails cleanly with 127 when GIZLET_RUNTIME_1 lacks ld-linux-aarch64.so.1.
set +e
no_rt1_out=$(run_unpriv env GIZLET_RUNTIME_1="$work/no-such-rt1" "$rootfs/bin/gmloadernext.aarch64" --version 2>&1)
no_rt1_rc=$?
set -e
[ "$no_rt1_rc" -eq 127 ] || { echo "FAIL: expected rc=127 when Runtime 1 loader missing, got $no_rt1_rc: $no_rt1_out" >&2; exit 1; }
printf '%s\n' "$no_rt1_out" | grep -q 'Runtime 1 loader not found'

# Verify direct invocation routes through Runtime 1's loader (not host /lib/ld-linux-aarch64.so.1).
help_out=$(run_unpriv "$rootfs/bin/gmloadernext.aarch64" --help)
echo "=== Direct bin/gmloadernext.aarch64 --help ==="
echo "$help_out"
printf '%s\n' "$help_out" | grep -q -- '-c <path>'
printf '%s\n' "$help_out" | grep -q -- '-a <path>'

ver_out=$(run_unpriv "$rootfs/bin/gmloadernext.aarch64" --version)
echo "=== Direct bin/gmloadernext.aarch64 --version ==="
echo "$ver_out"
printf '%s\n' "$ver_out" | grep -q '^gmloader-next 522d964025e8'

# Verify compatibility symlinks and PATH lookup work identically under UID 20001.
run_unpriv "$rootfs/bin/gmloader" -v | grep -q '^gmloader-next 522d964025e8'
run_unpriv "$rootfs/gmloadernext.aarch64" -h | grep -q -- '--version'
run_unpriv "$rootfs/gmloader" --version | grep -q '^gmloader-next 522d964025e8'
run_unpriv "$rootfs/usr/bin/gmloader" --version | grep -q '^gmloader-next 522d964025e8'
run_unpriv env PATH="$rootfs:/usr/bin:/bin" gmloadernext.aarch64 --version | grep -q '^gmloader-next 522d964025e8'

# Verify clean error handling for invalid options and missing option arguments.
set +e
bad_opt_out=$(run_unpriv "$rootfs/bin/gmloadernext.aarch64" --unknown-flag 2>&1)
bad_opt_rc=$?
missing_c_out=$(run_unpriv "$rootfs/bin/gmloadernext.aarch64" -c 2>&1)
missing_c_rc=$?
missing_a_out=$(run_unpriv "$rootfs/bin/gmloadernext.aarch64" -a 2>&1)
missing_a_rc=$?
set -e
[ "$bad_opt_rc" -eq 2 ] || { echo "FAIL: expected rc=2 for --unknown-flag, got $bad_opt_rc: $bad_opt_out" >&2; exit 1; }
printf '%s\n' "$bad_opt_out" | grep -qi 'unknown option'
[ "$missing_c_rc" -eq 2 ] || { echo "FAIL: expected rc=2 for -c without arg, got $missing_c_rc: $missing_c_out" >&2; exit 1; }
[ "$missing_a_rc" -eq 2 ] || { echo "FAIL: expected rc=2 for -a without arg, got $missing_a_rc: $missing_a_out" >&2; exit 1; }

# Verify JSON config parsing + missing APK clean error handling under UID 20001.
cat > "$work/game/gmloader.json" <<'JSON'
{
  "save_dir": "saves",
  "apk_path": "missing.apk",
  "show_cursor": false,
  "force_platform": "os_android"
}
JSON
chown 20001:20001 "$work/game/gmloader.json"

set +e
missing_apk_out=$(cd "$work/game" && run_unpriv "$rootfs/gmloadernext.aarch64" -c gmloader.json 2>&1)
missing_apk_rc=$?
set -e
echo "=== -c gmloader.json (missing APK) rc=$missing_apk_rc ==="
echo "$missing_apk_out"
[ "$missing_apk_rc" -eq 255 ] || { echo "FAIL: expected exit 255 (return -1) for missing APK, got $missing_apk_rc" >&2; exit 1; }
printf '%s\n' "$missing_apk_out" | grep -q 'Loading config file'
printf '%s\n' "$missing_apk_out" | grep -q 'Failure opening APK'

# Build a minimal valid ZIP APK (without libyoyo.so) to exercise bundled libzip.so.5 + liblzma.so.5 + Fake JavaVM.
python3 - "$work/game/minimal.apk" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("assets/game.droid", b"FORM\x00\x00\x00\x00")
PY
chown 20001:20001 "$work/game/minimal.apk"

set +e
apk_out=$(cd "$work/game" && run_unpriv "$rootfs/bin/gmloadernext.aarch64" -c gmloader.json -a minimal.apk 2>&1)
apk_rc=$?
set -e
echo "=== -c gmloader.json -a minimal.apk rc=$apk_rc ==="
echo "$apk_out"
[ "$apk_rc" -eq 255 ] || { echo "FAIL: expected exit 255 (return -1) for minimal APK without libyoyo.so, got $apk_rc" >&2; exit 1; }
printf '%s\n' "$apk_out" | grep -q "Using apk_path override from args: 'minimal.apk'"
printf '%s\n' "$apk_out" | grep -q "Failed to load module 'libyoyo.so'"

# Verify GMLOADER_SAVEDIR handling on standalone engine invocations under UID 20001.
canon_game=$(readlink -f "$work/game")
printf '%s\n' "$apk_out" | grep -Fq "Main: Using save_dir: '$canon_game/saves/'" || {
    echo "FAIL: expected default config save_dir '$canon_game/saves/' in output: $apk_out" >&2
    exit 1
}

set +e
empty_save_out=$(cd "$work/game" && run_unpriv env GMLOADER_SAVEDIR="" "$rootfs/bin/gmloadernext.aarch64" -c gmloader.json -a minimal.apk 2>&1)
empty_save_rc=$?
set -e
[ "$empty_save_rc" -eq 255 ] || { echo "FAIL: expected rc=255 for empty GMLOADER_SAVEDIR, got $empty_save_rc: $empty_save_out" >&2; exit 1; }
printf '%s\n' "$empty_save_out" | grep -Fq "Main: Using save_dir: '$canon_game/saves/'" || {
    echo "FAIL: empty GMLOADER_SAVEDIR was not ignored: $empty_save_out" >&2
    exit 1
}

mkdir -p "$work/env_save"
chown 20001:20001 "$work/env_save"
canon_env_save=$(readlink -f "$work/env_save")
set +e
env_save_out=$(cd "$work/game" && run_unpriv env GMLOADER_SAVEDIR="$canon_env_save" "$rootfs/bin/gmloadernext.aarch64" -c gmloader.json -a minimal.apk 2>&1)
env_save_rc=$?
set -e
[ "$env_save_rc" -eq 255 ] || { echo "FAIL: expected rc=255 for GMLOADER_SAVEDIR override, got $env_save_rc: $env_save_out" >&2; exit 1; }
printf '%s\n' "$env_save_out" | grep -Fq "Main: Using save_dir: '$canon_env_save/'" || {
    echo "FAIL: expected GMLOADER_SAVEDIR override '$canon_env_save/', got: $env_save_out" >&2
    exit 1
}

# 5. Direct runner (bin/launch) verification under UID 20001 with NoNewPrivileges=1
# against a root-owned read-only (0555) payload directory.
# Note: an end-to-end RunnerJNILib::Startup save file write requires a proprietary
# GameMaker libyoyo.so and OpenGL ES context unavailable in headless OSS CI, so this
# test verifies the real engine's resolved save_dir plus UID 20001 writability at
# that exact path against a 0555 payload directory.
pkg_dir="$work/pkg"
mkdir -p "$pkg_dir/bin" "$work/saves" "$work/markers"
install -m 0755 "$launch_bin" "$pkg_dir/bin/launch"
chmod -R a+rX "$pkg_dir"
chown 20001:20001 "$work/saves" "$work/markers"

ro_game="$work/ro_game"
mkdir -p "$ro_game"
cat > "$ro_game/gmloader.json" <<'JSON'
{
  "save_dir": "saves",
  "apk_path": "minimal.apk",
  "show_cursor": false,
  "force_platform": "os_android"
}
JSON
cp "$work/game/minimal.apk" "$ro_game/minimal.apk"
chown -R 0:0 "$ro_game"
chmod 0444 "$ro_game/gmloader.json" "$ro_game/minimal.apk"
chmod 0555 "$ro_game"
ro_before=$(find "$ro_game" -printf '%P %y %m %s %T@\n' | sort)

rt1_with_run="$work/rt1-with-run"
mkdir -p "$rt1_with_run/bin"
for item in "$rt1"/*; do
    [ -e "$item" ] || continue
    base=$(basename "$item")
    if [ "$base" = "bin" ]; then
        for bitem in "$item"/*; do
            [ -e "$bitem" ] || continue
            ln -s "$bitem" "$rt1_with_run/bin/$(basename "$bitem")"
        done
    else
        ln -s "$item" "$rt1_with_run/$base"
    fi
done
cat > "$rt1_with_run/bin/gizlet-run" <<EOF
#!/bin/sh
set -eu
if [ -n "\${GIZLET_RUN_MARKER:-}" ]; then
    printf 'invoked:%s\n' "\$1" > "\$GIZLET_RUN_MARKER"
fi
exec "$rt1/lib/ld-linux-aarch64.so.1" --inhibit-cache --library-path "$rt1/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}" "\$@"
EOF
chmod 0755 "$rt1_with_run/bin/gizlet-run"
chmod -R a+rX "$rt1_with_run"

canon_saves=$(readlink -f "$work/saves")
check_launch_case() {
    local label=$1 rt1_dir=$2 entry=$3 use_marker=$4
    local save_dir="$work/saves/$label"
    local expected_savedata="$canon_saves/$label/savedata"
    local marker="$work/markers/$label.marker"
    rm -f "$marker"

    local out rc
    set +e
    if [ "$use_marker" = "1" ]; then
        out=$(run_unpriv env \
            GIZLET_RUNTIME_1="$rt1_dir" \
            GIZLET_RUNNER_ROOT="$rootfs" \
            GMLOADER_SAVEDIR=/should/be/overridden \
            GIZLET_RUN_MARKER="$marker" \
            "$pkg_dir/bin/launch" run --dir="$ro_game" --entry="$entry" --save="$save_dir" 2>&1)
        rc=$?
    else
        out=$(run_unpriv env \
            GIZLET_RUNTIME_1="$rt1_dir" \
            GIZLET_RUNNER_ROOT="$rootfs" \
            GMLOADER_SAVEDIR=/should/be/overridden \
            "$pkg_dir/bin/launch" run --dir="$ro_game" --entry="$entry" --save="$save_dir" 2>&1)
        rc=$?
    fi
    set -e

    echo "=== bin/launch ($label) rc=$rc ==="
    echo "$out"
    [ "$rc" -eq 255 ] || { echo "FAIL ($label): expected rc=255, got $rc" >&2; exit 1; }
    printf '%s\n' "$out" | grep -q "Failed to load module 'libyoyo.so'" || {
        echo "FAIL ($label): expected minimal.apk to be opened (missing libyoyo.so error)" >&2
        exit 1
    }
    if printf '%s\n' "$out" | grep -q "Error while loading the config file"; then
        echo "FAIL ($label): unexpected config file load error" >&2
        exit 1
    fi
    if [ "$entry" = "gmloader.json" ]; then
        printf '%s\n' "$out" | grep -q "Loading config file" || {
            echo "FAIL ($label): expected gmloader.json to be loaded" >&2
            exit 1
        }
    fi
    if [ "$use_marker" = "1" ]; then
        [ -s "$marker" ] || { echo "FAIL ($label): fake gizlet-run marker was not written" >&2; exit 1; }
        grep -q "libexec/gmloadernext.aarch64" "$marker" || {
            echo "FAIL ($label): unexpected gizlet-run marker content: $(cat "$marker")" >&2
            exit 1
        }
    fi

    local actual_save
    actual_save=$(printf '%s\n' "$out" | sed -n "s/.*Main: Using save_dir: '\([^']*\)'.*/\1/p" | tail -n 1)
    [ "$actual_save" = "$expected_savedata/" ] || {
        echo "FAIL ($label): expected save_dir '$expected_savedata/', got '$actual_save'" >&2
        exit 1
    }
    run_unpriv /bin/sh -c 'f="$1/.gizlet-write-probe"; printf "ok\n" > "$f" && [ "$(cat "$f")" = "ok" ] && rm -f "$f"' _ "$actual_save" || {
        echo "FAIL ($label): UID 20001 write probe failed in '$actual_save'" >&2
        exit 1
    }

    local ro_after
    ro_after=$(find "$ro_game" -printf '%P %y %m %s %T@\n' | sort)
    [ "$ro_before" = "$ro_after" ] || {
        echo "FAIL ($label): read-only payload directory was modified" >&2
        exit 1
    }
}

check_launch_case "gizlet-run-json" "$rt1_with_run" "gmloader.json" 1
check_launch_case "gizlet-run-apk"  "$rt1_with_run" "minimal.apk"   1
check_launch_case "ldso-json"       "$rt1"          "gmloader.json" 0
check_launch_case "ldso-apk"        "$rt1"          "minimal.apk"   0

# Verify zero orphan background processes remain under UID 20001.
orphans=$(awk '$1 == "Uid:" && ($2 == "20001" || $3 == "20001") { print FILENAME }' /proc/[0-9]*/status 2>/dev/null || true)
[ -z "$orphans" ] || { echo "FAIL: orphan processes left under UID 20001: $orphans" >&2; exit 1; }

echo "smoke_gmloader.sh: all checks passed"
