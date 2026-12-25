#!/bin/bash
# Mechanical checks for mistakes that kept coming back. Each message says what to write instead.
#   tools/check.sh           lines added in the staged diff (the pre-commit hook runs this)
#   tools/check.sh --all     the whole tree
# Errors stop the commit; warnings only print.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"

# What the checks that read whole files look at: with --all this tree, else the commit's own
# content, as the tree can hold another session's edits or a file left out of the commit.
tree=.
if [ "${1:-}" != "--all" ]; then
    export_folder=$(cd "$(mktemp -d)" && pwd -P)
    trap 'rm -rf "$export_folder"' EXIT
    tree=$export_folder/tree
    git ls-files -z -- ClangNotch ClangNotchMobile tests tools \
        | git checkout-index -z --stdin --prefix="$tree/" || { echo "error: the staged files could not be read" >&2; exit 1; }
fi

# file:line:text for every line to look at: the whole tree with --all, else the lines the
# staged diff adds. The pattern is matched against the text alone.
if [ "${1:-}" = "--all" ]; then
    candidates() { grep -rn '' $1 2>/dev/null; }
else
    candidates() {
        git diff --cached -U0 --diff-filter=AM -- $1 | awk '
            /^\+\+\+ b\// { file = substr($0, 7); next }
            /^@@/ { split($3, a, ","); line = substr(a[1], 2) + 0; next }
            /^\+/ { print file ":" line ":" substr($0, 2); line++; next }
            /^ / { line++ }'
    }
fi
lines() {
    candidates "$1" | RE="$2" awk 'BEGIN { re = ENVIRON["RE"] }
        { i = index($0, ":"); rest = substr($0, i + 1); j = index(rest, ":")
          if (substr(rest, j + 1) ~ re) print }'
}

errors=0
report() {  # level, message, hits
    [ -z "$3" ] && return
    echo "$1: $2"
    echo "$3" | sed 's/^/    /' | cut -c1-200
    [ "$1" = "error" ] && errors=$((errors + 1))
}

