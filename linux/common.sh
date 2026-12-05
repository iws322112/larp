# Shared helpers for larp Linux build, setup, and launch scripts.
# Sourced by linux/build.sh, linux/setup.sh, and linux/run.sh.

larp_repo_root() {
  local script_dir
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
  (cd "$script_dir/.." && pwd -P)
}

larp_abspath() {
  local p="$1"
  if command -v realpath >/dev/null 2>&1; then
    realpath -m "$p"
  elif command -v readlink >/dev/null 2>&1; then
    readlink -f "$p" 2>/dev/null || printf '%s\n' "$p"
  else
    printf '%s\n' "$p"
  fi
}

larp_is_inside_repo() {
  local candidate repo
  candidate="$(larp_abspath "$1")"
  repo="$(larp_abspath "$2")"
  [[ "$candidate" == "$repo" || "$candidate" == "$repo/"* ]]
}

larp_toolchain_channel() {
  local repo_root="$1"
  local file="$repo_root/rust-toolchain.toml"
  local channel=""
  if [[ -f "$file" ]]; then
    channel="$(sed -n 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1)"
  fi
  printf '%s\n' "${channel:-1.98.1}"
}

larp_to_wine_path() {
  local abs
  abs="$(larp_abspath "$1")"
  printf 'Z:%s\n' "${abs//\//\\}"
}

