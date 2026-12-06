#!/bin/bash
# Builds the app, makes a synthetic 2-page sample exhibit, and runs the live-window UI test.
# Usage: scripts/run-uitest.sh [outdir]   (default: test-results)
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-test-results}"
mkdir -p "$OUT"
swift build -c release
swift scripts/make-sample-pdf.swift "$OUT/sample-exhibit.pdf"
.build/release/ExhibitCallout --uitest "$OUT/sample-exhibit.pdf" "$OUT" 2>&1 | tee "$OUT/uitest.log"
echo "PASS: $(grep -c '^PASS' "$OUT/uitest.log")  FAIL: $(grep -c '^FAIL' "$OUT/uitest.log" || true)"
