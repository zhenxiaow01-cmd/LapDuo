#!/usr/bin/env python3
"""
Standalone Windows Portable EXE Builder for LapDuo Desktop Client (`build_exe.py`)
==================================================================================
Produces `D:\\LapDuo\\dist\\LapDuoDesktop.exe` — a zero-dependency single-file Windows 10/11
portable executable (~40-50 MB) that runs on any PC without Python installed.
"""

from __future__ import annotations

from pathlib import Path
import shutil
import subprocess
import sys

from PIL import Image

DESKTOP_DIR = Path(__file__).resolve().parent
ROOT_DIR = DESKTOP_DIR.parent
ASSETS_DIR = DESKTOP_DIR / "assets"
DIST_DIR = ROOT_DIR / "dist"
BUILD_DIR = DESKTOP_DIR / "build"


def generate_ico() -> Path:
    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    src_png = ROOT_DIR / "App" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-Default.png"
    ico_path = ASSETS_DIR / "lapduo.ico"
    with Image.open(src_png) as im:
        im.save(ico_path, format="ICO", sizes=[(256, 256), (128, 128), (64, 64), (48, 48), (32, 32), (16, 16)])
    return ico_path


def main() -> int:
    ico_path = generate_ico()
    pyinstaller_exe = shutil.which("pyinstaller")
    if not pyinstaller_exe:
        candidate = Path(sys.executable).parent / "Scripts" / "pyinstaller.exe"
        if candidate.is_file():
            pyinstaller_exe = str(candidate)
    if not pyinstaller_exe:
        print("ERROR: pyinstaller not found", file=sys.stderr)
        return 1

    excludes = [
        "PySide6.QtWebEngineCore",
        "PySide6.QtWebEngineWidgets",
        "PySide6.QtWebEngineQuick",
        "PySide6.Qt3DCore",
        "PySide6.Qt3DRender",
        "PySide6.Qt3DInput",
        "PySide6.Qt3DLogic",
        "PySide6.Qt3DExtras",
        "PySide6.Qt3DAnimation",
        "PySide6.QtQml",
        "PySide6.QtQuick",
        "PySide6.QtQuickWidgets",
        "PySide6.QtQuick3D",
        "PySide6.QtMultimedia",
        "PySide6.QtMultimediaWidgets",
        "PySide6.QtCharts",
        "PySide6.QtGraphs",
        "PySide6.QtPdf",
        "PySide6.QtPdfWidgets",
        "PySide6.QtSql",
        "PySide6.QtSvg",
        "PySide6.QtSvgWidgets",
        "PySide6.QtBluetooth",
        "PySide6.QtNfc",
        "PySide6.QtPositioning",
        "PySide6.QtLocation",
        "PySide6.QtSensors",
        "PySide6.QtSerialPort",
        "PySide6.QtRemoteObjects",
        "PySide6.QtScxml",
        "PySide6.QtStateMachine",
        "PySide6.QtTextToSpeech",
        "PySide6.QtVirtualKeyboard",
        "PySide6.QtNetwork",
        "PySide6.QtOpenGL",
        "PySide6.QtOpenGLWidgets",
        "PySide6.QtPrintSupport",
        "PySide6.QtDesigner",
        "PySide6.QtHelp",
        "PySide6.QtTest",
        "PySide6.QtUiTools",
        "PySide6.QtXml",
        "PySide6.QtDBus",
        "cv2",
        "numpy",
        "PIL",
        "matplotlib",
        "scipy",
        "tkinter",
        "unittest",
        "pydoc",
    ]

    cmd = [
        pyinstaller_exe,
        "--noconfirm",
        "--clean",
        "--onefile",
        "--windowed",
        "--name",
        "LapDuoDesktop",
        "--icon",
        str(ico_path),
        "--add-data",
        f"{ico_path};assets",
        "--distpath",
        str(DIST_DIR),
        "--workpath",
        str(BUILD_DIR),
        "--specpath",
        str(BUILD_DIR),
        "--paths",
        str(DESKTOP_DIR),
        "--paths",
        str(ROOT_DIR / "host"),
        "--hidden-import",
        "udp_p2p",
        "--hidden-import",
        "cryptography.hazmat.primitives.asymmetric.x25519",
        "--hidden-import",
        "cryptography.hazmat.primitives.ciphers.aead",
        "--hidden-import",
        "cryptography.hazmat.primitives.kdf.hkdf",
    ]
    for mod in excludes:
        cmd.extend(["--exclude-module", mod])
    cmd.append(str(DESKTOP_DIR / "lapduo_desktop.py"))

    print("Building standalone LapDuoDesktop.exe...", flush=True)
    proc = subprocess.run(cmd, cwd=str(DESKTOP_DIR))
    if proc.returncode != 0:
        return proc.returncode

    exe_path = DIST_DIR / "LapDuoDesktop.exe"
    if not exe_path.is_file():
        print("ERROR: LapDuoDesktop.exe missing after build", file=sys.stderr)
        return 1
    size_mb = exe_path.stat().st_size / (1024 * 1024)
    print(f"[PASS] Built {exe_path} ({size_mb:.2f} MB)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
