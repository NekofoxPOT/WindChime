# Architecture boundary guard for WindChime (铃音)
# Enforces:
#   1. Zero `flutter_rust_bridge` references in the 6 domain crates.
#   2. Zero Android-exclusive crate leakage in the 6 domain crates' manifests/APIs.
#   3. Zero WebView packages in `pubspec.yaml` (D12: 100% pure native Flutter UI).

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

if ($failures.Count -gt 0) {
    Write-Error ("Architecture guard failed with $($failures.Count) violation(s):`n" + ($failures -join "`n"))
    exit 1
}

Write-Output "Architecture guard passed: 6 domain crates clean (zero FRB / zero Android leaks), pubspec.yaml clean (zero WebView)."
