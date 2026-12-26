#!/bin/sh
# Builds a minimal LLVM into dist/:
#
#   llvm-<arch>.tar.zst   lib/, include/, bin/llvm-config, libexec/
#
# The library carries only the target backend the host architecture
# JITs for, which keeps libLLVM.so small enough to embed in packages
# whose Mesa build needs lavapipe. llvm-config is a wrapper around the
# real binary: LLVM bakes its install prefix in at configure time, so
# the build uses a sentinel prefix that the wrapper rewrites to wherever
# the tree was unpacked.
#
# Usage: build.sh
#
# Runs as root in a Void Linux (glibc) container with this directory as
# the working directory and onelf on PATH.
set -eu
cd "$(dirname "$0")"

arch=$(uname -m)
case $arch in
x86_64)
    targets=X86
    ;;
aarch64)
    targets=AArch64
    ;;
*)
    echo "unsupported architecture: $arch" >&2
    exit 1
    ;;
esac

xbps-install -Syu xbps > /dev/null
xbps-install -Syu > /dev/null
xbps-install -y \
    base-devel cmake ninja python3 bison flex \
    zlib-devel libzstd-devel libffi-devel libedit-devel libxml2-devel \
    ncurses-devel expat-devel curl findutils gzip patch tar xz zstd \
    lld mold > /dev/null

toml() {
    python3 -c '
import sys, tomllib
value = tomllib.load(open("package.toml", "rb"))
for key in sys.argv[1].split("."):
    value = value[key]
print(value)
' "$1"
}

# fetch <source>: download a source into build/src once, and check it.
fetch() {
    version=$(toml "sources.$1.version")
    url=$(toml "sources.$1.url" | sed "s/{version}/$version/g")
    file=build/src/${url##*/}
    mkdir -p build/src
    if [ ! -f "$file" ]; then
        curl -fL --retry 3 -o "$file.part" "$url"
        mv "$file.part" "$file"
    fi
    echo "$(toml "sources.$1.sha256")  $file" | sha256sum -c - > /dev/null
    echo "$file"
}

work=$PWD/build/work
jobs=${JOBS:-$(nproc)}

llvm_source=$(fetch llvm)
rm -rf "$work/llvm" "$work/build" "$work/stage" "$work/tree"
mkdir -p "$work/llvm"
tar -xJf "$llvm_source" -C "$work/llvm" --strip-components=1

cmake -S "$work/llvm/llvm" -B "$work/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=MinSizeRel \
    -DCMAKE_INSTALL_PREFIX=/__onelf_llvm__ \
    -DLLVM_ENABLE_PROJECTS="" \
    -DLLVM_TARGETS_TO_BUILD="$targets" \
    -DLLVM_BUILD_LLVM_DYLIB=ON \
    -DLLVM_LINK_LLVM_DYLIB=ON \
    -DLLVM_INCLUDE_TESTS=OFF \
    -DLLVM_INCLUDE_EXAMPLES=OFF \
    -DLLVM_INCLUDE_BENCHMARKS=OFF \
    -DLLVM_INCLUDE_DOCS=OFF \
    -DLLVM_ENABLE_TERMINFO=OFF \
    -DLLVM_ENABLE_LIBEDIT=OFF \
    -DLLVM_ENABLE_LIBXML2=OFF \
    -DLLVM_ENABLE_FFI=OFF \
    -DLLVM_ENABLE_ZLIB=OFF \
    -DLLVM_ENABLE_ZSTD=OFF \
    -DLLVM_ENABLE_ASSERTIONS=OFF \
    -DLLVM_ENABLE_RTTI=ON \
    -DLLVM_ENABLE_BACKTRACES=OFF \
    -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=mold \
    -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=mold
cmake --build "$work/build" -j "$jobs"
DESTDIR="$work/stage" cmake --install "$work/build"

# Assemble the tree the tarball carries: the install prefix's contents
# at the root, with llvm-config replaced by a relocating wrapper.
tree=$work/tree
mkdir -p "$tree/bin" "$tree/libexec"
cp -a "$work/stage/__onelf_llvm__/." "$tree/"
# The dylib build still emits every component's static archive; the
# tarball carries only the shared library.
find "$tree/lib" -name '*.a' -delete
mv "$tree/bin/llvm-config" "$tree/libexec/llvm-config.bin"
# llvm-config is the only tool a consumer runs; the rest are build-time
# utilities the tarball does not carry.
find "$tree/bin" -mindepth 1 -delete
cat > "$tree/bin/llvm-config" <<'EOF'
#!/bin/sh
# llvm-config configured with the sentinel prefix /__onelf_llvm__.
# Rewrite its answers to wherever this tree was unpacked.
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export LD_LIBRARY_PATH="$root/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
out=$("$root/libexec/llvm-config.bin" "$@") || exit $?
printf '%s\n' "$out" | sed "s|/__onelf_llvm__|$root|g"
EOF
chmod +x "$tree/bin/llvm-config"

# glibc stays with the consumer; every other library the tree's
# objects need is copied in, like the Mesa build does.
is_glibc() {
    case $1 in
    ld-linux*.so.* | libc.so.* | libm.so.* | libmvec.so.* | libpthread.so.* | \
        libdl.so.* | librt.so.* | libresolv.so.* | libutil.so.* | libanl.so.*)
        return 0
        ;;
    esac
    return 1
}

set -- /usr/lib/ld-linux-*.so.*
loader=$1

close() {
    while :; do
        added=0
        find "$1/lib" -name '*.so*' -type f > "$work/objects"
        while read -r object; do
            "$loader" --library-path "$1/lib:/usr/lib" --list "$object" > "$work/list"
            awk '$2 == "=>" && $3 ~ /^\// { print $1, $3 }' "$work/list" > "$work/needs"
            while read -r soname path; do
                if is_glibc "$soname" || [ -e "$1/lib/$soname" ]; then
                    continue
                fi
                cp -L "$path" "$1/lib/$soname"
                added=1
            done < "$work/needs"
        done < "$work/objects"
        [ "$added" -eq 1 ] || break
    done
}

close "$tree"
find "$tree/lib" "$tree/libexec" -name '*.so*' -o -type f -perm -u+x | \
    while read -r f; do strip --strip-unneeded "$f" 2>/dev/null || true; done

rm -rf dist
mkdir -p dist
tar --zstd -cf "dist/llvm-$arch.tar.zst" --sort=name --owner=0 --group=0 \
    -C "$tree" .

ls -l dist
