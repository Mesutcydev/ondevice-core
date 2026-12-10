#!/usr/bin/env bash

# Build the Qwen4 + LFM3-Omni + Ternary Bonsai 2.5 (PTQ1_0) llama.cpp b13032
# runtime as an iOS + Simulator + Mac Catalyst XCFramework.
#
# Base commit: ggml-org/llama.cpp b13032 (845648f8a0a74c018feeb2209df046b16cb7522a),
# which adds native qwen4exp (Qwen4-35B-A3B text/vision, lazy PLE SSD streaming,
# per-context Metal mapping ranges) while retaining LFM3 / LFM3-Omni.
# Patch: Patches/llama.cpp-b13032-ptq1_0.patch adds GGML_TYPE_PTQ1_0 (id 143)
# and PrismML Metal kernels so Ternary Bonsai 2.5 27B continues working.
#
# Output goes to build/Qwen4PrismNative; build/LFM3OmniPrismNative is never
# modified so reverting the default runtime stays a one-line change.
#
# usage:
#   scripts/build_qwen4_runtime.sh --check        # verify inputs / built artifact
#   scripts/build_qwen4_runtime.sh                # build from the patched tree
#   scripts/build_qwen4_runtime.sh --from-scratch # download/extract b13032 and patch first
#
# env:
#   QWEN4_TREE   patched llama.cpp tree   (default build/qwen4-port/llama.cpp)
#   QWEN4_DEST   framework output folder  (default build/Qwen4PrismNative)

set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
patch="${repository_root}/Patches/llama.cpp-b13032-ptq1_0.patch"
commit="845648f8a0a74c018feeb2209df046b16cb7522a"
release="b13032+ptq1_0"
source_sha256="f127edff25fbb0b7b4de88f4fe841818aaeded1c4b342d7254fdaca3cc394f97"
cache_dir="${repository_root}/build/qwen4-port/cache"
tree="${QWEN4_TREE:-${repository_root}/build/qwen4-port/llama.cpp}"
dest="${QWEN4_DEST:-${repository_root}/build/Qwen4PrismNative}"

usage() {
  echo "usage: $0 [--check|--from-scratch]" >&2
  exit 64
}

check_tree() {
  [[ -d "$tree" ]] || { echo "error: patched tree is missing: $tree" >&2; exit 1; }
  git -C "$tree" apply --reverse --check "$patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the b13032 PTQ1_0 patch; run with --from-scratch" >&2
    exit 1
  }
  grep -q 'GGML_TYPE_PTQ1_0' "${tree}/ggml/include/ggml.h" || {
    echo "error: patched ggml.h has no GGML_TYPE_PTQ1_0" >&2
    exit 1
  }
  grep -q 'LLAMA_LAZY_MODE_ON' "${tree}/include/llama.h" || {
    echo "error: llama.h has no LLAMA_LAZY_MODE_ON (expected b13032+)" >&2
    exit 1
  }
  [[ -f "${tree}/src/models/qwen4exp.cpp" ]] || {
    echo "error: source tree is missing src/models/qwen4exp.cpp" >&2
    exit 1
  }
}

check_artifact() {
  local xcf="${dest}/llama.xcframework"
  [[ -d "$xcf" ]] || { echo "error: framework is missing: $xcf" >&2; exit 1; }
  local slice
  for slice in ios-arm64 ios-arm64-maccatalyst; do
    [[ -d "${xcf}/${slice}/llama.framework" ]] || {
      echo "error: ${slice} slice is missing" >&2
      exit 1
    }
  done
  ls -d "${xcf}"/*-simulator >/dev/null 2>&1 || {
    echo "error: simulator slice is missing" >&2
    exit 1
  }
  grep -q 'GGML_TYPE_PTQ1_0' "${xcf}/ios-arm64/llama.framework/Headers/ggml.h" || {
    echo "error: shipped headers have no GGML_TYPE_PTQ1_0" >&2
    exit 1
  }
  grep -q 'LLAMA_LAZY_MODE_ON' "${xcf}/ios-arm64/llama.framework/Headers/llama.h" || {
    echo "error: shipped headers have no LLAMA_LAZY_MODE_ON" >&2
    exit 1
  }
  echo "Qwen4 + PTQ1_0 runtime is ready at ${xcf}"
}

write_stamp() {
  local sha
  sha="$(shasum -a 256 "$patch" | cut -d' ' -f1)"
  mkdir -p "$dest"
  cat > "${dest}/runtime-version.json" <<EOF
{
  "commit": "${commit}",
  "release": "${release}",
  "simulator": "arm64+x86_64",
  "format": 4,
  "patch": "Patches/llama.cpp-b13032-ptq1_0.patch",
  "patch_sha256": "${sha}"
}
EOF
}

fresh_tree() {
  if [[ -d "$tree" ]]; then
    echo "error: ${tree} already exists; move it away before --from-scratch" >&2
    exit 1
  fi
  mkdir -p "$cache_dir"
  local archive="${cache_dir}/llama.cpp-${commit}.tar.gz"
  if [[ ! -f "$archive" ]]; then
    echo "==> Downloading llama.cpp b13032 (${commit})"
    curl -fsSL "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/${commit}" -o "$archive"
  fi
  local actual_sha
  actual_sha="$(shasum -a 256 "$archive" | awk '{print $1}')"
  [[ "$actual_sha" == "$source_sha256" ]] || {
    echo "error: archive SHA-256 mismatch: expected ${source_sha256}, got ${actual_sha}" >&2
    exit 1
  }
  echo "==> Extracting b13032 source to ${tree}"
  local tmp_extract="${cache_dir}/extract-$$"
  rm -rf "$tmp_extract"
  mkdir -p "$tmp_extract"
  tar -xzf "$archive" -C "$tmp_extract"
  mkdir -p "$(dirname "$tree")"
  mv "${tmp_extract}/llama.cpp-${commit}" "$tree"
  rm -rf "$tmp_extract"
  git -C "$tree" init -q
  git -C "$tree" add -A
  git -C "$tree" -c user.name=build -c user.email=build@local commit -qm "b13032 base"
  echo "==> Applying PTQ1_0 patch"
  git -C "$tree" apply "$patch"
}

case "${1:-}" in
  --check)
    check_tree
    check_artifact
    exit 0
    ;;
  --from-scratch)
    fresh_tree
    check_tree
    ;;
  "") ;;
  *) usage ;;
esac

check_tree
[[ -f "$patch" ]] || { echo "error: patch is missing: $patch" >&2; exit 1; }

echo "==> Building iOS device and simulator slices"
(cd "$tree" && ./build-xcframework.sh ios-sim ios-device)

echo "==> Adding the Mac Catalyst slice"
NATIVE_SOURCE_ROOT="$tree" \
NATIVE_XCFRAMEWORK="${tree}/build-apple/llama.xcframework" \
  "${repository_root}/scripts/native/build_catalyst_slice.sh" llama

echo "==> Installing the framework in ${dest}"
rm -rf "${dest}/llama.xcframework"
mkdir -p "$dest"
cp -R "${tree}/build-apple/llama.xcframework" "${dest}/llama.xcframework"
write_stamp

check_artifact
