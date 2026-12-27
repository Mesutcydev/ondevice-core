#!/usr/bin/env bash
# Build the full CodeLens-derived workbench and package a profile-less,
# re-signer-ready IPA. MLX, llama.cpp, Lens, Voice, Models, the share extension,
# Apple Private Cloud and the new Core AI runtime all stay in this product.
set -euo pipefail
# CocoaPods aborts (Encoding::CompatibilityError) under a non-UTF-8 locale.
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ -n "${XCODE_BETA_PATH:-}" ]]; then
  export DEVELOPER_DIR="$XCODE_BETA_PATH/Contents/Developer"
else
  export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
fi
OUT_DIR="${1:-$HOME/Desktop}"
VERSION="$(awk -F'"' '/MARKETING_VERSION:/ { print $2; exit }' project.yml)"
BUILD="$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ { print $2; exit }' project.yml)"
ARCHIVE="$ROOT/build/TokenAI-$VERSION-$BUILD.xcarchive"
IPA="$OUT_DIR/TokenAI-sideload-entitled-$VERSION-$BUILD.ipa"
LATEST="$OUT_DIR/TokenAI-sideload-entitled-latest.ipa"
APP="$ARCHIVE/Products/Applications/TokenAI.app"
MAIN_ENTITLEMENTS="$ROOT/IOSLocalLLM/IOSLocalLLM-PCC.entitlements"
EXT_ENTITLEMENTS="$ROOT/IOSLocalLLMShareExtension/IOSLocalLLMShareExtension.entitlements"

die() { echo "error: $*" >&2; exit 1; }

[[ -d "$DEVELOPER_DIR" ]] || die "Xcode Developer directory not found at $DEVELOPER_DIR"
[[ -n "$VERSION" && -n "$BUILD" ]] || die "could not resolve version/build"

echo "=== 1/8  Generate Xcode 27 project + CocoaPods workspace"
xcodegen generate >/dev/null
pod install >/dev/null

echo "=== 2/8  Verify catalog and all direct model links"
mkdir -p build
./scripts/verify_zoo_catalog.sh > build/sideload-catalog.log 2>&1 \
  || { tail -40 build/sideload-catalog.log; die "catalog invariants failed"; }
python3 scripts/verify_zoo_downloads.py > build/sideload-downloads.log 2>&1 \
  || { grep -E "FAIL|parsed" build/sideload-downloads.log; die "model link verification failed"; }

echo "=== 3/8  Archive the full workbench unsigned"
rm -rf "$ARCHIVE"
mkdir -p build "$OUT_DIR"
xcodebuild archive \
  -workspace TokenAI.xcworkspace \
  -scheme TokenAI \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  ONDEVICE_MODEL_POLICY=RESEARCH_MODE ONDEVICE_RESEARCH_BUILD=YES \
  > build/sideload-archive.log 2>&1 \
  || { tail -80 build/sideload-archive.log; die "archive failed"; }
[[ -d "$APP" ]] || die "archive contains no TokenAI.app"

echo "=== 4/8  Reject unsafe FoundationModels imports"
./scripts/verify_foundationmodels_symbols.sh "$APP" >/dev/null \
  || { ./scripts/verify_foundationmodels_symbols.sh "$APP" || true; die "dyld symbol preflight failed"; }

echo "=== 5/8  Verify archive identity and required resources"
PLIST="$APP/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")" == "com.token.TokenAI" ]] \
  || die "wrong bundle id"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$PLIST")" == "Token AI" ]] \
  || die "wrong display name"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")" == "$VERSION" ]] \
  || die "wrong version"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")" == "$BUILD" ]] \
  || die "wrong build"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$PLIST")" == "27.0" ]] \
  || die "wrong minimum OS"
[[ -f "$APP/PrivacyInfo.xcprivacy" ]] || die "privacy manifest missing"
[[ -d "$APP/PlugIns/TokenAIShare.appex" ]] || die "share extension missing"
[[ -d "$APP/PlugIns/TokenAIDownloads.appex" ]] || die "download activity extension missing"
[[ -d "$APP/Frameworks/llama.framework" ]] || die "llama framework missing"
[[ -d "$APP/Frameworks/whisper.framework" ]] || die "whisper framework missing"
otool -L "$APP/TokenAI" | grep -q 'CoreAI.framework' || die "CoreAI framework is not linked"

