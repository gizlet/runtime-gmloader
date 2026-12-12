#!/bin/sh
# Packs the compiled gmloadernext.aarch64 ELF under libexec/, a Runtime 1 loader
# wrapper at bin/gmloadernext.aarch64, PortMaster compatibility symlinks,
# non-Runtime-1 Debian forky runtime libraries (libopenal, libzip, liblzma,
# libpng), and copyright notices into a deterministic runtime.sqfs with zero
# duplicate libc6 / Mesa / ALSA / SDL2 / Runtime 1 libraries.
set -eu

out=$1
root=/tmp/runtime-root
stage=/tmp/payload
deb_unpack=/tmp/deb-unpack
mkdir -p "$root/bin" "$root/libexec" "$root/lib" "$root/usr/bin" "$stage" "$deb_unpack"

tar -xzf /in/payload.tar.gz -C "$stage"
install -m 0755 "$stage/bin/gmloadernext.aarch64" "$root/libexec/gmloadernext.aarch64"

# Install a POSIX wrapper at bin/gmloadernext.aarch64 so direct invocations
# (and all PortMaster compatibility symlinks) always execute through Gizlet OS
# Runtime 1's dynamic loader (${GIZLET_RUNTIME_1}/lib/ld-linux-aarch64.so.1)
# rather than relying on the host /lib/ld-linux-aarch64.so.1 interpreter.
cat > "$root/bin/gmloadernext.aarch64" <<'EOF'
#!/bin/sh
set -eu

case "$0" in
    */*) self=$0 ;;
    *) self=$(command -v -- "$0" 2>/dev/null || printf '%s' "$0") ;;
esac
if command -v readlink >/dev/null 2>&1; then
    resolved=$(readlink -f "$self" 2>/dev/null || printf '%s' "$self")
else
    resolved=$self
fi

root=$(CDPATH='' cd -- "$(dirname -- "$resolved")/.." && pwd)
elf="$root/libexec/gmloadernext.aarch64"
rt1="${GIZLET_RUNTIME_1:-/data/device/runtime/1}"
loader="$rt1/lib/ld-linux-aarch64.so.1"

if [ ! -x "$loader" ]; then
    printf 'gmloadernext: Runtime 1 loader not found at %s (set GIZLET_RUNTIME_1)\n' "$loader" >&2
    exit 127
fi

lib_path="$rt1/lib"
if [ -n "${LD_LIBRARY_PATH:-}" ]; then
    lib_path="$lib_path:$LD_LIBRARY_PATH"
fi
lib_path="$lib_path:$root/lib"

exec "$loader" --inhibit-cache --argv0 "$resolved" --library-path "$lib_path" "$elf" "$@"
EOF
chmod 0755 "$root/bin/gmloadernext.aarch64"

# Extract non-Runtime-1 runtime libraries and docs from locked forky .debs.
for deb in /in/debs/*.deb; do
    [ -f "$deb" ] || continue
    dpkg-deb -x "$deb" "$deb_unpack"
done

for dir in "$deb_unpack/usr/lib/aarch64-linux-gnu" "$deb_unpack/lib/aarch64-linux-gnu"; do
    if [ -d "$dir" ]; then
        cp -a "$dir/." "$root/lib/"
    fi
done
rm -rf "$root/lib/pkgconfig"
find "$root/lib" -type f -name '*.a' -delete

# OpenAL Soft configuration/data (e.g. alsoft.conf, HRTF tables) if present.
if [ -d "$deb_unpack/etc/openal" ]; then
    mkdir -p "$root/etc"
    cp -a "$deb_unpack/etc/openal" "$root/etc/"
fi
if [ -d "$deb_unpack/usr/share/openal" ]; then
    mkdir -p "$root/usr/share"
    cp -a "$deb_unpack/usr/share/openal" "$root/usr/share/"
fi

# Set DT_RUNPATH=$ORIGIN on bundled libzip so its sibling liblzma.so.5 resolves
# even if libzip.so.5 is loaded without $root/lib in LD_LIBRARY_PATH (DT_RUNPATH
# is searched after LD_LIBRARY_PATH, so Runtime 1 always takes precedence).
for libzip_so in "$root"/lib/libzip.so.5.*; do
    if [ -f "$libzip_so" ] && [ ! -L "$libzip_so" ]; then
        patchelf --set-rpath '$ORIGIN' "$libzip_so"
    fi
done

# PortMaster launch scripts mount gmloader-next.squashfs (or gmloader.squashfs),
# add it to PATH, and invoke gmloadernext.aarch64, gmloader, bin/gmloadernext.aarch64,
# or bin/gmloader.
for name in gmloader gmloadernext gmloader.aarch64; do
    ln -s gmloadernext.aarch64 "$root/bin/$name"
done
for name in gmloadernext.aarch64 gmloadernext gmloader gmloader.aarch64; do
    ln -s bin/gmloadernext.aarch64 "$root/$name"
done
ln -s ../../bin/gmloadernext.aarch64 "$root/usr/bin/gmloadernext.aarch64"
ln -s ../../bin/gmloadernext.aarch64 "$root/usr/bin/gmloader"

# Preserve copyright notices for gmloader-next, statically/header-compiled
# build dependencies (libbsd-dev, libmd-dev, nlohmann-json3-dev), bundled
# Debian runtime libs, and this package.
for cfile in "$stage"/doc/*.copyright; do
    [ -f "$cfile" ] || continue
    pkg=$(basename "$cfile" .copyright)
    mkdir -p "$root/usr/share/doc/$pkg"
    install -m 0644 "$cfile" "$root/usr/share/doc/$pkg/copyright"
done
for doc in "$deb_unpack"/usr/share/doc/*; do
    if [ -f "$doc/copyright" ]; then
        pkg=${doc##*/}
        mkdir -p "$root/usr/share/doc/$pkg"
        install -m 0644 "$doc/copyright" "$root/usr/share/doc/$pkg/copyright"
    fi
