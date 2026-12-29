#!/bin/sh
set -eu
cd "$(dirname "$0")"
arch=$(docker version --format '{{.Server.Arch}}')
case "$arch" in
  arm64) target=aarch64 ;;
  amd64) target=x86_64 ;;
  *) echo "unsupported Linux target" >&2; exit 1 ;;
esac
dir=$(mktemp -d)
trap 'rm -f "$dir/worker" "$dir/Dockerfile"; rmdir "$dir"' EXIT
zig cc -target "$target-linux-musl" -static -O2 -Wall -Wextra -Werror -o "$dir/worker" worker.c
cp Dockerfile "$dir/"
docker build --network none --quiet "$dir"
