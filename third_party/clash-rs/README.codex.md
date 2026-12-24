# clash-rs Dependency Record

Source: https://github.com/Watfaq/clash-rs
Pinned tag: v0.10.7
Pinned commit: 7260749781071eda10e322c78e78519d28b3b09e
License: Apache-2.0
Import mode: git submodule at `third_party/clash-rs/src`

Use in this project:
- App-local proxy core for public Steam Workshop browse requests.
- Bound to 127.0.0.1 only.
- No system VPN/TUN mode in first release.
- No Steam login/cookie proxying.
- No proxy subscription secrets sent to backend.

Runtime status policy:
- If `libclashrs.a` is not linked, native start returns `NATIVE_UNAVAILABLE`.
- If `libclashrs.a` is linked, native start runs `clash_start()` in a background thread.
- UI may show connected only after `127.0.0.1:<listenPort>` is reachable.
- No fallback stub may report a successful connection.

Build targets:
- `aarch64-unknown-linux-ohos`
- `x86_64-unknown-linux-ohos`

Build command:

```powershell
powershell -ExecutionPolicy Bypass -File tools/build-clash-rs-ohos.ps1
```

On macOS with DevEco Studio installed, use the equivalent shell script:

```sh
sh tools/build-clash-rs-ohos.sh
```

The script temporarily applies `third_party/clash-rs/patches/clash-rs-ohos.patch`, builds `clash-ffi` with DevEco OpenHarmony clang/sysroot, copies generated static libraries into the submodule `target/` layout expected by CMake, then restores the submodule working tree.

Expected local static library paths after build:
- `third_party/clash-rs/src/target/aarch64-unknown-linux-ohos/release/libclashrs.a`
- `third_party/clash-rs/src/target/x86_64-unknown-linux-ohos/release/libclashrs.a`

Local build status on 2026-09-27:
- `aarch64-unknown-linux-ohos`: built, 54 MB static library.
- `x86_64-unknown-linux-ohos`: built, 47 MB static library.
- HAP native link verified with `CLASH_RS_HAS_REAL_CORE=1` for both arm64-v8a and x86_64 in a fresh DevEco build.
- CMake now fails when either ABI library is missing; a disabled native core cannot be packaged by accident.

Key OHOS compatibility fixes captured in `patches/clash-rs-ohos.patch`:
- Exclude `sock2proc` for `target_env="ohos"`; OHOS does not need process-name/process-path routing for this app-local Workshop browse proxy.
- Make process rules return unsupported/false on OHOS instead of pulling `rtnetlink`/`nix 0.27`.
- Make `unix-udp-sock` Linux non-OHOS and `tproxy`-optional to avoid old `socket2` OHOS libc gaps.
- Enable `aws-lc-rs` for `clash-ffi` so `russh` has an explicit crypto backend.

Dependency rules:
- Keep the submodule pinned to the exact commit above until a separate upgrade review.
- Do not commit Rust `target/` outputs or generated `libclashrs.a` artifacts.
- Do not track upstream `master`.
- Re-run `tools/check-proxy-runtime-truth.ps1`, `tools/check-clash-rs-ohos-build.ps1`, and HAP build after native lifecycle/build-script changes.
