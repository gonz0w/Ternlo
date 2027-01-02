#!/bin/sh
# Hosted Linux runner only. Keep the pinned toolchain outside the checkout.
set -eu
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
archive=lean-4.37.1-linux.tar.zst
digest=dd354d8f12414de3ca9c53290c70c38f4272bd6d6c9b659da24fd3438873bea1
curl --fail --silent --show-error --location --proto '=https' --max-time 180 \
  "https://github.com/leanprover/lean4/releases/download/v4.37.1/$archive" \
  -o "$scratch/$archive"
printf '%s  %s\n' "$digest" "$scratch/$archive" | sha256sum -c -
tar --zstd -xf "$scratch/$archive" -C "$scratch" --exclude='*.a' --exclude='*/src/*'
export PATH="$scratch/lean-4.37.1-linux/bin:$PATH"
python3 -B verification/test_gate.py
python3 -B verification/gate.py
