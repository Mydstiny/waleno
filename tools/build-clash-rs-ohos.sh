#!/bin/sh
# Build the pinned clash-rs FFI library for DevEco's OpenHarmony targets.
# Generated Cargo target files stay under ignored third_party/clash-rs/build/.

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SRC="$ROOT/third_party/clash-rs/src"
PATCH="$ROOT/third_party/clash-rs/patches/clash-rs-ohos.patch"
DNS_PATCH="$ROOT/third_party/clash-rs/patches/clash-rs-ohos-dns.patch"
DEVECO_SDK_HOME=${DEVECO_SDK_HOME:-/Applications/DevEco-Studio.app/Contents/sdk}
OHOS_SDK_HOME=${OHOS_SDK_HOME:-$DEVECO_SDK_HOME/default/openharmony}
NATIVE_ROOT="$OHOS_SDK_HOME/native"
CARGO_HOME=${CARGO_HOME:-$ROOT/third_party/clash-rs/.cargo-home}
CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$ROOT/third_party/clash-rs/build/cargo-target}

# DevEco ships LLVM's archiver, but macOS also exposes /usr/bin/ranlib.  The
# latter cannot index OHOS ELF objects and truncates AWS-LC archives to an
# empty Darwin symbol table.  Use llvm-ar's `s` operation as a target-safe
# ranlib implementation for every CMake/Cargo native dependency.
RANLIB_WRAPPER="$CARGO_TARGET_DIR/ohos-ranlib"
mkdir -p "$CARGO_TARGET_DIR"
cat > "$RANLIB_WRAPPER" <<EOF
#!/bin/sh
exec "$NATIVE_ROOT/llvm/bin/llvm-ar" s "\$@"
EOF
chmod +x "$RANLIB_WRAPPER"

if [ ! -f "$SRC/Cargo.toml" ]; then
  echo "missing clash-rs submodule; run: git submodule update --init --recursive third_party/clash-rs/src" >&2
  exit 1
fi
if [ "$(git -C "$SRC" rev-parse HEAD)" != "7260749781071eda10e322c78e78519d28b3b09e" ]; then
  echo "clash-rs submodule is not pinned to 7260749781071eda10e322c78e78519d28b3b09e" >&2
  exit 1
fi
if [ ! -x "$NATIVE_ROOT/llvm/bin/aarch64-unknown-linux-ohos-clang" ] ||
   [ ! -x "$NATIVE_ROOT/llvm/bin/x86_64-unknown-linux-ohos-clang" ]; then
  echo "DevEco OpenHarmony clang targets are missing under $NATIVE_ROOT" >&2
  exit 1
fi

for file in Cargo.lock clash-lib/Cargo.toml clash-lib/src/app/router/rules/process.rs \
  clash-ffi/Cargo.toml clash-lib/src/app/dns/resolver/system.rs; do
  if ! git -C "$SRC" diff --quiet -- "$file"; then
    echo "clash-rs source is dirty: $file" >&2
    exit 1
  fi
done

cleanup() {
  git -C "$SRC" checkout -- Cargo.lock clash-lib/Cargo.toml \
    clash-lib/src/app/router/rules/process.rs clash-ffi/Cargo.toml \
    clash-lib/src/app/dns/resolver/system.rs >/dev/null 2>&1 || true
}
trap cleanup EXIT HUP INT TERM

