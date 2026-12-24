param(
  [string[]]$Targets = @('aarch64-unknown-linux-ohos', 'x86_64-unknown-linux-ohos'),
  [string]$CargoTargetDir = 'C:/tmp/clash-rs-ohos-target',
  [string]$RustToolchain = 'stable-x86_64-pc-windows-gnu'
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$src = Join-Path $root 'third_party/clash-rs/src'
$patch = Join-Path $root 'third_party/clash-rs/patches/clash-rs-ohos.patch'
$dnsPatch = Join-Path $root 'third_party/clash-rs/patches/clash-rs-ohos-dns.patch'

function Convert-ToShortPath([string]$Path) {
  $resolved = (Resolve-Path -LiteralPath $Path).Path
  try {
    $fs = New-Object -ComObject Scripting.FileSystemObject
    if ((Get-Item -LiteralPath $resolved).PSIsContainer) {
      return ($fs.GetFolder($resolved)).ShortPath.Replace('\\', '/')
    }
    return ($fs.GetFile($resolved)).ShortPath.Replace('\\', '/')
  } catch {
    return $resolved.Replace('\\', '/')
  }
}

function Set-TargetEnv([string]$Target, [string]$NativeRoot) {
  $targetEnv = $Target.Replace('-', '_')
  $targetEnvUpper = $targetEnv.ToUpperInvariant()
  $clang = Join-Path $NativeRoot 'llvm/bin/clang.exe'
  $clangxxCandidates = @(
    (Join-Path $NativeRoot 'llvm/bin/clang++.exe'),
    (Join-Path $NativeRoot 'llvm/bin/CLANG_~1.EXE')
  )
  $clangxx = $clangxxCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  $ar = Join-Path $NativeRoot 'llvm/bin/llvm-ar.exe'
  $sysroot = Join-Path $NativeRoot 'sysroot'

  foreach ($path in @($clang, $clangxx, $ar, $sysroot)) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) {
      throw "Missing OHOS native build tool/path for ${Target}: $path"
    }
  }

  $clangShort = Convert-ToShortPath $clang
  $clangxxShort = Convert-ToShortPath $clangxx
  $arShort = Convert-ToShortPath $ar
  $sysrootShort = Convert-ToShortPath $sysroot

  Set-Item -Path "Env:CC_$targetEnv" -Value $clangShort
  Set-Item -Path "Env:CXX_$targetEnv" -Value $clangxxShort
  Set-Item -Path "Env:AR_$targetEnv" -Value $arShort
  Set-Item -Path "Env:CFLAGS_$targetEnv" -Value "--target=$Target --sysroot=$sysrootShort"
  Set-Item -Path "Env:CXXFLAGS_$targetEnv" -Value "--target=$Target --sysroot=$sysrootShort"
  Set-Item -Path "Env:CARGO_TARGET_${targetEnvUpper}_LINKER" -Value $clangxxShort

  $sep = [char]0x1f
  $env:CARGO_ENCODED_RUSTFLAGS = "--cfg${sep}tokio_unstable${sep}-C${sep}link-arg=--target=$Target${sep}-C${sep}link-arg=--sysroot=$sysrootShort"
}


if (-not (Test-Path -LiteralPath (Join-Path $src 'Cargo.toml'))) {
  throw 'Missing clash-rs source. Run: git submodule update --init --recursive third_party/clash-rs/src'
}
if (-not (Test-Path -LiteralPath $patch)) {
  throw "Missing OHOS compatibility patch manifest: $patch"
}
if (-not (Test-Path -LiteralPath $dnsPatch)) {
  throw "Missing OHOS DNS compatibility patch: $dnsPatch"
}

$env:DEVECO_SDK_HOME = if ($env:DEVECO_SDK_HOME) { $env:DEVECO_SDK_HOME } else { 'C:/Program Files/Huawei/DevEco Studio/sdk' }
$env:OHOS_SDK_HOME = if ($env:OHOS_SDK_HOME) { $env:OHOS_SDK_HOME } else { $env:DEVECO_SDK_HOME }

$sdkRoot = (Resolve-Path -LiteralPath $env:OHOS_SDK_HOME).Path
$openharmonyRootCandidates = @(
  (Join-Path $sdkRoot 'default/openharmony'),
  (Join-Path $sdkRoot 'default/OpenHarmony'),
  (Join-Path $sdkRoot 'openharmony'),
  (Join-Path $sdkRoot 'OpenHarmony')
)
$openharmonyRoot = $openharmonyRootCandidates | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'native') } | Select-Object -First 1
if (-not $openharmonyRoot) {
  throw "Could not locate OpenHarmony native SDK under $sdkRoot"
}
$nativeRoot = Join-Path $openharmonyRoot 'native'

$env:OHOS_NDK_HOME = Convert-ToShortPath $openharmonyRoot
$env:OHOS_SDK_NATIVE = Convert-ToShortPath $nativeRoot
$env:CARGO_TARGET_DIR = $CargoTargetDir
$env:CMAKE_GENERATOR = if ($env:CMAKE_GENERATOR) { $env:CMAKE_GENERATOR } else { 'Ninja' }
if (-not $env:CMAKE_MAKE_PROGRAM) {
  $ninja = Get-Command ninja.exe -ErrorAction SilentlyContinue
  if ($ninja) { $env:CMAKE_MAKE_PROGRAM = $ninja.Source }
}
Remove-Item Env:RUSTFLAGS -ErrorAction SilentlyContinue

