#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/common.sh"

REPO_ROOT="$(larp_repo_root)"
# The Mesa cache variables as the caller passed them, before linux.env can set its own
# (see FROM_STEAM below).
CALLER_MESA_DIR="${MESA_SHADER_CACHE_DIR-}"
CALLER_MESA_MAX="${MESA_SHADER_CACHE_MAX_SIZE-}"
larp_load_config "$REPO_ROOT"

DRY_RUN=0
RUN_SETUP=0
REBUILD=0
NO_TAIL=0
PRINT_ENV=0
NO_NETNS="${LARP_NO_NETNS:-0}"
PROFILE="release"
GAME_ARG=""
PASS_ARGS=()

usage() {
  cat <<'EOF'
Usage: linux/run.sh [options] [game_exe_or_dir] [-- extra larp args...]

Launch an Xbox Series title via larp.exe inside Proton (umu-run).

Options:
  --dry-run                Prepare without passing --execute to larp.exe
  --setup                  Run linux/setup.sh before launching
  --rebuild                Build larp.exe from this checkout (linux/build.sh) first, then run it
  --profile <name>         Binary profile: release (default), diag, or tracy
  --gpu <auto|nvidia|amd>  Override GPU vendor detection
  --no-netns               Run in host network namespace instead of unshare --net
  --no-tail                Do not stream play.log to stdout while running
  --print-env              Print resolved environment and command, then exit
  -h, --help               Show this help message
EOF
}

ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --setup)
      RUN_SETUP=1
      shift
      ;;
    --rebuild)
      REBUILD=1
      shift
      ;;
    --profile)
      if [[ $# -lt 2 ]]; then
        printf 'error: --profile requires an argument.\n' >&2
        exit 1
      fi
      PROFILE="$2"
      shift 2
      ;;
    --gpu)
      if [[ $# -lt 2 ]]; then
        printf 'error: --gpu requires auto, nvidia, or amd.\n' >&2
        exit 1
      fi
      export LARP_LINUX_GPU="$2"
      shift 2
      ;;
    --no-netns)
      NO_NETNS=1
      shift
      ;;
    --no-tail)
      NO_TAIL=1
      shift
      ;;
    --print-env)
      PRINT_ENV=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      PASS_ARGS+=("$@")
      break
      ;;
    -*)
      PASS_ARGS+=("$1")
      shift
      ;;
    *)
      if [[ -z "$GAME_ARG" ]]; then
        GAME_ARG="$1"
      else
        PASS_ARGS+=("$1")
      fi
      shift
      ;;
  esac
done

case "$PROFILE" in
  release|diag|tracy) ;;
  *)
    printf 'error: invalid profile "%s" (expected release, diag, or tracy).\n' "$PROFILE" >&2
    exit 1
    ;;
esac

if [[ "$RUN_SETUP" -eq 1 && "$PRINT_ENV" -eq 0 ]]; then
  "$SCRIPT_DIR/setup.sh"
fi

if [[ "$PRINT_ENV" -eq 0 ]] && ! command -v umu-run >/dev/null 2>&1; then
  larp_reexec_in_nix "$REPO_ROOT" "$SCRIPT_PATH" "${ORIG_ARGS[@]}" || true
  printf 'error: umu-run is required to launch larp under Proton.\n' >&2
  printf 'Install umu-launcher, enter nix develop "path:%s", or set LARP_NIX_AUTO=1.\n' "$REPO_ROOT" >&2
  exit 1
fi

GAME_INPUT="${GAME_ARG:-${LARP_GAME_EXE:-}}"
if [[ -z "$GAME_INPUT" ]]; then
  printf 'error: no game executable specified.\n' >&2
  printf 'Pass /path/to/game_scarlett_master.exe or set LARP_GAME_EXE in ~/.config/larp/linux.env.\n' >&2
  exit 1
fi

if [[ -d "$GAME_INPUT" ]]; then
  if [[ -f "$GAME_INPUT/game_scarlett_master.exe" ]]; then
    GAME_EXE="$GAME_INPUT/game_scarlett_master.exe"
  elif [[ -f "$GAME_INPUT/game/game_scarlett_master.exe" ]]; then
    GAME_EXE="$GAME_INPUT/game/game_scarlett_master.exe"
  else
    printf 'error: could not find game_scarlett_master.exe inside directory "%s".\n' "$GAME_INPUT" >&2
    exit 1
  fi
else
  GAME_EXE="$GAME_INPUT"
fi

if [[ ! -f "$GAME_EXE" ]]; then
  printf 'error: game executable not found: %s\n' "$GAME_EXE" >&2
  exit 1
fi
GAME_EXE="$(larp_abspath "$GAME_EXE")"
GAME_DIR="$(dirname "$GAME_EXE")"

LARP_EXE="$REPO_ROOT/target/x86_64-pc-windows-msvc/$PROFILE/larp.exe"
BUILD_HINT="$SCRIPT_DIR/build.sh$([[ "$PROFILE" == "release" ]] || printf ' --%s' "$PROFILE")"
if [[ "$REBUILD" -eq 1 && "$PRINT_ENV" -eq 0 ]]; then
  BUILD_ARGS=()
  [[ "$PROFILE" == "release" ]] || BUILD_ARGS+=("--$PROFILE")
  "$SCRIPT_DIR/build.sh" "${BUILD_ARGS[@]}"
fi
if [[ ! -f "$LARP_EXE" ]]; then
  printf 'error: larp.exe not found at %s\n' "$LARP_EXE" >&2
  printf 'Build it first with: %s (or pass --rebuild)\n' "$BUILD_HINT" >&2
  exit 1
fi

# Which build runs. larp.exe carries the commit it was built from, with -dirty after it when
# the source differed from that commit (apps/larp/src/stamp.rs); the launcher reads it out of
# the file and says when larp.exe is not the build of this checkout.
# SOURCE_PATHS is what counts as source, as SOURCE in apps/larp/build.rs.
SOURCE_PATHS=(apps crates shaders Cargo.toml Cargo.lock rust-toolchain.toml .cargo)
EXE_STAMP="$(LC_ALL=C grep -a -o -m 1 'larp-build-stamp:[0-9a-f]\{40\}\(-dirty\)\{0,1\};' -- "$LARP_EXE" 2>/dev/null | head -n 1 || true)"
EXE_STAMP="${EXE_STAMP#larp-build-stamp:}"
EXE_STAMP="${EXE_STAMP%;}"
EXE_COMMIT="${EXE_STAMP%-dirty}"
EXE_BUILD="unknown"
if [[ -n "$EXE_STAMP" ]]; then
  EXE_BUILD="${EXE_COMMIT:0:7}${EXE_STAMP#"$EXE_COMMIT"}"
