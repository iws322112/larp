# Running larp on Linux (Proton / Wine)

`larp.exe` compiles on Linux as a Windows `x86_64-pc-windows-msvc` binary via `cargo-xwin`, then runs through `umu-launcher` and Steam Proton (`vkd3d-proton`).

**Related guides:** [Controls & DualSense](controls-and-input.md) · [CLI & Environment Variables](environment-variables.md) · [Troubleshooting & Crash Offsets](troubleshooting-and-crashes.md) · [FAQ](faq.md)

## Proprietary and Copyrighted Files

This repository contains **zero** game files, Windows system DLLs, MSVC/Windows SDK redistributables, or GPU vendor binaries. You must supply your own:

- **Game files**: your own Xbox Series title directory (for example, `game_scarlett_master.exe` and its archives).
- **Proton**: installed locally through Steam (`Proton - Experimental` recommended).
- **Windows cross-compilation SDK**: downloaded locally at build time by `cargo-xwin` into your user cache (never committed to the repo).
- **Native `d3dcompiler_47.dll`**: extracted opt-in into your Proton prefix from the SHA-256-pinned `Microsoft.Windows.SDK.CPP` NuGet package (`D3DCOMPILER_ACCEPT_LICENSE=1 linux/setup.sh`) or copied from a user-supplied x64 DLL (`linux/setup.sh --d3dcompiler /path/to/d3dcompiler_47.dll`).
- **Optional NVIDIA DLSS / AMD FSR DLLs**: `nvngx_dlssg.dll` and `nvngx_dlssd.dll` come from your installed NVIDIA driver's Wine directory, while `nvngx_dlss.dll` can be downloaded opt-in from the SHA-256-pinned official `NVIDIA/DLSS` (`v310.9.16`) release (`DLSS_ACCEPT_LICENSE=1 linux/setup.sh`) or linked from your own copy (`--dlss-dir /path/to/dir`). AMD FidelityFX DLLs must be supplied by the user.

Runtime caches, saves, logs, and the Proton prefix are always kept outside the repository because of `.larp-root` (`~/.local/share/larp` and `~/.cache/larp` by default, or `LARP_HOME` if configured).

---

## Requirements

### Nix / NixOS (`devenv`, `direnv`, or `nix develop`)

The included [devenv.nix](../devenv.nix), [devenv.yaml](../devenv.yaml), [.envrc](../.envrc), and [flake.nix](../flake.nix) provide every non-Rust build and runtime dependency (`cargo-xwin`, unwrapped `clang-cl`, `lld-link`, `dxc`, `umu-run`, `unzip`, `util-linux`, `curl`, `shellcheck`). You only need `rustup` with the toolchain from [rust-toolchain.toml](../rust-toolchain.toml) and `x86_64-pc-windows-msvc`:

```bash
rustup toolchain install 1.98.1 --profile minimal --target x86_64-pc-windows-msvc
```

Choose whichever workflow you prefer:

- **`devenv`**: run `devenv shell` in the repository root, or invoke the bundled commands (`larp-build`, `larp-setup`, `larp-run`, `larp-check`).
- **`direnv`**: run `direnv allow` once so entering the repository directory loads `devenv` automatically (falling back to `use flake` when `devenv` is not installed).
- **`nix develop` / scripts directly**: scripts under `linux/` do not invoke `nix develop` automatically by default; run `nix develop "path:."` explicitly or set `LARP_NIX_AUTO=1` to opt in.

### Arch / Fedora / Debian & Ubuntu

Install the cross-compile and Proton runtime dependencies with your package manager:

- **Arch Linux**: `pacman -S clang lld llvm cargo-xwin directx-shader-compiler umu-launcher unzip util-linux curl`
- **Fedora**: `dnf install clang lld llvm cargo-xwin directx-shader-compiler umu-launcher unzip util-linux curl`
- **Debian / Ubuntu**: install `clang`, `lld`, `llvm`, `unzip`, `util-linux`, `curl`, `umu-launcher` (or Steam runtime), `cargo install cargo-xwin`, and `dxc` from the DirectXShaderCompiler releases.
- **All distros**: install the pinned Rust target via `rustup toolchain install 1.98.1 --profile minimal --target x86_64-pc-windows-msvc`.

