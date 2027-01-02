#!/usr/bin/env sh
# Extract only the two pinned translation units. Never patch the reference installation.
set -eu
src=${1:?pass the upstream checkout}
out=${2:?pass a fresh output directory}
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
pin=8326b562193de2755c46e908ac4809fec089aa58
test "$(git -C "$src" rev-parse HEAD)" = "$pin" || { echo "Wrong upstream revision" >&2; exit 1; }
case "$(blood --version)" in "blood 0.0.25"*) ;; *) echo "Expected Blood 0.0.25" >&2; exit 1 ;; esac
mkdir "$out"
out=$(CDPATH= cd -- "$out" && pwd)
mkdir -p "$out/src" "$out/tools/server"
git -C "$src" show "$pin:tools/server/server-context.cpp" > "$out/tools/server/server-context.cpp"
git -C "$out" apply --no-index "$root/stream-ids.patch"
git -C "$src" show "$pin:src/llama-moe-cache.cpp" > "$out/src/llama-moe-cache.cpp"
git -C "$out" apply --no-index "$root/graph.patch"
git -C "$out" apply --no-index "$root/profile.patch"
git -C "$src" show "$pin:scripts/moe-cache-tune.py" > "$out/moe-cache-tune.py"
cd "$root"
export BLOOD_TOOLCHAIN=local BLOOD_OFFLINE=1
blood --db "${BLOODRUNNER_DB:?set a private query database}-expert" build expert_schedule \
    --release --emit cdylib --emit-header "$out/br_expert.h" \
    --target x86_64-pc-windows-msvc -o "$out/br_expert.dll"
test -s "$out/br_expert.lib"
cp "$root/link.ps1" "$out/"
