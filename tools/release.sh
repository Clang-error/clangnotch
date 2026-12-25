#!/bin/bash
# Builds a notarized ClangNotch release at ~/04.SideProjects/ClangNotch-Tools/notch-desk/자료함/ClangNotch.dmg (or $OUT).
#
# Needs, once:
#   - a "Developer ID Application" certificate in the keychain (Apple Developer Program;
#     Xcode > Settings > Accounts > Manage Certificates > + > Developer ID Application)
#   - notarytool credentials stored under the profile "clangnotch" (or $NOTARY_PROFILE):
#       xcrun notarytool store-credentials clangnotch --apple-id <Apple ID> --team-id <team ID>
#
# The version comes from the project (MARKETING_VERSION / CURRENT_PROJECT_VERSION); bump it
# before running. The app and the disk image are each notarized and stapled, so the app
# opens without a warning even offline and the in-app updater accepts it.
set -euo pipefail

# The energy mode helper runs as root once a user installs it, so the release refuses to go out
# unless it carries this team's Developer ID, the hardened runtime and the release-only caller
# check (built with RELEASE_PEER, which refuses a ClangNotch a debugger can attach to).
check_energy_helper() {
    local helper="$1/Contents/MacOS/ClangNotchEnergyHelper"
    local developer_id='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
    codesign --verify --strict -R "=$developer_id and certificate leaf[subject.OU] = \"$2\" and identifier \"com.clangerror.ClangNotch.EnergyHelper\"" "$helper" \
        || { echo "Energy helper: not signed with this team's Developer ID" >&2; return 1; }
    # Read whole first: `| grep -q` stops reading at the match and the writer dies of SIGPIPE,
    # which pipefail turns into a failed check (exit 141).
    local details text
    details=$(codesign -dv "$helper" 2>&1)
    [[ $details == *"flags="*"(runtime)"* ]] \
        || { echo "Energy helper: no hardened runtime" >&2; return 1; }
    text=$(strings "$helper")
    [[ $text == *"get-task-allow"* ]] \
        || { echo "Energy helper: built without the release caller check" >&2; return 1; }
    [ -f "$1/Contents/Library/LaunchDaemons/com.clangerror.ClangNotch.EnergyHelper.plist" ] \
        || { echo "Energy helper: launchd plist missing" >&2; return 1; }
}

# The terminal helper answers only an app of this team, and the app only this helper.
check_terminal_helper() {
    local helper="$1/Contents/MacOS/ClangNotchTerminalHelper" details
    codesign --verify --strict -R "=anchor apple generic and certificate leaf[subject.OU] = \"$2\" and identifier \"com.clangerror.ClangNotch.TerminalHelper\"" "$helper" \
        || { echo "Terminal helper: not signed with this team's Developer ID" >&2; return 1; }
    details=$(codesign -dv "$helper" 2>&1)
    [[ $details == *"flags="*"(runtime)"* ]] \
        || { echo "Terminal helper: no hardened runtime" >&2; return 1; }
}

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${NOTARY_PROFILE:-clangnotch}"
OUT="${OUT:-$HOME/04.SideProjects/ClangNotch-Tools/notch-desk/자료함/ClangNotch.dmg}"

identity_line=$(security find-identity -v -p codesigning | grep '"Developer ID Application: ' | head -1 || true)
if [ -z "$identity_line" ]; then
    echo "No Developer ID Application certificate in the keychain." >&2
    exit 1
