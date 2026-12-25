#!/bin/bash
# Builds Debug and puts it in /Applications without re-signing, quitting only the installed
# instance (by pid, other copies keep running). Nothing is touched if the build fails.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# Without get-task-allow: the installed copy runs all day with its TCC grants and keychain items,
# so another process allowed to debug could attach to it.
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Debug build -quiet CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
products=$(xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Debug -showBuildSettings 2>/dev/null \
    | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')
app="$products/ClangNotch.app"
[ -x "$app/Contents/MacOS/ClangNotch" ] || { echo "No build product at $app" >&2; exit 1; }
# Read whole first: `codesign | grep -q` under pipefail can fail on SIGPIPE and let it through.
entitlements=$(codesign -d --entitlements - "$app" 2>/dev/null || true)
case $entitlements in
    *get-task-allow*) echo "The build still allows debugging (get-task-allow); not installed" >&2; exit 1 ;;
esac

target=/Applications/ClangNotch.app
pid=$(pgrep -f "^$target/Contents/MacOS/ClangNotch( |$)" || true)
if [ -n "$pid" ]; then
    kill "$pid"
    for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
fi
rm -rf "$target"
cp -R "$app" "$target"
open "$target"
rm -rf "$app"
mdimport "$target"
sleep 1
echo "Installed $(defaults read "$target/Contents/Info.plist" CFBundleShortVersionString) (build $(defaults read "$target/Contents/Info.plist" CFBundleVersion)), pid $(pgrep -f "^$target/Contents/MacOS/ClangNotch( |\$)" || echo '?')"
