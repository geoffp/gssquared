#!/usr/bin/env bash
# Install what scripts/linux-smoke/smoke.sh needs: roughly what a GNOME desktop
# already has (mutter, Mesa, libdecor and a plugin, fonts) plus python3
# for the debug client. Nothing GSSquared-specific: the AppImage must bring the
# rest. Meant for throwaway containers (see run.sh), not for a desktop.
set -euo pipefail
. /etc/os-release
case "$ID" in
ubuntu|debian)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    # Ubuntu 22.04's libdecor (0.1) has only the cairo plugin.
    plugin=libdecor-0-plugin-1-gtk
    apt-cache show "$plugin" >/dev/null 2>&1 || plugin=libdecor-0-plugin-1-cairo
    apt-get install -y -qq --no-install-recommends \
        mutter dbus python3 libdecor-0-0 "$plugin" \
        libgl1-mesa-dri libegl1 libgles2 mesa-vulkan-drivers \
        libxkbcommon0 libwayland-client0 libwayland-cursor0 libwayland-egl1 \
        fontconfig fonts-dejavu-core
    rm -rf /var/lib/apt/lists/* ;;
fedora)
    dnf -y install \
        mutter dbus-daemon python3 libdecor \
        mesa-dri-drivers mesa-vulkan-drivers mesa-libEGL mesa-libGL \
        libxkbcommon fontconfig dejavu-sans-fonts
    dnf clean all ;;
arch)
    pacman -Syu --noconfirm --needed \
        mutter dbus python libdecor gtk3 \
        mesa vulkan-swrast libxkbcommon fontconfig ttf-dejavu
    pacman -Scc --noconfirm ;;
opensuse-tumbleweed|opensuse-leap)
    zypper --non-interactive install --no-recommends \
        mutter dbus-1-daemon dbus-1-tools python3 libdecor-0-0 libdecor \
        Mesa-dri Mesa-libEGL1 Mesa-libGL1 libvulkan_lvp \
        libxkbcommon0 fontconfig dejavu-fonts
    zypper clean -a ;;
*)
    echo "install-deps.sh: don't know how to install packages on $ID" >&2
    exit 2 ;;
esac