function Replace-InFile([string]$Path, [string]$Old, [string]$New) {
  $content = Get-Content -Raw -LiteralPath $Path
  $contentNorm = $content.Replace("`r`n", "`n")
  $oldNorm = $Old.Replace("`r`n", "`n")
  $newNorm = $New.Replace("`r`n", "`n")
  if ($contentNorm.Contains($newNorm)) {
    return
  }
  if (-not $contentNorm.Contains($oldNorm)) {
    $anchor = (($Old -split "`n") | Select-Object -First 1).Trim()
    throw "OHOS compatibility replacement anchor not found in ${Path}: $anchor"
  }
  Set-Content -LiteralPath $Path -Value $contentNorm.Replace($oldNorm, $newNorm) -Encoding UTF8
}

function Apply-OhosCompatibilityPatch() {
  Replace-InFile `
    -Path (Join-Path $src 'clash-lib/Cargo.toml') `
    -Old 'tproxy = [
    "dep:etherparse",
]' `
    -New 'tproxy = [
    "dep:etherparse",
    "dep:unix-udp-sock",
]'

  Replace-InFile `
    -Path (Join-Path $src 'clash-lib/Cargo.toml') `
    -Old '[target.''cfg(any(target_os="linux", target_os="macos", target_os="windows"))''.dependencies]' `
    -New '[target.''cfg(all(any(target_os="linux", target_os="macos", target_os="windows"), not(target_env = "ohos")))''.dependencies]'

  Replace-InFile `
    -Path (Join-Path $src 'clash-lib/Cargo.toml') `
    -Old '[target.''cfg(target_os="linux")''.dependencies]
unix-udp-sock = { git = "https://github.com/Watfaq/unix-udp-sock.git", rev = "847c80b519f0fd8cff5c887ae708429897d08671" }' `
    -New '[target.''cfg(all(target_os="linux", not(target_env = "ohos")))''.dependencies]
unix-udp-sock = { git = "https://github.com/Watfaq/unix-udp-sock.git", rev = "847c80b519f0fd8cff5c887ae708429897d08671", optional = true }'

  Replace-InFile `
    -Path (Join-Path $src 'clash-lib/src/app/router/rules/process.rs') `
    -Old '        #[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]' `
    -New '        #[cfg(all(
            any(target_os = "linux", target_os = "macos", target_os = "windows"),
            not(target_env = "ohos")
        ))]'

  Replace-InFile `
    -Path (Join-Path $src 'clash-lib/src/app/router/rules/process.rs') `
    -Old '        #[cfg(not(any(
            target_os = "linux",
            target_os = "macos",
            target_os = "windows"
        )))]' `
    -New '        #[cfg(any(
            not(any(target_os = "linux", target_os = "macos", target_os = "windows")),
            all(target_os = "linux", target_env = "ohos")
        ))]'

  Replace-InFile `
    -Path (Join-Path $src 'clash-ffi/Cargo.toml') `
    -Old 'features = ["shadowsocks", "tuic", "ssh", "zero_copy"]' `
    -New 'features = ["aws-lc-rs", "shadowsocks", "tuic", "ssh", "zero_copy"]'

  $systemResolverPath = Join-Path $src 'clash-lib/src/app/dns/resolver/system.rs'
  $systemResolver = Get-Content -Raw -LiteralPath $systemResolverPath
  if ($systemResolver -notmatch 'OH_NetConn_GetAddrInfo') {
    & git -C $src apply --whitespace=nowarn $dnsPatch
    if ($LASTEXITCODE -ne 0) {
      throw "Failed to apply OHOS DNS compatibility patch: $dnsPatch"
    }
  }
}


& git -C $src checkout -- Cargo.lock clash-lib/Cargo.toml clash-lib/src/app/router/rules/process.rs clash-ffi/Cargo.toml clash-lib/src/app/dns/resolver/system.rs | Out-Null
$status = & git -C $src status --porcelain
if ($status) {
  throw "clash-rs submodule patch-managed files must be clean before applying the OHOS build patch. Current status:`n$status"
}

Push-Location $src
try {
  Apply-OhosCompatibilityPatch

  foreach ($target in $Targets) {
    Write-Host "Building clash-ffi for $target"
    Set-TargetEnv -Target $target -NativeRoot $nativeRoot
    cargo "+$RustToolchain" build -p clash-ffi --release --target $target
    if ($LASTEXITCODE -ne 0) {
      throw "cargo build failed for $target"
    }

    $builtLib = Join-Path $CargoTargetDir "$target/release/libclashrs.a"
    if (-not (Test-Path -LiteralPath $builtLib)) {
      throw "Cargo finished but missing expected library: $builtLib"
    }

    $repoLibDir = Join-Path $src "target/$target/release"
    New-Item -ItemType Directory -Force -Path $repoLibDir | Out-Null
    Copy-Item -LiteralPath $builtLib -Destination (Join-Path $repoLibDir 'libclashrs.a') -Force
    Write-Host "Built and copied $target libclashrs.a"
  }
} finally {
  & git checkout -- Cargo.lock clash-lib/Cargo.toml clash-lib/src/app/router/rules/process.rs clash-ffi/Cargo.toml clash-lib/src/app/dns/resolver/system.rs | Out-Null
  Pop-Location
}
