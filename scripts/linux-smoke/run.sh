#!/usr/bin/env bash
# Smoke-test a Linux AppImage on several distros, in containers, from a Linux or
# macOS host with podman or docker.
#
#   scripts/linux-smoke/run.sh [options] APPIMAGE
#
#   --distro NAME   test only this distro (repeatable). Default: all of
#                     ubuntu-22.04     oldest supported: the release build host
#                     ubuntu-lts       current LTS        (ubuntu:latest)
#                     ubuntu-rolling   newest release     (ubuntu:rolling)
#                     fedora-previous  the release before fedora-latest
#                     fedora-latest    newest release     (fedora:latest)
#                     opensuse         rolling            (opensuse/tumbleweed)
#                     arch             rolling            (archlinux:latest)
#                   Fixed versions work too: ubuntu-24.04, fedora-44, ...
#   --rebuild       rebuild the distro images from the newest base images
#   --logs DIR      where to put logs (default: build/linux-smoke)
#
# The first run builds one image per distro (gs2-linux-smoke:NAME) with the test's
# packages installed; that needs the network. Later runs use those images and
# work offline. The moving names (ubuntu-lts, fedora-latest, ...) are resolved
# when an image is built, so run with --rebuild now and then (monthly, say) to
# pick up updates and new releases. Each test prints the version it ran on.
#
# Each test runs the AppImage under headless mutter (GNOME's compositor) and
# checks that it starts, answers on its debug socket, draws libdecor title-bar
# decorations, and quits cleanly. See smoke.sh.
#
# macOS: needs a podman machine, Docker Desktop, or similar. On Apple Silicon
# the x86_64 AppImage runs under emulation, which is slow but works.
# Set CONTAINER_ENGINE=docker to prefer docker when both are installed.
# (Written for the bash 3.2 that macOS ships.)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)

fedora=registry.fedoraproject.org/fedora
ubuntu=docker.io/library/ubuntu

distros=""
rebuild=0
logs="$repo/build/linux-smoke"
appimage=""
while [ $# -gt 0 ]; do
    case "$1" in
    --distro)  distros="$distros ${2:?--distro needs a name}"; shift ;;
    --rebuild) rebuild=1 ;;
    --logs)    logs=${2:?--logs needs a directory}; shift ;;
    -h|--help) sed -n '2,/^set -e/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*)        echo "unknown option: $1" >&2; exit 2 ;;
    *)         appimage=$1 ;;
    esac
    shift
done
[ -n "$appimage" ] || { echo "usage: $0 [--distro NAME]... [--rebuild] [--logs DIR] APPIMAGE" >&2; exit 2; }
[ -f "$appimage" ] || { echo "no such file: $appimage" >&2; exit 2; }
[ -n "$distros" ] || distros="ubuntu-22.04 ubuntu-lts ubuntu-rolling fedora-previous fedora-latest opensuse arch"

engine=${CONTAINER_ENGINE:-$(command -v podman || command -v docker || true)}
[ -n "$engine" ] || { echo "needs podman or docker" >&2; exit 2; }

ai_dir=$(cd "$(dirname "$appimage")" && pwd)
ai_name=$(basename "$appimage")
mkdir -p "$logs"
logs=$(cd "$logs" && pwd)
# Always x86_64: that's what the AppImage is, whatever the host.
platform="--platform linux/amd64"
# --rebuild also fetches the newest base images.
if [ $rebuild = 1 ]; then build_pull=--pull run_pull=always; else build_pull="" run_pull=missing; fi

# Print the base image for a distro name, or why there isn't one.
base_image() {
    local latest
    case "$1" in
    ubuntu-lts)      echo "$ubuntu:latest" ;;
    ubuntu-rolling)  echo "$ubuntu:rolling" ;;
    ubuntu-[0-9]*)   echo "$ubuntu:${1#ubuntu-}" ;;
    fedora-latest)   echo "$fedora:latest" ;;
    fedora-previous)
        # Ask fedora:latest which release it is.
        latest=$($engine run --rm --pull=$run_pull $platform "$fedora:latest" \
                 sh -c '. /etc/os-release; echo "$VERSION_ID"') \
            || { echo "can't run $fedora:latest to find its version"; return 1; }
        echo "$fedora:$((latest - 1))" ;;
    fedora-[0-9]*)   echo "$fedora:${1#fedora-}" ;;
    opensuse)        echo "registry.opensuse.org/opensuse/tumbleweed:latest" ;;
    arch)            echo "docker.io/library/archlinux:latest" ;;
    *)               echo "unknown distro"; return 1 ;;
    esac
}

# Test the AppImage on one distro, first building the distro's image if there
# is none yet (or with --rebuild). On failure, $why says what went wrong.
test_distro() {
    local d=$1 tag=gs2-linux-smoke:$1 base
    if [ $rebuild = 1 ] || ! $engine image inspect "$tag" >/dev/null 2>&1; then
        base=$(base_image "$d") || { why=$base; return 1; }
        echo "== building $tag from $base (needs the network)"
        why="image build failed; see $logs/build-$d.log"
        $engine build $platform $build_pull -q -t "$tag" --build-arg BASE="$base" \
            -f "$here/Containerfile" "$here" >"$logs/build-$d.log" 2>&1 || return 1
    fi
    why="logs: $logs/$d"
    rm -rf "${logs:?}/$d"
    # seccomp/label/apparmor/SYS_ADMIN: libdecor's GTK plugin loads its icons
    # through glycin, which sandboxes itself with bwrap; that can't start in a
    # default container. A real desktop doesn't have this problem.
    $engine run --rm --pull=never $platform \
        --security-opt seccomp=unconfined --security-opt label=disable \
        --security-opt apparmor=unconfined --cap-add SYS_ADMIN \
        -v "$repo:/src:ro" -v "$ai_dir:/ai:ro" -v "$logs:/logs" \
        "$tag" bash /src/scripts/linux-smoke/smoke.sh "/ai/$ai_name" "/logs/$d"
}

results=""
failed=0
for d in $distros; do
    if test_distro "$d"; then
        results="$results\n  ok    $d"
    else
        results="$results\n  FAIL  $d ($why)"; failed=1
    fi
    echo
done

printf "== %s%b\n" "$ai_name" "$results"
exit $failed
