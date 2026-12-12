#!/bin/bash
# Smoke verification for runtime.sqfs inside the forky VM/namespace:
#   1. Unpacks runtime.sqfs and asserts zero duplicate libc6 / Mesa / ALSA / SDL2 / Runtime 1 libs.
#   2. Verifies PortMaster binary & symlink layout and bundled non-Runtime-1 libraries under lib/.
#   3. Unpacks Runtime 1 fixture and checks ld-linux-aarch64.so.1 --list has 0 missing deps for
#      gmloadernext.aarch64 (without adding $rootfs/lib to LD_LIBRARY_PATH) and every bundled .so.
#   4. Runs clean CLI checks (--help, --version, argument errors, JSON config + minimal APK zip)
#      under non-root UID 20001 with --no-new-privs and verifies zero orphan processes remain.
set -eu

sqfs=$1
rt1_tar=$2

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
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

# 2. Required PortMaster layout, bundled non-Runtime-1 libs, and copyrights.
for req in \
    bin/gmloadernext.aarch64 \
    bin/gmloader \
    bin/gmloadernext \
    bin/gmloader.aarch64 \
    gmloadernext.aarch64 \
    gmloadernext \
    gmloader \
    gmloader.aarch64 \
    usr/bin/gmloadernext.aarch64 \
    usr/bin/gmloader \
    lib/libopenal.so.1 \
    lib/libzip.so.5 \
    lib/liblzma.so.5 \
    lib/libpng16.so.16 \
    usr/share/doc/gmloader-next/copyright \
    usr/share/doc/libopenal1/copyright \
    usr/share/doc/libzip5/copyright \
    usr/share/doc/liblzma5/copyright \
    usr/share/doc/libpng16-16t64/copyright \
    usr/share/doc/runtime-gmloader/copyright; do
    [ -e "$rootfs/$req" ] || { echo "FAIL: missing $req in runtime.sqfs" >&2; exit 1; }
done

# 3. Dynamic linking against Runtime 1 fixture (zero unresolved symbols).
echo "=== Dynamic link check: bin/gmloadernext.aarch64 (LD_LIBRARY_PATH=rt1/lib only) ==="
ld_out=$("$rt1/lib/ld-linux-aarch64.so.1" --library-path "$rt1/lib" --list "$rootfs/bin/gmloadernext.aarch64" 2>&1) || {
    echo "$ld_out" >&2
    exit 1
}
echo "$ld_out"
if printf '%s\n' "$ld_out" | grep -q 'not found'; then
    echo "FAIL: unresolved dynamic symbols in bin/gmloadernext.aarch64" >&2
    exit 1
fi
printf '%s\n' "$ld_out" | grep -q "libSDL2-2.0.so.0 => $rt1/lib/libSDL2-2.0.so.0"
printf '%s\n' "$ld_out" | grep -Eq "libzip\.so\.5 => $rootfs/(bin/\.\./)?lib/libzip\.so\.5"
printf '%s\n' "$ld_out" | grep -Eq "liblzma\.so\.5 => $rootfs/(bin/\.\./)?lib/liblzma\.so\.5"
if printf '%s\n' "$ld_out" | grep -qE '=> /(usr/)?lib'; then
    echo "FAIL: unexpected host sysroot library fallback in bin/gmloadernext.aarch64" >&2
    exit 1
fi

echo "=== Dynamic link check: top-level symlink gmloadernext.aarch64 ==="
sym_ld_out=$("$rt1/lib/ld-linux-aarch64.so.1" --library-path "$rt1/lib" --list "$rootfs/gmloadernext.aarch64" 2>&1) || {
    echo "$sym_ld_out" >&2
    exit 1
}
if printf '%s\n' "$sym_ld_out" | grep -q 'not found'; then
    echo "FAIL: unresolved dynamic symbols via top-level symlink gmloadernext.aarch64" >&2
    exit 1
fi
if printf '%s\n' "$sym_ld_out" | grep -qE '=> /(usr/)?lib'; then
    echo "FAIL: unexpected host sysroot library fallback via top-level symlink" >&2
    exit 1
fi