fi
STALE_WARNING=""
if command -v git >/dev/null 2>&1 \
    && SRC_TOP="$(git -C "$REPO_ROOT" rev-parse --show-toplevel 2>/dev/null)" && [[ "$SRC_TOP" -ef "$REPO_ROOT" ]] \
    && SRC_COMMIT="$(git -C "$REPO_ROOT" rev-parse --verify HEAD 2>/dev/null)"; then
  SRC_CHANGED="$(git -C "$REPO_ROOT" --no-optional-locks status --porcelain --untracked-files=normal -- "${SOURCE_PATHS[@]}" 2>/dev/null | head -n 1 || true)"
  STALE=""
  STALE_ADVICE="Run $BUILD_HINT, or pass --rebuild, to build this checkout"
  if [[ -z "$EXE_STAMP" ]]; then
    STALE="does not say which commit it was built from, so it may not be a build of this checkout (at ${SRC_COMMIT:0:7})"
  elif [[ "$EXE_COMMIT" != "$SRC_COMMIT" ]]; then
    APART=""
    if git -C "$REPO_ROOT" merge-base --is-ancestor "$EXE_COMMIT" "$SRC_COMMIT" 2>/dev/null; then
      APART=", $(git -C "$REPO_ROOT" rev-list --count "$EXE_COMMIT..$SRC_COMMIT") commits later"
    elif git -C "$REPO_ROOT" merge-base --is-ancestor "$SRC_COMMIT" "$EXE_COMMIT" 2>/dev/null; then
      APART=", $(git -C "$REPO_ROOT" rev-list --count "$SRC_COMMIT..$EXE_COMMIT") commits earlier"
      STALE_ADVICE="larp.exe is the newer of the two; a rebuild would go back to this checkout's source"
    fi
    STALE="was built from commit ${EXE_COMMIT:0:7}, and this checkout is at ${SRC_COMMIT:0:7}$APART"
  elif [[ "$EXE_STAMP" == "$EXE_COMMIT" && -n "$SRC_CHANGED" ]]; then
    STALE="was built from commit ${EXE_COMMIT:0:7} as committed, and this checkout has uncommitted source changes"
  elif [[ "$EXE_STAMP" != "$EXE_COMMIT" && -z "$SRC_CHANGED" ]]; then
    STALE="was built with uncommitted changes that this checkout (at ${SRC_COMMIT:0:7}) does not have"
  fi
  if [[ -n "$STALE" ]]; then
    STALE_WARNING="warning: $LARP_EXE $STALE. $STALE_ADVICE."
    printf '%s\n' "$STALE_WARNING" >&2
  fi
fi

PROTON_DIR="$(larp_find_proton || true)"
if [[ -z "$PROTON_DIR" ]]; then
  printf 'error: no Steam Proton installation found. Set PROTONPATH=/path/to/proton.\n' >&2
  exit 1
fi

# Capture launcher-local paths before sanitizing LARP_* variables for larp.exe.
LOCAL_DATA_DIR="$LARP_LINUX_DATA"
LOCAL_CACHE_DIR="$LARP_LINUX_CACHE"
LOCAL_DLSS_DIR="$LARP_LINUX_DLSS_DIR"
LOCAL_LOG_CFG="$LARP_LINUX_LOG"
# The patched vkd3d-proton for AMD: LARP_VKD3D_PROTON_DIR, else a build of your own in
# $LOCAL_DATA_DIR/vkd3d-proton, else the one shipped in linux/vkd3d-proton.
if [[ -n "${LARP_VKD3D_PROTON_DIR:-}" ]]; then
  LOCAL_VKD3D_CUSTOM_DIR="$LARP_VKD3D_PROTON_DIR"
elif [[ -e "$LOCAL_DATA_DIR/vkd3d-proton/d3d12.dll" || -e "$LOCAL_DATA_DIR/vkd3d-proton/d3d12core.dll" ]]; then
  LOCAL_VKD3D_CUSTOM_DIR="$LOCAL_DATA_DIR/vkd3d-proton"
else
  LOCAL_VKD3D_CUSTOM_DIR="$SCRIPT_DIR/vkd3d-proton"
fi
SYS32="$(larp_wine_system32_dir)"

if [[ ! -f "$WINEPREFIX/pfx/system.reg" ]]; then
  printf 'warning: Proton prefix %s is not initialized yet; run %s/setup.sh first for best results.\n' "$WINEPREFIX" "$SCRIPT_DIR" >&2
elif ! larp_has_native_d3dcompiler; then
  printf 'warning: native d3dcompiler_47.dll is not installed in %s; host ray tracing will stay disabled until %s/setup.sh runs.\n' "$SYS32" "$SCRIPT_DIR" >&2
fi

if [[ -n "${LARP_RESOLUTION:-}" ]]; then
  printf 'warning: LARP_RESOLUTION=%s is set; Xbox Series X builds allocate a fixed 64 MiB 4K backbuffer arena and can assert on lower resolutions.\n' "$LARP_RESOLUTION" >&2
fi

GPU_VENDOR="$(larp_detect_gpu)"
CPUS="$(nproc 2>/dev/null || echo 8)"
PRELOAD_DEFAULT="$(( (CPUS * 3) / 4 ))"
[[ "$PRELOAD_DEFAULT" -lt 4 ]] && PRELOAD_DEFAULT=4
[[ "$PRELOAD_DEFAULT" -gt 18 ]] && PRELOAD_DEFAULT=18

DSTORAGE_DEFAULT="$(( (CPUS * 2) / 3 ))"
[[ "$DSTORAGE_DEFAULT" -lt 4 ]] && DSTORAGE_DEFAULT=4
[[ "$DSTORAGE_DEFAULT" -gt 16 ]] && DSTORAGE_DEFAULT=16

export GAMEID="${GAMEID:-umu-default}"
export PROTONPATH="$PROTON_DIR"
export GLIBC_TUNABLES="${GLIBC_TUNABLES:-glibc.pthread.rseq=0}"
export DISABLE_LSFGVK="${DISABLE_LSFGVK:-1}"

