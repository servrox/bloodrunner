#!/usr/bin/env sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source=${1:?pass the path to a clean disposable checkout}
pin=8326b562193de2755c46e908ac4809fec089aa58
test "$(git -C "$source" rev-parse HEAD)" = "$pin" || { echo "Wrong upstream revision" >&2; exit 1; }
test -z "$(git -C "$source" status --porcelain --untracked-files=normal)" || { echo "Refusing a dirty source checkout" >&2; exit 1; }
git -C "$source" apply --check "$root/patches/0001-msvc-cuda-constexpr.patch"
git -C "$source" apply "$root/patches/0001-msvc-cuda-constexpr.patch"
echo "Verified patch applied to pinned source."