Install **Proton - Experimental** through Steam (or set `PROTONPATH=/path/to/proton`). On X11/Wayland multi-GPU systems (e.g., Intel/AMD iGPU + discrete NVIDIA), ensure Vulkan ICDs are installed for your discrete GPU.

---

## Quickstart

1. **Cross-compile `larp.exe` and replacement DXIL shaders:**

   ```bash
   ./linux/build.sh --install-toolchain
   ```

   Pass `--diag` for diagnostics builds or `--tracy` for Tracy builds. `linux/build.sh` compiles the `.hlsl` sources into `.dxil` binaries under `target/shader-replace/`, and `linux/run.sh` points `LARP_SHADER_REPLACE` to that compiled `.dxil` directory automatically.

2. **Run the guided interactive setup (Proton prefix, config, `d3dcompiler_47.dll`, and NVIDIA DLSS):**

   Run `linux/setup.sh` in a terminal to walk through configuring `~/.config/larp/linux.env`, initializing the Proton prefix, reviewing and explicitly accepting or skipping native `d3dcompiler_47.dll` (Windows SDK NuGet) and `nvngx_dlss.dll` (official `NVIDIA/DLSS` `v310.9.16`), or providing local DLL paths:

   ```bash
   ./linux/setup.sh
   ```

   For unattended or scripted setup, pass `--non-interactive` with explicit license opt-ins or local paths:

   ```bash
   D3DCOMPILER_ACCEPT_LICENSE=1 DLSS_ACCEPT_LICENSE=1 ./linux/setup.sh --non-interactive
   # Or use flags / local DLLs:
   ./linux/setup.sh --non-interactive --d3dcompiler /path/to/d3dcompiler_47.dll --dlss-dir /path/to/dir
   ```

   License links verified by `setup.sh`:
   - Microsoft Windows SDK: <https://aka.ms/WinSDKLicenseURL>
   - NVIDIA RTX SDKs (`v310.9.16`): <https://github.com/NVIDIA/DLSS/blob/v310.9.16/LICENSE.txt>

   Other useful setup flags: `--skip-d3dcompiler`, `--force-d3dcompiler`, `--skip-dlss`, `--force-dlss`, and `--check` (read-only status check).

3. **Launch the title:**

   ```bash
   ./linux/run.sh /path/to/game/game_scarlett_master.exe
   ```

   Full output is written to timestamped `logs/play-YYYYMMDD-HHMMSS.log` (symlinked at `play.log`) inside your data directory and streamed to the terminal (`--no-tail` disables streaming; `--dry-run` skips `--execute`). On non-zero exit, `linux/run.sh` prints key error lines and actionable hints.

---

## Persistent Configuration (`~/.config/larp/linux.env`)

Copy [linux/config.example.env](../linux/config.example.env) to `~/.config/larp/linux.env` to store your local game path, custom data directory (`LARP_HOME`), Proton path, or preferred `LARP_*` defaults without modifying tracked files:

```bash
mkdir -p ~/.config/larp
cp linux/config.example.env ~/.config/larp/linux.env
```

Once configured, you can start the game simply with:

```bash
./linux/run.sh
```

`linux/run.sh` automatically populates `PRESSURE_VESSEL_FILESYSTEMS_RW` with non-standard directories outside `$HOME` and `/tmp` (such as `/games`, `/mnt`, `/data`, `/run/media/...`, or resolved external DLSS symlink targets) for Proton's `steamrt4` container. Because `steamrt4` already shares `$HOME` (under default `--share-home`) and `/tmp`, `PRESSURE_VESSEL_FILESYSTEMS_RW` stays empty by design when all configured paths live inside `$HOME` or `/tmp`. Unrecognized `LARP_*` environment variables outside the explicit runtime allowlist are stripped with a warning before launching `larp.exe`.

---

## Command Quick Reference