# Steam exports its own WINEDLLOVERRIDES (e.g. dxgi=n) into a non-Steam shortcut. Proton
# appends its own entries, and Wine takes the last entry for a DLL, but Proton reads an
# inherited dxgi=b as a request for Wine's builtin dxgi.dll and drops its own. Inherited
# entries for these DLLs are dropped, so Proton's defaults and the two below apply; the
# rest are kept.
larp_dll_overrides() {
  local own='dxgi=n,b;d3dcompiler_47=n,b'
  local kept="" entry suffix name joined entries=() names=() rest=()
  # Arrays, not unquoted expansions: Wine takes entries such as '*dxgi=n', which the shell
  # would otherwise match against file names.
  IFS=';' read -r -a entries <<< "${1:-}"
  for entry in ${entries[@]+"${entries[@]}"}; do
    suffix=""
    [[ "$entry" == *=* ]] && suffix="=${entry#*=}"
    # One entry can name several DLLs: d3d11,dxgi=n.
    IFS=',' read -r -a names <<< "${entry%%=*}"
    rest=()
    for name in ${names[@]+"${names[@]}"}; do
      case "$name" in
        d3d12|d3d12core|dxgi|d3d11|d3dcompiler_47|'') ;;
        *) rest+=("$name") ;;
      esac
    done
    if [[ ${#rest[@]} -gt 0 ]]; then
      joined="$(IFS=','; printf '%s' "${rest[*]}")"
      kept="${kept:+$kept;}$joined$suffix"
    fi
  done
  printf '%s\n' "${kept:+$kept;}$own"
}

WINEDLLOVERRIDES="$(larp_dll_overrides "${WINEDLLOVERRIDES:-}")"
export WINEDLLOVERRIDES

# Started from a Steam shortcut, Steam adds its Fossilize capture layer and points Mesa's
# shader cache at its own directory and size. The layer records each of the ~83,600
# pipelines larp.exe recreates on every start, a dump nothing here reads, and costs CPU per
# pipeline: it is always off. Steam's cache variables are dropped unless
# LARP_KEEP_STEAM_MESA_CACHE=1 keeps them. Steam's own variables show that Steam started
# the launcher; cache variables set for a start from a terminal or in linux.env are the user's and stay.
FROM_STEAM=0
if [[ -n "${SteamGameId:-}${SteamAppId:-}${SteamEnv:-}${ENABLE_VK_LAYER_VALVE_steam_fossilize_1:-}" ]] \
  || compgen -v STEAM_FOSSILIZE_ >/dev/null; then
  FROM_STEAM=1
fi
export DISABLE_VK_LAYER_VALVE_steam_fossilize_1=1
while IFS= read -r fossilize_var; do
  unset "$fossilize_var"
done < <(compgen -v STEAM_FOSSILIZE_ || true)
if [[ "$FROM_STEAM" -eq 1 && "${LARP_KEEP_STEAM_MESA_CACHE:-0}" != "1" ]]; then
  # A value linux.env set is the user's, not Steam's.
  if [[ "${MESA_SHADER_CACHE_DIR-}" == "$CALLER_MESA_DIR" ]]; then
    unset MESA_SHADER_CACHE_DIR
  fi
  if [[ "${MESA_SHADER_CACHE_MAX_SIZE-}" == "$CALLER_MESA_MAX" ]]; then
    unset MESA_SHADER_CACHE_MAX_SIZE
  fi
fi
export MESA_SHADER_CACHE_DIR="${MESA_SHADER_CACHE_DIR:-$LOCAL_CACHE_DIR/mesa}"
export MESA_SHADER_CACHE_MAX_SIZE="${MESA_SHADER_CACHE_MAX_SIZE:-32G}"

# Map short aliases (matching larp-linux) when LARP_* counterparts are unset.
map_short_alias() {
  local short_name="$1" larp_name="$2"
  if [[ -z "${!larp_name:-}" && -n "${!short_name:-}" ]]; then
    export "$larp_name=${!short_name}"
  fi
}

map_short_alias SONY_PAD LARP_SONY_PAD
map_short_alias DUALSENSE_RUMBLE LARP_DUALSENSE_RUMBLE
map_short_alias RUMBLE_GAIN LARP_RUMBLE_GAIN
map_short_alias HAPTICS_GAIN_DB LARP_HAPTICS_GAIN_DB
map_short_alias HAPTICS_LOG LARP_HAPTICS_LOG
map_short_alias SPEAKER LARP_SPEAKER
map_short_alias SPEAKER_GAIN_DB LARP_SPEAKER_GAIN_DB
map_short_alias SPEAKER_SCANNER LARP_SPEAKER_SCANNER
map_short_alias PAD_EFFECTS_LOG LARP_PAD_EFFECTS_LOG
map_short_alias DUALSENSE_ICONS_PATH LARP_DUALSENSE_ICONS_PATH
map_short_alias PHONE_PHOTO_BACK LARP_PHONE_PHOTO_BACK
map_short_alias FRAME_RATE LARP_FRAME_RATE
map_short_alias SHADER_OPT LARP_SHADER_OPT
map_short_alias MESH_EDGE_FLAGS LARP_MESH_EDGE_FLAGS

export LARP_CACHE_DIR="${LARP_CACHE_DIR:-$(larp_to_wine_path "$LOCAL_CACHE_DIR")}"
export LARP_DATA_DIR="${LARP_DATA_DIR:-$(larp_to_wine_path "$LOCAL_DATA_DIR/data")}"

SHADER_REPLACE_DIR="$REPO_ROOT/target/shader-replace"
if [[ -d "$SHADER_REPLACE_DIR" && -z "${LARP_SHADER_REPLACE:-}" ]]; then
  export LARP_SHADER_REPLACE
  LARP_SHADER_REPLACE="$(larp_to_wine_path "$SHADER_REPLACE_DIR")"
fi

export LARP_FRAME_RATE="${LARP_FRAME_RATE:-60}"
export LARP_PRELOAD_THREADS="${LARP_PRELOAD_THREADS:-$PRELOAD_DEFAULT}"
export LARP_DSTORAGE_WORKERS="${LARP_DSTORAGE_WORKERS:-$DSTORAGE_DEFAULT}"
export LARP_DSTORAGE_STAGING_MB="${LARP_DSTORAGE_STAGING_MB:-128}"
export LARP_DSTORAGE_CACHE_GB="${LARP_DSTORAGE_CACHE_GB:-64}"

extra_pv_paths=()
if [[ -n "${LARP_DUALSENSE_ICONS_PATH:-}" ]]; then
  if [[ "$LARP_DUALSENSE_ICONS_PATH" != [A-Za-z]:* ]]; then
    if [[ -d "$LARP_DUALSENSE_ICONS_PATH" ]]; then
      extra_pv_paths+=("$LARP_DUALSENSE_ICONS_PATH")
      LARP_DUALSENSE_ICONS_PATH="$(larp_to_wine_path "$LARP_DUALSENSE_ICONS_PATH")"
      export LARP_DUALSENSE_ICONS_PATH
    else
      printf 'warning: LARP_DUALSENSE_ICONS_PATH="%s" does not exist; ignoring.\n' "$LARP_DUALSENSE_ICONS_PATH" >&2
      unset LARP_DUALSENSE_ICONS_PATH
    fi
  fi
elif [[ -d "$LOCAL_DATA_DIR/data/dualsense-icons" ]]; then
  LARP_DUALSENSE_ICONS_PATH="$(larp_to_wine_path "$LOCAL_DATA_DIR/data/dualsense-icons")"
  export LARP_DUALSENSE_ICONS_PATH
fi

# larp.exe reads LARP_CONTROLS_INI as a Windows path.
if [[ -n "${LARP_CONTROLS_INI:-}" && "$LARP_CONTROLS_INI" != [A-Za-z]:* ]]; then
  if [[ -f "$LARP_CONTROLS_INI" ]]; then
    extra_pv_paths+=("$(dirname "$(larp_abspath "$LARP_CONTROLS_INI")")")
    LARP_CONTROLS_INI="$(larp_to_wine_path "$LARP_CONTROLS_INI")"
    export LARP_CONTROLS_INI
  else
    printf 'warning: LARP_CONTROLS_INI="%s" does not exist; ignoring.\n' "$LARP_CONTROLS_INI" >&2
    unset LARP_CONTROLS_INI
  fi
fi

dlss_symlinks=()
# Which vkd3d-proton goes into the prefix; the log records it. Only the patched build
# (patches/vkd3d-proton-wave32.patch) reads VKD3D_FORCE_WAVE32.
VKD3D_PROTON_USED="Proton's own"
VKD3D_PROTON_WARNING=""
VKD3D_PATCHED_DIR=""
case "$GPU_VENDOR" in
  nvidia)
    export VKD3D_CONFIG="${VKD3D_CONFIG:-pipeline_library_app_cache}"
    export PROTON_FORCE_NVAPI="${PROTON_FORCE_NVAPI:-1}"
    export VKD3D_FILTER_DEVICE_NAME="${VKD3D_FILTER_DEVICE_NAME:-NVIDIA}"
    export DXVK_FILTER_DEVICE_NAME="${DXVK_FILTER_DEVICE_NAME:-NVIDIA}"
    export __GL_SHADER_DISK_CACHE="${__GL_SHADER_DISK_CACHE:-1}"
    export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP="${__GL_SHADER_DISK_CACHE_SKIP_CLEANUP:-1}"
    export __GL_SHADER_DISK_CACHE_PATH="${__GL_SHADER_DISK_CACHE_PATH:-$LOCAL_CACHE_DIR/gl-shader-cache}"

    if [[ -e "$LOCAL_DLSS_DIR/nvngx_dlss.dll" ]]; then
      export LARP_DLSS_PATH="${LARP_DLSS_PATH:-$(larp_to_wine_path "$LOCAL_DLSS_DIR")}"
      export LARP_UPSCALER="${LARP_UPSCALER:-dlss}"
      export LARP_UPSCALER_SCALE="${LARP_UPSCALER_SCALE:-balanced}"
      export LARP_REFLEX="${LARP_REFLEX:-boost}"
      dlss_symlinks+=("$LOCAL_DLSS_DIR/nvngx_dlss.dll")
      if [[ -e "$LOCAL_DLSS_DIR/nvngx_dlssg.dll" ]]; then
        export LARP_FRAME_GENERATION="${LARP_FRAME_GENERATION:-2x}"
        export LARP_FRAME_GENERATOR="${LARP_FRAME_GENERATOR:-dlss}"
        dlss_symlinks+=("$LOCAL_DLSS_DIR/nvngx_dlssg.dll")
      fi
      if [[ -e "$LOCAL_DLSS_DIR/nvngx_dlssd.dll" ]]; then
        dlss_symlinks+=("$LOCAL_DLSS_DIR/nvngx_dlssd.dll")
      fi
    fi
    ;;
  amd)
    export AMD_VULKAN_ICD="${AMD_VULKAN_ICD:-RADV}"
    export VKD3D_CONFIG="${VKD3D_CONFIG:-pipeline_library_app_cache,dxr11,no_descriptor_heap}"
    export VKD3D_FORCE_WAVE32="${VKD3D_FORCE_WAVE32:-1}"

    if [[ -f "$LOCAL_VKD3D_CUSTOM_DIR/d3d12.dll" && -f "$LOCAL_VKD3D_CUSTOM_DIR/d3d12core.dll" ]]; then
      for vkd_dll in d3d12.dll d3d12core.dll; do
        if ! larp_is_pe64 "$LOCAL_VKD3D_CUSTOM_DIR/$vkd_dll"; then
          printf 'error: %s/%s is not a 64-bit Windows PE DLL.\n' "$LOCAL_VKD3D_CUSTOM_DIR" "$vkd_dll" >&2
          exit 1
        fi
        if [[ "$PRINT_ENV" -eq 0 && -d "$SYS32" ]]; then
          larp_install_if_changed "$LOCAL_VKD3D_CUSTOM_DIR/$vkd_dll" "$SYS32/$vkd_dll" 1
        fi
      done
      # larp_dll_overrides dropped any inherited d3d12 and d3d12core entries.
      export WINEDLLOVERRIDES="d3d12=n,b;d3d12core=n,b;$WINEDLLOVERRIDES"
      VKD3D_PROTON_USED="patched ($LOCAL_VKD3D_CUSTOM_DIR), installed before Proton's prefix setup"
      VKD3D_PATCHED_DIR="$LOCAL_VKD3D_CUSTOM_DIR"
    elif [[ -f "$LOCAL_VKD3D_CUSTOM_DIR/d3d12.dll" || -f "$LOCAL_VKD3D_CUSTOM_DIR/d3d12core.dll" ]]; then
      printf 'error: incomplete %s (need both 64-bit d3d12.dll and d3d12core.dll).\n' "$LOCAL_VKD3D_CUSTOM_DIR" >&2
      exit 1
    else
      VKD3D_PROTON_WARNING="warning: no patched vkd3d-proton in $LOCAL_VKD3D_CUSTOM_DIR. On an AMD GPU, Proton's own build leaves VKD3D_FORCE_WAVE32 without effect and character faces broken, and larp is not tested with it. Build vkd3d-proton with the patches in patches/ and put its d3d12.dll and d3d12core.dll there (see docs/linux.md)."
      printf '%s\n' "$VKD3D_PROTON_WARNING" >&2
    fi

    if [[ "$PRINT_ENV" -eq 0 && -d "$SYS32" ]]; then
      for fsr4_cand in "$LOCAL_DATA_DIR/fsr4/amdxcffx64.dll" "$LOCAL_DATA_DIR/fsr/amdxcffx64.dll"; do
        if larp_is_pe64 "$fsr4_cand"; then
          larp_install_if_changed "$fsr4_cand" "$SYS32/amdxcffx64.dll"
          break
        fi
      done
    fi

    if [[ -n "${LARP_FSR_PATH:-}" ]]; then
      export LARP_UPSCALER="${LARP_UPSCALER:-fsr}"
      export LARP_UPSCALER_SCALE="${LARP_UPSCALER_SCALE:-balanced}"
    fi
    ;;
  *)
    export VKD3D_CONFIG="${VKD3D_CONFIG:-pipeline_library_app_cache}"
    ;;
