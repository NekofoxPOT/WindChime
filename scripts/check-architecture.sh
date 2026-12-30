#!/usr/bin/env bash
# Architecture boundary guard for WindChime (铃音)
# Enforces:
#   1. Zero `flutter_rust_bridge` references in the 6 domain crates.
#   2. Zero Android-exclusive crate leakage in the 6 domain crates.
#   3. Zero WebView packages in `pubspec.yaml` (D12: 100% pure native Flutter UI).
#   4. Zero reverse imports from `lib/core/` into `lib/ui/` (D21).
#   5. Zero cross-theme horizontal imports between `lib/ui/{fluid_ui,native_ui,agile_ui,web_ui}/` (D21).
#   6. Zero concrete theme imports inside `lib/ui/shared/` (D21).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOMAIN_CRATES=(
  "windchime_dsp"
  "windchime_audio"
  "windchime_metadata"
  "windchime_visual"
  "windchime_library"
  "windchime_core"
)

FAILED=0

for crate in "${DOMAIN_CRATES[@]}"; do
  crate_dir="${REPO_ROOT}/rust/crates/${crate}"
  if [[ ! -d "${crate_dir}" ]]; then
    echo "ERROR: Missing expected domain crate directory: rust/crates/${crate}" >&2
    FAILED=1
    continue
  fi

  if grep -rn --include='*.rs' --include='*.toml' 'flutter_rust_bridge' "${crate_dir}"; then
    echo "ERROR: [FRB-LEAK] Domain crate ${crate} must not reference flutter_rust_bridge." >&2
    FAILED=1
  fi

  if grep -rnE --include='*.rs' --include='*.toml' '\b(jni::|ndk::|ndk_sys::|android_logger)\b' "${crate_dir}"; then
    echo "ERROR: [ANDROID-LEAK] Domain crate ${crate} must not leak Android-only types." >&2
    FAILED=1
  fi
done

if grep -nE '^[[:space:]]*(webview_flutter|flutter_inappwebview|webview_windows|flutter_webview_plugin)[[:space:]]*:' "${REPO_ROOT}/pubspec.yaml"; then
  echo "ERROR: [NO-WEBVIEW-D12] WindChime forbids WebView dependencies; UI must be 100% native Flutter." >&2
  FAILED=1
fi

if [[ -d "${REPO_ROOT}/lib/core" ]]; then
  if grep -rnE --include='*.dart' "import[[:space:]]+['\"]package:windchime/ui/" "${REPO_ROOT}/lib/core"; then
    echo "ERROR: [CORE-TO-UI-D21] lib/core must not import package:windchime/ui/." >&2
    FAILED=1
  fi
fi

THEME_DIRS=("fluid_ui" "native_ui" "agile_ui" "web_ui")
for theme in "${THEME_DIRS[@]}"; do
  theme_dir="${REPO_ROOT}/lib/ui/${theme}"
  if [[ ! -d "${theme_dir}" ]]; then
    continue
  fi
  if grep -rnE --include='*.dart' "import[[:space:]]+['\"]package:windchime/ui/(fluid_ui|native_ui|agile_ui|web_ui)/" "${theme_dir}" | grep -v "package:windchime/ui/${theme}/"; then
    echo "ERROR: [CROSS-THEME-D21] Theme ${theme} must not cross-import sibling themes." >&2
    FAILED=1
  fi
done

if [[ -d "${REPO_ROOT}/lib/ui/shared" ]]; then
  if grep -rnE --include='*.dart' "import[[:space:]]+['\"]package:windchime/ui/(fluid_ui|native_ui|agile_ui|web_ui)/" "${REPO_ROOT}/lib/ui/shared"; then
    echo "ERROR: [SHARED-TO-THEME-D21] lib/ui/shared must not import concrete theme packages." >&2
    FAILED=1
  fi
fi

if [[ "${FAILED}" -ne 0 ]]; then
  exit 1
fi

echo "Architecture guard passed: 6 Rust domain crates clean, zero WebView (D12), zero core->ui / cross-theme / shared->theme leaks (D21)."
