#!/bin/sh
# Run from compiler/. Use the local Hex archive cache only.
set -eu
out="$PWD/_build/m16/h2"
mkdir -p "$out/ebin"
export ERL_LIBS="$out"
build() {
    src="$HOME/.hex/packages/hexpm/$1.tar"
    echo "$2  $src" | shasum -a 256 -c -
    dir="$out/${1%-*}"
    mkdir -p "$dir"
    tar -xOf "$src" contents.tar.gz | tar -xz -C "$dir"
    erlc -W0 +deterministic -I "$dir/include" -o "$dir/ebin" "$dir"/src/*.erl
    cp "$dir"/ebin/* "$out/ebin/"
    cp "$dir/LICENSE" "$out/ebin/LICENSE-$1"
}
build cowlib-2.16.0 7f478d80d66b747344f0ea7708c187645cfcc08b11aa424632f78e25bf05db51
build ranch-2.2.0 fa0b99a1780c80218a4197a59ea8d3bdae32fbff7e88527d7d8a4787eff4f8e7
build cowboy-2.14.2 569081da046e7b41b5df36aa359be71a0c8874e5b9cff6f747073fc57baf1ab9
erlc +deterministic -o "$out/ebin" ops/hosts/ternlo_h2.erl
