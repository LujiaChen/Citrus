#!/usr/bin/env bash
# Compiles the real app sources with a test entry point and runs them on synthetic files.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$PROJECT_DIR/.build/verify"
mkdir -p "$OUT_DIR"

SOURCES=()
while IFS= read -r file; do
    SOURCES+=("$file")
done < <(find "$PROJECT_DIR/Sources/Citrus" -name '*.swift' ! -name main.swift ! -name DebugLog.swift | sort)

swiftc -Onone -swift-version 5 -j 8 \
    -target arm64-apple-macosx14.0 \
    -sdk "$(xcrun --show-sdk-path)" \
    -module-name CitrusVerify \
    "${SOURCES[@]}" "$PROJECT_DIR"/Tests/Verify/*.swift \
    -o "$OUT_DIR/verify"

FIXTURES="$(mktemp -d "${TMPDIR:-/tmp}/citrus-verify.XXXXXX")"
trap 'rm -rf "$FIXTURES"' EXIT
"$OUT_DIR/verify" "$FIXTURES"