| Script | Key Flags | Purpose |
|---|---|---|
| [`linux/build.sh`](../linux/build.sh) | `--install-toolchain`, `--check-deps`, `--diag`, `--tracy` | Cross-compiles `larp.exe` (`x86_64-pc-windows-msvc`) and compiles `85` `.dxil` replacement shaders. |
| [`linux/setup.sh`](../linux/setup.sh) | `--check`, `--non-interactive`, `--accept-d3dcompiler-license`, `--accept-dlss-license`, `--d3dcompiler <path>`, `--dlss-dir <dir>`, `--skip-d3dcompiler`, `--force-d3dcompiler`, `--skip-dlss`, `--force-dlss` | Walks through `~/.config/larp/linux.env`, initializes the Proton prefix, installs opt-in `d3dcompiler_47.dll` and `nvngx_dlss.dll`, and links NVIDIA driver DLLs. |
| [`linux/run.sh`](../linux/run.sh) | `--dry-run`, `--print-env`, `--setup`, `--rebuild`, `--no-netns`, `--no-tail`, `--gpu auto\|nvidia\|amd`, `--profile release\|diag\|tracy`, `-- <larp args>` | Launches `larp.exe` under `umu-run` with isolated netns, GPU defaults, and failure diagnostics. |

### Which build runs

`larp.exe` records the commit it was built from, followed by `-dirty` when the source (`apps`, `crates`, `shaders`, `Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml`, `.cargo`) differed from that commit. It shows the stamp in the window title after `larp`, on the first line of its output (`larp           14f14a4`) and in `larp.exe --version`. A build made outside a git checkout says `unknown`.

`linux/run.sh` reads the stamp from the file and warns, on the terminal and in `play.log`, when `larp.exe` is not the build of the checkout: built from another commit, or built with or without uncommitted source changes that the checkout does not share. `linux/run.sh --rebuild` runs `linux/build.sh` for the selected `--profile` first and then launches the result.

---

## VRAM Profiles (`series-s` vs `series-x`), Saves & Shader Cache

- **VRAM profile (`series-x` vs `series-s`):** `linux/run.sh` defaults to `series-x`. For **8–12 GB VRAM** cards, pass extra arguments after `--` to run the Series S profile and cap streaming memory:
  ```bash
  ./linux/run.sh -- --console series-s --stream-budget 2500
  ```
- **Save directory (`7952987A`):** Saves and Xbox storage live under `$LARP_LINUX_DATA/data/7952987A/` (`~/.local/share/larp/data/7952987A/` or `$LARP_HOME/data/7952987A/`). When migrating saves from Windows, Darner, or VIctory, copy **both** `saves/` and `storage/` (never `settings.ini`).
- **Clearing shader caches:** Removing `$LARP_LINUX_CACHE` (`~/.cache/larp` or `$LARP_HOME/cache`) clears cached pipelines and shader artifacts without touching your saves or Proton prefix.

---

## Network Isolation & Linux Stability Defaults

- **Isolated network namespace**: `linux/run.sh` runs `umu-run` inside `unshare --user --map-current-user --net` by default, preventing outbound crash uploads (such as Backtrace) without breaking X11 or host audio. Pass `--no-netns` or set `LARP_NO_NETNS=1` to run in the host network namespace.
- **Controller hotplug in netns**: when network isolation is active, `linux/run.sh` sets `SDL_JOYSTICK_DISABLE_UDEV=1` (unless overridden to `0`) so SDL watches `/dev/input` instead of udev netlink sockets. If Wine detects an isolated namespace without `SDL_JOYSTICK_DISABLE_UDEV`, a startup diagnostic logs a warning.
- **Started from Steam (non-Steam shortcut, Game Mode)**: Steam turns on its Fossilize capture layer and points `MESA_SHADER_CACHE_DIR` and `MESA_SHADER_CACHE_MAX_SIZE` at its own shader cache. `linux/run.sh` always turns the layer off (`DISABLE_VK_LAYER_VALVE_steam_fossilize_1=1`) and unsets `STEAM_FOSSILIZE_*`. When Steam started it, it also drops the two Mesa variables unless `LARP_KEEP_STEAM_MESA_CACHE=1`. The Mesa cache then defaults to `$LARP_LINUX_CACHE/mesa` at `32G`. A `MESA_SHADER_CACHE_DIR` or `MESA_SHADER_CACHE_MAX_SIZE` set in `linux.env`, or for a start from a terminal, is used as it is.
- **Runtime stability env defaults**: `GLIBC_TUNABLES="glibc.pthread.rseq=0"` and `DISABLE_LSFGVK=1` are exported by default unless already set.
- **DLL override defaults (`WINEDLLOVERRIDES`)**: `linux/run.sh` sets `dxgi=n,b` and `d3dcompiler_47=n,b` so DXVK's `dxgi.dll` and native Microsoft `d3dcompiler_47.dll` load instead of Wine builtins. It drops inherited entries for `d3d12`, `d3d12core`, `dxgi`, `d3d11` and `d3dcompiler_47`, from the environment or `linux.env`, and keeps the rest. Steam exports its own `WINEDLLOVERRIDES` (for example `dxgi=n`) into a non-Steam shortcut. Proton reads an inherited `dxgi=b` as a request for Wine's builtin `dxgi.dll` and drops its own override, which ends in the `libvkd3d-1.dll` crash described under Troubleshooting.

