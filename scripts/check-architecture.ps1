# Architecture boundary guard for WindChime (铃音)
# Enforces:
#   1. Zero `flutter_rust_bridge` references in the 6 domain crates.
#   2. Zero Android-exclusive crate leakage in the 6 domain crates' manifests/APIs.
#   3. Zero WebView packages in `pubspec.yaml` (D12: 100% pure native Flutter UI).
#   4. Zero reverse imports from `lib/core/` into `lib/ui/` (D21).
#   5. Zero cross-theme horizontal imports between `lib/ui/{fluid_ui,native_ui,agile_ui,web_ui}/` (D21).
#   6. Zero concrete theme imports inside `lib/ui/shared/` (D21).

$ErrorActionPreference = "Stop"

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$domainCrates = @(
    "windchime_dsp",
    "windchime_audio",
    "windchime_metadata",
    "windchime_visual",
    "windchime_library",
    "windchime_core"
)

$failures = [System.Collections.Generic.List[string]]::new()

foreach ($crate in $domainCrates) {
    $crateDir = Join-Path $repoRoot "rust/crates/$crate"
    if (-not (Test-Path $crateDir)) {
        $failures.Add("Missing expected domain crate directory: rust/crates/$crate")
        continue
    }

    $files = Get-ChildItem -Path $crateDir -Recurse -File | Where-Object {
        $_.Extension -in @(".rs", ".toml")
    }

    foreach ($file in $files) {
        $frbHits = Select-String -Path $file.FullName -Pattern 'flutter_rust_bridge'
        foreach ($hit in $frbHits) {
            $failures.Add("[FRB-LEAK] $($hit.Path):$($hit.LineNumber): $($hit.Line.Trim())")
        }

        $androidHits = Select-String -Path $file.FullName -Pattern '\b(jni::|ndk::|ndk_sys::|android_logger)\b'
        foreach ($hit in $androidHits) {
            $failures.Add("[ANDROID-LEAK] $($hit.Path):$($hit.LineNumber): $($hit.Line.Trim())")
        }
    }
}

$pubspecPath = Join-Path $repoRoot "pubspec.yaml"
$webviewHits = Select-String -Path $pubspecPath -Pattern '^\s*(webview_flutter|flutter_inappwebview|webview_windows|flutter_webview_plugin)\s*:'
foreach ($hit in $webviewHits) {
    $failures.Add("[NO-WEBVIEW-D12] $($hit.Path):$($hit.LineNumber): $($hit.Line.Trim())")
}

# Rule 4 (D21): `lib/core/` MUST NOT import `package:windchime/ui/`
$coreDir = Join-Path $repoRoot "lib/core"
if (Test-Path $coreDir) {
    $coreDartFiles = Get-ChildItem -Path $coreDir -Recurse -File -Filter "*.dart"
    foreach ($file in $coreDartFiles) {
        $hits = Select-String -Path $file.FullName -Pattern "import\s+['""]package:windchime/ui/"
        foreach ($hit in $hits) {
            $failures.Add("[CORE-TO-UI-D21] $($hit.Path):$($hit.LineNumber): $($hit.Line.Trim())")
        }
    }
}

# Rule 5 (D21): Concrete theme directories MUST NOT cross-import sibling themes
$themeDirs = @("fluid_ui", "native_ui", "agile_ui", "web_ui")
foreach ($theme in $themeDirs) {
    $dir = Join-Path $repoRoot "lib/ui/$theme"
    if (-not (Test-Path $dir)) { continue }
    $dartFiles = Get-ChildItem -Path $dir -Recurse -File -Filter "*.dart"
    foreach ($file in $dartFiles) {
        $hits = Select-String -Path $file.FullName -Pattern "import\s+['""]package:windchime/ui/(fluid_ui|native_ui|agile_ui|web_ui)/"
        foreach ($hit in $hits) {
            if ($hit.Line -notmatch "package:windchime/ui/$theme/") {
                $failures.Add("[CROSS-THEME-D21] $($hit.Path):$($hit.LineNumber): $($hit.Line.Trim())")
            }
        }
    }
}

# Rule 6 (D21): `lib/ui/shared/` MUST NOT import any concrete theme package
$sharedDir = Join-Path $repoRoot "lib/ui/shared"
if (Test-Path $sharedDir) {
    $sharedFiles = Get-ChildItem -Path $sharedDir -Recurse -File -Filter "*.dart"
    foreach ($file in $sharedFiles) {
        $hits = Select-String -Path $file.FullName -Pattern "import\s+['""]package:windchime/ui/(fluid_ui|native_ui|agile_ui|web_ui)/"
        foreach ($hit in $hits) {
            $failures.Add("[SHARED-TO-THEME-D21] $($hit.Path):$($hit.LineNumber): $($hit.Line.Trim())")
        }
    }
}

if ($failures.Count -gt 0) {
    Write-Error ("Architecture guard failed with $($failures.Count) violation(s):`n" + ($failures -join "`n"))
    exit 1
}

Write-Output "Architecture guard passed: 6 Rust domain crates clean, zero WebView (D12), zero core->ui / cross-theme / shared->theme leaks (D21)."
