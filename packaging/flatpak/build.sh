#!/usr/bin/env bash
# Build GSSquared as a Flatpak bundle, in a container, from a Linux or macOS host
# with podman or docker.
#
#   packaging/flatpak/build.sh [--arch x86_64|aarch64] [--test] [--rebuild]
#
#   --arch      CPU to build for. Default: this machine's, so an Apple Silicon
#               Mac builds aarch64 at full speed. Building x86_64 there runs
#               under emulation and is slow; build it on an x86_64 Linux host
#               instead (gs2-release build --platform flatpak).
#   --test      also smoke-test the bundle (scripts/linux-smoke/smoke.sh)
#   --rebuild   rebuild the builder image and update the runtime and SDK
#
# Writes build/flatpak/gssquared-<version>-Linux-<arch>.flatpak. Users install
# it with `flatpak install --user <file>`, which fetches the freedesktop runtime
# from Flathub if they don't have it.
#
# The first run for an architecture needs the network: it builds the builder
# image and downloads the runtime and SDK (about 1 GB) into the volume
# gs2-flatpak. Later runs work offline. CONTAINER_ENGINE=docker picks docker
# over podman. (Written for the bash 3.2 that macOS ships.)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)

test=0; rebuild=0; arch=$(uname -m)
while [ $# -gt 0 ]; do
    case "$1" in
    --arch)    arch=${2:?--arch needs x86_64 or aarch64}; shift ;;
    --test)    test=1 ;;
    --rebuild) rebuild=1 ;;
    -h|--help) sed -n '2,/^set -e/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *)         echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
case "$arch" in
x86_64|amd64)  arch=x86_64;  platform="--platform linux/amd64" ;;
aarch64|arm64) arch=aarch64; platform="--platform linux/arm64" ;;
*)             echo "unsupported architecture: $arch (use x86_64 or aarch64)" >&2; exit 2 ;;
esac

engine=${CONTAINER_ENGINE:-$(command -v podman || command -v docker || true)}
[ -n "$engine" ] || { echo "needs podman or docker" >&2; exit 2; }

# The build copies the tree without .git, so the version is worked out here and
# handed to CMake in gs2-version.cmake (see the manifest).
out=$repo/build/flatpak
mkdir -p "$out"
patch=$(git -C "$repo" rev-list --count HEAD)
cat >"$out/gs2-version.cmake" <<EOF
set(VERSION_PATCH $patch)
set(GIT_HASH $(git -C "$repo" rev-parse --short HEAD))
EOF
cmake_var() { sed -n "s/^set($1 \"\(.*\)\")/\1/p" "$repo/CMakeLists.txt"; }
bundle=gssquared-$(cmake_var VERSION_MAJOR).$(cmake_var VERSION_MINOR).$patch-Linux-$arch.flatpak

image=gs2-flatpak-builder:$arch
if [ $rebuild = 1 ] || ! $engine image inspect "$image" >/dev/null 2>&1; then
    echo "== building the $image image (needs the network)"
    pull=""; [ $rebuild = 1 ] && pull="--pull"
    $engine build $platform $pull -q -t "$image" -f "$here/Containerfile" "$repo" >/dev/null
fi

echo "== building $bundle"
# --privileged: flatpak-builder and flatpak run sandbox with bwrap, which needs it
# inside a container.
exec $engine run --rm --pull=never $platform --privileged \
    -v "$repo:/src:ro" -v "$out:/out" \
    -v gs2-flatpak:/root/.local/share/flatpak -v gs2-flatpak-builder:/cache \
    "$image" bash /src/packaging/flatpak/in-container.sh "$bundle" "$test" "$rebuild"
