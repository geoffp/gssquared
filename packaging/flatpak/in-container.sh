#!/usr/bin/env bash
# The part of build.sh that runs in the builder container. The repo is at /src
# (read-only), build/flatpak at /out, installed runtimes and flatpak-builder's
# cache in volumes.
#
#   in-container.sh BUNDLE TEST REBUILD
set -euo pipefail
bundle=$1 test=$2 rebuild=$3
manifest=/src/packaging/flatpak/net.gssquared.GSSquared.yml
app_id=$(basename "$manifest" .yml)
arch=$(uname -m)

# The runtime, SDK, GL drivers and SDK extensions the manifest names, from
# Flathub. Only needs the network when one is missing, or with --rebuild.
version=$(sed -n "s/^runtime-version: *'\(.*\)'/\1/p" "$manifest")
extensions=$(sed -n 's/^ *- \(org\.freedesktop\.Sdk\.Extension\.[A-Za-z0-9_]*\) *$/\1/p' "$manifest")
refs=()
missing=$rebuild
for r in org.freedesktop.Platform org.freedesktop.Sdk org.freedesktop.Platform.GL.default $extensions; do
    refs+=("$r//$version")
    flatpak --user info "$r//$version" >/dev/null 2>&1 || missing=1
done
if [ "$missing" = 1 ]; then
    echo "== installing the freedesktop $version runtime and SDK (needs the network)"
    flatpak --user remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    flatpak --user install -y --noninteractive flathub "${refs[@]}"
fi

echo "== flatpak-builder (log: build/flatpak/flatpak-builder-$arch.log)"
flatpak-builder --user --disable-rofiles-fuse --disable-updates --force-clean --ccache \
    --state-dir="/cache/$arch/state" --repo="/cache/$arch/repo" "/cache/$arch/build-dir" "$manifest" \
    >"/out/flatpak-builder-$arch.log" 2>&1 || { tail -40 "/out/flatpak-builder-$arch.log"; exit 1; }
flatpak build-bundle --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo \
    "/cache/$arch/repo" "/out/$bundle" "$app_id"
echo "== wrote build/flatpak/$bundle"

if [ "$test" = 1 ]; then
    rm -rf "/out/smoke-$arch"  # no leftovers from earlier runs
    bash /src/scripts/linux-smoke/smoke.sh "/out/$bundle" "/out/smoke-$arch"
fi