for so in "$rootfs"/lib/*.so*; do
    [ -f "$so" ] && [ ! -L "$so" ] || continue
    echo "=== Dynamic link check: ${so#"$rootfs"/} ==="
    so_out=$("$rt1/lib/ld-linux-aarch64.so.1" --library-path "$rt1/lib:$rootfs/lib" --list "$so" 2>&1) || {
        echo "$so_out" >&2
        exit 1
    }
    echo "$so_out"
    if printf '%s\n' "$so_out" | grep -q 'not found'; then
        echo "FAIL: unresolved dynamic symbols in $so" >&2
        exit 1
    fi
    if printf '%s\n' "$so_out" | grep -qE '=> /(usr/)?lib'; then
        echo "FAIL: unexpected host sysroot library fallback in $so" >&2
        exit 1
    fi
done

# 4. Run CLI smoke tests under non-root UID 20001 with NoNewPrivileges.
run_unpriv() {
    setpriv --reuid=20001 --regid=20001 --clear-groups --no-new-privs \
        env -i \
        PATH=/usr/bin:/bin \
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

run_rt1_unpriv() {
    run_unpriv "$rt1/lib/ld-linux-aarch64.so.1" --library-path "$rt1/lib" "$@"
}

uid_check=$(run_unpriv /bin/sh -c 'id -u; grep ^NoNewPrivs: /proc/self/status')
echo "=== Unprivileged sandbox verification ==="
echo "$uid_check"
printf '%s\n' "$uid_check" | grep -qx '20001'
printf '%s\n' "$uid_check" | grep -qE '^NoNewPrivs:[[:space:]]+1$'

help_out=$(run_rt1_unpriv "$rootfs/bin/gmloadernext.aarch64" --help)
echo "=== --help ==="
echo "$help_out"
printf '%s\n' "$help_out" | grep -q -- '-c <path>'
printf '%s\n' "$help_out" | grep -q -- '-a <path>'

ver_out=$(run_rt1_unpriv "$rootfs/bin/gmloadernext.aarch64" --version)
echo "=== --version ==="
echo "$ver_out"
printf '%s\n' "$ver_out" | grep -q '^gmloader-next 522d964025e8'

# Verify compatibility symlinks work identically under UID 20001.
run_rt1_unpriv "$rootfs/bin/gmloader" -v | grep -q '^gmloader-next 522d964025e8'
run_rt1_unpriv "$rootfs/gmloadernext.aarch64" -h | grep -q -- '--version'
run_rt1_unpriv "$rootfs/gmloader" --version | grep -q '^gmloader-next 522d964025e8'

# Verify clean error handling for invalid options and missing option arguments.
set +e
bad_opt_out=$(run_rt1_unpriv "$rootfs/bin/gmloadernext.aarch64" --unknown-flag 2>&1)
bad_opt_rc=$?
missing_c_out=$(run_rt1_unpriv "$rootfs/bin/gmloadernext.aarch64" -c 2>&1)
missing_c_rc=$?
missing_a_out=$(run_rt1_unpriv "$rootfs/bin/gmloadernext.aarch64" -a 2>&1)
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
missing_apk_out=$(cd "$work/game" && run_rt1_unpriv "$rootfs/gmloadernext.aarch64" -c gmloader.json 2>&1)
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
apk_out=$(cd "$work/game" && run_rt1_unpriv "$rootfs/bin/gmloadernext.aarch64" -c gmloader.json -a minimal.apk 2>&1)
apk_rc=$?
set -e
echo "=== -c gmloader.json -a minimal.apk rc=$apk_rc ==="
echo "$apk_out"
[ "$apk_rc" -eq 255 ] || { echo "FAIL: expected exit 255 (return -1) for minimal APK without libyoyo.so, got $apk_rc" >&2; exit 1; }
printf '%s\n' "$apk_out" | grep -q "Using apk_path override from args: 'minimal.apk'"
printf '%s\n' "$apk_out" | grep -q "Failed to load module 'libyoyo.so'"

# Verify zero orphan background processes remain under UID 20001.
orphans=$(awk '$1 == "Uid:" && ($2 == "20001" || $3 == "20001") { print FILENAME }' /proc/[0-9]*/status 2>/dev/null || true)
[ -z "$orphans" ] || { echo "FAIL: orphan processes left under UID 20001: $orphans" >&2; exit 1; }

echo "smoke_gmloader.sh: all checks passed"
