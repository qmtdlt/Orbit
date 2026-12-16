"""Sign the selected Mac apps. Only export verified files to release/."""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

arch = sys.argv[1]
suffix = {"arm64": "arm64", "x86_64": "amd64"}[arch]
team = os.environ["ORBIT_APPLE_TEAM_ID"]
identity = os.environ["ORBIT_CODESIGN_IDENTITY"]
keychain = Path(os.environ["RUNNER_TEMP"]) / "orbit-signing.keychain-db"


def run(*command, **kwargs):
    return subprocess.run(command, check=True, text=True, **kwargs)


def architecture(binary):
    actual = run("lipo", "-archs", binary, capture_output=True).stdout.strip()
    if actual != arch:
        raise ValueError(f"Expected {arch}, found {actual} in {binary}")


def sign(path, *options):
    run("codesign", "--force", "--timestamp", "--keychain", keychain, "--sign", identity, *options, path)


def verify(path, runtime=True):
    run("codesign", "--verify", "--strict", "--deep", path)
    details = run("codesign", "-dvvv", path, capture_output=True).stderr
    if (f"TeamIdentifier={team}" not in details.splitlines()
            or not re.search(r"^Authority=Developer ID Application: .+", details, re.M)
            or not re.search(r"^Timestamp=.+", details, re.M)
            or (runtime and not re.search(r"flags=.*\bruntime\b", details))):
        raise ValueError(f"Invalid Developer ID signature: {path}")


def application_binary(app, identifier):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info["CFBundleIdentifier"] != identifier
            or info["CFBundleShortVersionString"] != os.environ["VERSION"]):
        raise ValueError("Unexpected application identifier or version")
    binary = app / "Contents/MacOS" / info["CFBundleExecutable"]
    architecture(binary)
    return binary


def notarize(path):
    result = run("xcrun", "notarytool", "submit", path, "--keychain-profile", "orbit-notary",
                 "--keychain", keychain, "--wait", "--timeout", "35m", "--output-format", "json",
                 stdout=subprocess.PIPE)
    report = json.loads(result.stdout)
    print(path.name, report.get("id"), report.get("status"), flush=True)
    if report.get("status") != "Accepted":
        raise ValueError("Notarization did not succeed")


def package(work, name, identifier, archive, filename):
    payload = work / "payload"
    payload.mkdir()
    run("ditto", "-x", "-k", archive, payload)
    app = payload / f"{name}.app"
    executable = application_binary(app, identifier)
    helpers = set()
    if name == "Orbit Core":
        entitlements = work / "node.plist"
        entitlements.write_bytes(plistlib.dumps({"com.apple.security.cs.allow-jit": True}))
        for helper in ("node", "orbit-core"):
            path = executable.parent / helper
            architecture(path)
            options = ["--entitlements", entitlements] if helper == "node" else []
            sign(path, "--options", "runtime", *options)
            verify(path)
            helpers.add(path)
        app_options = []
    else:
        entitlements = work / "desktop.plist"
        entitlements.write_bytes(plistlib.dumps({
            "com.apple.security.device.audio-input": True,
            "com.apple.security.device.camera": True,
        }))
        app_options = ["--entitlements", entitlements]

    for item in app.rglob("*"):
        if item.is_file() and not item.is_symlink() and item != executable and item not in helpers:
            if "Mach-O" in run("file", "-b", item, capture_output=True).stdout:
                raise ValueError(f"Nested code needs explicit signing: {item}")
    sign(app, "--options", "runtime", *app_options)
    verify(app)
    (payload / "Applications").symlink_to("/Applications")
    dmg = work / filename
    run("hdiutil", "create", "-volname", name, "-srcfolder", payload, "-format", "UDZO", "-fs", "HFS+", dmg)
    sign(dmg)
    notarize(dmg)
    run("xcrun", "stapler", "staple", dmg)
    run("xcrun", "stapler", "validate", dmg)
    verify(dmg, runtime=False)
    run("hdiutil", "verify", dmg)
    run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", "--verbose=2", dmg)
    mount = work / "mounted"
    mount.mkdir()
    run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, dmg)
    try:
        installed = mount / app.name
        binary = application_binary(installed, identifier)
        verify(installed)
        for helper in helpers:
            architecture(binary.parent / helper.name)
            verify(binary.parent / helper.name)
        run("spctl", "--assess", "--type", "execute", "--verbose=2", installed)
    finally:
        run("hdiutil", "detach", mount)
    run("ditto", dmg, Path("release") / filename)


apps = []
if os.environ["SIGN_DESKTOP"] == "true":
    apps.append(("Orbit", "com.qmtdlt.orbit.desktop", "incoming/Orbit.app.zip",
                 f"Orbit-macOS-{suffix}.dmg"))
if os.environ["SIGN_CORE"] == "true":
    apps.append(("Orbit Core", "com.qmtdlt.orbit.core", f"incoming/Orbit-Core-{suffix}.app.zip",
                 f"Orbit-Core-macos-{suffix}.dmg"))
if not apps:
    raise SystemExit("No macOS application selected")

Path("release").mkdir()
for app in apps:
    with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as folder:
        package(Path(folder), *app)
