#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/common.sh"

REPO_ROOT="$(larp_repo_root)"
larp_load_config "$REPO_ROOT"

CONFIG_FILE="${LARP_LINUX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/larp/linux.env}"
CHECK_ONLY=0
NON_INTERACTIVE=0
SKIP_D3DCOMPILER=0
FORCE_D3DCOMPILER=0
ACCEPT_D3DCOMPILER_LICENSE="${D3DCOMPILER_ACCEPT_LICENSE:-0}"
D3DCOMPILER_PATH_ARG="${D3DCOMPILER_47:-}"
SKIP_DLSS=0
FORCE_DLSS=0
ACCEPT_DLSS_LICENSE="${DLSS_ACCEPT_LICENSE:-0}"
DLSS_SOURCE_ARG=""

D3DCOMPILER_VERSION="${D3DCOMPILER_VERSION:-10.0.26100.7705}"
D3DCOMPILER_SHA256="${D3DCOMPILER_SHA256:-ff455660bee071a744715a9665666fa29c07681579d3d815959a9eec5a556424}"
D3DCOMPILER_URL="${D3DCOMPILER_URL:-https://api.nuget.org/v3-flatcontainer/microsoft.windows.sdk.cpp/$D3DCOMPILER_VERSION/microsoft.windows.sdk.cpp.$D3DCOMPILER_VERSION.nupkg}"

DLSS_VERSION="${DLSS_VERSION:-v310.9.16}"
DLSS_SHA256="${DLSS_SHA256:-d00b5b0ab29c3ca101b70c3a5ecb3a01b7ef33766a3383a28a18623083e6123e}"
DLSS_URL="${DLSS_URL:-https://github.com/NVIDIA/DLSS/raw/$DLSS_VERSION/lib/Windows_x86_64/rel/nvngx_dlss.dll}"

usage() {
  cat <<'EOF'
Usage: linux/setup.sh [options]

Interactive guided setup (when run in a terminal) or scripted setup for
runtime directories, Proton prefix, native d3dcompiler_47.dll (host ray tracing),
and optional NVIDIA DLSS (nvngx_dlss.dll + driver links) outside the larp repository.

Options:
  --check                        Check current Linux setup status without modifying anything
  --non-interactive              Do not prompt interactively; use flags/env defaults only
  --dlss-dir <dir>               Symlink/install user-provided nvngx_dlss.dll from <dir>
  --accept-dlss-license          Accept NVIDIA RTX SDKs license and fetch x64 nvngx_dlss.dll
  --skip-dlss                    Skip NVIDIA DLSS setup
  --force-dlss                   Reinstall nvngx_dlss.dll even if already present
  --d3dcompiler <path>           Install a user-provided 64-bit native d3dcompiler_47.dll
  --accept-d3dcompiler-license   Accept the Microsoft Windows SDK license and extract x64 d3dcompiler_47.dll
  --skip-d3dcompiler             Skip installation of native d3dcompiler_47.dll
  --force-d3dcompiler            Reinstall native d3dcompiler_47.dll even if already present
  -h, --help                     Show this help message
EOF
}

ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY=1
      shift
      ;;
    --non-interactive)
      NON_INTERACTIVE=1
      shift
      ;;
    --dlss-dir)
      if [[ $# -lt 2 ]]; then
        printf 'error: --dlss-dir requires a directory argument.\n' >&2
        exit 1
      fi
      DLSS_SOURCE_ARG="$2"
      shift 2
      ;;
    --accept-dlss-license)
      ACCEPT_DLSS_LICENSE=1
      shift
      ;;
    --skip-dlss)
      SKIP_DLSS=1
      shift
      ;;
    --force-dlss)
      FORCE_DLSS=1
      shift
      ;;
    --d3dcompiler)
      if [[ $# -lt 2 ]]; then
        printf 'error: --d3dcompiler requires a file path argument.\n' >&2
        exit 1
      fi
      D3DCOMPILER_PATH_ARG="$2"
      shift 2
      ;;
    --accept-d3dcompiler-license)
      ACCEPT_D3DCOMPILER_LICENSE=1
      shift
      ;;
    --skip-d3dcompiler)
      SKIP_D3DCOMPILER=1
      shift
      ;;
    --force-d3dcompiler)
      FORCE_D3DCOMPILER=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'error: unknown option: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

