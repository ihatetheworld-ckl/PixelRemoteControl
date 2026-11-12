#!/bin/bash
set -euo pipefail
pixelmirror_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$pixelmirror_root"
pixelmirror_build="${PIXELMIRROR_TEST_DIR:-/private/tmp/PixelRemoteControl-tests}"
export CLANG_MODULE_CACHE_PATH="${pixelmirror_build}/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
swift test --disable-sandbox --scratch-path "$pixelmirror_build" --cache-path "$pixelmirror_build/cache" "$@"
