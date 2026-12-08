"""Use Ferestre's cached 0.0.9 Vulkan feeder in the offline LARP sandbox."""
import hashlib
from pathlib import Path
import shutil
import sys


MODEL = Path("dlssnr-amd/CC_SMALL_FP8.bin")
MODEL_SHA256 = "7e966e2639dbec6596aa0bac3b8761137d2c40ca8cb4aca30df7ca10043c6e33"
FILES = {
    "reshade/dlssnr_amd.addon64": "dlssnr_amd.addon64",
    "reshade/ReShade.ini": "ReShade.ini",
    "reshade/ReShadePreset.ini": "ReShadePreset.ini",
    "vulkan/ReShade64.dll": "ReShade64.dll",
    "vulkan/vulkan-1.dll": "vulkan-1.dll",
    "vulkan/winevulkan.dll": "winevulkan.dll",
    "ini/dlssnr-amd-addon.ini": "dlssnr-amd.ini",
}
DIRS = {
    "reshade/reshade-shaders": "reshade-shaders",
    "vulkan/vk-override": "vk-override",
    "dlssnr-amd/shaders": "dlssnr-amd/shaders",
    "dlssnr-amd/lang": "dlssnr-amd/lang",
}


def available(package):
    return (
        (package / ".ferestre-sha256").is_file()
        and (package / MODEL).is_file()
        and all((package / name).is_file() for name in FILES)
        and all((package / name).is_dir() for name in DIRS)
    )


def stage(package, dest):
    if not available(package):
        raise SystemExit("DLSSNR-AMD: the Ferestre 0.0.9 Vulkan payload is incomplete")
    with (package / MODEL).open("rb") as model:
        if hashlib.file_digest(model, "sha256").hexdigest() != MODEL_SHA256:
            raise SystemExit("DLSSNR-AMD: CC_SMALL_FP8 model checksum differs")
    for source, target in FILES.items():
        shutil.copyfile(package / source, dest / target)
    (dest / MODEL.parent).mkdir()
    (dest / MODEL).symlink_to(package / MODEL)
    for source, target in DIRS.items():
        shutil.copytree(package / source, dest / target)


if __name__ == "__main__":
    command, path, *args = sys.argv[1:]
    if command == "available":
        sys.exit(0 if available(Path(path)) else 1)
    if command == "stage":
        stage(Path(path), Path(args[0]))
    else:
        raise SystemExit(f"Unknown command: {command}")
