"""Read the saved F10 choices that need a runtime mounted before Wine starts."""
from pathlib import Path
import sys


CHOICES = {
    "upscaler": ("off", "dlss", "fsr", "dittosr"),
    "dlssnr": ("off", "on"),
}


def read_options(path):
    try:
        raw = path.read_bytes()
    except OSError:
        return {}
    encoding = "utf-16" if raw.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig"
    options = {}
    for line in raw.decode(encoding, errors="replace").splitlines():
        key, sep, value = line.split("#", 1)[0].split(";", 1)[0].partition("=")
        key = key.strip()
        if not sep or key not in CHOICES:
            continue
        value = value.strip().casefold()
        choices = CHOICES[key]
        if value == "default" or value in choices:
            options[key] = value
            continue
        try:
            number = float(value)
        except ValueError:
            continue
        for index, choice in enumerate(choices):
            if abs(number - index) < 1e-4:
                options[key] = choice
                break
    return options


if __name__ == "__main__":
    options = read_options(Path(sys.argv[1]))
    print(int(options.get("upscaler") == "fsr"), int(options.get("dlssnr") == "on"))
