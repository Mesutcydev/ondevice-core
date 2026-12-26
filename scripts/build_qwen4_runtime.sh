#!/usr/bin/env bash

# Build the Qwen4 + LFM3-Omni + Ternary Bonsai 2.5 (PTQ1_0) llama.cpp b13145
# runtime as an iOS + Simulator + Mac Catalyst XCFramework.
#
# Base commit: ggml-org/llama.cpp b13145 (efa8709c5421c9c9303aeab8e3a30efa5534c118),
# which includes native qwen4exp (Qwen4-35B-A3B text/vision, lazy PLE prefetch,
# per-context Metal mapping ranges) + PR #34038 (iOS MoE cache F_NOCACHE direct
# I/O) while retaining LFM3 / LFM3-Omni and MiniCPM5.
# Patches:
#   1. Patches/llama.cpp-b13032-ptq1_0.patch adds GGML_TYPE_PTQ1_0 (id 143)
#      and PrismML Metal kernels so Ternary Bonsai 2.5 27B continues working.
#   2. Patches/llama.cpp-b13145-apple-moe-prefill.patch cherry-picks upstream
#      PRs #34226 (macOS/Apple MoE cache direct I/O), #34165 (zero-blit idle
#      shared-memory Metal transfers), and #34015 (deferred PLE gather overlap).
#
# Output goes to build/Qwen4PrismNative; build/LFM3OmniPrismNative is never
# modified so reverting the default runtime stays a one-line change.
#
# usage:
#   scripts/build_qwen4_runtime.sh --check        # verify inputs / built artifact
#   scripts/build_qwen4_runtime.sh                # build from the patched tree
#   scripts/build_qwen4_runtime.sh --from-scratch # download/extract b13145 and patch first
#
# env:
#   QWEN4_TREE   patched llama.cpp tree   (default build/qwen4-port/llama.cpp)
#   QWEN4_DEST   framework output folder  (default build/Qwen4PrismNative)

