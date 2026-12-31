#!/usr/bin/env bash
# test-purchase.sh: run the App Store edition's purchase code against Apple's local test store (no account, no money).
# usage: ops/test-purchase.sh      builds a small host app in a temporary folder; needs Xcode and xcodegen
set -euo pipefail
APPLE="$(cd "$(dirname "$0")/../apple" && pwd)"
WORK="$(mktemp -d)"; trap 'rm -rf -- "$WORK"' EXIT
mkdir "$WORK/App" "$WORK/Tests"
cp "$APPLE/StoreKit/PurchaseTests/HostMain.swift" "$WORK/App/main.swift"
cp "$APPLE/Sources/Distavo/Unlock/StoreKitPurchaseStore.swift" "$WORK/App/"
cp "$APPLE/StoreKit/PurchaseTests/PurchaseTests.swift" "$APPLE/StoreKit/DistavoUnlock.storekit" "$WORK/Tests/"
cat > "$WORK/project.yml" <<YML
name: Host
options: {deploymentTarget: {macOS: "14.0"}}
packages: {DistavoCore: {path: "$APPLE/DistavoCore"}}
settings: {CODE_SIGN_STYLE: Manual, CODE_SIGN_IDENTITY: "-", SWIFT_VERSION: "5.0", GENERATE_INFOPLIST_FILE: YES, CURRENT_PROJECT_VERSION: "1", MARKETING_VERSION: "1.29.0"}
targets:
  Host:
    {type: application, platform: macOS, sources: [App], dependencies: [{package: DistavoCore, product: DistavoUnlock}],
     settings: {PRODUCT_BUNDLE_IDENTIFIER: uk.co.riera.distavo.storetest, SWIFT_ACTIVE_COMPILATION_CONDITIONS: "DEBUG UNLOCK_ENABLED EDITION_APPSTORE", ENABLE_TESTABILITY: YES}}
  Tests:
    {type: bundle.unit-test, platform: macOS, sources: [Tests], dependencies: [{target: Host}, {package: DistavoCore, product: DistavoUnlock}],
     settings: {PRODUCT_BUNDLE_IDENTIFIER: uk.co.riera.distavo.storetest.tests}}
schemes: {Host: {build: {targets: {Host: all, Tests: [test]}}, test: {targets: [Tests]}}}
YML
cd "$WORK" && xcodegen generate -q
xcodebuild test -project Host.xcodeproj -scheme Host -derivedDataPath build -destination 'platform=macOS' > log.txt 2>&1 || { grep -E "error:|Fatal" log.txt | head -20; echo "purchase tests FAILED"; exit 1; }
grep -E "^(RESULT|Test Case.*(passed|failed))" log.txt; echo "purchase tests passed"
