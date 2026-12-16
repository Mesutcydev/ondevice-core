#!/usr/bin/env bash
# Optional local-staging helper for the SmolVLM2 GGUF pair (~520 MB).
# Note: SmolVLM2 is no longer bundled in the app IPA (it downloads on demand
# from the Download Center); keep this script only for manual offline staging.
# Pins the exact audited commit from IOSLocalLLM/Resources/AuditedModelRevisions.json.
set -euo pipefail

REPO="ggml-org/SmolVLM2-500M-Video-Instruct-GGUF"
REV="ccd7aae53bcb1997355c2f094959e72b3642ce17"
DEST="$(cd "$(dirname "$0")/.." && pwd)/IOSLocalLLM/Resources/BundledVLM/ggml-org_SmolVLM2-500M-Video-Instruct-GGUF"
mkdir -p "$DEST"

fetch() {
    local file="$1" expect="$2" out="$DEST/$3"
    if [ -f "$out" ] && [ "$(stat -f %z "$out")" = "$expect" ]; then
        echo "already present: $3"
        return
    fi
    echo "downloading $3 ..."
    curl -fL --retry 3 -o "$out" \
        "https://huggingface.co/$REPO/resolve/$REV/$file"
    local actual
    actual=$(stat -f %z "$out")
    if [ "$actual" != "$expect" ]; then
        echo "size mismatch for $3: got $actual want $expect" >&2
        rm -f "$out"
        exit 1
    fi
}

# Sizes from the ggml-org repo tree (Q8_0 pair = ~520 MB).
fetch "SmolVLM2-500M-Video-Instruct-Q8_0.gguf" "436808704" "SmolVLM2-500M-Video-Instruct-Q8_0.gguf"
fetch "mmproj-SmolVLM2-500M-Video-Instruct-Q8_0.gguf" "108785184" "mmproj-SmolVLM2-500M-Video-Instruct-Q8_0.gguf"

echo "BundledVLM ready at $DEST"
ls -la "$DEST"