report error 'Settings text: write menu paths with "→" and lists with commas, not ->, › or ·. The notch screens may use · (not ->).' \
    "$(lines "ClangNotch/Views/Settings ClangNotch/Views/Tutorial" 'L\("[^"]*(›|->|·)')"

ARROW='Paths and renames in the apps and the public documents take "→", not "->" (user, 2026-12-08).'
report error "$ARROW" "$(lines "ClangNotch/Views ClangNotchMobile/Sources" 'L\("[^"]*->')"
report error "$ARROW" "$(lines "README.md README.ko.md MOBILE.md MOBILE.ko.md PRIVACY.md PRIVACY.ko.md SECURITY.md" ' -> ')"

# The settings views plus the two network ones that live outside Settings/.
SETTINGS_TEXT="ClangNotch/Views/Settings ClangNotch/Views/Network/TWorldUsageView.swift ClangNotch/Views/Network/TetherPlaceViews.swift"
report error 'Settings text: in Korean write 맥, 아이폰, 아이패드 and 메뉴 막대 (not Mac, iPhone, iPad, 메뉴바); macOS stays macOS.' \
    "$(lines "$SETTINGS_TEXT" 'L\("[^"]*(Mac|iPhone|iPad|메뉴바)')"
report error 'Settings text: write 에어팟 맥스 in full, never 맥스 alone.' \
    "$(lines "$SETTINGS_TEXT" 'L\("[^"]*맥스' | awk '{ s = $0; gsub(/에어팟 맥스/, "", s); if (s ~ /맥스/) print }')"

# Checked by file, since a caption spans lines: a SettingToggle's caption and a Text(L(…)) styled
# .caption, of three words or more (labels and statuses like 감지됨 stay bare).
if [ "${1:-}" = "--all" ]; then
    caption_files=$(ls ClangNotch/Views/Settings/*.swift; echo "$SETTINGS_TEXT" | tr ' ' '\n' | grep '\.swift$')
else
    caption_files=$(git diff --cached --name-only --diff-filter=AM -- $SETTINGS_TEXT | grep '\.swift$')
fi
report error 'Settings text: end a description with a period, in both languages ("… 표시.", "… shows.").' \
    "$([ -n "$caption_files" ] && cd "$tree" && perl -0777 -ne '
        my $L = qr/L\(\s*"((?:[^"\\]|\\.)*)"\s*,\s*"((?:[^"\\]|\\.)*)"\s*\)/;
        my ($s, @hits) = ($_);
        while (/SettingToggle\(\s*$L\s*,\s*(?:[^,]*?\?\s*)?$L/g) { push @hits, [$-[3], $3, $4] }
        while (/Text\(\s*$L\s*\)\s*\.font\(\.caption\)/g) { push @hits, [$-[1], $1, $2] }
        for (@hits) {
            my ($pos, $ko, $en) = @$_;
            next if (() = $ko =~ / /g) < 2 or ($ko =~ /[.…]$/ and $en =~ /[.…]$/);
            print "$ARGV:", 1 + (() = substr($s, 0, $pos) =~ /\n/g), ":$ko\n";
        }' $caption_files)"

report error \
    'Notch text: no guide sentences ("~하면 여기에 표시됩니다"). Hide the empty part or leave it blank; keep labels to a few words.' \
    "$(lines "$(ls -d ClangNotch/Views/*/ | grep -v '/Settings/$' | tr '\n' ' ')" 'L\("[^"]*(니다|세요|어요|해요)\.?"')"

report error 'App text: write 세션 ("세션이 작업을 끝내면", "끝낸 세션"), not 턴.' \
    "$(lines "ClangNotch" 'L\("[^"]*턴' | grep -v '패턴')"

report error 'Settings text: call it a 드롭다운 (복사 드롭다운), not 방울.' \
    "$(lines "ClangNotch/Views/Settings" 'L\("[^"]*방울')"

# .hidden (and showsIndicators: false) still lets macOS bring a scroller back, as when a playing
# track grew the open notch past its height (2026-12-04).
report error 'Notch views: hide scroll bars with .scrollIndicators(.never), not .hidden or showsIndicators: false.' \
    "$(lines "$(ls -d ClangNotch/Views/*/ | grep -v '/Settings/$' | tr '\n' ' ')" '(scrollIndicators\(\.hidden|showsIndicators: *false)')"

# Other sessions run test copies of the app; killing by name takes those down too.
report error 'Scripts: kill the one instance by its pid (pgrep -f "^/Applications/ClangNotch.app/..."), never pkill or killall.' \
    "$(lines "tools" '(^|[;&|])[[:space:]]*(pkill|killall)([[:space:]]|$)')"

report error 'Scripts: "| grep -q" fails under pipefail when the writer is still writing (SIGPIPE). Read the output into a variable and test it, or use grep without -q.' \
    "$(lines "tools" '\|[[:space:]]*grep[[:space:]]+(-[a-zA-Z]*q|--quiet)' | grep -v -e '^[^:]*:[0-9]*:[[:space:]]*#' -e '^tools/check.sh:')"

# Checked by whole files.
report error 'Accessibility: check it with AccessibilityAccess.isGranted, not AXIsProcessTrusted(): from macOS 27.3 that is also true when only some apps are allowed, and the event taps then fail.' \
    "$(cd "$tree" && grep -rn --include='*.swift' 'AXIsProcessTrusted()' ClangNotch | grep -v 'ClangNotch/Core/KeyboardLock/AccessibilityAccess.swift')"
report error 'Event taps: an active tap handles .tapDisabledByTimeout / .tapDisabledByUserInput with EventTapRecovery.tapWasDisabled(tap), not CGEvent.tapEnable(…, enable: true): re-enabled without Accessibility it freezes the keyboard and mouse.' \
    "$(cd "$tree" && grep -rl --include='*.swift' 'tapDisabledByTimeout' ClangNotch | xargs grep -l '\.defaultTap' 2>/dev/null | xargs grep -L 'EventTapRecovery.tapWasDisabled' 2>/dev/null)"

report error 'AudioObjectRemovePropertyListenerBlock never matches a Swift closure (each pass bridges a new block), so the listener stays. Use AudioObjectAddPropertyListener / RemovePropertyListener with a static AudioObjectPropertyListenerProc.' \
    "$(lines "ClangNotch ClangNotchMobile" 'AudioObjectRemovePropertyListenerBlock')"

report warning 'repeatForever: fine for a fixed view; on a view whose SF Symbol name changes it redraws at display rate for good (the 30% CPU usage-card bug). Keep the symbol name fixed.' \
    "$(lines "ClangNotch" '\.repeatForever\(')"

report warning 'notchVM.fold(): a dropdown that ends goes through restorePeek() or foldPeek(), which hand the notch to the next notice; a bare fold left notices that never came down (tests/NotchDropdownModelChecks.swift).' \
    "$(lines "ClangNotch/Views" 'notchVM\.fold\(\)')"

report warning 'notchVM.close(): close the open notch with closeNotch(), which lets its notices go; one left set held back every later Done.' \
    "$(lines "ClangNotch/Views" 'notchVM\.close\(\)')"

report error 'layoutPriority() before a padding or frame: the wrapper hides it from the stack, which then squeezed the folder and branch names to one letter. Put it last.' \
    "$(candidates "ClangNotch ClangNotchMobile" | awk '
        { i = index($0, ":"); rest = substr($0, i + 1); j = index(rest, ":"); text = substr(rest, j + 1) }
        text ~ /^[[:space:]]*\.(padding|frame)\(/ && before { print }
        text ~ /layoutPriority\(.*\)\.(padding|frame)\(/ { print }
        { before = text ~ /\.layoutPriority\([^)]*\)[[:space:]]*$/ }')"

# A line marked allow-print is one that must print: debugLog itself, or a script embedded in a string.
report warning 'print(: app logging goes through debugLog() so release builds stay quiet. A print that must stay (debugLog itself, a script in a string) gets an allow-print comment on its line.' \
    "$(lines "ClangNotch" '^[[:space:]]*print\(' | grep -v 'allow-print')"

report error 'Process: start a program by a path that is not a literal /usr/bin, /bin, /usr/sbin or /sbin one through DisclaimedLaunch.configure, so it does not get this app'"'"'s privacy grants (Accessibility, Input Monitoring, Location).' \
    "$(lines "ClangNotch" 'executableURL = (URL\(fileURLWithPath: [a-z]|[a-z][A-Za-z]*URL$|[a-z][A-Za-z]*$)' | grep -v 'Core/Update/UpdateInstaller.swift:.*fileURLWithPath: executable)' | grep -v 'Core/Helpers/DisclaimedLaunch.swift' | grep -v 'Core/Media/NowPlayingMonitor.swift:.*executableURL = perl$')"
report error 'posix_spawn: call DisclaimedLaunch.disclaim(&attributes) before it and start nothing when it fails, so the child does not get this app'"'"'s privacy grants.' \
    "$(cd "$tree" && grep -rl --include='*.swift' 'posix_spawnp\{0,1\}(' ClangNotch | xargs grep -L 'disclaim(&attributes)' 2>/dev/null)"
report error 'ClangNotch/Shared is compiled into the Windows app too: import Foundation only, and no Darwin-only calls (autoreleasepool, memmem, gmtime_r, timegm, makeFileSystemObjectSource). Mac-only code stays outside Shared.' \
    "$(lines "ClangNotch/Shared" '^import [A-Za-z]|autoreleasepool|memmem\(|gmtime_r\(|timegm\(|makeFileSystemObjectSource' | grep -v ':import Foundation$')"
report error 'sqlite3: pass "-init", "/dev/null" first; the sqlite3 shell runs ~/.sqliterc otherwise.' \
    "$(lines "ClangNotch" '"/usr/bin/sqlite3"' | grep -v '"-init", "/dev/null"')"
report error 'Hooks reach the app on HookSocket (a Unix socket), not a 127.0.0.1 port another account could take.' \
    "$(lines "ClangNotch" 'http://127\.0\.0\.1|hostPort\(host: "127')"
report error 'An SSH tunnel (-R) ends at HookSocket.remotePath: on HookSocket.path a host'"'"'s request looks like one from this Mac (an approval it never asked for).' \
    "$(lines "ClangNotch" '"-R".*HookSocket\.path')"

# Checked by whole files: the sidebar search lists rows by id (SettingsIndex.swift); a row
# whose mark was dropped, or an index entry for a row that is gone, finds nothing.
report error 'Settings search: every .settingsRow("id") needs a SettingsItem with that id in Core/Settings/SettingsIndex.swift, and every SettingsItem a row marked with it (tab rows: "tab." + mode).' \
    "$(cd "$tree" && python3 - <<'PY'
import re, glob
rows = set()
for f in glob.glob("ClangNotch/Views/**/*.swift", recursive=True):
    rows |= set(re.findall(r'settingsRow\("([^"]+)"\)', open(f).read()))
index = open("ClangNotch/Core/Settings/SettingsIndex.swift").read()
items = set(re.findall(r'SettingsItem\("([^"]+)"', index)) - {"tab."} | {"tab." + m for m in re.findall(r'\btab\("([^"]+)"', index)}
modes = re.search(r"case (ai, [^\n]+)", open("ClangNotch/Views/Notch/NotchMode.swift").read()).group(1)
rows |= {"tab." + m.strip() for m in modes.split(",") if m.strip() != "ai"}
for i in sorted(rows - items): print("no index entry: " + i)
for i in sorted(items - rows): print("no row marked: " + i)
PY
)"

if [ "${1:-}" != "--all" ]; then
    # Nothing without a log, which a Claude Code hook writes (tools/session-edits.py).
    report error 'Another Claude session edited these files and has not committed them. Commit only what is yours, or, when its edits belong in this commit too: ALLOW_OTHER_EDITS=1 git commit …' \
        "$(python3 tools/session-edits.py check)"
fi

# Staged files only: --all is followed by the checks themselves (tools/release.sh).
if [ "${1:-}" != "--all" ]; then
    typecheck() {
        python3 "$tree/tests/run_standalone_checks.py" --typecheck "$@" 2>"$export_folder/stderr" \
            || echo "tests/run_standalone_checks.py: $(tail -1 "$export_folder/stderr")"
    }
    staged=$(git diff --cached --name-only --no-renames --diff-filter=AMD -- 'ClangNotch/*.swift' 'ClangNotchMobile/*.swift' \
        'tests/*.swift' tests/run_standalone_checks.py)
    report error 'A stand-alone check no longer compiles with this change: bring tests/ along, and commit every file they use (python3 tests/run_standalone_checks.py runs them).' \
        "$([ -n "$staged" ] && typecheck $staged | sed "s|$tree/||g")"
fi

exit $((errors > 0))
