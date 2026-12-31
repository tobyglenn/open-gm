"""Collects what a phone needs to run Open Manager by itself: Python's library, a few packages and the Hub's own files.

Usage, with Python 3.14 and requirements.txt installed: pack.py <folder with python3.14's library> <packages folder> <output folder>
Nothing is downloaded. Only compiled files are kept, so the app opens faster and nothing is written beside them.
"""
import compileall
import importlib.util
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HUB = ("accounts adaptive_training api_client api_v1 app coach coach_claude community debug_routes gm_features gm_store history lan_transport "
       "mcp_server muscles nearby_pairing services workout_builder").split()
PACKAGES = "blinker certifi charset_normalizer click flask idna itsdangerous jinja2 markupsafe requests urllib3 werkzeug".split()
UNUSED = {"__pycache__", "test", "tests", "idlelib", "tkinter", "turtledemo", "turtle.py", "ensurepip", "pydoc_data", "site-packages", "venv", "lib2to3", "__phello__"}


def skip(folder, names):
    return {n for n in names if n in UNUSED or n.startswith(("config-3", "_test", "xx", "_xx", "_ctypes_test", "_remote_debugging")) or n.endswith((".pyi", ".a"))}


def native(folder, names):
    return skip(folder, names) | {n for n in names if n.endswith((".so", ".dylib", ".c"))}  # this computer's; each has a Python version


def main(library, packages, out):
    if sys.version_info[:2] != (3, 14):
        sys.exit("Use Python 3.14, the version inside the phone apps.")
    if out.exists():
        shutil.rmtree(out)
    shutil.copytree(library, out / "python/lib/python3.14", ignore=skip, symlinks=False)
    code = out / "hub"
    code.mkdir(parents=True)
    for name in PACKAGES:
        shutil.copytree(packages / name, code / name, ignore=native)
        for info in packages.glob(f"{name}-*.dist-info"):  # versions and licenses
            shutil.copytree(info, code / info.name, ignore=lambda _, names: {"RECORD", "INSTALLER", "REQUESTED", "direct_url.json"} & set(names))
    for name in HUB:
        shutil.copy(ROOT / f"{name}.py", code)
    shutil.copy(ROOT / "phone-hub/phone_hub.py", code)
    (code / "contracts").mkdir()
    shutil.copy(ROOT / "contracts/voice-commands.json", code / "contracts")
    if not compileall.compile_dir(out, quiet=1, legacy=True, stripdir=str(out), invalidation_mode=None, workers=0):
        sys.exit("Some files did not compile.")
    for source in out.rglob("*.py"):
        if not Path(importlib.util.source_from_cache(importlib.util.cache_from_source(str(source))) + "c").exists():
            sys.exit(f"{source} did not compile.")
        source.unlink()


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*(Path(a).resolve() for a in sys.argv[1:]))
