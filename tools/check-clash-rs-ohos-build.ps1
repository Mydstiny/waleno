param(
  [string]$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)

$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $Root 'tools/build-clash-rs-ohos.ps1'
$failed = $false

if (-not (Test-Path -LiteralPath $scriptPath)) {
  Write-Host '[FAIL] missing tools/build-clash-rs-ohos.ps1'
  exit 1
}

$script = Get-Content -Raw -LiteralPath $scriptPath

foreach ($pattern in @(
  'stable-x86_64-pc-windows-gnu',
  'CARGO_ENCODED_RUSTFLAGS',
  'CARGO_TARGET_DIR',
  'OHOS_NDK_HOME',
  'Set-TargetEnv',
  'Env:CC_',
  'Env:CXX_',
  'Env:AR_',
  'CARGO_TARGET_',
  '_LINKER',
  'clash-rs-ohos.patch',
  'libclashrs.a'
)) {
  if ($script -notmatch [regex]::Escape($pattern)) {
    Write-Host "[FAIL] build-clash-rs-ohos.ps1 missing required OHOS build hardening: $pattern"
    $failed = $true
  }
}

$patchPath = Join-Path $Root 'third_party/clash-rs/patches/clash-rs-ohos.patch'
if (-not (Test-Path -LiteralPath $patchPath)) {
  Write-Host '[FAIL] missing OHOS compatibility patch for clash-rs.'
  $failed = $true
} else {
  $patch = Get-Content -Raw -LiteralPath $patchPath
  foreach ($pattern in @(
    'not(target_env = "ohos")',
    'all(target_os = "linux", target_env = "ohos")',
    'all(target_os="linux", not(target_env = "ohos"))',
    'aws-lc-rs'
  )) {
    if ($patch -notmatch [regex]::Escape($pattern)) {
      Write-Host "[FAIL] OHOS compatibility patch missing: $pattern"
      $failed = $true
    }
  }
}

if ($failed) {
  exit 1
}

Write-Host '[PASS] clash-rs OHOS build script checks passed.'
