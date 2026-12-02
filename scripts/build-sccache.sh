#!/usr/bin/env bash
# Build sccache from our fork and package it for one host. Mirrors
# [tool.sccache.source] in nano-ros's nros-sdk-index.toml (phase-596 W6b).
#
#   build-sccache.sh <version> <host-key> <upstream>  ->  dist/sccache-<host>.tar.zst
#
# `upstream` is a full 40-hex COMMIT on NEWSLabNTU/sccache (a patch line such
# as `nano-ros-v0.17.0-patches`, carried on mozilla's release tag). It is
# fetched by sha, so the build is exactly that commit. 0.17.0-nros2 is the
# first: SCCACHE_BASEDIRS applied to Rust hash keys, so a crate built from two
# checkout paths shares one cache entry.
#
# Linux is built for the host's own `*-unknown-linux-musl` triple, as mozilla
# releases it: statically linked, no PT_INTERP, no DT_NEEDED, so the dist has
# no glibc floor. OpenSSL is vendored (built with musl-gcc), the same feature
# upstream's release job passes. macOS is a native build; the workflow's
# MACOSX_DEPLOYMENT_TARGET sets its floor.
set -euo pipefail

usage="usage: build-sccache.sh <version> <host-key> <40-hex commit on NEWSLabNTU/sccache>"
version="${1:?$usage}"
host="${2:?$usage}"
upstream="${3:?$usage}"
FORK=https://github.com/NEWSLabNTU/sccache

[[ "$upstream" =~ ^[0-9a-f]{40}$ ]] \
    || { echo "error: upstream must be a full commit sha on $FORK, got '$upstream'" >&2; exit 1; }

root="$(pwd)"
src="$root/sccache-src"
prefix="$root/out/sccache"
rm -rf "$src" "$prefix"
mkdir -p "$prefix/bin" "$root/dist"

git init -q "$src"
git -C "$src" fetch --depth 1 "$FORK" "$upstream"
git -C "$src" checkout -q FETCH_HEAD
got="$(git -C "$src" rev-parse HEAD)"
[ "$got" = "$upstream" ] || { echo "error: fetched $got, wanted $upstream" >&2; exit 1; }
echo "sccache $version: building $FORK at $upstream for $host"

features=(--features=openssl/vendored)
case "$host" in
    linux-x86_64) target=x86_64-unknown-linux-musl ;;
    linux-arm64) target=aarch64-unknown-linux-musl ;;
    macos-arm64) target=aarch64-apple-darwin ;;
    *) echo "error: unknown host key '$host'" >&2; exit 1 ;;
esac

if [[ "$host" == linux-* ]]; then
    if ! command -v musl-gcc >/dev/null; then
        sudo apt-get update -qq
        sudo apt-get install -y -qq musl-tools
    fi
    cc_var="CC_${target//-/_}"
    export "$cc_var=musl-gcc"
fi
rustup target add "$target"

(cd "$src" && CARGO_PROFILE_RELEASE_LTO=true \
    cargo build --locked --release --bin sccache --target "$target" "${features[@]}")

bin="$src/target/$target/release/sccache"
cp "$bin" "$prefix/bin/sccache"
cp "$src/LICENSE" "$prefix/LICENSE"

# The dist promises "statically linked" on Linux (the index's `floor = { none
# = ... }`): refuse to package anything else.
if [[ "$host" == linux-* ]]; then
    if readelf -lW "$prefix/bin/sccache" | grep -q 'INTERP'; then
        echo "error: $prefix/bin/sccache has a PT_INTERP: not static" >&2; exit 1
    fi
    if readelf -dW "$prefix/bin/sccache" | grep -q 'NEEDED'; then
        echo "error: $prefix/bin/sccache has DT_NEEDED entries: not static" >&2; exit 1
    fi
fi
"$prefix/bin/sccache" --version

tar --use-compress-program "zstd -19 -T0" \
    -cf "dist/sccache-${host}.tar.zst" -C "$prefix" .
echo "built dist/sccache-${host}.tar.zst"
