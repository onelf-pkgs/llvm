#!/bin/sh
# Verify the tarball build.sh produced: it holds a working libLLVM and a
# relocating llvm-config.
set -eu
cd "$(dirname "$0")"

arch=$(uname -m)
tarball=$(ls dist/llvm-$arch.tar.zst)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/tree"
tar --zstd -xf "$tarball" -C "$work/tree"
tree=$work/tree

version=$(python3 -c '
import tomllib
print(tomllib.load(open("package.toml", "rb"))["sources"]["llvm"]["version"])
')
[ "$("$tree/bin/llvm-config" --version)" = "$version" ]
[ "$("$tree/bin/llvm-config" --libdir)" = "$tree/lib" ]
[ "$("$tree/bin/llvm-config" --includedir)" = "$tree/include" ]
"$tree/bin/llvm-config" --libs --system-libs > /dev/null
"$tree/bin/llvm-config" --cxxflags > /dev/null

# The main shared object resolves with only the tree's lib directory
# and glibc's paths to search.
set -- /usr/lib/ld-linux-*.so.*
loader=$1
so=$(find "$tree/lib" -name 'libLLVM.so.*' -type f | sort -V | tail -n1)
LD_LIBRARY_PATH="$tree/lib" "$loader" --library-path "$tree/lib:/usr/lib" --list "$so" \
    | tee "$work/list" | grep -q "not found" && {
        echo "libLLVM has unresolved dependencies" >&2
        exit 1
    } || true
ls -l "$tarball"
