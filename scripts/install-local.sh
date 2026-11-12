#!/bin/bash
set -euo pipefail
pixelmirror_root="$(cd "$(dirname "$0")/.." && pwd)"
pixelmirror_build="${PIXELMIRROR_BUILD_DIR:-/private/tmp/PixelRemoteControl-build}"
pixelmirror_source="$pixelmirror_build/app-staging/Pixel Mirror.app"
pixelmirror_destination='/Applications/Pixel Mirror.app'
cd "$pixelmirror_root"
if [[ ! -d "$pixelmirror_source" ]]; then bash scripts/build-app.sh; fi
codesign --verify --deep --strict "$pixelmirror_source"
export CLANG_MODULE_CACHE_PATH="$pixelmirror_build/module-cache"
# Ask both the old preview and the installed app to quit gracefully, releasing their own session.
swift - <<'SWIFT'
import AppKit
let applications = ["me.ihtw.PixelMirror.prototype", "me.ihtw.PixelMirror"].flatMap {
    NSRunningApplication.runningApplications(withBundleIdentifier: $0)
}
for app in applications { app.terminate() }
let deadline = Date().addingTimeInterval(8)
while applications.contains(where: { !$0.isTerminated }) && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
guard applications.allSatisfy(\.isTerminated) else {
    fputs("Pixel Mirror is still running. Quit it before installing.\n", stderr)
    exit(1)
}
SWIFT
pixelmirror_stage="$(mktemp -d '/Applications/.PixelMirror-install.XXXXXX')"
trap 'rm -rf "$pixelmirror_stage"' EXIT
ditto --norsrc --noextattr "$pixelmirror_source" "$pixelmirror_stage/Pixel Mirror.app"
codesign --verify --deep --strict "$pixelmirror_stage/Pixel Mirror.app"
if [[ -d "$pixelmirror_destination" ]]; then
    mv "$pixelmirror_destination" "$pixelmirror_stage/Previous.app"
fi
if ! mv "$pixelmirror_stage/Pixel Mirror.app" "$pixelmirror_destination"; then
    if [[ -d "$pixelmirror_stage/Previous.app" ]]; then
        mv "$pixelmirror_stage/Previous.app" "$pixelmirror_destination"
    fi
    exit 1
fi
codesign --verify --deep --strict "$pixelmirror_destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$pixelmirror_destination"
open "$pixelmirror_destination"
printf 'Installed and opened: %s\n' "$pixelmirror_destination"
