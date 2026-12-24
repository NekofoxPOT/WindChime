# Resolve WindChime HarmonyOS signing material and write it into ohos/build-profile.json5.
#
# Sources (first match wins, per field):
#   1. environment variables  WINDCHIME_STORE_FILE / WINDCHIME_STORE_PASSWORD / WINDCHIME_KEY_ALIAS
#                             WINDCHIME_KEY_PASSWORD / WINDCHIME_CERT_PATH / WINDCHIME_PROFILE
#                             WINDCHIME_SIGN_ALG
#   2. ohos/key.properties  (git-ignored; see ohos/key.properties.example)
#
# Usage:
#   scripts/setup-signing.ps1              # patch build-profile.json5 from key.properties/env
#   scripts/setup-signing.ps1 -Clear       # drop the patch again (empty signingConfigs)
#   scripts/setup-signing.ps1 -Restore     # restore the pre-patch backup, if any
#   scripts/setup-signing.ps1 -Check       # only report what would be used
param(
  [string]$PropertiesFile = '',
  [switch]$Clear,
  [switch]$Restore,
  [switch]$Check
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$ohosDir = Join-Path $root 'ohos'
$profilePath = Join-Path $ohosDir 'build-profile.json5'
$backupPath = "$profilePath.bak"

if (-not $PropertiesFile) { $PropertiesFile = Join-Path $ohosDir 'key.properties' }

function Read-Properties([string]$path) {
  $map = @{}
  if (-not (Test-Path -LiteralPath $path)) { return $map }
  foreach ($line in Get-Content -LiteralPath $path) {
    $trimmed = $line.Trim()
    if ($trimmed -eq '' -or $trimmed.StartsWith('#') -or $trimmed.StartsWith(';')) { continue }
    $idx = $trimmed.IndexOf('=')
    if ($idx -le 0) { continue }
    $key = $trimmed.Substring(0, $idx).Trim()
    $value = $trimmed.Substring($idx + 1).Trim()
    $map[$key] = $value
  }
  return $map
}

function Resolve-Setting([string]$envName, [string]$propertyName, [hashtable]$properties, [string]$fallback) {
  $fromEnv = [Environment]::GetEnvironmentVariable($envName)
  if (-not [string]::IsNullOrWhiteSpace($fromEnv)) { return $fromEnv }
  if ($properties.ContainsKey($propertyName) -and -not [string]::IsNullOrWhiteSpace($properties[$propertyName])) {
    return $properties[$propertyName]
  }
  return $fallback
}

function Resolve-PathValue([string]$value) {
  if ([string]::IsNullOrWhiteSpace($value)) { return $value }
  if ([System.IO.Path]::IsPathRooted($value)) { return $value }
  return (Join-Path $ohosDir $value)
}

function Escape-Json([string]$value) { return $value.Replace('\', '\\').Replace('"', '\"') }

function Write-Profile([string]$text) {
  if (-not (Test-Path -LiteralPath $backupPath) -and -not $Check -and -not $Restore) {
    Copy-Item -LiteralPath $profilePath -Destination $backupPath -Force
  }
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($profilePath, $text, $utf8)
}

function Clear-SigningConfig {
  $text = Get-Content -LiteralPath $profilePath -Raw
  $patched = [regex]::Replace($text, '(?s)"signingConfigs"\s*:\s*\[.*?\]', '"signingConfigs": [],')
  Write-Profile $patched
}

if ($Restore) {
  if (Test-Path -LiteralPath $backupPath) {
    Copy-Item -LiteralPath $backupPath -Destination $profilePath -Force
    Remove-Item -LiteralPath $backupPath -Force
    Write-Host '==> signing config restored from backup'
  } else {
    Write-Host '==> nothing to restore'
  }
  exit 0
}

$props = Read-Properties $PropertiesFile

$storeFile = Resolve-PathValue (Resolve-Setting 'WINDCHIME_STORE_FILE' 'storeFile' $props '')
$storePwd = Resolve-Setting 'WINDCHIME_STORE_PASSWORD' 'storePassword' $props ''
$keyAlias = Resolve-Setting 'WINDCHIME_KEY_ALIAS' 'keyAlias' $props ''
$keyPwd = Resolve-Setting 'WINDCHIME_KEY_PASSWORD' 'keyPassword' $props ''
$certPath = Resolve-PathValue (Resolve-Setting 'WINDCHIME_CERT_PATH' 'certpath' $props '')
$profileFile = Resolve-PathValue (Resolve-Setting 'WINDCHIME_PROFILE' 'profile' $props '')
$signAlg = Resolve-Setting 'WINDCHIME_SIGN_ALG' 'signAlg' $props 'SHA256withECDSA'

if ($Clear) {
  Clear-SigningConfig
  Write-Host '==> signingConfigs cleared'
  exit 0
}

$missing = @()
if ([string]::IsNullOrWhiteSpace($storeFile)) { $missing += 'storeFile' } elseif (-not (Test-Path -LiteralPath $storeFile)) { $missing += "storeFile (not found: $storeFile)" }
if ([string]::IsNullOrWhiteSpace($storePwd)) { $missing += 'storePassword' }
if ([string]::IsNullOrWhiteSpace($keyAlias)) { $missing += 'keyAlias' }
if ([string]::IsNullOrWhiteSpace($keyPwd)) { $missing += 'keyPassword' }
if ([string]::IsNullOrWhiteSpace($certPath)) { $missing += 'certpath' } elseif (-not (Test-Path -LiteralPath $certPath)) { $missing += "certpath (not found: $certPath)" }
if ([string]::IsNullOrWhiteSpace($profileFile)) { $missing += 'profile' } elseif (-not (Test-Path -LiteralPath $profileFile)) { $missing += "profile (not found: $profileFile)" }

if ($missing.Count -gt 0) {
  Write-Warning ("Signing material missing: " + ($missing -join ', '))
  Write-Warning "Create $PropertiesFile from key.properties.example, or set the WINDCHIME_* env vars."
  exit 2
}

if ($Check) {
  Write-Host "storeFile     : $storeFile"
  Write-Host "certpath      : $certPath"
  Write-Host "profile       : $profileFile"
  Write-Host "keyAlias      : $keyAlias"
  Write-Host "signAlg       : $signAlg"
  exit 0
}

$block = @"
"signingConfigs": [
    {
      "name": "default",
      "type": "HarmonyOS",
      "material": {
        "storeFile": "$(Escape-Json $storeFile)",
        "storePassword": "$(Escape-Json $storePwd)",
        "keyAlias": "$(Escape-Json $keyAlias)",
        "keyPassword": "$(Escape-Json $keyPwd)",
        "certpath": "$(Escape-Json $certPath)",
        "profile": "$(Escape-Json $profileFile)",
        "signAlg": "$(Escape-Json $signAlg)"
      }
    }
  ]
"@

$text = Get-Content -LiteralPath $profilePath -Raw
if ($text -notmatch '"signingConfigs"\s*:') {
  throw "build-profile.json5 has no ""signingConfigs"" key; cannot patch signing material."
}
$patched = [regex]::Replace($text, '(?s)"signingConfigs"\s*:\s*\[.*?\]', $block.TrimEnd())
Write-Profile $patched
Write-Host "==> signingConfigs written (profile: $(Split-Path -Leaf $profileFile), key: $keyAlias)"