python3 - "$SRC" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
replacements = {
    root / 'clash-lib/Cargo.toml': [
        ('tproxy = [\n    "dep:etherparse",\n]',
         'tproxy = [\n    "dep:etherparse",\n    "dep:unix-udp-sock",\n]'),
        ('[target.\'cfg(any(target_os="linux", target_os="macos", target_os="windows"))\'.dependencies]',
         '[target.\'cfg(all(any(target_os="linux", target_os="macos", target_os="windows"), not(target_env = "ohos")))\'.dependencies]'),
        ('[target.\'cfg(target_os="linux")\'.dependencies]\nunix-udp-sock = { git = "https://github.com/Watfaq/unix-udp-sock.git", rev = "847c80b519f0fd8cff5c887ae708429897d08671" }',
         '[target.\'cfg(all(target_os="linux", not(target_env = "ohos")))\'.dependencies]\nunix-udp-sock = { git = "https://github.com/Watfaq/unix-udp-sock.git", rev = "847c80b519f0fd8cff5c887ae708429897d08671", optional = true }'),
    ],
    root / 'clash-lib/src/app/router/rules/process.rs': [
        ('#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]',
         '#[cfg(all(\n            any(target_os = "linux", target_os = "macos", target_os = "windows"),\n            not(target_env = "ohos")\n        ))]'),
        ('#[cfg(not(any(\n            target_os = "linux",\n            target_os = "macos",\n            target_os = "windows"\n        )))]',
         '#[cfg(any(\n            not(any(target_os = "linux", target_os = "macos", target_os = "windows")),\n            all(target_os = "linux", target_env = "ohos")\n        ))]'),
    ],
    root / 'clash-ffi/Cargo.toml': [
        ('features = ["shadowsocks", "tuic", "ssh", "zero_copy"]',
         'features = ["aws-lc-rs", "shadowsocks", "tuic", "ssh", "zero_copy"]'),
    ],
}
for path, edits in replacements.items():
    text = path.read_text()
    for old, new in edits:
        if old not in text:
            raise SystemExit(f'patch anchor missing: {path}: {old.splitlines()[0]}')
        text = text.replace(old, new, 1)
    path.write_text(text)
PY

git -C "$SRC" apply --whitespace=nowarn "$DNS_PATCH"

export PATH="$NATIVE_ROOT/build-tools/cmake/bin:$PATH"
export CARGO_HOME
export CARGO_TARGET_DIR
export CMAKE_GENERATOR=${CMAKE_GENERATOR:-Ninja}

# rustup may be installed without its cargo/rustc shims on PATH. Resolve the
# selected stable toolchain explicitly so this works from a clean macOS shell.
if ! command -v cargo >/dev/null 2>&1 || ! command -v rustc >/dev/null 2>&1; then
  if ! command -v rustup >/dev/null 2>&1; then
    echo "rustup is required to locate the stable Rust toolchain" >&2
    exit 1
  fi
  RUSTC_PATH=$(rustup which rustc)
  export PATH="$(dirname "$RUSTC_PATH"):$PATH"
fi
if ! command -v cargo >/dev/null 2>&1; then
  echo "cargo is required to build clash-ffi" >&2
  exit 1
fi

build_target() {
  target=$1
  target_key=$(printf '%s' "$target" | tr '[:lower:]-' '[:upper:]_')
  target_key_lower=$(printf '%s' "$target" | tr '[:upper:]' '[:lower:]' | tr '-' '_')
  clang="$NATIVE_ROOT/llvm/bin/$target-clang"
  clangxx="$NATIVE_ROOT/llvm/bin/$target-clang++"
  export "CC_${target_key}=$clang"
  export "CXX_${target_key}=$clangxx"
  export "AR_${target_key}=$NATIVE_ROOT/llvm/bin/llvm-ar"
  export "RANLIB_${target_key}=$RANLIB_WRAPPER"
  export "CC_${target_key_lower}=$clang"
  export "CXX_${target_key_lower}=$clangxx"
  export "AR_${target_key_lower}=$NATIVE_ROOT/llvm/bin/llvm-ar"
  export "RANLIB_${target_key_lower}=$RANLIB_WRAPPER"
  export "CMAKE_RANLIB=$RANLIB_WRAPPER"
  export "CMAKE_C_COMPILER_RANLIB=$RANLIB_WRAPPER"
  export "CMAKE_ASM_COMPILER_RANLIB=$RANLIB_WRAPPER"
  export "CARGO_TARGET_${target_key}_LINKER=$clangxx"
  export "CFLAGS_${target_key}=--target=$target --sysroot=$NATIVE_ROOT/sysroot"
  export "CXXFLAGS_${target_key}=--target=$target --sysroot=$NATIVE_ROOT/sysroot"
  echo "Building clash-ffi for $target"
  (
    cd "$SRC"
    cargo build -p clash-ffi --release --target "$target"
  )
  built="$CARGO_TARGET_DIR/$target/release/libclashrs.a"
  if [ ! -f "$built" ]; then
    echo "cargo finished without $built" >&2
    exit 1
  fi
  mkdir -p "$SRC/target/$target/release"
  cp "$built" "$SRC/target/$target/release/libclashrs.a"
  echo "Built $SRC/target/$target/release/libclashrs.a"
}

build_target aarch64-unknown-linux-ohos
build_target x86_64-unknown-linux-ohos