---

## GPU & Driver Notes

### NVIDIA

- Enables `VKD3D_CONFIG=pipeline_library_app_cache`, `PROTON_FORCE_NVAPI=1`, `VKD3D_FILTER_DEVICE_NAME=NVIDIA`, `DXVK_FILTER_DEVICE_NAME=NVIDIA`, and persistent NVIDIA GL/Vulkan shader caches outside the repo.
- Enables `LARP_UPSCALER=dlss`, `LARP_UPSCALER_SCALE=balanced`, and `LARP_REFLEX=boost` when `nvngx_dlss.dll` is present, plus `LARP_FRAME_GENERATION=2x` (`LARP_FRAME_GENERATOR=dlss`) when `nvngx_dlssg.dll` is linked.
- `VKD3D_CONFIG=pipeline_library_app_cache` keeps compiled pipelines in `larp`'s own disk cache instead of duplicating them in `vkd3d-proton.cache`.
- Windows `nvidiaProfileInspector` and `larp nv-profile` (which raise the Windows D3D12 DRS shader heap cap `0x001ABC0F` from 512 MiB to 1024/2048 MiB) do not apply under Linux/Proton, because rendering goes through Vulkan + `vkd3d-proton` rather than Windows D3D12 DRS. Shader caching is handled instead by `VKD3D_CONFIG=pipeline_library_app_cache`, `__GL_SHADER_DISK_CACHE=1`, and `__GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1`, and DLSS presets use `LARP_DLSS_PRESET`.

### AMD (Mesa RADV)

