#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
build="$project/.build"
upstream="$build/idevice-source"
revision=c8fff6d7fb2690eaeb591ce510754effa7b1e19b

mkdir -p "$build/idevice"
if [[ ! -d "$upstream/.git" ]]; then
    git init -q "$upstream"
fi
if ! git -C "$upstream" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git -C "$upstream" fetch --depth 1 https://github.com/jkcoxson/idevice.git "$revision"
fi
git -C "$upstream" checkout --quiet --detach "$revision"

patch="$project/scripts/verify-existing-pair.patch"
if ! git -C "$upstream" apply --reverse --check "$patch" 2>/dev/null; then
    git -C "$upstream" apply "$patch"
fi

IPHONEOS_DEPLOYMENT_TARGET=27.0 CARGO_TARGET_DIR="$build/cargo" \
    cargo build --locked --manifest-path "$upstream/Cargo.toml" \
    --release --target aarch64-apple-ios -p idevice-ffi \
    --no-default-features --features ring,tunnel_tcp_stack,dvt,location_simulation

cp "$upstream/ffi/idevice.h" "$build/idevice/"
cp "$upstream/LICENSE.txt" "$build/idevice/"
cp "$build/cargo/aarch64-apple-ios/release/libidevice_ffi.a" "$build/idevice/"