esac

# Network isolation prevents outbound crash uploads (such as Backtrace) without blocking
# X11 or host audio. Note: umu-run rejects UID 0, so map the current user explicitly.
NETNS_CMD=()
NETNS_MODE="host"
if [[ "$NO_NETNS" == "1" ]]; then
  NETNS_MODE="host (LARP_NO_NETNS=1)"
elif command -v unshare >/dev/null 2>&1; then
  if unshare --user --map-current-user --net true 2>/dev/null; then
    NETNS_CMD=(unshare --user --map-current-user --net)
    NETNS_MODE="isolated"
  elif unshare --user --map-user="$(id -u)" --map-group="$(id -g)" --net true 2>/dev/null; then
    NETNS_CMD=(unshare --user --map-user="$(id -u)" --map-group="$(id -g)" --net)
    NETNS_MODE="isolated"
  else
    NETNS_MODE="host (unshare unavailable)"
  fi
else
  NETNS_MODE="host (unshare missing)"
fi

if [[ "$NETNS_MODE" == "isolated" ]]; then
  if [[ "${SDL_JOYSTICK_DISABLE_UDEV:-1}" != "0" ]]; then
    export SDL_JOYSTICK_DISABLE_UDEV=1
  else
    unset SDL_JOYSTICK_DISABLE_UDEV
  fi