- Defaults `AMD_VULKAN_ICD=RADV`, `VKD3D_CONFIG=pipeline_library_app_cache,dxr11,no_descriptor_heap`, and `VKD3D_FORCE_WAVE32=1`.
- [linux/vkd3d-proton/](../linux/vkd3d-proton) ships a prebuilt 64-bit `d3d12.dll` and `d3d12core.dll`, which `linux/run.sh` installs into the prefix on AMD. They are [vkd3d-proton](https://github.com/HansKristian-Work/vkd3d-proton) at commit `71cae091b065` (its `subprojects/dxil-spirv` at `b540c8a2484e`) with the two patches under [patches/](../patches), taken from larp-linux; vkd3d-proton is under the LGPL 2.1 ([linux/vkd3d-proton/LICENSE](../linux/vkd3d-proton/LICENSE)):
  - [patches/vkd3d-proton-wave32.patch](../patches/vkd3d-proton-wave32.patch): honors `VKD3D_FORCE_WAVE32=1` by capping `WaveLaneCountMax` to `32` so compute shaders stay active.
  - [patches/dxil-spirv-typed-uav-coherence.patch](../patches/dxil-spirv-typed-uav-coherence.patch): preserves typed UAV coherence across workgroup barriers to avoid skinning/face-network artifacts.
- To use a build of your own instead, check out that commit with its submodules, apply `patches/vkd3d-proton-wave32.patch` at the top and `patches/dxil-spirv-typed-uav-coherence.patch` in `subprojects/dxil-spirv`, then build:

  ```bash
  meson setup --cross-file build-win64.txt --buildtype release --strip \
    --prefix "$PWD/inst" --bindir x64 --libdir x64 build-x64
  ninja -C build-x64 install
  ```

  Place the resulting `inst/x64/d3d12.dll` and `d3d12core.dll` in `$LARP_LINUX_DATA/vkd3d-proton/` (or set `LARP_VKD3D_PROTON_DIR`); either wins over the shipped build. Optional `amdxcffx64.dll` for FSR 4 goes in `$LARP_LINUX_DATA/fsr4/` or `$LARP_LINUX_DATA/fsr/`. `linux/run.sh` installs them atomically into the prefix.
- The log's `[launcher] vkd3d-proton=` line says which build `linux/run.sh` installed: `patched (<dir>)` or `Proton's own`. Without the patched build `VKD3D_FORCE_WAVE32` does nothing; the log says so, and an AMD run warns.
- Proton's prefix setup copies its own `d3d12.dll` and `d3d12core.dll` into `system32` on every `umu-run` launch, after `linux/run.sh` installed the patched pair. The `[launcher] vkd3d-proton in the prefix after the run:` line therefore records which build the run really had, and the launcher warns when Proton replaced the patched build.
- If you supply `amd_fidelityfx_loader_dx12.dll` and point `LARP_FSR_PATH` at its folder (as a `Z:\...` Windows path), `linux/run.sh` enables FSR upscaling automatically.

---

## Linux Ported Runtime Switches

All `LARP_*` variables below are allowlisted in `linux/run.sh` (short aliases from `larp-linux` such as `SONY_PAD` are also mapped automatically; `chad.dll` phone-call FFT convolution is enabled natively with no extra flags):

| Variable | Default | Purpose |
|---|---|---|
| `LARP_SONY_PAD` | `1` (under Wine) | Direct-HID DualSense/DS4 stack via `Z:\dev\hidrawN` with RGB lightbar, adaptive triggers, and USB audio haptics; disables the XInput/HID `playstation.rs` hook to avoid contention. Set `0` to fall back to SDL3/XInput. |
| `LARP_DUALSENSE_RUMBLE` | `1` | Set `0` to disable HID motor rumble while keeping 4-channel USB audio haptics on DualSense. |
| `LARP_RUMBLE_GAIN` | `1` | Sony pad motor strength multiplier, `0.5` to `8`. |
| `LARP_HAPTICS_GAIN_DB` | `8.0` | DualSense 4-channel 48 kHz USB audio haptics gain in dB. |
| `LARP_SPEAKER` | `1` | Route controller-speaker audio (phone, GPS, radio) to the DualSense internal speaker over USB (`0` keeps it on main audio). Needs a DualSense on USB at launch; without one the audio stays on main audio. Unplugging it mid-session silences that audio until it returns. |
| `LARP_SPEAKER_GAIN_DB` | `10` | DualSense internal-speaker gain in dB (also adjustable live in `F10` -> `Controller speaker volume`). |
| `LARP_SPEAKER_SCANNER` | `0` | Set `1` to mirror police scanner audio to the DualSense speaker. |
| `LARP_PAD_EFFECTS_LOG` | `0` | Set `1` to log decoded pad effect events and each change of a trigger's effect. |
| `LARP_DUALSENSE_ICONS_PATH` | `$LARP_LINUX_DATA/data/dualsense-icons` | Directory containing user-supplied `platform.ttpf` and/or `platform_ps5.input_icons.gfx`. When a converted `.gfx` override is active, `LARP_PROMPTS=auto` skips runtime Scaleform redrawing to avoid double-patching. |
| `LARP_PHONE_PHOTO_BACK` | `1` | Set `0` to disable `960x536` linear RGBA8 phone-camera GPU->CPU readback. |

---

## First-Run Shader Pre-Warming & Controls

- **Two-stage pipeline pre-warming**: on a cold first launch, `larp` pre-warms roughly `~60,000` startup pipelines while holding title input on the landing screen (`Compiling pipelines` bar at the top). Press **Cross (`X`) / `A` / `Enter`** after input unlocks to start loading, which triggers a second render-phase batch (`~23,500` pipelines). Both batches cache to disk for fast subsequent launches.
- **Overlays & windowing**:
  - `F9`: Toggle performance overlay.
  - `F10`: Toggle live `larp` settings menu (writes to `settings.ini`).
  - **Display → Presentation sync** changes how the next frame is presented, including generated frames. **VSync** (default) waits for a display refresh to avoid tearing. **FreeSync / VRR** requests variable refresh when DXGI supports it and otherwise uses VSync. Enable Adaptive Sync in the compositor and monitor first, because DXGI support alone does not establish that the screen is using VRR. **Off** uses no presentation wait or tearing flag, and leaves synchronization to the host. This setting does not change the title's FPS cap.
  - `Alt+Enter`: Toggle borderless fullscreen (`LARP_DISPLAY_MODE=borderless` can also be used safely at startup).
- **Controllers & KB+M**: DualSense/DualShock 4 controllers work natively over Bluetooth/USB HID; once a controller button is pressed in `LARP_CONTROLS=auto`, keyboard-to-pad fallback steps aside automatically. If your keyboard exposes a HID gamepad interface (for example, QMK/VIA keyboards such as the Keychron V6), `LARP_CONTROLS=auto` can treat that interface as an active controller and block KB+M; set `LARP_CONTROLS=mnk` so keyboard, Raw Input mouse, and gamepads all work simultaneously.
- **Custom keybinds (`controls.ini`)**: copy [docs/controls.example.ini](controls.example.ini) to a path of your choice, for example `~/.config/larp/controls.ini`, and set `LARP_CONTROLS_INI` to it in `linux.env`. `linux/run.sh` converts the Linux path to the `Z:\` path `larp.exe` reads. The Windows instruction to place it next to `options.ini` does not apply to a Linux build.

---

## Troubleshooting

- **Pre-draw crash inside `libvkd3d-1.dll` (`dxgi.dll` on the stack)**: Wine's builtin `dxgi.dll` loaded instead of DXVK's `dxgi.dll`. `linux/run.sh` sets `WINEDLLOVERRIDES="dxgi=n,b;d3dcompiler_47=n,b"` automatically; manual Proton or Wine launches must export `WINEDLLOVERRIDES="dxgi=n,b;d3dcompiler_47=n,b"`.
- **Host ray tracing says `disabled` / `E5005: Method 'Load4' is not defined`**: Wine's builtin `d3dcompiler_47.dll` (`vkd3d-shader`) cannot compile `RWByteAddressBuffer::Load4`, which drops host ray tracing. Run `D3DCOMPILER_ACCEPT_LICENSE=1 ./linux/setup.sh` (or `./linux/setup.sh --d3dcompiler /path/to/d3dcompiler_47.dll`) to install native x64 Microsoft `d3dcompiler_47.dll` (`tier=1.2` RT active) into the prefix.
- **`Error: no replacement shaders` on manual launches**: `LARP_SHADER_REPLACE` must point to the compiled `.dxil` directory (`target/shader-replace/` generated by `linux/build.sh`), not the `.hlsl` source directory. `linux/run.sh` sets this automatically.
- **`int3` / `0x80000003` (`+0x247af2d`) crash at startup with custom resolution**: `v4+` fixed standard 16:9 custom resolutions (`1440p`/`1080p`/`936p`/`720p`) via legacy UI layout + aligned UI memory pools, while older builds or unsupported sizes still assert. Delete any custom `resolution = ...` line in `$LARP_LINUX_DATA/data/7952987A/settings.ini` and use `LARP_UPSCALER_SCALE` (`quality`, `balanced`, `performance`, `ultra performance`) if a startup assert occurs.
- **DualSense / DS4 `failed to open hidraw node` warning**: ensure your user can read/write `/dev/hidraw*` devices (install your distro's `steam-devices` / udev `uaccess` rules and reconnect the controller), or set `LARP_SONY_PAD=0` to use SDL3/XInput.
- **Inspecting crashes & logs**: `linux/run.sh` writes each launch to `$LARP_LINUX_DATA/logs/play-YYYYMMDD-HHMMSS.log` (symlinked at `$LARP_LINUX_DATA/play.log`) and prints the last error lines on failure.
- **Blank/frozen window under X11 compositors (`picom`, etc.) or tiling WMs**: toggle fullscreen with your window manager or `Alt+Enter` so the compositor unredirects the swap chain window.
- **Debugging stalls or black frames**: launch with `LARP_STALL_S=5` (dumps all thread stacks on stalls) or `LARP_CAPTURE=/tmp/larp-capture` (saves presented PNGs), e.g. `LARP_STALL_S=5 ./linux/run.sh`.
