#!/usr/bin/env sh
# Reuse installed Blood 0.0.25, Clang and the supplied linker; no tool installation.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"
: "${BLOODRUNNER_DB:=${TMPDIR:-/tmp}/bloodrunner-$(id -u)-db}"
: "${BLOODRUNNER_CACHE:=${TMPDIR:-/tmp}/bloodrunner-$(id -u)-cache}"
export BLOOD_TOOLCHAIN=local BLOOD_OFFLINE=1 XDG_CACHE_HOME="$BLOODRUNNER_CACHE"
version=$(blood --version)
case "$version" in "blood 0.0.25"*) ;; *) echo "Expected Blood 0.0.25, found $version" >&2; exit 1 ;; esac
: "${BLOODRUNNER_FIXTURE_DB:=$BLOODRUNNER_DB-fixture}"
mkdir -p "$BLOODRUNNER_DB" "$BLOODRUNNER_FIXTURE_DB" "$BLOODRUNNER_CACHE" build
mode=${1:-linux}
if [ "$mode" = windows ]; then
  win_cc=${BLOOD_CC:?set unwrapped Clang for the Windows target}
  win_lib=${LIB:?set semicolon-separated existing MSVC, UM and UCRT x64 library directories}
  # Unit tests run natively on Linux; use its normal wrapped compiler and headers.
  unset BLOOD_CC LIB
fi
blood --db "$BLOODRUNNER_DB" check --all-errors
blood --db "$BLOODRUNNER_DB" test --show-output
case "$mode" in
 linux)
   blood --db "$BLOODRUNNER_DB" build bloodrunner.main --dev -o "$root/build/bloodrunner"
   (
     cd "$root/tests/fixture"
     mkdir -p build
     blood --db "$BLOODRUNNER_FIXTURE_DB" build fixture.main --dev -o "$PWD/build/bloodrunner-fixture"
   )
   ;;
 windows)
   export BLOOD_CC="$win_cc" LIB="$win_lib"
   blood --db "$BLOODRUNNER_DB" build bloodrunner.main --dev --target x86_64-pc-windows-msvc -o "$root/build/bloodrunner-windows.exe"
   (
     cd "$root/tests/fixture"
     mkdir -p build
     blood --db "$BLOODRUNNER_FIXTURE_DB" build fixture.main --dev --target x86_64-pc-windows-msvc -o "$PWD/build/bloodrunner-fixture.exe"
   )
   ;;
 *) echo "Use linux or windows" >&2; exit 2 ;;
esac
