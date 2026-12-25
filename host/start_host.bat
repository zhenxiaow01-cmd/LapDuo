@echo off
chcp 65001 >nul
title 折本 LapDuo - Windows 扫码被控端
cd /d "%~dp0"

if exist "D:\Python312\python.exe" (
    "D:\Python312\python.exe" -X utf8 "%~dp0lapduo_host.py" --open-ui %*
) else (
    python -X utf8 "%~dp0lapduo_host.py" --open-ui %*
)
pause