larp_cmd_quote() {
  local s="$1"
  local escaped trailing
  if [[ "$s" == *\"* || "$s" == *$'\n'* || "$s" == *$'\r'* ]]; then
    printf 'error: argument cannot contain double quotes or newlines for cmd.exe batch launch: %s\n' "$s" >&2
    return 1
  fi
  escaped="${s//%/%%}"
  # Double trailing backslashes so Windows CommandLineToArgvW does not treat \" as an escaped quote.
  if [[ "$escaped" =~ (\\+)$ ]]; then
    trailing="${BASH_REMATCH[1]}"
    escaped+="$trailing"
  fi
  printf '"%s"\n' "$escaped"
}

larp_load_config() {
  local repo_root="$1"
  local cfg="${LARP_LINUX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/larp/linux.env}"
  local -a saved_names=()
  local -A saved_vals=()
  local var

  # Preserve caller-provided environment overrides when sourcing linux.env defaults.
  while IFS= read -r var; do
    [[ -n "$var" ]] || continue
    if [[ -n "${!var+x}" ]]; then
      saved_names+=("$var")
      saved_vals["$var"]="${!var}"
    fi
  done < <(
    compgen -e LARP_ || true
    printf '%s\n' \
      WINEPREFIX PROTONPATH GAMEID \
      PRESSURE_VESSEL_FILESYSTEMS_RW \
      D3DCOMPILER_47 D3DCOMPILER_ACCEPT_LICENSE D3DCOMPILER_VERSION D3DCOMPILER_SHA256 D3DCOMPILER_URL \
      DLSS_ACCEPT_LICENSE DLSS_VERSION DLSS_SHA256 DLSS_URL \
      SDL_JOYSTICK_DISABLE_UDEV VKD3D_CONFIG VKD3D_FORCE_WAVE32 GLIBC_TUNABLES DISABLE_LSFGVK WINEDLLOVERRIDES \
      SONY_PAD DUALSENSE_RUMBLE RUMBLE_GAIN HAPTICS_GAIN_DB HAPTICS_LOG \
      SPEAKER SPEAKER_GAIN_DB SPEAKER_SCANNER PAD_EFFECTS_LOG \
      DUALSENSE_ICONS_PATH PHONE_PHOTO_BACK \
      FRAME_RATE SHADER_OPT MESH_EDGE_FLAGS
  )

  if [[ -f "$cfg" && "$cfg" != "/dev/null" ]]; then
    local allexport_was=0
    [[ $- == *a* ]] && allexport_was=1
    set -a
    # shellcheck source=/dev/null
    source "$cfg"
    if [[ "$allexport_was" -eq 0 ]]; then
      set +a
    fi
  fi

  for var in "${saved_names[@]}"; do
    export "$var=${saved_vals[$var]}"
  done

  if [[ -n "${LARP_HOME:-}" ]]; then
    LARP_LINUX_DATA="${LARP_LINUX_DATA:-$LARP_HOME}"
    LARP_LINUX_CACHE="${LARP_LINUX_CACHE:-$LARP_HOME/cache}"
  else
    LARP_LINUX_DATA="${LARP_LINUX_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/larp}"
    LARP_LINUX_CACHE="${LARP_LINUX_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/larp}"
  fi

  if larp_is_inside_repo "$LARP_LINUX_DATA" "$repo_root"; then
    printf 'error: LARP_LINUX_DATA (%s) must be outside the larp repo (%s) because of .larp-root.\n' "$LARP_LINUX_DATA" "$repo_root" >&2
    return 1
  fi
  if larp_is_inside_repo "$LARP_LINUX_CACHE" "$repo_root"; then
    printf 'error: LARP_LINUX_CACHE (%s) must be outside the larp repo (%s) because of .larp-root.\n' "$LARP_LINUX_CACHE" "$repo_root" >&2
    return 1
  fi

  export WINEPREFIX="${WINEPREFIX:-$LARP_LINUX_DATA/pfx}"
  if larp_is_inside_repo "$WINEPREFIX" "$repo_root"; then
    printf 'error: WINEPREFIX (%s) must be outside the larp repo (%s) because of .larp-root.\n' "$WINEPREFIX" "$repo_root" >&2
    return 1
  fi

  export LARP_LINUX_DATA
  export LARP_LINUX_CACHE
  export LARP_LINUX_DLSS_DIR="${LARP_LINUX_DLSS_DIR:-$LARP_LINUX_DATA/dlss}"
  export LARP_LINUX_LOG="${LARP_LINUX_LOG:-$LARP_LINUX_DATA/play.log}"
}

# Steam's numbered Proton releases, newest version first, then the named
# builds (Hotfix and the like). Plain sort -r puts 9.0 before 10.0.
larp_sort_proton_dirs() {
  local -a dirs=()
  mapfile -t dirs
  [[ "${#dirs[@]}" -gt 0 ]] || return 0
  printf '%s\n' "${dirs[@]}" | grep -E '/Proton [0-9]' | sort -rV || true
  printf '%s\n' "${dirs[@]}" | grep -Ev '/Proton [0-9]' | sort -r || true
}

larp_find_proton() {
  if [[ -n "${PROTONPATH:-}" ]]; then
    if [[ -f "$PROTONPATH/proton" ]]; then
      printf '%s\n' "$PROTONPATH"
      return 0
    fi
    return 1
  fi

  local steam_roots=(
    "$HOME/.local/share/Steam"
    "$HOME/.steam/root"
    "$HOME/.steam/steam"
    "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"
  )
  local root cand
  for root in "${steam_roots[@]}"; do
    [[ -d "$root" ]] || continue
    cand="$root/steamapps/common/Proton - Experimental"
    if [[ -f "$cand/proton" ]]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done

  for root in "${steam_roots[@]}"; do
    [[ -d "$root" ]] || continue
    while IFS= read -r cand; do
      if [[ -f "$cand/proton" ]]; then
        printf '%s\n' "$cand"
        return 0
      fi
    done < <(larp_sort_proton_dirs < <(compgen -G "$root/steamapps/common/Proton *" 2>/dev/null))

    while IFS= read -r cand; do
      if [[ -f "$cand/proton" ]]; then
        printf '%s\n' "$cand"
        return 0
      fi
    done < <(compgen -G "$root/compatibilitytools.d/GE-Proton*" 2>/dev/null | sort -rV)
  done

  return 1
}

larp_detect_gpu() {
  local override="${LARP_LINUX_GPU:-auto}"
  override="${override,,}"
  case "$override" in
    nvidia|amd)
      printf '%s\n' "$override"
      return 0
      ;;
  esac

  local vendor_file vendor has_nvidia=0 has_amd=0
  for vendor_file in /sys/class/drm/card*/device/vendor; do
    [[ -r "$vendor_file" ]] || continue
    vendor="$(<"$vendor_file")"
    vendor="${vendor,,}"
    case "$vendor" in
      0x10de) has_nvidia=1 ;;
      0x1002) has_amd=1 ;;
    esac
  done

  if [[ "$has_nvidia" -eq 1 ]]; then
    printf 'nvidia\n'
  elif [[ "$has_amd" -eq 1 ]]; then
    printf 'amd\n'
  else
    printf 'unknown\n'
  fi
}

larp_wine_system32_dir() {
  printf '%s/pfx/drive_c/windows/system32\n' "$WINEPREFIX"
}

larp_is_pe64() {
  local f="$1" mz off machine
  [[ -f "$f" ]] || return 1
  mz="$(od -An -tx2 -N2 -- "$f" 2>/dev/null | tr -d ' \n')" || return 1
  [[ "$mz" == "5a4d" ]] || return 1
  off="$(od -An -tu4 -j60 -N4 -- "$f" 2>/dev/null | tr -d ' \n')" || return 1
  [[ "$off" =~ ^[0-9]+$ ]] || return 1
  [[ "$(od -An -tx1 -j"$off" -N4 -- "$f" 2>/dev/null | tr -d ' \n')" == "50450000" ]] || return 1
  machine="$(od -An -tx2 -j$((off + 4)) -N2 -- "$f" 2>/dev/null | tr -d ' \n')" || return 1
  [[ "$machine" == "8664" ]]
}

larp_is_wine_builtin() {
  head -c 128 -- "$1" 2>/dev/null | grep -aqE 'Wine (builtin|placeholder) DLL'
}

