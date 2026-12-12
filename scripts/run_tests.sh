#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -z "${SDKROOT:-}" ]] && ! xcrun --find metal >/dev/null 2>&1; then
    if [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]]; then
        export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
    fi
    DEV_FW="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
    exec swift test --build-system native --disable-xctest \
        -Xswiftc -F -Xswiftc "$DEV_FW" \
        -Xlinker -F -Xlinker "$DEV_FW" \
        -Xlinker -rpath -Xlinker "$DEV_FW" \
        "$@"
else
    exec swift test "$@"
fi