fi

# Strip launcher-only and unrecognized LARP_* variables before invoking Wine / larp.exe.
declare -A LARP_LAUNCHER_VARS=(
  [LARP_DLSS_SOURCE_DIR]=1
  [LARP_GAME_DIR]=1
  [LARP_GAME_EXE]=1
  [LARP_HOME]=1
  [LARP_IN_NIX_SHELL]=1
  [LARP_KEEP_STEAM_MESA_CACHE]=1
  [LARP_LINUX_CACHE]=1
  [LARP_LINUX_CONFIG]=1
  [LARP_LINUX_DATA]=1
  [LARP_LINUX_DLSS_DIR]=1
  [LARP_LINUX_GPU]=1
  [LARP_LINUX_LOG]=1
  [LARP_NO_NETNS]=1
  [LARP_NIX_AUTO]=1
  [LARP_VKD3D_PROTON_DIR]=1
)

declare -A LARP_RUNTIME_ALLOWLIST=(
  [LARP_AFTERMATH]=1
  [LARP_AFTERMATH_PATH]=1
  [LARP_ALIAS_POOL_DUMP]=1
  [LARP_ALIAS_SHARE]=1
  [LARP_AMD_GLASS_PREPASS]=1
  [LARP_ASK_WHY]=1
  [LARP_CACHE_DIR]=1
  [LARP_CAPTURE]=1
  [LARP_CAPTURE_FRAMES]=1
  [LARP_CAPTURE_WORLD]=1
  [LARP_CAPTURE_WORLD_EVERY]=1
  [LARP_CARD_TIMES]=1
  [LARP_CONTROLS]=1
  [LARP_CONTROLS_INI]=1
  [LARP_CORES]=1
  [LARP_CVV]=1
  [LARP_D3D12_DEBUG]=1
  [LARP_D3D12_DRED]=1
  [LARP_D3D12_GBV]=1
  [LARP_DARK_TITLE]=1
  [LARP_DATA_DIR]=1
  [LARP_DISPLAY_MODE]=1
  [LARP_DISPLAY_REFRESH]=1
  [LARP_DLSS_JITTER]=1
  [LARP_DLSS_LOG]=1
  [LARP_DLSS_PATH]=1
  [LARP_DLSS_PRESET]=1
  [LARP_DSTORAGE_CACHE_CHECK]=1
  [LARP_DSTORAGE_CACHE_GB]=1
  [LARP_DSTORAGE_STAGING_MB]=1
  [LARP_DSTORAGE_WORKERS]=1
  [LARP_DS_LIGHTBAR]=1
  [LARP_DS_TRIGGERS]=1
  [LARP_DS_TRIGGER_RUMBLE]=1
  [LARP_DUALSENSE]=1
  [LARP_DUALSENSE_ICONS_PATH]=1
  [LARP_DUALSENSE_RUMBLE]=1
  [LARP_DUMP_DRAW_BYTES]=1
  [LARP_DUMP_TARGETS]=1
  [LARP_DXIL]=1
  [LARP_EMIT_DUMP]=1
  [LARP_EXPOSURE]=1
  [LARP_FG_HUDLESS]=1
  [LARP_FIRST_PERSON]=1
  [LARP_FRAME_GENERATION]=1
  [LARP_FRAME_GENERATOR]=1
  [LARP_FRAME_RATE]=1
  [LARP_FSR_PATH]=1
  [LARP_GPU_TIMING]=1
  [LARP_HAPTICS_GAIN_DB]=1
  [LARP_HAPTICS_LOG]=1
  [LARP_HDR]=1
  [LARP_HDR_MAX_NITS]=1
  [LARP_HDR_PAPER_WHITE]=1
  [LARP_HEAP_CHECK]=1
  [LARP_HELPER_PRIORITY]=1
  [LARP_HOST_MAX_WAVE]=1
  [LARP_HOST_NAME]=1
  [LARP_INPUT_SCRIPT]=1
  [LARP_KEPT_CHECK]=1
  [LARP_LANGUAGE]=1
  [LARP_LEAVE_OUT]=1
  [LARP_LOG]=1
  [LARP_LOOP_REPORT]=1
  [LARP_MAP_DRAG_INVERT]=1
  [LARP_MAP_DRAG_SENS]=1
  [LARP_MAP_MOUSE]=1
  [LARP_MAP_WHEEL_INVERT]=1
  [LARP_MESH_EDGE_FLAGS]=1
  [LARP_MFG_UNLOCKER]=1
  [LARP_MFG_UNLOCKER_DLL]=1
  [LARP_MOUSE_CAMERA]=1
  [LARP_MOUSE_CAMERA_SENS]=1
  [LARP_MOUSE_INVERT_Y]=1
  [LARP_MOUSE_SENS]=1
  [LARP_MVFG_OFF]=1
  [LARP_NAME_OBJECTS]=1
  [LARP_NO_ADVISOR]=1
  [LARP_NO_MODS]=1
  [LARP_NOTE_BUFFERS]=1
  [LARP_ONE_QUEUE]=1
  [LARP_PAD_EFFECTS_LOG]=1
  [LARP_PERF_OVERLAY]=1
  [LARP_PHONE_PHOTO_BACK]=1
  [LARP_PIPELINE_WAIT_MS]=1
  [LARP_PIX]=1
  [LARP_PRELOAD_CPU]=1
  [LARP_PRELOAD_THREADS]=1
  [LARP_PROMPTS]=1
  [LARP_RECORD]=1
  [LARP_RECORD_BACKLOG_MB]=1
  [LARP_RECORD_CHUNK_MB]=1
  [LARP_RECORD_CONSTANTS]=1
  [LARP_RECORD_COPIES]=1
  [LARP_RECORD_CROP]=1
  [LARP_RECORD_DEPTH]=1
  [LARP_RECORD_FIRST]=1
  [LARP_RECORD_FLASH]=1
  [LARP_RECORD_POOL_MB]=1
  [LARP_RECORD_RING_MB]=1
  [LARP_RECORD_TOGGLE_GB]=1
  [LARP_REFLEX]=1
  [LARP_RELAUNCHED_FROM]=1
  [LARP_RESOLUTION]=1
  [LARP_RUMBLE_GAIN]=1
  [LARP_RT_POSITIONS_MB]=1
  [LARP_RT_WHOLE]=1
  [LARP_SDL_PATH]=1
  [LARP_SHADER_LOOP_LIMIT]=1
  [LARP_SHADER_NAMES]=1
  [LARP_SHADER_OPT]=1
  [LARP_SHADER_REPLACE]=1
  [LARP_SHADER_SAVE]=1
  [LARP_SHARPENING]=1
  [LARP_SKIP_PIPELINES]=1
  [LARP_SONY_PAD]=1
  [LARP_SPEAKER]=1
  [LARP_SPEAKER_GAIN_DB]=1
  [LARP_SPEAKER_SCANNER]=1
  [LARP_STACKS]=1
  [LARP_STALL_S]=1
  [LARP_STREAMED_FINAL_CHECK]=1
  [LARP_STRETCH]=1
  [LARP_SUBRENDER_WORKERS]=1
  [LARP_TEXTURE_DETAIL]=1
  [LARP_TRACY_FINE]=1
  [LARP_TRACY_WAIT]=1
  [LARP_TRAINER]=1
  [LARP_UPSCALER]=1
  [LARP_UPSCALER_SCALE]=1
  [LARP_VEHICLE_AUTO_CENTER]=1
  [LARP_VIEW_LIMIT]=1
  [LARP_VOICE_LOG]=1
  [LARP_WARP]=1
  [LARP_WATCH_PICKS]=1
  [LARP_WCHEAP_FINAL_CHECK]=1
  [LARP_WHEEL_SCROLL_INVERT]=1
  [LARP_WHEEL_SENS]=1
  [LARP_WRITERS]=1
  [LARP_XMA_DUMP]=1
  [LARP_XMA_PRIORITY]=1
  [LARP_XMA_REFERENCE]=1
  [LARP_XMA_STREAMS]=1
)

