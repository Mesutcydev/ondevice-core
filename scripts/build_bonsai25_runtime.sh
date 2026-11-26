#!/usr/bin/env bash

# Build the PTQ1_0 port of llama.cpp b11960 as an iOS XCFramework.
#
# The port adds GGML_TYPE_PTQ1_0 (id 143) from upstream PR #29672 plus the
# PrismML PTQ1_0 Metal kernels. It is applied on top of the b11960 source that
# build/LFM3OmniNative already uses, and the result goes to
# build/LFM3OmniPrismNative. build/LFM3OmniNative is never modified.
#
# usage:
#   scripts/build_bonsai25_runtime.sh --check        # verify inputs / built artifact
#   scripts/build_bonsai25_runtime.sh                # build from the patched tree
#   scripts/build_bonsai25_runtime.sh --from-scratch # rebuild the tree from b11960 first
#
# env:
#   BONSAI25_TREE   patched llama.cpp tree   (default build/bonsai25-port/llama.cpp)
#   BONSAI25_DEST   framework output folder  (default build/LFM3OmniPrismNative)

set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
patch="${repository_root}/Patches/llama.cpp-b11960-ptq1_0.patch"
base_source="${repository_root}/build/LFM3OmniNative/cache/llama.cpp-8642541b255bfb5dc39cd351a178be09013a55d6"
tree="${BONSAI25_TREE:-${repository_root}/build/bonsai25-port/llama.cpp}"
dest="${BONSAI25_DEST:-${repository_root}/build/LFM3OmniPrismNative}"
commit="8642541b255bfb5dc39cd351a178be09013a55d6"

usage() {
  echo "usage: $0 [--check|--from-scratch]" >&2
  exit 64
}

check_tree() {
  [[ -d "$tree" ]] || { echo "error: patched tree is missing: $tree" >&2; exit 1; }
  git -C "$tree" apply --reverse --check "$patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the PTQ1_0 patch; run with --from-scratch" >&2
    exit 1
  }
  grep -q 'GGML_TYPE_PTQ1_0' "${tree}/ggml/include/ggml.h" || {
    echo "error: patched ggml.h has no GGML_TYPE_PTQ1_0" >&2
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
  echo "PTQ1_0 runtime is ready at ${xcf}"
}

write_stamp() {
  local sha
  sha="$(shasum -a 256 "$patch" | cut -d' ' -f1)"
  mkdir -p "$dest"
  cat > "${dest}/runtime-version.json" <<EOF
{
  "commit": "${commit}",
  "release": "b11960+ptq1_0",
  "simulator": "arm64+x86_64",
  "format": 4,
  "patch": "Patches/llama.cpp-b11960-ptq1_0.patch",
  "patch_sha256": "${sha}"
}
EOF
}

fresh_tree() {
  [[ -d "$base_source" ]] || {
    echo "error: b11960 source is missing: $base_source" >&2
    echo "       run python3 scripts/bootstrap_lfm3_omni_runtime.py first" >&2
    exit 1
  }
  if [[ -d "$tree" ]]; then
    echo "error: ${tree} already exists; move it away before --from-scratch" >&2
    exit 1
  fi
  echo "==> Copying b11960 source to ${tree}"
  mkdir -p "$tree"
  rsync -a --exclude '.git' "${base_source}/" "${tree}/"
  git -C "$tree" init -q
  git -C "$tree" add -A
  git -C "$tree" -c user.name=build -c user.email=build@local commit -qm "b11960 base"
  echo "==> Applying PTQ1_0 patch"
  git -C "$tree" apply "$patch"
}

case "${1:-}" in
  --check)
    check_tree
    check_artifact
    ;;
  --from-scratch)
    fresh_tree
    check_tree
    ;;
  "") ;;
  *) usage ;;
esac

if [[ "${1:-}" == "--check" ]]; then
  exit 0
fi

check_tree
[[ -f "$patch" ]] || { echo "error: patch is missing: $patch" >&2; exit 1; }

# The two iOS slices come from upstream's script (build names as arguments keep
# the macOS/tvOS/visionOS slices out).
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
