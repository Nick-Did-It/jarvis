#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
/usr/bin/swift test --parallel
# The test target does not link the app, so compile the product itself.
/usr/bin/swift build --product Jarvis