while IFS= read -r larp_var; do
  [[ -n "$larp_var" ]] || continue
  if [[ -n "${LARP_LAUNCHER_VARS[$larp_var]:-}" ]]; then
    unset "$larp_var"
  elif [[ -z "${LARP_RUNTIME_ALLOWLIST[$larp_var]:-}" ]]; then
    printf 'warning: ignoring unrecognized LARP_* variable: %s\n' "$larp_var" >&2
    unset "$larp_var"
  fi
done < <(compgen -e LARP_ || true)

PV_RW="$(larp_collect_pv_paths \
  "$REPO_ROOT" \
  "$GAME_DIR" \
  "$LOCAL_DATA_DIR" \
  "$LOCAL_CACHE_DIR" \
  "$WINEPREFIX" \
  "$LOCAL_DLSS_DIR" \
  ${dlss_symlinks[@]+"${dlss_symlinks[@]}"} \
  ${extra_pv_paths[@]+"${extra_pv_paths[@]}"})"
if [[ -n "$PV_RW" ]]; then
  export PRESSURE_VESSEL_FILESYSTEMS_RW="$PV_RW"
fi

LARP_EXE_WIN="$(larp_to_wine_path "$LARP_EXE")"
GAME_EXE_WIN="$(larp_to_wine_path "$GAME_EXE")"

STAMP="$(date +%Y%m%d-%H%M%S)"
if [[ "$LOCAL_LOG_CFG" == "$LOCAL_DATA_DIR/play.log" ]]; then
  ACTUAL_LOG="$LOCAL_DATA_DIR/logs/play-$STAMP.log"
else
  ACTUAL_LOG="$LOCAL_LOG_CFG"
fi
LOG_WIN="$(larp_to_wine_path "$ACTUAL_LOG")"