fi
identity=$(sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' <<<"$identity_line")
# By hash: two certificates with one name (a renewal) make the name ambiguous to codesign.
identity_hash=$(awk '{print $2}' <<<"$identity_line")
team=$(sed -n 's/.*(\([A-Z0-9]*\))$/\1/p' <<<"$identity")
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo "No notarytool credentials under \"$PROFILE\". Run once in a terminal:" >&2
    echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id $team" >&2
    exit 1
fi
echo "Signing as: $identity"

for check in "$ROOT"/tests/run_*_checks.py; do
    CHINESE_REQUIRED=1 python3 "$check" >/dev/null || { echo "Check failed: $check" >&2; exit 1; }
done
"$ROOT"/tools/check.sh --all >/dev/null || { "$ROOT"/tools/check.sh --all >&2; exit 1; }
# UI text that is new or rewritten since the last release goes out only once the user has
# reviewed it (ui-text-review lives outside the repo, on the maintainer's Mac).
review_tool="$HOME/04.SideProjects/ClangNotch-Tools/ui-text-review"
if [ -x "$review_tool" ]; then
    marketing=$(sed -n 's/.*MARKETING_VERSION = \(.*\);/\1/p' "$ROOT/ClangNotch.xcodeproj/project.pbxproj" | head -1)
    "$review_tool" --check "$marketing" || exit 1
fi

work=$(mktemp -d)
# The app copies in here get registered with LaunchServices; take them out with the folder.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
    find "$work" -name "*.app" -type d -prune -exec "$lsregister" -u {} \; 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

# The status says how it went: notarytool can exit 0 for a rejected submission, and
# non-zero for one whose log is still worth reading.
notarize() {
    local result status id
    result=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json) || true
    status=$(plutil -extract status raw - <<<"$result" 2>/dev/null) || true
    if [ "$status" != "Accepted" ]; then
        echo "Notarizing $(basename "$1") came back \"$status\":" >&2
        echo "$result" >&2
        id=$(plutil -extract id raw - <<<"$result" 2>/dev/null) || true
        [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2
        exit 1
    fi
    echo "Notarized: $(basename "$1")"
}

# Derived data inside the work folder: the archive's intermediates hold a copy of the app that
# LaunchServices registers, and in the shared DerivedData it outlives the run.
xcodebuild -project "$ROOT/ClangNotch.xcodeproj" -scheme ClangNotch -configuration Release \
    -archivePath "$work/ClangNotch.xcarchive" -derivedDataPath "$work/dd" DEVELOPMENT_TEAM="$team" \
    -allowProvisioningUpdates -quiet archive

cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>developer-id</string>
    <key>teamID</key><string>$team</string>
    <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
PLIST
# Re-signs with the Developer ID, a secure timestamp and no get-task-allow.
xcodebuild -exportArchive -archivePath "$work/ClangNotch.xcarchive" -exportPath "$work/export" \
    -exportOptionsPlist "$work/export.plist" -allowProvisioningUpdates -quiet
app="$work/export/ClangNotch.app"
check_energy_helper "$app" "$team"
check_terminal_helper "$app" "$team"

ditto -c -k --keepParent "$app" "$work/ClangNotch.zip"
notarize "$work/ClangNotch.zip"
xcrun stapler staple -q "$app"

# Made in the work folder and moved out only once it passes, so a failed run never leaves
# an unnotarized image under the release's name.
image="$work/ClangNotch.dmg"
mkdir "$work/dmg"
ditto "$app" "$work/dmg/ClangNotch.app"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -volname ClangNotch -srcfolder "$work/dmg" -format UDZO "$image" -quiet
codesign --sign "$identity_hash" --timestamp "$image"
notarize "$image"
xcrun stapler staple -q "$image"

spctl --assess --type execute -vv "$app"
spctl --assess --type open --context context:primary-signature -vv "$image"
mkdir -p "$(dirname "$OUT")"
mv -f "$image" "$OUT"
version=$(defaults read "$app/Contents/Info.plist" CFBundleShortVersionString)
build=$(defaults read "$app/Contents/Info.plist" CFBundleVersion)
# Kept so a user's crash or hang report can be read back to functions.
symbols="$HOME/Library/Developer/ClangNotch-dSYMs/$version-$build"
mkdir -p "$symbols" && cp -R "$work/ClangNotch.xcarchive/dSYMs/." "$symbols/"
echo "Symbols: $symbols"
echo "Ready: $OUT ($version, build $build)"