python3 scripts/collect_sideload_notices.py "$APP" build/sideload-archive.log

echo "=== 6/8  Ad-hoc sign with the exact app + extension entitlements"
rm -f "$IPA" "$LATEST"
./scripts/package_adhoc_sideloadable_ipa.sh \
  "$APP" "$IPA" "$MAIN_ENTITLEMENTS" "$EXT_ENTITLEMENTS"
cp "$IPA" "$LATEST"

echo "=== 7/8  Verify final Payload, signatures, flags and entitlements"
VERIFY="$(mktemp -d "${TMPDIR:-/tmp}/tokenai-ipa.XXXXXX")"
trap 'rm -rf "$VERIFY"' EXIT
unzip -tq "$IPA" >/dev/null || die "IPA zip integrity failed"
unzip -q "$IPA" -d "$VERIFY"
ROOT_ENTRIES="$(find "$VERIFY" -mindepth 1 -maxdepth 1 -print | wc -l | tr -d ' ')"
[[ "$ROOT_ENTRIES" == "1" && -d "$VERIFY/Payload" ]] || die "IPA root must contain only Payload/"
SIGNED_APP="$VERIFY/Payload/TokenAI.app"
SIGNED_EXT="$SIGNED_APP/PlugIns/TokenAIShare.appex"
SIGNED_DOWNLOADS_EXT="$SIGNED_APP/PlugIns/TokenAIDownloads.appex"
codesign --verify --deep --strict "$SIGNED_APP" || die "final app signature invalid"
[[ -d "$SIGNED_EXT" ]] || die "final share extension missing"
[[ -d "$SIGNED_DOWNLOADS_EXT" ]] || die "final download activity extension missing"
codesign --verify --strict "$SIGNED_DOWNLOADS_EXT" || die "final download activity extension signature invalid"
[[ -f "$SIGNED_APP/PrivacyInfo.xcprivacy" ]] || die "final privacy manifest missing"
for key in UIFileSharingEnabled LSSupportsOpeningDocumentsInPlace; do
  [[ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$SIGNED_APP/Info.plist")" == "true" ]] \
    || die "$key is not true"
done
ACTUAL="$VERIFY/app-entitlements.plist"
codesign -d --entitlements :- "$SIGNED_APP" > "$ACTUAL" 2>/dev/null
for key in \
  com.apple.developer.kernel.increased-memory-limit \
  com.apple.developer.kernel.extended-virtual-addressing \
  com.apple.developer.kernel.increased-debugging-memory-limit \
  com.apple.developer.private-cloud-compute \
  com.apple.security.application-groups; do
  /usr/libexec/PlistBuddy -c "Print :$key" "$ACTUAL" >/dev/null 2>&1 \
    || die "entitlement missing from final binary: $key"
done
/usr/libexec/PlistBuddy -c "Print :com.apple.developer.icloud-services" "$ACTUAL" >/dev/null 2>&1 \
  && die "iCloud entitlement must not ship: the app has no iCloud feature"
EXT_ACTUAL="$VERIFY/extension-entitlements.plist"
codesign -d --entitlements :- "$SIGNED_EXT" > "$EXT_ACTUAL" 2>/dev/null
/usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups:0' "$EXT_ACTUAL" \
  | grep -q '^group.com.token.TokenAI$' \
  || die "share extension app-group entitlement mismatch"
DOWNLOADS_EXT_ACTUAL="$VERIFY/downloads-extension-entitlements.plist"
codesign -d --entitlements :- "$SIGNED_DOWNLOADS_EXT" > "$DOWNLOADS_EXT_ACTUAL" 2>/dev/null
[[ ! -s "$DOWNLOADS_EXT_ACTUAL" ]] || die "download activity extension unexpectedly carries custom entitlements"

echo "=== 8/8  Artifact"
SIZE="$(stat -f %z "$IPA")"
SHA="$(shasum -a 256 "$IPA" | awk '{print $1}')"
echo "IPA: $IPA"
echo "LATEST: $LATEST"
echo "SIZE: $SIZE bytes"
echo "SHA256: $SHA"
echo "APP ENTITLEMENTS:"
plutil -p "$ACTUAL" | sed 's/^/  /'
echo "EXTENSION ENTITLEMENTS:"
plutil -p "$EXT_ACTUAL" | sed 's/^/  /'
