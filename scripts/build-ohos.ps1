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

# Signing: patch ohos/build-profile.json5 from ohos/key.properties (or WINDCHIME_* env vars)
# for the duration of the build only, then put the original file back so no password is ever
# left in a tracked file. Run scripts/setup-signing.ps1 -Check to see what would be used.
$signingScript = Join-Path $PSScriptRoot 'setup-signing.ps1'
$signingPatched = $false
$keyProps = Join-Path $root 'ohos\key.properties'
if ((Test-Path -LiteralPath $keyProps) -or -not [string]::IsNullOrWhiteSpace($env:WINDCHIME_STORE_FILE)) {
  & powershell -ExecutionPolicy Bypass -File $signingScript -PropertiesFile $keyProps
  if ($LASTEXITCODE -eq 0) {
    $signingPatched = $true
  } else {
    Write-Warning 'Signing config not applied; the HAP will be built unsigned.'
  }
} else {
  Write-Host "==> no ohos/key.properties (see key.properties.example); building without release signing"
}

Write-Host "==> flutter build hap $mode"
Push-Location $root
try { & $ohosFlutter build hap $mode --no-pub } finally {
  Pop-Location
  if ($signingPatched) {
    & powershell -ExecutionPolicy Bypass -File $signingScript -Restore
  }
}

if ($Sign) {
  $signDir = Join-Path $root 'ohos\signing'
  $unsigned = Join-Path $root 'ohos\entry\build\default\outputs\default\entry-default-unsigned.hap'
  $signed = Join-Path $signDir 'windchime-signed.hap'
  if (-not (Test-Path (Join-Path $signDir 'windchime.p12'))) {
    Write-Warning "Signing materials missing under $signDir; skip signing."
    exit 0
  }
  # hap-sign-tool signs the *unsigned* package by hand; passwords/alias come from
  # ohos/key.properties (or the WINDCHIME_* env vars) as well.
  $propsPath = Join-Path $root 'ohos\key.properties'
  $props = @{}
  if (Test-Path -LiteralPath $propsPath) {
    foreach ($line in Get-Content -LiteralPath $propsPath) {
      $t = $line.Trim()
      if ($t -eq '' -or $t.StartsWith('#') -or $t.IndexOf('=') -le 0) { continue }
      $props[$t.Substring(0, $t.IndexOf('=')).Trim()] = $t.Substring($t.IndexOf('=') + 1).Trim()
    }
  }
  $pick = {
    param($envName, $propName, $fallback)
    $v = [Environment]::GetEnvironmentVariable($envName)
    if ([string]::IsNullOrWhiteSpace($v)) { $v = $props[$propName] }
    if ([string]::IsNullOrWhiteSpace($v)) { $v = $fallback }
    return $v
  }
  $pwd = & $pick 'WINDCHIME_STORE_PASSWORD' 'storePassword' 'windchime_ohos_debug_signing_pass_2026'
  $keyPwdUsed = & $pick 'WINDCHIME_KEY_PASSWORD' 'keyPassword' $pwd
  $keyAliasUsed = & $pick 'WINDCHIME_KEY_ALIAS' 'keyAlias' 'openharmony application release'
  $certUsed = & $pick 'WINDCHIME_CERT_PATH' 'certpath' (Join-Path $signDir 'app-cert-chain.cer')
  $profileUsed = & $pick 'WINDCHIME_PROFILE' 'profile' (Join-Path $signDir 'windchime.p7b')
  if (-not [System.IO.Path]::IsPathRooted($certUsed)) { $certUsed = Join-Path $root "ohos\$certUsed" }
  if (-not [System.IO.Path]::IsPathRooted($profileUsed)) { $profileUsed = Join-Path $root "ohos\$profileUsed" }
  $java = 'C:\HarmonyOS\tool\jre\bin\java.exe'
  $tool = 'C:\HarmonyOS\sdk\default\openharmony\toolchains\lib\hap-sign-tool.jar'
  Write-Host '==> sign-app'
  & $java -jar $tool sign-app `
    -keyAlias $keyAliasUsed `
    -signAlg SHA256withECDSA -mode localSign `
    -appCertFile $certUsed `
    -profileFile $profileUsed `
    -inFile $unsigned -keystoreFile (Join-Path $signDir 'windchime.p12') -outFile $signed `
    -keyPwd $keyPwdUsed -keystorePwd $pwd
  Write-Host "==> signed: $signed"
}
