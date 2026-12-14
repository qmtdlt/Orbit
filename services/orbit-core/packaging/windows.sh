#!/bin/bash
# Run from services/orbit-core on Ubuntu with MinGW and NSIS.
set -euo pipefail
export GOOS=windows GOARCH=amd64 CC=x86_64-w64-mingw32-gcc
mkdir -p packaging/payload dist
cp ../../apps/orbit-desktop/src-tauri/icons/icon.ico packaging/icon.ico
printf '1 ICON "packaging/icon.ico"\n' | x86_64-w64-mingw32-windres -J rc -O coff -o cmd/orbit-tray/icon_windows_amd64.syso
CGO_ENABLED=1 go build -trimpath -ldflags="-H windowsgui -extldflags=-static" -o "packaging/payload/Orbit Core.exe" ./cmd/orbit-tray
CGO_ENABLED=0 go build -trimpath -o packaging/payload/orbit-core.exe ./cmd/orbit-core
python3 packaging/runtime.py win-x64 packaging/payload packaging/payload
makensis -INPUTCHARSET UTF8 "-DVERSION=$VERSION" packaging/windows.nsi
mv packaging/Orbit-Core-windows-amd64.exe dist/