done
for notice in /in/notices/*; do
    [ -f "$notice" ] || continue
    pkg=${notice##*/}
    mkdir -p "$root/usr/share/doc/$pkg"
    install -m 0644 "$notice" "$root/usr/share/doc/$pkg/copyright"
done

chmod -R u-s,g-s "$root"

# Assert zero forbidden system / Runtime 1 libraries are bundled in runtime.sqfs.
forbidden=$(find "$root" \( \( -type f -o -type l \) \( \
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
if [ -n "$forbidden" ]; then
    echo "ERROR: forbidden system/Runtime 1 libraries present in runtime.sqfs:" >&2
    echo "$forbidden" >&2
    exit 1
fi

abs_links=$(find "$root" -type l -lname '/*')
[ -z "$abs_links" ] || { echo "ERROR: absolute symlinks in runtime.sqfs: $abs_links" >&2; exit 1; }

# Verify wrapper script syntax and ELF DT_RUNPATH ($ORIGIN-relative only).
sh -n "$root/bin/gmloadernext.aarch64"
for elf in "$root/libexec/gmloadernext.aarch64" "$root"/lib/*.so*; do
    [ -f "$elf" ] && [ ! -L "$elf" ] || continue
    if readelf -dW "$elf" | grep -q '(RPATH)'; then
        echo "ERROR: legacy DT_RPATH forbidden in $elf" >&2
        exit 1
    fi
    runpath=$(readelf -dW "$elf" | sed -n 's/.*(RUNPATH).*\[\(.*\)\]/\1/p')
    if [ -n "$runpath" ]; then
        case "$runpath" in
            '$ORIGIN'|'$ORIGIN/'*) ;;
            *) echo "ERROR: unexpected DT_RUNPATH '$runpath' in $elf" >&2; exit 1 ;;
        esac
    fi
done

for req in \
    bin/gmloadernext.aarch64 \
    bin/gmloader \
    libexec/gmloadernext.aarch64 \
    gmloadernext.aarch64 \
    gmloader \
    usr/bin/gmloadernext.aarch64 \
    usr/bin/gmloader \
    lib/libopenal.so.1 \
    lib/libzip.so.5 \
    lib/liblzma.so.5 \
    lib/libpng16.so.16 \
    usr/share/doc/gmloader-next/copyright \
    usr/share/doc/libbsd-dev/copyright \
    usr/share/doc/libmd-dev/copyright \
    usr/share/doc/nlohmann-json3-dev/copyright \
    usr/share/doc/libopenal1/copyright \
    usr/share/doc/libopenal-data/copyright \
    usr/share/doc/libzip5/copyright \
    usr/share/doc/liblzma5/copyright \
    usr/share/doc/libpng16-16t64/copyright \
    usr/share/doc/runtime-gmloader/copyright; do
    [ -e "$root/$req" ] || { echo "ERROR: missing $req in runtime.sqfs" >&2; exit 1; }
done

epoch=$SOURCE_DATE_EPOCH
find "$root" -exec touch -h -d "@$epoch" {} +
unset SOURCE_DATE_EPOCH
mkdir -p "$(dirname "/out/$out")"
mksquashfs "$root" "/out/$out" -comp zstd -noappend -no-xattrs -all-root \
    -all-time "$epoch" -mkfs-time "$epoch" -no-progress -quiet
