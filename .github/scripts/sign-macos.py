"""Sign Orbit Desktop and Core. Only export verified files to release/."""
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


def application_binary(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (info["CFBundleIdentifier"] != "com.qmtdlt.orbit.desktop"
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


with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as folder:
    work = Path(folder)
    payload = work / "payload"
    payload.mkdir()
    run("ditto", "-x", "-k", "incoming/Orbit.app.zip", payload)
    app = payload / "Orbit.app"
    executable = application_binary(app)
    # Orbit currently ships a single Mach-O. Fail closed if helpers are added.
    for item in app.rglob("*"):
        if item.is_file() and not item.is_symlink() and item != executable:
            if "Mach-O" in run("file", "-b", item, capture_output=True).stdout:
                raise ValueError(f"Nested code needs explicit signing: {item}")
    entitlements = work / "entitlements.plist"
    entitlements.write_bytes(plistlib.dumps({
        "com.apple.security.device.audio-input": True,
        "com.apple.security.device.camera": True,
    }))
    sign(app, "--options", "runtime", "--entitlements", entitlements)
    verify(app)
    (payload / "Applications").symlink_to("/Applications")
    dmg = work / f"Orbit-macOS-{suffix}.dmg"
    run("hdiutil", "create", "-volname", "Orbit", "-srcfolder", payload, "-format", "UDZO", "-fs", "HFS+", dmg)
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
        installed = mount / "Orbit.app"
        application_binary(installed)
        verify(installed)
        run("spctl", "--assess", "--type", "execute", "--verbose=2", installed)
    finally:
        run("hdiutil", "detach", mount)

    # Standalone command-line executables can be notarized via ZIP but cannot be stapled.
    core = work / "orbit-core"
    run("ditto", f"incoming/orbit-core-{suffix}", core)
    core.chmod(0o755)
    architecture(core)
    sign(core, "--options", "runtime", "--identifier", "com.qmtdlt.orbit.core")
    verify(core)
    package = work / "core.zip"
    run("ditto", "-c", "-k", "--keepParent", core, package)
    notarize(package)
    verify(core)
    out = Path("release")
    out.mkdir()
    run("tar", "-czf", out / f"Orbit-Core-macos-{suffix}.tar.gz", "-C", work, "orbit-core")
    run("ditto", dmg, out / dmg.name)