set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
patch="${repository_root}/Patches/llama.cpp-b13032-ptq1_0.patch"
perf_patch="${repository_root}/Patches/llama.cpp-b13145-apple-moe-prefill.patch"
# Non-fatal Metal device-event wait timeout (TestFlight 2.6.1-134 SIGABRT in
# ggml_metal_device_event_synchronize during llama_context teardown).
wait_patch="${repository_root}/Patches/llama.cpp-b13145-metal-event-timeout.patch"
# App-local MTP shim (tools/mtmd/tokai-spec-shim.{h,mm}) + build-xcframework.sh
# wiring (llama-common, shim compile/link, header copy). Lives here, not only in
# the regenerable tree: build/ wipes destroyed the never-committed original.
shim_patch="${repository_root}/Patches/llama.cpp-b13145-tokai-spec-shim.patch"
# LES in-place streamed experts (tc-mb/llama.cpp-omni graft): per-layer I8
# carrier tensors + per-family strided views, bounded load prefetch. Activates
# only for GGUFs declaring les.moe.layout (minicpm5_moe / qwen4exp).
les_patch="${repository_root}/Patches/llama.cpp-b13145-les-inplace.patch"
# Direct-indexed O(|token_count|) repetition-penalty fast path in
# llama_sampler_penalties_apply. (Metal 4 tensor16 kernels were reverted after
# build 158 showed mul_mv_mma outperforming them on iPhone 18 Pro.)
tensor16_patch="${repository_root}/Patches/llama.cpp-b13145-metal4-tensor16-fast-penalties.patch"
# Qwen4 performance pack: upstream PRs #33695 (DFlash2 attn_input tap), #35642
# (target-device feature gather), #34973 (MoE cache Gate/Up/SwiGLU fusion),
# #34961 (Apple vm_statistics64 speculative page fix), #35118 (strided attn
# gate), #34822 (Metal 4-row k-quant MUL_MAT_ID), #34164 (PLE direct depthwise
# conv + BF16 Metal), plus Apple UMA zero-blit direct-write moe_cache_reader
# and LES expert-major single-pread MoE cache integration.
qwen4_perf_patch="${repository_root}/Patches/llama.cpp-b13145-qwen4-perf.patch"
commit="efa8709c5421c9c9303aeab8e3a30efa5534c118"
release="b13145+ptq1_0+apple-moe-prefill+les-inplace+fast-penalties+qwen4-perf"
source_sha256="af90706edad17f268e2213bd59de7ac8de953df4fde6f8755ef217f13d36ced4"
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
    echo "error: $tree does not carry the PTQ1_0 patch; run with --from-scratch" >&2
    exit 1
  }
  git -C "$tree" apply --reverse --check --exclude='src/llama-moe-cache.cpp' --exclude='src/models/qwen4exp.cpp' "$perf_patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the b13145 Apple MoE/prefill patch; run with --from-scratch" >&2
    exit 1
  }
  git -C "$tree" apply --reverse --check "$wait_patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the Metal event-wait patch; run with --from-scratch" >&2
    exit 1
  }
  git -C "$tree" apply --reverse --check "$shim_patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the tokai-spec-shim patch (or its shim differs from Patches/); run with --from-scratch" >&2
    exit 1
  }
  git -C "$tree" apply --reverse --check "$les_patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the LES in-place patch; run with --from-scratch" >&2
    exit 1
  }
  git -C "$tree" apply --reverse --check "$tensor16_patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the fast-penalties patch; run with --from-scratch" >&2
    exit 1
  }
  git -C "$tree" apply --reverse --check "$qwen4_perf_patch" >/dev/null 2>&1 || {
    echo "error: $tree does not carry the qwen4-perf patch; run with --from-scratch" >&2
    exit 1
  }
  grep -q 'llama_set_embeddings_layer_inp_attn' "${tree}/src/llama-ext.h" || {
    echo "error: src/llama-ext.h is missing llama_set_embeddings_layer_inp_attn" >&2
    exit 1
  }
  grep -q 'direct_uma' "${tree}/src/llama-moe-cache.cpp" || {
    echo "error: src/llama-moe-cache.cpp is missing direct_uma zero-blit reader" >&2
    exit 1
  }
  grep -q 'N_R0_ID_Q4_K' "${tree}/ggml/src/ggml-metal/ggml-metal-impl.h" || {
    echo "error: ggml-metal-impl.h is missing N_R0_ID_Q4_K (#34822)" >&2
    exit 1
  }
  grep -q 'defer_ple' "${tree}/src/models/qwen4exp.cpp" || {
    echo "error: src/models/qwen4exp.cpp is missing defer_ple (PR #34015)" >&2
    exit 1
  }
  grep -q 'direct_indexed' "${tree}/src/llama-sampler.cpp" || {
    echo "error: src/llama-sampler.cpp is missing direct_indexed penalties fast path" >&2
    exit 1
  }
  grep -q 'tokai_spec_has_metal4_tensor' "${tree}/tools/mtmd/tokai-spec-shim.h" || {
    echo "error: tokai-spec-shim.h is missing tokai_spec_has_metal4_tensor" >&2
    exit 1
  }
  [[ -f "${tree}/src/llama-moe-experts.cpp" ]] || {
    echo "error: source tree is missing src/llama-moe-experts.cpp (LES in-place)" >&2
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
  grep -q 'F_NOCACHE' "${tree}/src/llama-moe-cache.cpp" || {
    echo "error: llama-moe-cache.cpp has no Apple F_NOCACHE direct I/O (expected b13145+)" >&2
    exit 1
  }
  grep -q 'ggml_metal_is_idle' "${tree}/ggml/src/ggml-metal/ggml-metal-context.m" || {
    echo "error: ggml-metal-context.m is missing PR #34165 zero-blit fast path" >&2
    exit 1
  }
  [[ -f "${tree}/src/models/qwen4exp.cpp" ]] || {
    echo "error: source tree is missing src/models/qwen4exp.cpp" >&2
    exit 1
  }
  [[ -f "${tree}/tools/mtmd/tokai-spec-shim.mm" ]] || {
    echo "error: source tree is missing tools/mtmd/tokai-spec-shim.mm (MTP shim)" >&2
    exit 1
  }
  grep -q 'LLAMA_BUILD_COMMON=ON' "${tree}/build-xcframework.sh" || {
    echo "error: build-xcframework.sh does not build llama-common (MTP driver)" >&2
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
  xcrun nm -gU "${xcf}/ios-arm64/llama.framework/llama" 2>/dev/null | grep -q '_tokai_spec_init' || {
    echo "error: shipped device slice is missing the tokai_spec MTP shim symbols" >&2
    exit 1
  }
  xcrun nm -gU "${xcf}/ios-arm64/llama.framework/llama" 2>/dev/null | grep -q '_tokai_spec_has_metal4_tensor' || {
    echo "error: shipped device slice is missing _tokai_spec_has_metal4_tensor" >&2
    exit 1
  }
  xcrun nm -gU "${xcf}/ios-arm64/llama.framework/llama" 2>/dev/null | grep 'llama_set_embeddings_layer_inp_attn' >/dev/null || {
    echo "error: shipped device slice is missing llama_set_embeddings_layer_inp_attn" >&2
    exit 1
  }
  [[ -f "${dest}/runtime-version.json" ]] || {
    echo "error: missing runtime stamp ${dest}/runtime-version.json" >&2
    exit 1
  }
  # Provenance check: the shipped framework must have been built from the exact
  # patches currently tracked in Patches/. A mismatch means the patch changed
  # without rebuilding the binary, so fail instead of reporting a stale runtime
  # as ready.
  python3 - "${dest}/runtime-version.json" "$repository_root" <<'PY'
import hashlib, json, pathlib, sys
stamp_path = pathlib.Path(sys.argv[1])
root = pathlib.Path(sys.argv[2])
stamp = json.loads(stamp_path.read_text(encoding="utf-8"))
checks = {
    "patch": "patch_sha256",
    "perf_patch": "perf_patch_sha256",
    "wait_patch": "wait_patch_sha256",
    "shim_patch": "shim_patch_sha256",
    "les_patch": "les_patch_sha256",
    "tensor16_patch": "tensor16_patch_sha256",
    "qwen4_perf_patch": "qwen4_perf_patch_sha256",
}
for key, sha_key in checks.items():
    rel = stamp.get(key)
    if not rel:
        sys.exit(f"error: runtime stamp is missing {key}")
    patch_path = root / rel
    if not patch_path.is_file():
        sys.exit(f"error: stamped patch is missing on disk: {rel}")
    actual = hashlib.sha256(patch_path.read_bytes()).hexdigest()
    stamped = stamp.get(sha_key, "")
    if actual != stamped:
        sys.exit(
            f"error: {rel} changed after the runtime was built "
            f"(stamp {stamped[:12]}…, current {actual[:12]}…). Rebuild the runtime."
        )
PY
  echo "Qwen4 + PTQ1_0 runtime is ready at ${xcf}"
}

write_stamp() {
  local sha perf_sha wait_sha shim_sha les_sha tensor16_sha qwen4_perf_sha
  sha="$(shasum -a 256 "$patch" | cut -d' ' -f1)"
  perf_sha="$(shasum -a 256 "$perf_patch" | cut -d' ' -f1)"
  wait_sha="$(shasum -a 256 "$wait_patch" | cut -d' ' -f1)"
  shim_sha="$(shasum -a 256 "$shim_patch" | cut -d' ' -f1)"
  les_sha="$(shasum -a 256 "$les_patch" | cut -d' ' -f1)"
  tensor16_sha="$(shasum -a 256 "$tensor16_patch" | cut -d' ' -f1)"
  qwen4_perf_sha="$(shasum -a 256 "$qwen4_perf_patch" | cut -d' ' -f1)"
  mkdir -p "$dest"
  cat > "${dest}/runtime-version.json" <<EOF
{
  "commit": "${commit}",
  "release": "${release}",
  "simulator": "arm64+x86_64",
  "format": 4,
  "patch": "Patches/llama.cpp-b13032-ptq1_0.patch",
  "patch_sha256": "${sha}",
  "perf_patch": "Patches/llama.cpp-b13145-apple-moe-prefill.patch",
  "perf_patch_sha256": "${perf_sha}",
  "wait_patch": "Patches/llama.cpp-b13145-metal-event-timeout.patch",
  "wait_patch_sha256": "${wait_sha}",
  "shim_patch": "Patches/llama.cpp-b13145-tokai-spec-shim.patch",
  "shim_patch_sha256": "${shim_sha}",
  "les_patch": "Patches/llama.cpp-b13145-les-inplace.patch",
  "les_patch_sha256": "${les_sha}",
  "tensor16_patch": "Patches/llama.cpp-b13145-metal4-tensor16-fast-penalties.patch",
  "tensor16_patch_sha256": "${tensor16_sha}",
  "qwen4_perf_patch": "Patches/llama.cpp-b13145-qwen4-perf.patch",
  "qwen4_perf_patch_sha256": "${qwen4_perf_sha}"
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
    echo "==> Downloading llama.cpp b13145 (${commit})"
    curl -fsSL "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/${commit}" -o "$archive"
  fi
  local actual_sha
  actual_sha="$(shasum -a 256 "$archive" | awk '{print $1}')"
  [[ "$actual_sha" == "$source_sha256" ]] || {
    echo "error: archive SHA-256 mismatch: expected ${source_sha256}, got ${actual_sha}" >&2
    exit 1
  }
  echo "==> Extracting b13145 source to ${tree}"
  local tmp_extract="${cache_dir}/extract-$$"
  rm -rf "$tmp_extract"
  mkdir -p "$tmp_extract"
  tar -xzf "$archive" -C "$tmp_extract"
  mkdir -p "$(dirname "$tree")"
  mv "${tmp_extract}/llama.cpp-${commit}" "$tree"
  rm -rf "$tmp_extract"
  git -C "$tree" init -q
  git -C "$tree" add -A
  git -C "$tree" -c user.name=build -c user.email=build@local commit -qm "b13145 base"
  echo "==> Applying PTQ1_0 patch"
  git -C "$tree" apply "$patch"
  echo "==> Applying b13145 Apple MoE/prefill patch (#34226, #34165, #34015)"
  git -C "$tree" apply "$perf_patch"
  echo "==> Applying non-fatal Metal event-wait patch"
  git -C "$tree" apply "$wait_patch"
  echo "==> Applying tokai-spec-shim patch"
  git -C "$tree" apply "$shim_patch"
  echo "==> Applying LES in-place streamed-experts patch"
  git -C "$tree" apply "$les_patch"
  echo "==> Applying direct-indexed fast-penalties patch"
  git -C "$tree" apply "$tensor16_patch"
  echo "==> Applying Qwen4 perf patch (#33695, #35642, #34973, #34961, #35118, #34822, #34164, UMA zero-blit, LES single-pread)"
  git -C "$tree" apply "$qwen4_perf_patch"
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
[[ -f "$perf_patch" ]] || { echo "error: perf patch is missing: $perf_patch" >&2; exit 1; }
[[ -f "$wait_patch" ]] || { echo "error: patch is missing: $wait_patch" >&2; exit 1; }
[[ -f "$shim_patch" ]] || { echo "error: patch is missing: $shim_patch" >&2; exit 1; }
[[ -f "$les_patch" ]] || { echo "error: patch is missing: $les_patch" >&2; exit 1; }
[[ -f "$tensor16_patch" ]] || { echo "error: patch is missing: $tensor16_patch" >&2; exit 1; }
[[ -f "$qwen4_perf_patch" ]] || { echo "error: patch is missing: $qwen4_perf_patch" >&2; exit 1; }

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