RUN_ARGS=("run" "$GAME_EXE_WIN")
if [[ "$DRY_RUN" -eq 0 ]]; then
  RUN_ARGS+=("--execute")
fi
RUN_ARGS+=("${PASS_ARGS[@]}")

if [[ "$PRINT_ENV" -eq 1 ]]; then
  cat <<EOF
GPU vendor:                   $GPU_VENDOR
NETNS_MODE:                   $NETNS_MODE
SDL_JOYSTICK_DISABLE_UDEV:    ${SDL_JOYSTICK_DISABLE_UDEV:-}
GLIBC_TUNABLES:               $GLIBC_TUNABLES
DISABLE_LSFGVK:               $DISABLE_LSFGVK
VKD3D_CONFIG:                 ${VKD3D_CONFIG:-}
VKD3D_FORCE_WAVE32:           ${VKD3D_FORCE_WAVE32:-}
MESA_SHADER_CACHE_DIR:        $MESA_SHADER_CACHE_DIR
MESA_SHADER_CACHE_MAX_SIZE:   $MESA_SHADER_CACHE_MAX_SIZE
WINEDLLOVERRIDES:             ${WINEDLLOVERRIDES:-}
PROTONPATH:                   $PROTONPATH
WINEPREFIX:                   $WINEPREFIX
LOCAL_DATA_DIR:               $LOCAL_DATA_DIR
LOCAL_CACHE_DIR:              $LOCAL_CACHE_DIR
PRESSURE_VESSEL_FILESYSTEMS_RW=${PRESSURE_VESSEL_FILESYSTEMS_RW:-}
LARP_CACHE_DIR:               $LARP_CACHE_DIR
LARP_DATA_DIR:                $LARP_DATA_DIR
LARP_SHADER_REPLACE:          ${LARP_SHADER_REPLACE:-}
LARP_DLSS_PATH:               ${LARP_DLSS_PATH:-}
LARP_UPSCALER:                ${LARP_UPSCALER:-}
LARP_UPSCALER_SCALE:          ${LARP_UPSCALER_SCALE:-}
LARP_FRAME_GENERATION:        ${LARP_FRAME_GENERATION:-}
LARP_FRAME_GENERATOR:         ${LARP_FRAME_GENERATOR:-}
LARP_REFLEX:                  ${LARP_REFLEX:-}
LARP_DISPLAY_MODE:            ${LARP_DISPLAY_MODE:-}
LARP_SONY_PAD:                ${LARP_SONY_PAD:-}
LARP_SPEAKER:                 ${LARP_SPEAKER:-}
LARP_DUALSENSE_ICONS_PATH:    ${LARP_DUALSENSE_ICONS_PATH:-}
LARP_PHONE_PHOTO_BACK:        ${LARP_PHONE_PHOTO_BACK:-}
LARP_PRELOAD_THREADS:         $LARP_PRELOAD_THREADS
LARP_DSTORAGE_WORKERS:        $LARP_DSTORAGE_WORKERS
LARP_EXE_WIN:                 $LARP_EXE_WIN
GAME_EXE_WIN:                 $GAME_EXE_WIN
LOG_WIN:                      $LOG_WIN
EOF
  exit 0
fi

mkdir -p \
  "$(dirname "$ACTUAL_LOG")" \
  "$LOCAL_DATA_DIR/logs" \
  "$LOCAL_DATA_DIR/data" \
  "$LOCAL_CACHE_DIR/gl-shader-cache"

if [[ "$LOCAL_LOG_CFG" == "$LOCAL_DATA_DIR/play.log" ]]; then
  if [[ -f "$LOCAL_DATA_DIR/play.log" && ! -L "$LOCAL_DATA_DIR/play.log" ]]; then
    mv -f "$LOCAL_DATA_DIR/play.log" "$LOCAL_DATA_DIR/logs/play-prev-$STAMP.log"
  fi
  if [[ -e "$ACTUAL_LOG" ]]; then
    ACTUAL_LOG="$(mktemp "$LOCAL_DATA_DIR/logs/play-$STAMP.XXXXXX.log")"
    LOG_WIN="$(larp_to_wine_path "$ACTUAL_LOG")"
  else
    : > "$ACTUAL_LOG"
  fi
  ln -sfn "logs/$(basename "$ACTUAL_LOG")" "$LOCAL_DATA_DIR/play.log"
else
  : > "$ACTUAL_LOG"
fi

{
  printf '[launcher] proton=%s\n' "$PROTONPATH"
  printf '[launcher] gpu=%s netns=%s sdl_disable_udev=%s\n' "$GPU_VENDOR" "$NETNS_MODE" "${SDL_JOYSTICK_DISABLE_UDEV:-unset}"
  WAVE32_SHOWN="${VKD3D_FORCE_WAVE32:-unset}"
  if [[ -n "${VKD3D_FORCE_WAVE32:-}" && "$VKD3D_PROTON_USED" != patched* ]]; then
    WAVE32_SHOWN="$VKD3D_FORCE_WAVE32 (no effect: vkd3d-proton is not the patched build)"
  fi
  printf '[launcher] vkd3d-proton=%s vkd3d_force_wave32=%s\n' "$VKD3D_PROTON_USED" "$WAVE32_SHOWN"
  if [[ -n "$VKD3D_PROTON_WARNING" ]]; then printf '[launcher] %s\n' "$VKD3D_PROTON_WARNING"; fi
  printf '[launcher] vkd3d_config=%s winedlloverrides=%s glibc_tunables=%s disable_lsfgvk=%s\n' \
    "${VKD3D_CONFIG:-unset}" "${WINEDLLOVERRIDES:-unset}" "$GLIBC_TUNABLES" "$DISABLE_LSFGVK"
  printf '[launcher] larp_exe=%s build=%s\n' "$LARP_EXE" "$EXE_BUILD"
  if [[ -n "$STALE_WARNING" ]]; then printf '[launcher] %s\n' "$STALE_WARNING"; fi
  printf '[launcher] game_exe=%s\n' "$GAME_EXE"
} >> "$ACTUAL_LOG"

LAUNCH_LOG_LINE="$(wc -l < "$ACTUAL_LOG")"

LARP_EXE_QUOTED="$(larp_cmd_quote "$LARP_EXE_WIN")"
LOG_WIN_QUOTED="$(larp_cmd_quote "$LOG_WIN")"
BATCH_CMD_LINE="$LARP_EXE_QUOTED"
for arg in "${RUN_ARGS[@]}"; do
  qarg="$(larp_cmd_quote "$arg")"
  BATCH_CMD_LINE+=" $qarg"
