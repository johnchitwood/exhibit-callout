#!/bin/bash
# Runs the UI test and stops it if it hangs.
cd "$(dirname "$0")/.."; mkdir -p test-results
node_modules/.bin/electron test/uitest.js > test-results/log.txt 2>&1 & P=$!
for i in $(seq 1 120); do sleep 1; kill -0 $P 2>/dev/null || break; done
kill $P 2>/dev/null; cat test-results/log.txt