IS_INTERACTIVE=0
if [[ "$NON_INTERACTIVE" -eq 0 && "$CHECK_ONLY" -eq 0 && -t 0 && -t 1 ]]; then
  IS_INTERACTIVE=1
fi

CLEANUP=()
cleanup() {
  if [[ "${#CLEANUP[@]}" -gt 0 ]]; then
    rm -rf -- "${CLEANUP[@]}"
  fi
}
trap cleanup EXIT

# A function run inside $(...) works on a copy of CLEANUP, and the subshell
# has no EXIT trap: the paths it registers would never be removed. Give such
# a subshell its own list and trap.
own_cleanup_in_subshell() {
  if (( BASH_SUBSHELL > 0 )); then
    CLEANUP=()
    trap cleanup EXIT
  fi
}

extract_tool() {
  if command -v unzip >/dev/null 2>&1; then
    printf 'unzip\n'
  elif command -v bsdtar >/dev/null 2>&1; then
    printf 'bsdtar\n'
  elif command -v python3 >/dev/null 2>&1; then
    printf 'python3\n'
  else
    return 1
  fi
}

ask_yn() {
  local prompt="$1" default="${2:-n}" suffix="[y/N]" reply=""
  [[ "$default" == "y" ]] && suffix="[Y/n]"
  while true; do
    printf '%s %s ' "$prompt" "$suffix" >&2
    if ! IFS= read -r reply; then
      printf '\n' >&2
      reply="$default"
      break
    fi
    reply="${reply,,}"
    reply="${reply#"${reply%%[![:space:]]*}"}"
    reply="${reply%"${reply##*[![:space:]]}"}"
    if [[ -z "$reply" ]]; then
      reply="$default"
      break
    fi
    case "$reply" in
      y|yes) reply="y"; break ;;
      n|no) reply="n"; break ;;
      *) printf 'Please answer y or n.\n' >&2 ;;
    esac
  done
  [[ "$reply" == "y" ]]
}