done

BATCH_FILE="$(mktemp -p "$LOCAL_CACHE_DIR" larp-launch.XXXXXX.cmd)"
BATCH_WIN="$(larp_to_wine_path "$BATCH_FILE")"

cat > "$BATCH_FILE" <<EOF
@echo off
setlocal disabledelayedexpansion
$BATCH_CMD_LINE >> $LOG_WIN_QUOTED 2>&1
set LARP_RC=%ERRORLEVEL%
echo [larp exited with code %LARP_RC%] >> $LOG_WIN_QUOTED
exit /b %LARP_RC%
EOF

TAIL_PID=""
cleanup() {
  if [[ -n "$TAIL_PID" ]]; then
    kill "$TAIL_PID" 2>/dev/null || true
    wait "$TAIL_PID" 2>/dev/null || true
  fi
  rm -f "$BATCH_FILE"
}
trap cleanup EXIT

if [[ "$NO_TAIL" -eq 0 ]]; then
  tail -n +1 -f "$ACTUAL_LOG" &
  TAIL_PID=$!
fi

START_TS="$(date +%s)"
set +e
"${NETNS_CMD[@]}" umu-run cmd /c "$BATCH_WIN"
UMU_RC=$?
set -e
ELAPSED="$(( $(date +%s) - START_TS ))"

sleep 0.2
LARP_RC="$(sed -n 's/^\[larp exited with code \([0-9-]*\)\].*/\1/p' "$ACTUAL_LOG" | tail -n 1 | tr -d '\r')"

# Proton's prefix setup copies its own d3d12.dll and d3d12core.dll into system32 on every
# run, after the patched build was installed above: say which build the run really had.
if [[ -n "$VKD3D_PATCHED_DIR" && -d "$SYS32" ]]; then
  if cmp -s -- "$VKD3D_PATCHED_DIR/d3d12.dll" "$SYS32/d3d12.dll" \
      && cmp -s -- "$VKD3D_PATCHED_DIR/d3d12core.dll" "$SYS32/d3d12core.dll"; then
    printf '[launcher] vkd3d-proton in the prefix after the run: patched\n' >> "$ACTUAL_LOG"
  else
    printf '[launcher] vkd3d-proton in the prefix after the run: not the patched build (Proton replaced it)\n' >> "$ACTUAL_LOG"
    printf 'warning: Proton replaced the patched vkd3d-proton from %s in the prefix, so this run did not use it.\n' "$VKD3D_PATCHED_DIR" >&2
  fi
fi

FINAL_RC=0
if [[ "$UMU_RC" -ne 0 ]]; then
  FINAL_RC="$UMU_RC"
elif [[ -n "$LARP_RC" && "$LARP_RC" -ne 0 ]]; then
  FINAL_RC="$LARP_RC"
fi

if [[ "$FINAL_RC" -ne 0 ]]; then
  RUN_LOG="$(tail -n +"$((LAUNCH_LOG_LINE + 1))" -- "$ACTUAL_LOG" || true)"
  RUN_LINE_COUNT="$(printf '%s\n' "$RUN_LOG" | wc -l)"
  {
    printf '\n================================================================\n'
    printf 'ERROR: larp failed (umu_rc=%s, larp_rc=%s) after %ss\n' "$UMU_RC" "${LARP_RC:-unknown}" "$ELAPSED"
    printf 'Proton: %s | GPU: %s | NetNS: %s | vkd3d-proton: %s\n' "$(basename "$PROTONPATH")" "$GPU_VENDOR" "$NETNS_MODE" "$VKD3D_PROTON_USED"
    printf -- '----------------------------------------------------------------\n'
    if [[ -z "$RUN_LOG" ]]; then
      printf '(no output captured from larp.exe)\n'
    elif [[ "$RUN_LINE_COUNT" -le 20 ]]; then
      printf '%s\n' "$RUN_LOG"
    else
      ERR_LINES="$(printf '%s\n' "$RUN_LOG" | grep -E -i 'err:module:|err:seh:|err:vulkan:|err:ntdll:|err:winediag:|ERROR|FATAL|panic|status c000|not found|failed to|cannot open' | tail -n 10 || true)"
      if [[ -n "$ERR_LINES" ]]; then
        printf 'Key error lines:\n%s\n' "$ERR_LINES"
        printf -- '----------------------------------------------------------------\n'
      fi
      printf 'Last 12 lines of log:\n%s\n' "$(printf '%s\n' "$RUN_LOG" | tail -n 12)"
    fi
    if grep -qE 'c0000135|import_dll' <<< "$RUN_LOG"; then
      printf -- '----------------------------------------------------------------\n'
      printf 'Hint: Missing Windows DLL (0xc0000135). Check import_dll lines above or run linux/setup.sh.\n'
    elif grep -qE '0x80000003|-2147483645' <<< "$RUN_LOG"; then
      printf -- '----------------------------------------------------------------\n'
      printf 'Hint: Breakpoint assert (0x80000003); ensure resolution stays default in settings.ini (4K backbuffer arena).\n'
    elif grep -qE 'libvkd3d-1\.dll' <<< "$RUN_LOG"; then
      printf -- '----------------------------------------------------------------\n'
      printf 'Hint: Crash inside libvkd3d-1.dll. Ensure DXVK dxgi is active (WINEDLLOVERRIDES="dxgi=n,b;d3dcompiler_47=n,b").\n'
    elif [[ "$NETNS_MODE" == "isolated" && "$ELAPSED" -lt 10 ]] && ! grep -qE '^(larp|build)[[:space:]]' <<< "$RUN_LOG"; then
      # larp.exe prints its "larp" and "build" lines first. Without them, Wine did not get it running,
      # which the namespace can cause; a crash after that line is not the namespace's.
      printf -- '----------------------------------------------------------------\n'
      printf 'Hint: larp.exe did not start. If Wine fails inside the network namespace here, run linux/setup.sh, or retry once with --no-netns (or LARP_NO_NETNS=1) to check. That turns network isolation off, so do not keep it set.\n'
    fi
    printf 'Full log: %s\n' "$ACTUAL_LOG"
    printf '================================================================\n'
  } >&2
  exit "$FINAL_RC"
fi
