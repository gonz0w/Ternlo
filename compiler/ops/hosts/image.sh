#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")/../.."
mkdir -p _build/m14
docker build -t ternlo-host:14 ops/hosts
cd _build/m14
test ! -e disk.raw || { echo "Refusing to overwrite the guest backing disk" >&2; exit 1; }
id=$(docker create ternlo-host:14)
trap 'docker container rm "$id" >/dev/null' EXIT
docker cp "$id:/kernel" kernel
docker cp "$id:/ramdisk" ramdisk
docker export "$id" | docker run -i --rm ternlo-host:14 sh -ec '
 mkdir /fs
 tar -C /fs -xf -
 test -x /fs/boot-host
 truncate -s 6G /disk
 mkfs.ext4 -q -F -d /fs /disk >&2
 gzip -1c /disk
' >disk.gz
gzip -dc disk.gz >disk.raw
