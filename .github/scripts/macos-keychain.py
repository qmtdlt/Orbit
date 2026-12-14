"""Set up an isolated signing keychain on a GitHub-hosted Mac."""
import base64
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import subprocess
import sys

temp = Path(os.environ["RUNNER_TEMP"])
keychain = temp / "orbit-signing.keychain-db"
original = temp / "orbit-keychains.json"
archive = temp / "orbit-signing.p12"


def run(*args):
    # Never print the argument list or credential-tool output.
    result = subprocess.run(args, capture_output=True)
    if result.returncode:
        raise SystemExit(f"Failed: {args[0]} {args[1]} (exit {result.returncode})")
    return result.stdout.decode()


def cleanup():
    try:
        if original.exists():
            run("security", "list-keychains", "-d", "user", "-s", *json.loads(original.read_text()))
            original.unlink()
    finally:
        archive.unlink(missing_ok=True)
        if keychain.exists():
            run("security", "delete-keychain", keychain)


def setup():
    os.umask(0o077)
    team = os.environ["ORBIT_APPLE_TEAM_ID"]
    sha = os.environ["ORBIT_CODESIGN_IDENTITY"]
    if not re.fullmatch("[A-Z0-9]{10}", team) or not re.fullmatch("[A-F0-9]{40}", sha):
        raise SystemExit("Check ORBIT_APPLE_TEAM_ID and ORBIT_CODESIGN_IDENTITY")
    credentials = {}
    for name in ("ORBIT_APPLE_CERTIFICATES_P12", "ORBIT_APPLE_CERTIFICATES_PASSWORD",
                 "ORBIT_APPLE_ID", "ORBIT_APPLE_APP_PASSWORD"):
        credentials[name] = os.environ.pop(name, "")
        if not credentials[name]:
            raise SystemExit(f"Missing secret: {name}")

    previous = shlex.split(run("security", "list-keychains", "-d", "user"))
    original.write_text(json.dumps(previous))
    password = secrets.token_hex(32)
    run("security", "create-keychain", "-p", password, keychain)
    run("security", "set-keychain-settings", "-lut", "7200", keychain)
    run("security", "unlock-keychain", "-p", password, keychain)
    try:
        archive.write_bytes(base64.b64decode(credentials["ORBIT_APPLE_CERTIFICATES_P12"], validate=True))
        run("security", "import", archive, "-k", keychain, "-P", credentials["ORBIT_APPLE_CERTIFICATES_PASSWORD"],
            "-T", "/usr/bin/codesign")
    finally:
        archive.unlink(missing_ok=True)
    run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, keychain)
    run("security", "list-keychains", "-d", "user", "-s", keychain, *previous)
    identities = run("security", "find-identity", "-v", "-p", "codesigning", keychain)
    if not any(sha in line and "Developer ID Application:" in line and f"({team})" in line
               for line in identities.splitlines()):
        raise SystemExit("Imported Developer ID identity or Team ID mismatch")
    run("xcrun", "notarytool", "store-credentials", "orbit-notary", "--keychain", keychain,
        "--apple-id", credentials["ORBIT_APPLE_ID"], "--team-id", team,
        "--password", credentials["ORBIT_APPLE_APP_PASSWORD"])


if sys.argv[1:] == ["--cleanup"]:
    cleanup()
elif not sys.argv[1:]:
    setup()
else:
    raise SystemExit("Expected no arguments or --cleanup")
