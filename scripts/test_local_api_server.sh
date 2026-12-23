#!/usr/bin/env bash
# Runs the local API server over loopback sockets on this Mac, with a scripted
# model in place of the app's runtimes. No phone, simulator or weights needed.
set -euo pipefail
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test_directory="$(mktemp -d)"
trap 'rm -rf "$test_directory"' EXIT
sources="$test_directory/Sources/IOSLocalLLM"
tests="$test_directory/Tests/LocalAPITests"
mkdir -p "$sources" "$tests"
cp "$repository_root/IOSLocalLLM/Services/Bridge/LocalAPIServer.swift" \
   "$repository_root/IOSLocalLLM/Services/Bridge/BridgeServer.swift" \
   "$repository_root/IOSLocalLLM/Services/Bridge/AuthFailureThrottle.swift" \
   "$repository_root/IOSLocalLLM/Services/Bridge/RemoteInferenceGate.swift" \
   "$repository_root/IOSLocalLLM/Models/ChatMessage.swift" \
   "$repository_root/IOSLocalLLM/Models/ApplePrivateCloudTypes.swift" \
   "$repository_root/scripts/tests/LocalAPIHostStubs.swift" "$sources/"
cp "$repository_root/IOSLocalLLMTests/LocalAPIServerTests.swift" \
   "$repository_root/scripts/tests/LocalAPISocketTests.swift" "$tests/"
cat > "$test_directory/Package.swift" <<'SWIFT'
// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "LocalAPIChecks", platforms: [.iOS(.v17), .macCatalyst(.v17)], targets: [
    .target(name: "IOSLocalLLM"),
    .testTarget(name: "LocalAPITests", dependencies: ["IOSLocalLLM"])
])
SWIFT
cd "$test_directory"
xcodebuild test -scheme LocalAPIChecks-Package -destination 'platform=macOS,arch=arm64,variant=Mac Catalyst' \
    -derivedDataPath "$test_directory/build" COMPILER_INDEX_STORE_ENABLE=NO \
    | grep -E 'error:|Fatal error|Executed|\*\* TEST'
echo "Local API server checks passed"
