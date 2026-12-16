# Build the WindChime HarmonyOS (ohos) HAP end-to-end.
#
# Prerequisites (one-time, machine setup):
#   1. HarmonyOS Flutter SDK at C:\HarmonyOS\ohos_flutter
#   2. OpenHarmony SDK API 26 under C:\HarmonyOS\sdk (legacy `default/openharmony` layout),
#      plus a versioned view at C:\HarmonyOS\ohos_sdk_hv\26.0.1 (junctions to the legacy
#      component dirs) because hvigor 26 rejects the legacy layout directly.
#   3. ohos/local.properties -> sdk.dir=C:/HarmonyOS/ohos_sdk_hv
#
# Usage:  powershell -ExecutionPolicy Bypass -File scripts/build-ohos.ps1 [-Release] [-Sign]
param(
  [switch]$Release,
  [switch]$Sign
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$ohosFlutter = 'C:\HarmonyOS\ohos_flutter\bin\flutter.bat'
$sdkHv = 'C:\HarmonyOS\ohos_sdk_hv'
$ndk = Join-Path $sdkHv '26.0.1\native'

if (-not (Test-Path $ndk)) {
  Write-Error "Versioned SDK view not found: $ndk (create junctions to C:\HarmonyOS\sdk\default\openharmony\* first)"
}

$env:DEVECO_SDK_HOME = $sdkHv
$env:OHOS_BASE_SDK_HOME = $sdkHv
$env:OHOS_SDK_HOME = $ndk

$clang = Join-Path $ndk 'llvm\bin\clang.exe'
$ar = Join-Path $ndk 'llvm\bin\llvm-ar.exe'
$env:CC_aarch64_unknown_linux_ohos = $clang
$env:AR_aarch64_unknown_linux_ohos = $ar
$env:CFLAGS_aarch64_unknown_linux_ohos = "--target=aarch64-linux-ohos --sysroot=$ndk\sysroot -D__MUSL__"
$env:CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER = $clang
$env:CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_RUSTFLAGS = "-C link-arg=--target=aarch64-linux-ohos -C link-arg=-fuse-ld=lld -C link-arg=--sysroot=$ndk\sysroot -C link-arg=-D__MUSL__"

$cargoProfile = if ($Release) { 'release' } else { 'debug' }
$cargoArgs = @('build', '-p', 'rust_lib_windchime', '--target', 'aarch64-unknown-linux-ohos')
if ($Release) { $cargoArgs += '--release' }
Write-Host "==> cargo $($cargoArgs -join ' ')"
Push-Location (Join-Path $root 'rust')
try { & cargo @cargoArgs } finally { Pop-Location }

$soSrc = Join-Path $root "rust\target\aarch64-unknown-linux-ohos\$cargoProfile\librust_lib_windchime.so"
$soDir = Join-Path $root 'ohos\entry\libs\arm64-v8a'
New-Item -ItemType Directory -Path $soDir -Force | Out-Null
Copy-Item -LiteralPath $soSrc -Destination (Join-Path $soDir 'librust_lib_windchime.so') -Force
Write-Host "==> staged $soSrc"

$mode = if ($Release) { '--release' } else { '--debug' }
Write-Host "==> flutter build hap $mode"
Push-Location $root
try { & $ohosFlutter build hap $mode --no-pub } finally { Pop-Location }

if ($Sign) {
  $signDir = Join-Path $root 'ohos\signing'
  $unsigned = Join-Path $root 'ohos\entry\build\default\outputs\default\entry-default-unsigned.hap'
  $signed = Join-Path $signDir 'windchime-signed.hap'
  if (-not (Test-Path (Join-Path $signDir 'windchime.p12'))) {
    Write-Warning "Signing materials missing under $signDir; skip signing."
    exit 0
  }
  $java = 'C:\HarmonyOS\tool\jre\bin\java.exe'
  $tool = 'C:\HarmonyOS\sdk\default\openharmony\toolchains\lib\hap-sign-tool.jar'
  $pwd = 'windchime_ohos_debug_signing_pass_2026'
  Write-Host '==> sign-app'
  & $java -jar $tool sign-app `
    -keyAlias 'openharmony application release' `
    -signAlg SHA256withECDSA -mode localSign `
    -appCertFile (Join-Path $signDir 'app-cert-chain.cer') `
    -profileFile (Join-Path $signDir 'windchime.p7b') `
    -inFile $unsigned -keystoreFile (Join-Path $signDir 'windchime.p12') -outFile $signed `
    -keyPwd $pwd -keystorePwd $pwd
  Write-Host "==> signed: $signed"
}
