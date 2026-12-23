#!/usr/bin/env bash
# Model-free policy checks; no Core AI SDK or downloaded weights required.
set -euo pipefail
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_directory="$(mktemp -d)"
trap 'rm -rf "$test_directory"' EXIT
mkdir -p "$test_directory/Sources/IOSLocalLLM" "$test_directory/Tests/PolicyTests"
# Only the pure policy: the part after this mark reads the app's live catalog.
sed '/^\/\/ MARK: - Live catalog/,$d' "$repository_root/IOSLocalLLM/Services/AssistantVisionPolicy.swift" \
    > "$test_directory/Sources/IOSLocalLLM/AssistantVisionPolicy.swift"
sed -n '/^public enum ModelRuntime/,/^}/p' "$repository_root/IOSLocalLLM/Models/ModelCatalogTypes.swift" \
    > "$test_directory/Sources/IOSLocalLLM/ModelRuntime.swift"
{
    echo "enum MemoryAdvisor {"
    grep -E "static let (loadSpikeMultiplier|loadHeadroomReserve)\b" "$repository_root/IOSLocalLLM/Services/MemoryAdvisor.swift"
    echo "}"
} > "$test_directory/Sources/IOSLocalLLM/MemoryAdvisor.swift"
cp "$repository_root/IOSLocalLLM/Models/Bonsai2Compatibility.swift" \
   "$repository_root/IOSLocalLLM/Models/MiniCPMV47Catalog.swift" \
   "$repository_root/IOSLocalLLM/Services/MLXAssistantKVCachePolicy.swift" \
   "$repository_root/IOSLocalLLM/Services/ModelCheckpointCompatibility.swift" \
   "$repository_root/IOSLocalLLM/Services/ModelMemoryBudget.swift" \
   "$test_directory/Sources/IOSLocalLLM/"
# Tests that need the app's catalogs or the native bridge run with the app's own tests.
python3 - "$repository_root/IOSLocalLLMTests/AssistantVisionPolicyTests.swift" \
    > "$test_directory/Tests/PolicyTests/AssistantVisionPolicyTests.swift" <<'PYTHON'
import re, sys
source = open(sys.argv[1], encoding="utf-8").read()
app_only = re.compile("ChatMessage|LlamaCppVLM|InstalledModelRegistry|BundledVLMInstaller|LocalModelRegistry")
print(re.sub(r"(?ms)^    (?:@MainActor )?func test.*?^    }\n",
             lambda test: "" if app_only.search(test[0]) else test[0], source))
PYTHON
cat > "$test_directory/Tests/PolicyTests/HostStubs.swift" <<'SWIFT'
// Any distinct identifiers do: the policy only compares them.
enum BundledVLMInstaller { static let bundledRepoID = "example/smolvlm" }
enum FastVLMService { static let modelID = "fastvlm" }
enum FastVLMConfig { static let defaultRepoID = "example/fastvlm" }
SWIFT
cp "$repository_root/IOSLocalLLMTests/Bonsai2CompatibilityTests.swift" \
   "$repository_root/IOSLocalLLMTests/MLXQuantizationPolicyTests.swift" \
   "$test_directory/Tests/PolicyTests/"
cat > "$test_directory/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "QuantizationPolicyChecks", targets: [
    .target(name: "IOSLocalLLM"),
    .testTarget(name: "PolicyTests", dependencies: ["IOSLocalLLM"]),
])
SWIFT
CLANG_MODULE_CACHE_PATH="$test_directory/module-cache" \
SWIFT_MODULE_CACHE_PATH="$test_directory/module-cache" \
swift test --package-path "$test_directory" --scratch-path "$test_directory/.build" \
    --cache-path "$test_directory/cache" --config-path "$test_directory/config" \
    --security-path "$test_directory/security" --disable-sandbox
