#!/bin/sh
# Compiles JohnnyonFlame/gmloader-next for ARM64 inside the Debian forky
# (20261208T000000Z) sysroot against Runtime 1's SDL2 2.32.10 ABI and pinned
# forky libzip / libbsd / nlohmann-json packages.
set -eu

out=$1
mkdir -p /tmp/gmloader /tmp/sdl2 /tmp/stage/bin /tmp/stage/doc

tar -xzf /in/gmloader.tar.gz -C /tmp/gmloader --strip-components=1
patch -d /tmp/gmloader -p1 < /in/gmloader-gizlet.patch
tar -xzf /in/sdl2-dev.tar.gz -C /tmp/sdl2

export PKG_CONFIG_PATH=/tmp/sdl2/lib/pkgconfig:/usr/lib/aarch64-linux-gnu/pkgconfig:/usr/share/pkgconfig

pkg-config --cflags --libs sdl2
pkg-config --cflags --libs libzip
pkg-config --cflags --libs zlib

libclang_so=$(find /usr/lib -maxdepth 4 \( -name 'libclang-*.so.1' -o -name 'libclang-*.so' \) 2>/dev/null | sort | head -n 1)
[ -n "$libclang_so" ] || { echo "libclang shared library not found in sysroot" >&2; exit 1; }
clang_inc=$(find /usr/lib/llvm-*/lib/clang/*/include -maxdepth 0 -type d 2>/dev/null | sort | head -n 1)
[ -n "$clang_inc" ] || { echo "clang builtin include dir not found in sysroot" >&2; exit 1; }
cxx_inc=$(find /usr/include/c++ -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -n 1)
cxx_arch_inc=$(find /usr/include/aarch64-linux-gnu/c++ -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -n 1)
llvm_inc="$clang_inc $cxx_inc $cxx_arch_inc /usr/include/aarch64-linux-gnu /usr/include"

echo "Using libclang: $libclang_so"
echo "Using LLVM_INC: $llvm_inc"

if [ -f /usr/lib/aarch64-linux-gnu/libbsd.a ] && [ -f /usr/lib/aarch64-linux-gnu/libmd.a ]; then
    system_bsd_libs="/usr/lib/aarch64-linux-gnu/libbsd.a /usr/lib/aarch64-linux-gnu/libmd.a"
else
    system_bsd_libs="-lbsd -lmd"
fi
echo "Using SYSTEM_BSD_LIBS: $system_bsd_libs"

build_date=$(date -u -d "@$SOURCE_DATE_EPOCH" +%Y%m%d_%H%M%S)
cpus=$(nproc 2>/dev/null || echo 4)

cd /tmp/gmloader
make -f Makefile.gmloader -j"$cpus" \
    ARCH=aarch64-linux-gnu \
    CROSS= \
    CC=gcc \
    CXX=g++ \
    LD=ld \
    PKG_CONFIG=pkg-config \
    USE_SYSTEM_DEPS=1 \
    SYSTEM_BSD_LIBS="$system_bsd_libs" \
    OPTM="-O2" \
    BUILD_DATE="$build_date" \
    GITHUB_SHA="522d964025e8ecb739c5aeb0f57afaf6f7927849" \
    GITHUB_REF_NAME="master" \
    LLVM_FILE="$libclang_so" \
    LLVM_INC="$llvm_inc" \
    EXTRA_CFLAGS="-ffile-prefix-map=/tmp/gmloader/=gmloader/" \
    EXTRA_CXXFLAGS='-ffile-prefix-map=/tmp/gmloader/=gmloader/ -DGMLOADER_VERSION_STR=\"522d964025e8\"' \
    EXTRA_LDFLAGS='-Wl,--as-needed -Wl,--enable-new-dtags,-rpath,\$$ORIGIN/../lib' \
    > /tmp/make.log 2>&1 || {
    tail -n 120 /tmp/make.log >&2
    exit 1
}

bin=/tmp/gmloader/build/aarch64-linux-gnu/gmloader/gmloadernext.aarch64
[ -f "$bin" ] || { echo "compiled gmloadernext.aarch64 missing" >&2; exit 1; }

strip --strip-unneeded -o /tmp/stage/bin/gmloadernext.aarch64 "$bin"
chmod 0755 /tmp/stage/bin/gmloadernext.aarch64

readelf -h /tmp/stage/bin/gmloadernext.aarch64 | grep -q 'Machine:.*AArch64'
echo "gmloadernext.aarch64 dynamic entries:"
readelf -dW /tmp/stage/bin/gmloadernext.aarch64 | grep -E '\((NEEDED|RPATH|RUNPATH)\)' || true

install -m 0644 /tmp/gmloader/LICENSE.md /tmp/stage/doc/gmloader-next.copyright
for pkg in libbsd-dev libmd-dev nlohmann-json3-dev; do
    cfile="/usr/share/doc/$pkg/copyright"
    [ -f "$cfile" ] || { echo "missing copyright file $cfile for compiled dependency $pkg" >&2; exit 1; }
    install -m 0644 "$cfile" "/tmp/stage/doc/$pkg.copyright"
done

mkdir -p "$(dirname "/out/$out")"
tar --sort=name --owner=0 --group=0 --numeric-owner \
    --mtime="@$SOURCE_DATE_EPOCH" -I 'gzip -n' \
    -cf "/out/$out" -C /tmp/stage .
