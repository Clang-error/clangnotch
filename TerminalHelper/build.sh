#!/bin/sh
# build.sh <output> [clang flags…]: the "Terminal helper" build phase and tests/run_terminal_helper_checks.py.
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=$1
shift
xcrun clang -O2 -Wall -Wno-deprecated-declarations "$@" \
  "$here/owner.c" "$here/side.c" "$here/recover.c" "$here/note.c" "$here/trust.c" -lbsm -o "$out"
