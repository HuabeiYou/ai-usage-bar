#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/ai-usage-tests.XXXXXX")"
trap 'rm -rf "$work"' EXIT

xcrun swiftc -swift-version 6 -parse-as-library -lsqlite3 \
    -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$work/ModuleCache" \
    Sources/{Localization,Models,PricingCatalog,QuotaFetchers,UsageDatabase,LogScanner,Stores}.swift \
    Tests/UsageTests.swift -o "$work/usage-tests"

# Never load the user's shell profile or use the real CLI directories in tests.
unset AI_USAGE_NO_SCAN_CACHE
SHELL=/usr/bin/false AI_USAGE_OFFLINE=1 TZ=America/Los_Angeles "$work/usage-tests" "$work"
