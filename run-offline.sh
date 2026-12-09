#!/usr/bin/bash
# Keep Wine, the game and its helper processes inside the same namespace.
set -euo pipefail
umask 077

die() { printf 'cnf-offline: %s\n' "$*" >&2; exit 1; }
usage() {
    printf '%s\n' "Usage: $0 [--sdr | --hdr-from-sdr] [--fsr4] [--no-pr185] [GAME_DIR]" "       $0 [--play | --probe] [GAME_DIR]" "       $0 --check"
}
default_game="$HOME/Games/GTA6.Xbox.v1.0.2.1-CYBERLEEK"
hdr=1
fsr=0
pr185=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --sdr) hdr=0 ;;
        --hdr-from-sdr) hdr=sdr ;;
        --fsr4) fsr=1 ;;
        --no-pr185) pr185=0 ;;
        *) break ;;
    esac
    shift
done
if [[ "${1:-}" != --play ]] && { [[ "$hdr" != 1 ]] || (( fsr || ! pr185 )); }; then
    set -- --play "$@"
fi
mode=${1:---play}
case "$mode" in
    --help|-h) usage; exit 0 ;;
    --check) [[ $# == 1 ]] || { usage >&2; exit 2; } ;;
    --probe|--play)
        [[ $# -le 2 ]] || { usage >&2; exit 2; }
        game_dir=${2:-"$default_game"}
        ;;
    *) usage >&2; exit 2 ;;
esac
[[ $EUID != 0 ]] || die 'run this as your normal user'
base=${XDG_DATA_HOME:-"$HOME/.local/share"}/cnf-offline
[[ "$base" = /* && ! -L "$base" ]] || die 'expected an absolute, non-symlinked runtime directory'
[[ -d "$base" && $(stat -c '%u:%a' -- "$base") = "$EUID:700" ]] ||
    die "missing private runtime directory at $base"
for part in app state; do
    [[ -d "$base/$part" && ! -L "$base/$part" && $(stat -c '%u:%a' -- "$base/$part") = "$EUID:700" ]] ||
        die "missing private runtime subdirectory at $base/$part"
done
[[ -f "$base/app/larp.exe" && -d "$base/app/shader-replace" ]] || die 'the CNF build is missing'
[[ -x /usr/bin/bwrap && -x /usr/bin/wine && -x /usr/bin/wineserver ]] ||
    die 'Bubblewrap and Wine must be installed'

args=(--unshare-user --disable-userns --unshare-all --cap-drop ALL
      --new-session --die-with-parent --clearenv --hostname cnf-offline
      --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib
      --symlink usr/lib /lib64 --proc /proc --dev /dev --tmpfs /tmp
      --ro-bind /sys/devices/system/cpu /sys/devices/system/cpu
      --ro-bind /etc/fonts /etc/fonts
      --dir /home/player --perms 0700 --dir /session
      --ro-bind "$base/app" /app --bind "$base/state" /state
      --setenv HOME /home/player --setenv USER player --setenv PATH /usr/bin
      --setenv XDG_RUNTIME_DIR /session --setenv WINEPREFIX /state/prefix
      --setenv WINEDEBUG -all --setenv LARP_CACHE_DIR 'Z:\state\cache'
      --setenv LARP_DATA_DIR 'Z:\state\data'
      --setenv LARP_SHADER_REPLACE 'Z:\app\shader-replace'
      --setenv LARP_NO_MODS 1
      --setenv CNF_LUCIA_WARDROBE 1
      --setenv LARP_NATIVE_SHADERS '0873f80dd84a3c5c 32ed072b9f845048 f607780aa8e502d0'
      --setenv MESA_SHADER_CACHE_DIR /state/mesa-cache
      --setenv VKD3D_SHADER_CACHE_PATH /state/vkd3d-cache
      --setenv WINEDLLOVERRIDES 'd3d12,d3d12core,dxgi=n;d3dcompiler_47=n,b;winemenubuilder.exe,mscoree,mshtml=d'
      --chdir /app)
if [[ "$mode" != --check ]]; then
    game=$(realpath -e -- "$game_dir") || die 'game directory does not exist'
    [[ -d "$game" && "$game" != / ]] || die 'expected the game directory'
    [[ -f "$game/game_scarlett_master.exe" && ! -L "$game/game_scarlett_master.exe" ]] ||
        die 'expected a regular game_scarlett_master.exe'
    args+=(--ro-bind "$game" /game --setenv LARP_GAME_DIR 'Z:\game')
fi
if [[ "$mode" == --play ]]; then
    display=${WAYLAND_DISPLAY:-}
    [[ -n ${XDG_RUNTIME_DIR:-} && -n "$display" && "$display" != */* &&
        -S "$XDG_RUNTIME_DIR/$display" ]] || die 'play requires a Wayland session'
    audio_socket="$XDG_RUNTIME_DIR/pulse/native"
    [[ -S "$audio_socket" ]] || die 'play requires a local PipeWire-Pulse or PulseAudio socket'
    # The title requires a Wine playback device when it enters its first menu.
    dxvk_hdr=1
    [[ "$hdr" != 0 ]] || dxvk_hdr=0
    args+=(--ro-bind "$audio_socket" /session/pulse/native
           --setenv PULSE_SERVER unix:/session/pulse/native
           --setenv LARP_HDR "$hdr" --setenv DXVK_HDR "$dxvk_hdr"
           --setenv LARP_DISPLAY_MODE borderless --setenv LARP_BORDERLESS_EXACT 1
           --setenv LARP_DEFER_CACHED_COMPUTE 1 --setenv LARP_ALIAS_SHARE 0
           --setenv LARP_WINE_NO_SPARSE 0)
    if (( ! pr185 )); then
        args+=(--setenv LARP_FAST_HEAP_TABLES 0
               --setenv LARP_OPT_COPY_BATCH 0
               --setenv LARP_OPT_VIEW_MIRROR 0
               --setenv LARP_OPT_LIST_REUSE 0
               --setenv LARP_OPT_RELEASE_HELD 0)
    fi
    script_dir=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")
    options=$(/usr/bin/python3 -IS "$script_dir/linux/offline-settings.py" "$base/state/data/7952987A/settings.ini")
    read -r fsr_selected nr_selected <<< "$options"
    # Have FSR ready so the F10 menu can select it on a renderer reset.
    # The normal shortcut only uses it when the player chooses it.
    if [[ -f "$base/fsr4/amd_fidelityfx_loader_dx12.dll" &&
          -f "$base/fsr4/amdxc64.dll" &&
          -f "$base/fsr4/amdxcffx64.dll" ]]; then
        args+=(--ro-bind "$base/fsr4" /fsr4 --setenv LARP_FSR_PATH 'Z:\fsr4'
               --setenv FSR4_UPGRADE 1)
        if (( ! fsr )); then
            args+=(--setenv LARP_FSR_EXPLICIT 1)
        fi
    elif (( fsr )); then
        die 'the local FidelityFX runtime is missing'
    elif (( fsr_selected )); then
        printf '%s\n' 'cnf-offline: FSR was selected but the FidelityFX runtime is missing' >&2
    fi
    local_pad=$(realpath -e /dev/input/by-id/usb-Flydigi_Flydigi_VADER4_Flydigi_VADER4-event-joystick 2>/dev/null) || local_pad=
    pads=()
    for pad in /dev/input/event*; do
        [[ "$pad" =~ ^/dev/input/event[0-9]+$ && -c "$pad" && -r "$pad" ]] || continue
        if [[ "$pad" != "$local_pad" ]]; then
            # Sunshine's libvirtualhid gamepads get new event numbers on reconnect.
            device="/sys/class/input/${pad##*/}/device"
            IFS= read -r identity 2>/dev/null < "$device/uniq" || continue
            IFS= read -r physical 2>/dev/null < "$device/phys" || continue
            [[ "$identity" =~ ^[[:xdigit:]]{4}:[[:xdigit:]]{4}/sunshine-gamepad-[0-9]+$ &&
               "$physical" == libvirtualhid/uhid/* ]] || continue
        fi
        props=$(udevadm info --query=property --name="$pad" 2>/dev/null) || continue
        if [[ $'\n'$props$'\n' == *$'\nID_INPUT_JOYSTICK=1\n'* &&
              $'\n'$props$'\n' != *$'\nID_INPUT_KEYBOARD=1\n'* &&
              $'\n'$props$'\n' != *$'\nID_INPUT_MOUSE=1\n'* ]]; then
            pads+=("$pad")
            args+=(--dev-bind "$pad" "$pad")
        fi
    done
    if (( ${#pads[@]} )); then
        pad_devices=$(IFS=,; printf '%s' "${pads[*]}")
        args+=(--setenv SDL_JOYSTICK_DISABLE_UDEV 1 --setenv SDL_JOYSTICK_DEVICE "$pad_devices")
    fi
    render=
    for candidate in /dev/dri/renderD*; do
        [[ -c "$candidate" && -r "$candidate" && -w "$candidate" ]] || continue
        [[ $(cat "/sys/class/drm/${candidate##*/}/device/vendor") == 0x1002 ]] || continue
        render=$candidate
        break
    done
    [[ -n "$render" ]] || die 'no accessible AMD render node'
    number=$(cat "/sys/class/drm/${render##*/}/dev")
    char_dir=$(realpath -e "/sys/dev/char/$number")
    pci_dir=$(realpath -e "$char_dir/device")
    nr_helper="$script_dir/linux/dlssnr-offline.py"
    nr_package=${XDG_STATE_HOME:-"$HOME/.local/state"}/ferestre/dlssnr/packages/0.0.9-x86_64
    nr_status=off
    if (( nr_selected )); then
        device=$(<"$pci_dir/device")
        gfx_major=$(cat "$pci_dir/ip_discovery/die/0/GC/0/major" 2>/dev/null) || gfx_major=
        if [[ "$gfx_major" != 12 && ! "$device" =~ ^0x(7550|7551|7590)$ ]]; then
            nr_status=unsupported
        elif ! /usr/bin/python3 -IS "$nr_helper" available "$nr_package"; then
            nr_status=missing
        else
            nr_status=enabled
            args+=(--ro-bind "$nr_helper" /nr-setup.py --ro-bind "$nr_package" /nr-package)
        fi
    fi
    args+=(--setenv LARP_DLSSNR_STATUS "$nr_status")
    args+=(--ro-bind "$XDG_RUNTIME_DIR/$display" /session/wayland
           --setenv WAYLAND_DISPLAY wayland --dev-bind "$render" "$render"
           --ro-bind "$pci_dir" "$pci_dir" --dir /sys/dev/char
           --symlink "$char_dir" "/sys/dev/char/$number"
           --setenv VK_DRIVER_FILES /usr/share/vulkan/icd.d/radeon_icd.json)
fi

host_session=()
if [[ "$mode" == --play && -x /usr/bin/game-performance ]]; then
    # The helper below inhibits desktop idle without also blocking shutdown.
    export GAME_PERFORMANCE_SCREENSAVER_ON=1
    host_session+=(/usr/bin/game-performance)
fi

# Drop inherited descriptors so the workload cannot reuse a host socket or file.
exec /usr/bin/flock -n -E 75 "$base/state/launcher.lock" "${host_session[@]}" /usr/bin/python3 -I -c '
import os, subprocess, sys
os.closerange(3, os.sysconf("SC_OPEN_MAX"))
mode, *command = sys.argv[1:]
if mode != "--play":
    os.execv(command[0], command)

# Keep the session bus connection outside Bubblewrap and alive for the
# lifetime of the child. Disconnecting releases both desktop inhibitors.
try:
    from gi.repository import Gio, GLib
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
except (ImportError, ValueError, RuntimeError) as error:
    print(f"cnf-offline: desktop inhibition unavailable: {error}", file=sys.stderr)
    os.execv(command[0], command)

for interface in ("org.freedesktop.ScreenSaver", "org.freedesktop.PowerManagement.Inhibit"):
    try:
        bus.call_sync(interface, "/" + interface.replace(".", "/"), interface,
                      "Inhibit", GLib.Variant("(ss)", ("CNF (Offline)", "Game running")),
                      GLib.VariantType.new("(u)"), Gio.DBusCallFlags.NONE, 1500)
    except GLib.Error as error:
        print(f"cnf-offline: {interface}: {error.message}", file=sys.stderr)

status = subprocess.call(command)
sys.exit(status if status >= 0 else 128 - status)
' "$mode" /usr/bin/bwrap "${args[@]}" -- /usr/bin/bash -euc '
    mode=$1
    if [[ "$mode" == --check ]]; then
        python3 -IS -c "
import errno, os, socket, sys
assert {n for _, n in socket.if_nameindex()} == {\"lo\"}
assert not os.path.exists(\"/run/user\")
assert not os.path.exists(sys.argv[1])
assert os.statvfs(\"/app\").f_flag & os.ST_RDONLY
assert (os.statvfs(\"/state\").f_flag & os.ST_RDONLY) == 0
with socket.socket() as sock:
    sock.settimeout(1)
    assert sock.connect_ex((\"192.0.2.1\", 443)) == errno.ENETUNREACH
print(\"Offline namespace and mount checks passed\")
" "$2"
    fi
    if [[ ! -f "$WINEPREFIX/system.reg" ]]; then
        wine wineboot -u
        wineserver -w
        [[ -f "$WINEPREFIX/system.reg" ]]
    fi
    mkdir -p /state/{cache,data,mesa-cache,vkd3d-cache}
    if [[ -d /fsr4 ]]; then
        install -m 644 /fsr4/{amdxc64,amdxcffx64}.dll "$WINEPREFIX/drive_c/windows/system32/"
        # AMD FidelityFX FG 4 needs a Windows 11 build number. Scope this
        # to larp.exe in the offline prefix, rather than changing Wine globally.
        appdefaults="HKCU\Software\Wine\AppDefaults\larp.exe"
        if ! wine reg query "$appdefaults" /v Version 2>/dev/null | grep -Eq "REG_SZ[[:space:]]+win11[[:space:]]*$"; then
            wine reg add "$appdefaults" /v Version /t REG_SZ /d win11 /f >/dev/null
            wineserver -w
        fi
    fi
    if [[ "$mode" != --check ]]; then
        test -r /game/game_scarlett_master.exe
        python3 -IS -c "import os; assert os.statvfs(\"/game\").f_flag & os.ST_RDONLY"
    fi
    case "$mode" in
        --check)
            wine /app/larp.exe --version
            exec wine /app/larp.exe config
            ;;
        --probe) exec wine /app/larp.exe run "Z:\game\game_scarlett_master.exe" ;;
        --play)
            if [[ "$LARP_DLSSNR_STATUS" = enabled ]]; then
                nr_app=$(mktemp -d /tmp/dlssnr.XXXXXXXX)
                if python3 -IS /nr-setup.py stage /nr-package "$nr_app"; then
                    cp -- /app/larp.exe /app/*.dll "$nr_app/"
                    export WINEDLLOVERRIDES="$WINEDLLOVERRIDES;winevulkan,vulkan-1=n,b"
                    cd "$nr_app"
                    echo "DLSSNR-AMD: Ferestre Vulkan feeder (CC_SMALL_FP8)"
                    result=0
                    wine ./larp.exe run "Z:\game\game_scarlett_master.exe" --execute --console series-x || result=$?
                    mkdir -p /state/dlssnr-logs
                    for log in ReShade.log dlssnr-amd.log; do
                        if [[ -f "$log" ]]; then install -m 600 -- "$log" "/state/dlssnr-logs/$log"; fi
                    done
                    exit "$result"
                fi
                export LARP_DLSSNR_STATUS=missing
            fi
            if [[ "$LARP_DLSSNR_STATUS" != off ]]; then
                printf "DLSSNR-AMD unavailable (%s); starting normally\n" "$LARP_DLSSNR_STATUS" >&2
            fi
            exec wine /app/larp.exe run "Z:\game\game_scarlett_master.exe" --execute --console series-x
            ;;
    esac
' cnf-offline "$mode" "$HOME" </dev/null
