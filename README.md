# llvm

Minimal LLVM builds for onelf packages, one `llvm-<arch>.tar.zst` per
release.

Each tarball is an LLVM install prefix stripped to what an LLVM
consumer needs at package build time:

- `lib/` — `libLLVM.so` built with only the backend the architecture
  JITs for (`X86` on x86_64, `AArch64` on aarch64), plus every
  non-glibc library it needs
- `include/` — the LLVM headers
- `bin/llvm-config` — a wrapper around the real `llvm-config` in
  `libexec/`, rewriting the sentinel install prefix to wherever the
  tree was unpacked
- `lib/cmake/` — the CMake package files

It exists so packages that build Mesa with lavapipe can link against a
small `libLLVM` instead of pulling a distribution LLVM into their
build. Consumers pin the tarball as a source in their `package.toml`;
the control repository follows upstream `llvmorg-*` releases here.

Releases are tagged `v<llvm version>-<release>`.
