#!/usr/bin/env bash
# Smoke-test a GSSquared AppImage or Flatpak bundle on the distro this runs on.
#
#   scripts/linux-smoke/smoke.sh PACKAGE LOG_DIR
#
# Meant for a throwaway container: run.sh calls it for AppImages, one container
# per distro, and packaging/flatpak/build.sh --test for Flatpak bundles.
#
# Runs the emulator under a headless GNOME compositor (mutter), where libdecor
# has to draw the title bar, and drives it over its debug socket. Passes only if
# it starts, answers, draws window decorations, and quits cleanly.
set -euo pipefail

# Give mutter and the emulator a session bus, as a desktop would.
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    exec dbus-run-session -- bash "$0" "$@"
fi

package=$(realpath "${1:?usage: $0 PACKAGE LOG_DIR}")
log_dir=$(realpath -m "${2:?usage: $0 PACKAGE LOG_DIR}")
repo=$(cd "$(dirname "$0")/../.." && pwd)
app_id=net.gssquared.GSSquared
emu_log=$log_dir/emulator.log
mkdir -p "$log_dir"
. /etc/os-release
echo "== $PRETTY_NAME"

# Flatpak shares $XDG_RUNTIME_DIR/app/$app_id with its sandbox, where
# XDG_RUNTIME_DIR is always /run/user/UID. Use that for both kinds of package.
XDG_RUNTIME_DIR=/run/user/$(id -u)
export XDG_RUNTIME_DIR WAYLAND_DISPLAY=gs2-smoke
unset DISPLAY
sock=$XDG_RUNTIME_DIR/app/$app_id/debug.sock
mkdir -p "$(dirname "$sock")"
chmod 700 "$XDG_RUNTIME_DIR"
rm -f "$sock"

if [[ $package == *.flatpak ]]; then
    flatpak --user install -y --noninteractive --reinstall "$package" >"$log_dir/install.log" 2>&1 \
        || { tail -20 "$log_dir/install.log"; exit 1; }
    run_emulator() {
        flatpak run --env=WAYLAND_DEBUG=client --env=SDL_VIDEO_DRIVER=wayland "$app_id" "$@"
    }
else
    run_emulator() {
        APPIMAGE_EXTRACT_AND_RUN=1 WAYLAND_DEBUG=client SDL_VIDEO_DRIVER=wayland "$package" "$@"
    }
fi

wait_for() { for _ in $(seq 100); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }

echo "== running $(basename "$package") under mutter $(mutter --version 2>&1 | head -1 | cut -d' ' -f2)"
mutter --headless --wayland --no-x11 --wayland-display "$WAYLAND_DISPLAY" \
    --virtual-monitor 1280x800 >"$log_dir/mutter.log" 2>&1 &
mutter_pid=$!
trap 'kill $mutter_pid 2>/dev/null || true' EXIT
wait_for "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" || { echo "mutter did not start"; tail "$log_dir/mutter.log"; exit 1; }

run_emulator --no-quit-confirm --debug "$sock" -p 0 >"$emu_log" 2>&1 &
emu_pid=$!

# Wait for the debug socket, check the emulator answers, then ask it to quit.
client=0
timeout 60 python3 -I - "$repo/clients/python/src" "$sock" >"$log_dir/client.log" 2>&1 <<'PY' || client=$?
import os, sys, time
sys.path.insert(0, sys.argv[1])
from gs2debug import Client
sock = sys.argv[2]
for _ in range(300):
    if os.path.exists(sock):
        break
    time.sleep(0.1)
else:
    sys.exit("debug socket never appeared")
c = Client()
c.connect(sock)
c.hello()
print(c.get_status())
time.sleep(3)  # let a few frames, and the decorations, draw
c.quit()
PY

emu_status="still running after quit"
for _ in $(seq 100); do kill -0 $emu_pid 2>/dev/null || break; sleep 0.1; done
if kill -0 $emu_pid 2>/dev/null; then
    # Hung: record what each thread is blocked in, then kill it.
    for t in /proc/$emu_pid/task/*; do
        echo "$(cat "$t/comm"): $(cat "$t/wchan" 2>/dev/null)"
        cat "$t/stack" 2>/dev/null | head -8
    done >"$log_dir/hang.txt" 2>&1
    kill -9 $emu_pid
else
    emu_status=0; wait $emu_pid || emu_status=$?
fi

fail=0
check() {
    local label=$1; shift
    if "$@"; then echo "  ok    $label"; else echo "  FAIL  $label"; fail=1; fi
}
log_lacks() { ! grep -qE "$1" "$emu_log"; }
subsurfaces=$(grep -c 'wl_subcompositor.*get_subsurface' "$emu_log") || subsurfaces=0

check "libraries resolve (no missing GLIBC/GLIBCXX symbols)" \
    log_lacks "version .(GLIBC|GLIBCXX|CXXABI)_[0-9.]+' not found|error while loading shared libraries"
check "debug protocol: hello, status, quit" [ "$client" = 0 ]
check "emulator exited 0 (got $emu_status)" [ "$emu_status" = 0 ]
check "no libdecor plugin errors" log_lacks 'No plugins found|Failed to load plugin'
check "window decorations drawn ($subsurfaces subsurfaces)" [ "$subsurfaces" -gt 0 ]

if [ $fail = 1 ]; then
    echo "== FAILED on $PRETTY_NAME. Logs in $log_dir"
    grep -vE '^\[[0-9:.]+\] ' "$emu_log" | tail -20 || true  # skip the Wayland trace
    tail -5 "$log_dir/client.log"
    exit 1
fi
echo "== passed on $PRETTY_NAME"
