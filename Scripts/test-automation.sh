#!/bin/zsh
# CLT-only parser/framing regression checks; no XCTest or display changes.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clarity-automation-tests.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
swiftc -swift-version 5 Sources/MacDisplay/Features/Automation/Protocol/*.swift \
  Tests/AutomationProtocol/main.swift -o "$WORK_DIR/automation-tests"
"$WORK_DIR/automation-tests"