ask_value() {
  local prompt="$1" default="${2:-}" reply=""
  if [[ -n "$default" ]]; then
    printf '%s [%s]: ' "$prompt" "$default" >&2
  else
    printf '%s: ' "$prompt" >&2
  fi
  if ! IFS= read -r reply; then
    printf '\n' >&2
    reply="$default"
  fi
  reply="${reply#"${reply%%[![:space:]]*}"}"
  reply="${reply%"${reply##*[![:space:]]}"}"
  if [[ -z "$reply" ]]; then
    reply="$default"
  fi
  if [[ "$reply" == '~' ]]; then
    reply="$HOME"
  elif [[ "${#reply}" -ge 2 && "${reply:0:1}" == '~' && "${reply:1:1}" == '/' ]]; then
    reply="$HOME/${reply:2}"
  fi
  printf '%s\n' "$reply"
}

upsert_env_var() {
  local file="$1" key="$2" val="$3" escaped tmp line replaced=0
  mkdir -p "$(dirname "$file")"
  # Single quotes: the file is sourced, so \$, backticks and \$(...) in a
  # value must stay literal. An embedded ' becomes '\''.
  escaped="${val//\'/\'\\\'\'}"
  tmp="$(mktemp "${file}.tmp.XXXXXX")"
  CLEANUP+=("$tmp")
  if [[ -f "$file" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?${key}= ]]; then
        if [[ "$replaced" -eq 0 ]]; then
          printf "%s='%s'\n" "$key" "$escaped" >> "$tmp"
          replaced=1
        fi
      else
        printf '%s\n' "$line" >> "$tmp"
      fi
    done < "$file"
  fi
  if [[ "$replaced" -eq 0 ]]; then
    printf "%s='%s'\n" "$key" "$escaped" >> "$tmp"
  fi
  mv -f "$tmp" "$file"
}

resolve_game_exe_input() {
  local cand="$1"
  if [[ -f "$cand" ]]; then
    larp_abspath "$cand"
    return 0
  elif [[ -d "$cand" ]]; then
    if [[ -f "$cand/game_scarlett_master.exe" ]]; then
      larp_abspath "$cand/game_scarlett_master.exe"
      return 0
    elif [[ -f "$cand/game/game_scarlett_master.exe" ]]; then
      larp_abspath "$cand/game/game_scarlett_master.exe"
      return 0
    fi
  fi
  return 1
}

download_pinned() {
  local url="$1" out="$2" want="$3" part actual
  part="${out}.part.$$"
  CLEANUP+=("$part")
  rm -f "$part"
  mkdir -p "$(dirname "$out")"

  if [[ ! -f "$out" ]] || [[ "$(larp_sha256_of "$out" 2>/dev/null || true)" != "$want" ]]; then
    printf 'Downloading %s...\n' "$url" >&2
    if command -v curl >/dev/null 2>&1; then
      curl -fL --retry 3 --connect-timeout 20 -o "$part" "$url" || { rm -f "$part"; return 1; }
    elif command -v wget >/dev/null 2>&1; then
      wget -O "$part" "$url" || { rm -f "$part"; return 1; }
    else
      printf 'error: curl or wget is required to download %s\n' "$url" >&2
      return 1
    fi
    mv -f "$part" "$out"
  fi

  actual="$(larp_sha256_of "$out" 2>/dev/null || true)"
  if [[ "$actual" != "$want" ]]; then
    rm -f "$out"
    printf 'error: SHA-256 mismatch for %s (expected %s, got %s)\n' "$url" "$want" "${actual:-none}" >&2
    return 1
  fi
}

fetch_nuget_d3dcompiler() {
  local cache_dir="$LARP_LINUX_CACHE/d3dcompiler"
  local archive="$cache_dir/microsoft.windows.sdk.cpp.$D3DCOMPILER_VERSION.nupkg"
  local cached_dll="$cache_dir/d3dcompiler_47.dll"
  local stamp="$cache_dir/d3dcompiler_47.dll.sha256"
  local member="c/Redist/D3D/x64/d3dcompiler_47.dll"
  local tmp="${cached_dll}.part.$$"
  local ok=0
  own_cleanup_in_subshell

  if [[ "$ACCEPT_D3DCOMPILER_LICENSE" != "1" ]]; then
    return 1
  fi

  if larp_is_pe64 "$cached_dll" && ! larp_is_wine_builtin "$cached_dll" \
      && [[ "$(cat "$stamp" 2>/dev/null || true)" == "$D3DCOMPILER_SHA256" ]]; then
    printf '%s\n' "$cached_dll"
    return 0
  fi

  download_pinned "$D3DCOMPILER_URL" "$archive" "$D3DCOMPILER_SHA256" || return 1

  mkdir -p "$cache_dir"
  CLEANUP+=("$tmp")
  rm -f "$tmp"

  if command -v unzip >/dev/null 2>&1; then
    unzip -p "$archive" "$member" > "$tmp" 2>/dev/null && ok=1
  elif command -v bsdtar >/dev/null 2>&1; then
    bsdtar -xOf "$archive" "$member" > "$tmp" 2>/dev/null && ok=1
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys, zipfile; sys.stdout.buffer.write(zipfile.ZipFile(sys.argv[1]).read(sys.argv[2]))' \
      "$archive" "$member" > "$tmp" 2>/dev/null && ok=1
  else
    printf 'error: unzip, bsdtar, or python3 is required to extract %s\n' "$member" >&2
    return 1
  fi

  if [[ "$ok" -ne 1 ]] || ! larp_is_pe64 "$tmp" || larp_is_wine_builtin "$tmp"; then
    rm -f "$tmp"
    printf 'error: failed to extract 64-bit PE %s from %s\n' "$member" "$archive" >&2
    return 1
  fi

  mv -f "$tmp" "$cached_dll"
  printf '%s\n' "$D3DCOMPILER_SHA256" > "$stamp"
  printf '%s\n' "$cached_dll"
}

fetch_github_dlss() {
  local cache_dir="$LARP_LINUX_CACHE/dlss"
  local cached_dll="$cache_dir/nvngx_dlss.dll"
  local stamp="$cache_dir/nvngx_dlss.dll.sha256"
  local tmp="${cached_dll}.part.$$"
  own_cleanup_in_subshell

  if [[ "$ACCEPT_DLSS_LICENSE" != "1" ]]; then
    return 1
  fi

  if larp_is_pe64 "$cached_dll" && ! larp_is_wine_builtin "$cached_dll" \
      && [[ "$(cat "$stamp" 2>/dev/null || true)" == "$DLSS_SHA256" ]]; then
    printf '%s\n' "$cached_dll"
    return 0
  fi

  mkdir -p "$cache_dir"
  CLEANUP+=("$tmp")
  rm -f "$tmp"
  download_pinned "$DLSS_URL" "$tmp" "$DLSS_SHA256" || return 1

  if ! larp_is_pe64 "$tmp" || larp_is_wine_builtin "$tmp"; then
    rm -f "$tmp"
    printf 'error: downloaded nvngx_dlss.dll from %s is not a valid 64-bit PE DLL\n' "$DLSS_URL" >&2
    return 1
  fi

  mv -f "$tmp" "$cached_dll"
  printf '%s\n' "$DLSS_SHA256" > "$stamp"
  printf '%s\n' "$cached_dll"
}

GPU_VENDOR="$(larp_detect_gpu)"
PROTON_DIR="$(larp_find_proton || true)"

if [[ "$CHECK_ONLY" -eq 1 ]]; then
  printf 'larp Linux setup check\n'
  printf '  repo:          %s\n' "$REPO_ROOT"
  printf '  data dir:      %s\n' "$LARP_LINUX_DATA"
  printf '  cache dir:     %s\n' "$LARP_LINUX_CACHE"
  printf '  wineprefix:    %s\n' "$WINEPREFIX"
  printf '  gpu:           %s\n' "$GPU_VENDOR"
  printf '  proton:        %s\n' "${PROTON_DIR:-MISSING}"
  printf '  umu-run:       %s\n' "$(command -v umu-run || echo MISSING)"
  printf '  unshare:       %s\n' "$(command -v unshare || echo MISSING)"
  printf '  unzip/python3: %s\n' "$(extract_tool || echo MISSING)"
  if [[ -f "$WINEPREFIX/pfx/system.reg" ]]; then
    printf '  prefix init:   yes\n'
  else
    printf '  prefix init:   no\n'
  fi
  if larp_has_native_d3dcompiler; then
    printf '  d3dcompiler:   native x64 Microsoft d3dcompiler_47.dll installed\n'
  else
    printf '  d3dcompiler:   missing or Wine builtin (host ray tracing disabled)\n'
  fi
  if [[ "$GPU_VENDOR" == "nvidia" ]]; then
    for dll in nvngx_dlss.dll nvngx_dlssg.dll nvngx_dlssd.dll; do
      if [[ -e "$LARP_LINUX_DLSS_DIR/$dll" ]]; then
        printf '  %s: present (%s)\n' "$dll" "$LARP_LINUX_DLSS_DIR/$dll"
      else
        printf '  %s: missing in %s\n' "$dll" "$LARP_LINUX_DLSS_DIR"
      fi
    done
  fi
  exit 0
fi

missing_tools=()
if ! command -v umu-run >/dev/null 2>&1; then
  missing_tools+=(umu-run)
fi
if [[ "$SKIP_D3DCOMPILER" -eq 0 && ( "$IS_INTERACTIVE" -eq 1 || "$ACCEPT_D3DCOMPILER_LICENSE" == "1" ) ]]; then
  if ! extract_tool >/dev/null 2>&1; then
    missing_tools+=(unzip)
  fi
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    missing_tools+=(curl)
  fi
elif [[ "$GPU_VENDOR" == "nvidia" && "$SKIP_DLSS" -eq 0 && ( "$IS_INTERACTIVE" -eq 1 || "$ACCEPT_DLSS_LICENSE" == "1" ) ]]; then
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    missing_tools+=(curl)
  fi
fi

if [[ "${#missing_tools[@]}" -gt 0 ]]; then
  larp_reexec_in_nix "$REPO_ROOT" "$SCRIPT_PATH" "${ORIG_ARGS[@]}" || true
  printf 'error: missing required runtime tool(s): %s\n' "${missing_tools[*]}" >&2
  printf 'Install them with your package manager, run nix develop "path:%s", or set LARP_NIX_AUTO=1.\n' "$REPO_ROOT" >&2
  exit 1
fi

if [[ -z "$PROTON_DIR" ]]; then
  printf 'error: no Steam Proton installation found.\n' >&2
  printf 'Install Proton Experimental via Steam, or set PROTONPATH=/path/to/proton.\n' >&2
  exit 1
fi

if [[ "$IS_INTERACTIVE" -eq 1 ]]; then
  printf '=== larp Linux Guided Setup ===\n'
  printf '  GPU:      %s\n' "$GPU_VENDOR"
  printf '  Proton:   %s\n' "$PROTON_DIR"
  printf '  Data dir: %s\n' "$LARP_LINUX_DATA"
  printf '  Config:   %s\n\n' "$CONFIG_FILE"

  do_config=0
  if [[ ! -f "$CONFIG_FILE" || -z "${LARP_GAME_EXE:-}" ]]; then
    do_config=1
  elif ask_yn "Configuration already exists at $CONFIG_FILE. Review or update it?" n; then
    do_config=1
  fi

  if [[ "$do_config" -eq 1 ]]; then
    chosen_game="${LARP_GAME_EXE:-}"
    while true; do
      game_input="$(ask_value 'Path to game_scarlett_master.exe or game folder (blank to skip)' "$chosen_game")"
      if [[ -z "$game_input" ]]; then
        chosen_game=""
        break
      fi
      if resolved_game="$(resolve_game_exe_input "$game_input")"; then
        chosen_game="$resolved_game"
        break
      fi
      printf 'warning: could not find game_scarlett_master.exe at "%s".\n' "$game_input" >&2
    done

    chosen_home="${LARP_HOME:-$LARP_LINUX_DATA}"
    while true; do
      home_input="$(ask_value 'Runtime data/prefix directory outside repo (LARP_HOME)' "$chosen_home")"
      if larp_is_inside_repo "$home_input" "$REPO_ROOT"; then
        printf 'error: "%s" is inside the repo (%s); pick a directory outside because of .larp-root.\n' "$home_input" "$REPO_ROOT" >&2
        continue
      fi
      chosen_home="$(larp_abspath "$home_input")"
      break
    done

    if [[ "$chosen_home" != "${LARP_HOME:-$LARP_LINUX_DATA}" ]]; then
      export LARP_HOME="$chosen_home"
      export LARP_LINUX_DATA="$chosen_home"
      export LARP_LINUX_CACHE="$chosen_home/cache"
      export WINEPREFIX="$chosen_home/pfx"
      export LARP_LINUX_DLSS_DIR="$chosen_home/dlss"
      export LARP_LINUX_LOG="$chosen_home/play.log"
    fi

    display_default="y"
    if [[ "${LARP_DISPLAY_MODE:-borderless}" == "windowed" ]]; then
      display_default="n"
    fi
    chosen_display="windowed"
    if ask_yn 'Start in borderless fullscreen by default (LARP_DISPLAY_MODE=borderless)?' "$display_default"; then
      chosen_display="borderless"
    fi

    if [[ "$CONFIG_FILE" != "/dev/null" ]] && ask_yn "Save these settings to $CONFIG_FILE?" y; then
      [[ -n "$chosen_game" ]] && upsert_env_var "$CONFIG_FILE" LARP_GAME_EXE "$chosen_game"
      upsert_env_var "$CONFIG_FILE" LARP_HOME "$chosen_home"
      upsert_env_var "$CONFIG_FILE" LARP_DISPLAY_MODE "$chosen_display"
      printf 'Saved configuration to %s.\n\n' "$CONFIG_FILE"
    fi
  fi
fi

mkdir -p \
  "$LARP_LINUX_DATA/data" \
  "$LARP_LINUX_DATA/logs" \
  "$LARP_LINUX_DLSS_DIR" \
  "$WINEPREFIX" \
  "$LARP_LINUX_CACHE/d3dcompiler" \
  "$LARP_LINUX_CACHE/dlss" \
  "$LARP_LINUX_CACHE/gl-shader-cache" \
  "$LARP_LINUX_CACHE/dstorage" \
  "$LARP_LINUX_CACHE/images" \
  "$LARP_LINUX_CACHE/pipelines" \
  "$LARP_LINUX_CACHE/shaders"

PV_RW="$(larp_collect_pv_paths "$REPO_ROOT" "$LARP_LINUX_DATA" "$LARP_LINUX_CACHE" "$WINEPREFIX")"
if [[ -n "$PV_RW" ]]; then
  export PRESSURE_VESSEL_FILESYSTEMS_RW="$PV_RW"
fi

export GAMEID="${GAMEID:-umu-default}"
export PROTONPATH="$PROTON_DIR"

if [[ ! -f "$WINEPREFIX/pfx/system.reg" ]]; then
  printf 'Initializing Proton prefix at %s...\n' "$WINEPREFIX"
  umu-run cmd /c exit 0
fi

# --- Native d3dcompiler_47.dll (host ray tracing) ---
if [[ "$SKIP_D3DCOMPILER" -eq 0 ]]; then
  SYS32="$(larp_wine_system32_dir)"
  PREFIX_D3DCOMPILER="$SYS32/d3dcompiler_47.dll"
  SAVED_D3DCOMPILER="$SYS32/d3dcompiler_47.dll.larp-saved"
  MANAGED_D3DCOMPILER="$WINEPREFIX/.larp-managed-d3dcompiler"
  NATIVE_SRC=""

  if [[ -n "$D3DCOMPILER_PATH_ARG" ]]; then
    if ! larp_is_pe64 "$D3DCOMPILER_PATH_ARG" || larp_is_wine_builtin "$D3DCOMPILER_PATH_ARG"; then
      printf 'error: %s is not a native 64-bit Windows d3dcompiler_47.dll.\n' "$D3DCOMPILER_PATH_ARG" >&2
      exit 1
    fi
    NATIVE_SRC="$(larp_abspath "$D3DCOMPILER_PATH_ARG")"
  elif [[ "$FORCE_D3DCOMPILER" -eq 0 ]] && larp_has_native_d3dcompiler; then
    printf 'Native d3dcompiler_47.dll already present in %s.\n' "$SYS32"
  else
    if [[ "$IS_INTERACTIVE" -eq 1 && "$ACCEPT_D3DCOMPILER_LICENSE" != "1" ]]; then
      printf '\nNative x64 Microsoft d3dcompiler_47.dll is required for host ray tracing under Wine.\n'
      if ask_yn "Download & extract it from Microsoft.Windows.SDK.CPP ($D3DCOMPILER_VERSION) via NuGet?" y; then
        printf '  License: https://aka.ms/WinSDKLicenseURL\n'
        if ask_yn 'Do you accept the Microsoft Windows SDK License Terms?' n; then
          ACCEPT_D3DCOMPILER_LICENSE=1
        fi
      fi
      if [[ "$ACCEPT_D3DCOMPILER_LICENSE" != "1" ]]; then
        custom_d3d="$(ask_value 'Optional path to your own x64 d3dcompiler_47.dll (blank to skip)' '')"
        if [[ -n "$custom_d3d" ]]; then
          if ! larp_is_pe64 "$custom_d3d" || larp_is_wine_builtin "$custom_d3d"; then
            printf 'warning: %s is not a native 64-bit PE d3dcompiler_47.dll; skipping.\n' "$custom_d3d" >&2
          else
            NATIVE_SRC="$(larp_abspath "$custom_d3d")"
          fi
        fi
      fi
    fi

    if [[ -z "$NATIVE_SRC" ]]; then
      NATIVE_SRC="$(fetch_nuget_d3dcompiler || true)"
    fi

    if [[ -z "$NATIVE_SRC" ]]; then
      cat <<EOF
note: native Microsoft d3dcompiler_47.dll is not installed in $SYS32.
Wine's builtin d3dcompiler_47 disables host ray tracing in larp.exe.
To extract the x64 DLL from Microsoft.Windows.SDK.CPP ($D3DCOMPILER_VERSION), read:
  https://aka.ms/WinSDKLicenseURL
Then re-run with:
  D3DCOMPILER_ACCEPT_LICENSE=1 linux/setup.sh
Or provide your own x64 copy:
  linux/setup.sh --d3dcompiler /path/to/d3dcompiler_47.dll
EOF
    fi
  fi

  if [[ -n "$NATIVE_SRC" ]]; then
    if [[ ! -f "$NATIVE_SRC" ]] || ! larp_is_pe64 "$NATIVE_SRC" || larp_is_wine_builtin "$NATIVE_SRC"; then
      printf 'error: %s is not a valid native x64 d3dcompiler_47.dll.\n' "$NATIVE_SRC" >&2
      exit 1
    fi
    if [[ ! -f "$MANAGED_D3DCOMPILER" && ! -e "$SAVED_D3DCOMPILER" && -f "$PREFIX_D3DCOMPILER" && ! -L "$PREFIX_D3DCOMPILER" ]]; then
      if ! cmp -s "$NATIVE_SRC" "$PREFIX_D3DCOMPILER"; then
        mv -f "$PREFIX_D3DCOMPILER" "$SAVED_D3DCOMPILER"
      fi
    fi
    larp_install_if_changed "$NATIVE_SRC" "$PREFIX_D3DCOMPILER" 1
    : > "$MANAGED_D3DCOMPILER"
    printf 'Installed native x64 d3dcompiler_47.dll into %s.\n' "$PREFIX_D3DCOMPILER"
  fi
fi

# --- NVIDIA DLSS (driver Wine DLLs + opt-in/user-supplied nvngx_dlss.dll) ---
if [[ "$GPU_VENDOR" == "nvidia" && "$SKIP_DLSS" -eq 0 ]]; then
  nv_wine_dir="$(larp_find_nvidia_wine_dir || true)"
  if [[ -n "$nv_wine_dir" ]]; then
    for dll in nvngx_dlssg.dll nvngx_dlssd.dll; do
      if [[ ! -e "$LARP_LINUX_DLSS_DIR/$dll" && -e "$nv_wine_dir/$dll" ]]; then
        ln -s "$nv_wine_dir/$dll" "$LARP_LINUX_DLSS_DIR/$dll"
        printf 'Linked %s -> %s\n' "$LARP_LINUX_DLSS_DIR/$dll" "$nv_wine_dir/$dll"
      fi
    done
  fi

  DLSS_DEST="$LARP_LINUX_DLSS_DIR/nvngx_dlss.dll"
  dlss_src="${DLSS_SOURCE_ARG:-${LARP_DLSS_SOURCE_DIR:-}}"

  if [[ -n "$dlss_src" ]]; then
    if [[ -d "$dlss_src" ]]; then
      dlss_src="$dlss_src/nvngx_dlss.dll"
    fi
    if ! larp_is_pe64 "$dlss_src" || larp_is_wine_builtin "$dlss_src"; then
      printf 'error: %s is not a valid native 64-bit nvngx_dlss.dll.\n' "$dlss_src" >&2
      exit 1
    fi
    ln -sf "$(larp_abspath "$dlss_src")" "$DLSS_DEST"
    printf 'Linked user-supplied nvngx_dlss.dll -> %s\n' "$dlss_src"
  elif [[ "$FORCE_DLSS" -eq 0 ]] && larp_is_pe64 "$DLSS_DEST" && ! larp_is_wine_builtin "$DLSS_DEST"; then
    printf 'NVIDIA nvngx_dlss.dll already present in %s.\n' "$LARP_LINUX_DLSS_DIR"
  else
    dlss_fetched=""
    if [[ "$IS_INTERACTIVE" -eq 1 && "$ACCEPT_DLSS_LICENSE" != "1" ]]; then
      printf '\nNVIDIA DLSS Super Resolution requires x64 nvngx_dlss.dll in %s.\n' "$LARP_LINUX_DLSS_DIR"
      if ask_yn "Download x64 nvngx_dlss.dll from the official NVIDIA/DLSS ($DLSS_VERSION) repository?" y; then
        printf '  License: https://github.com/NVIDIA/DLSS/blob/%s/LICENSE.txt\n' "$DLSS_VERSION"
        if ask_yn 'Do you accept the NVIDIA RTX SDKs License Terms?' n; then
          ACCEPT_DLSS_LICENSE=1
        fi
      fi
      if [[ "$ACCEPT_DLSS_LICENSE" != "1" ]]; then
        custom_dlss="$(ask_value 'Optional path to a local nvngx_dlss.dll or folder (blank to skip)' '')"
        if [[ -n "$custom_dlss" ]]; then
          [[ -d "$custom_dlss" ]] && custom_dlss="$custom_dlss/nvngx_dlss.dll"
          if ! larp_is_pe64 "$custom_dlss" || larp_is_wine_builtin "$custom_dlss"; then
            printf 'warning: %s is not a valid 64-bit PE nvngx_dlss.dll; skipping.\n' "$custom_dlss" >&2
          else
            ln -sf "$(larp_abspath "$custom_dlss")" "$DLSS_DEST"
            printf 'Linked user-supplied nvngx_dlss.dll -> %s\n' "$custom_dlss"
          fi
        fi
      fi
    fi

    if [[ ! -e "$DLSS_DEST" || "$FORCE_DLSS" -eq 1 ]]; then
      dlss_fetched="$(fetch_github_dlss || true)"
      if [[ -n "$dlss_fetched" ]]; then
        if [[ ! -f "$dlss_fetched" ]] || ! larp_is_pe64 "$dlss_fetched" || larp_is_wine_builtin "$dlss_fetched"; then
          printf 'error: %s is not a valid x64 nvngx_dlss.dll.\n' "$dlss_fetched" >&2
          exit 1
        fi
        larp_install_if_changed "$dlss_fetched" "$DLSS_DEST" 1
        printf 'Installed x64 nvngx_dlss.dll into %s.\n' "$DLSS_DEST"
      elif [[ ! -e "$DLSS_DEST" ]]; then
        cat <<EOF
note: nvngx_dlss.dll was not found in $LARP_LINUX_DLSS_DIR.
To download the x64 DLL from official NVIDIA/DLSS ($DLSS_VERSION), read:
  https://github.com/NVIDIA/DLSS/blob/$DLSS_VERSION/LICENSE.txt
Then re-run with:
  DLSS_ACCEPT_LICENSE=1 linux/setup.sh
Or copy/link your own nvngx_dlss.dll:
  linux/setup.sh --dlss-dir /path/to/dir
EOF
      fi
    fi
  fi
fi

printf '\nSetup complete.\n'
if [[ ! -f "$REPO_ROOT/target/x86_64-pc-windows-msvc/release/larp.exe" ]]; then
  printf 'Next step 1: build larp.exe with: %s/build.sh --install-toolchain\n' "$SCRIPT_DIR"
  printf 'Next step 2: launch the game with: %s/run.sh\n' "$SCRIPT_DIR"
else
  printf 'Next step: launch the game with: %s/run.sh\n' "$SCRIPT_DIR"
fi
