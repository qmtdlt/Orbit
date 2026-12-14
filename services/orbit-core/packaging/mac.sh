#!/bin/bash
# Run from services/orbit-core on macOS.
set -euo pipefail
export GOARCH="$1" MACOSX_DEPLOYMENT_TARGET=13.0
case "$GOARCH" in
  arm64) runtime=darwin-arm64 ;;
  amd64) runtime=darwin-x64 ;;
  *) exit 1 ;;
esac
app="Orbit Core.app"
bin="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$bin" "$resources" mac-input
CGO_ENABLED=1 go build -trimpath -o "$bin/Orbit Core" ./cmd/orbit-tray
CGO_ENABLED=0 go build -trimpath -o "$bin/orbit-core" ./cmd/orbit-core
cp ../../apps/orbit-desktop/src-tauri/icons/icon.icns "$resources/OrbitCore.icns"
python3 packaging/runtime.py "$runtime" "$bin" "$resources"
python3 - <<'PY'
import os
import plistlib
from pathlib import Path

Path("Orbit Core.app/Contents/Info.plist").write_bytes(plistlib.dumps({
    "CFBundleIdentifier": "com.qmtdlt.orbit.core",
    "CFBundleExecutable": "Orbit Core",
    "CFBundleName": "Orbit Core",
    "CFBundleDisplayName": "Orbit Core",
    "CFBundleIconFile": "OrbitCore.icns",
    "CFBundlePackageType": "APPL",
    "CFBundleVersion": os.environ["VERSION"],
    "CFBundleShortVersionString": os.environ["VERSION"],
    "LSMinimumSystemVersion": "13.0",
    "LSUIElement": True,
    "LSMultipleInstancesProhibited": True,
    "NSLocalNetworkUsageDescription": "通过局域网连接已配对的 Orbit 设备。",
    "NSBonjourServices": ["_orbit-core._tcp", "_orbit-join._tcp"],
}))
PY
ditto -c -k --keepParent "$app" "mac-input/Orbit-Core-$GOARCH.app.zip"
