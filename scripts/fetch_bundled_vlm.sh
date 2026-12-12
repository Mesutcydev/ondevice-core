#!/usr/bin/env bash
# Re-fetch the bundled SmolVLM2 GGUF pair for offline Lens first-run.
# Sources the exact revision the app's BundledVLMInstaller expects and
# verifies sizes before placing files. ~520 MB download.
set -euo pipefail

REPO="ggml-org/SmolVLM2-500M-Video-Instruct-GGUF"
REV="main"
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
