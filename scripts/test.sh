#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
/usr/bin/swift test --parallel