larp_sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    return 1
  fi
}

larp_install_if_changed() {
  local src="$1" dst="$2" required="${3:-0}" tmp
  if [[ ! -f "$src" ]]; then
    if [[ "$required" == "1" ]]; then
      printf 'error: required file missing: %s\n' "$src" >&2
      return 1
    fi
    return 0
  fi
  if [[ -f "$dst" && ! -L "$dst" ]] && cmp -s "$src" "$dst"; then
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  tmp="$(mktemp "${dst}.tmp.XXXXXX")"
  if install -m 0644 "$src" "$tmp" && mv -fT "$tmp" "$dst"; then
    return 0
  fi
  rm -f "$tmp"
  printf 'error: failed to install %s -> %s\n' "$src" "$dst" >&2
  return 1
}

larp_has_native_d3dcompiler() {
  local dll
  dll="$(larp_wine_system32_dir)/d3dcompiler_47.dll"
  larp_is_pe64 "$dll" && ! larp_is_wine_builtin "$dll"
}

larp_find_nvidia_wine_dir() {
  local dirs=(
    "/run/opengl-driver/lib/nvidia/wine"
    "/usr/lib/nvidia/wine"
    "/usr/lib64/nvidia/wine"
    "/usr/lib/x86_64-linux-gnu/nvidia/wine"
    "/usr/lib/x86_64-linux-gnu/GL/default/lib/nvidia/wine"
  )
  local d
  for d in "${dirs[@]}"; do
    if [[ -d "$d" ]]; then
      printf '%s\n' "$d"
      return 0
    fi
  done
  return 1
}

larp_collect_pv_paths() {
  local -a raw_paths=()
  local -A seen=()
  local -a filtered=()
  local item existing target parent p
  local share_home=1 home_abs

  # Preserve caller-provided PRESSURE_VESSEL_FILESYSTEMS_RW entries without filtering.
  if [[ -n "${PRESSURE_VESSEL_FILESYSTEMS_RW:-}" ]]; then
    IFS=':' read -r -a existing <<< "$PRESSURE_VESSEL_FILESYSTEMS_RW"
    for p in "${existing[@]}"; do
      [[ -n "$p" && "$p" != *:* ]] || continue
      if [[ -z "${seen[$p]:-}" ]]; then
        seen["$p"]=1
        filtered+=("$p")
      fi
    done
  fi

  for item in "$@"; do
    [[ -n "$item" ]] || continue
    if [[ -e "$item" ]]; then
      if [[ -L "$item" ]]; then
        target="$(realpath -e "$item" 2>/dev/null || true)"
        if [[ -n "$target" ]]; then
          parent="$target"
          [[ -f "$parent" ]] && parent="$(dirname "$parent")"
          raw_paths+=("$parent")
        fi
      fi
      parent="$(larp_abspath "$item")"
      [[ -f "$parent" ]] && parent="$(dirname "$parent")"
      raw_paths+=("$parent")
    else
      raw_paths+=("$(larp_abspath "$item")")
    fi
  done

  # pressure-vessel (steamrt4) already shares $HOME (under default --share-home) and /tmp,
  # so PRESSURE_VESSEL_FILESYSTEMS_RW is intentionally empty for the default layout.
  if [[ "${PRESSURE_VESSEL_SHARE_HOME:-1}" == "0" || -n "${PRESSURE_VESSEL_HOME:-}" ]]; then
    share_home=0
  fi
  home_abs="$(larp_abspath "$HOME")"

  for p in "${raw_paths[@]}"; do
    [[ -n "$p" && "$p" != *:* ]] || continue
    if [[ "$share_home" -eq 1 && ( "$p" == "$home_abs" || "$p" == "$home_abs/"* ) ]]; then
      continue
    fi
    case "$p" in
      /run/media|/run/media/*)
        ;;
      /|/tmp|/tmp/*|/usr|/usr/*|/var|/var/*|/etc|/etc/*|/run|/run/*|/dev|/dev/*|/proc|/proc/*|/sys|/sys/*|/nix|/nix/*)
        continue
        ;;
    esac
    if [[ -z "${seen[$p]:-}" ]]; then
      seen["$p"]=1
      filtered+=("$p")
    fi
  done

  local IFS=':'
  printf '%s\n' "${filtered[*]:-}"
}

larp_reexec_in_nix() {
  local repo_root="$1"
  local script_path="$2"
  shift 2
  if [[ "${LARP_NIX_AUTO:-0}" != "1" || "${LARP_IN_NIX_SHELL:-0}" == "1" ]]; then
    return 1
  fi
  if ! command -v nix >/dev/null 2>&1; then
    return 1
  fi
  printf 'info: entering Nix devShell (LARP_NIX_AUTO=1): nix develop "path:%s"\n' "$repo_root" >&2
  export LARP_IN_NIX_SHELL=1
  exec nix develop "path:$repo_root" -c "$script_path" "$@"
}
