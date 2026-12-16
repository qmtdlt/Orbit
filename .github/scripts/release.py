"""Plan a manual release, verify its assets, then update the public download index."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

REPO = os.environ["GH_REPO"]
SHA = os.environ["GITHUB_SHA"]
TAG = os.environ["TAG"]
TAG_PATTERN = re.compile(r"v(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){2}")
BRANCH = "orbit-downloads"
MANIFEST = "downloads.json"
SUMS = "SHA256SUMS.txt"
TARGETS = {
    "android": ("Orbit-Android.apk",),
    "windows": ("Orbit-Windows-amd64.exe",),
    "macos": ("Orbit-macOS-arm64.dmg", "Orbit-macOS-amd64.dmg"),
    "core_windows": ("Orbit-Core-windows-amd64.exe",),
    "core_macos": ("Orbit-Core-macos-arm64.dmg", "Orbit-Core-macos-amd64.dmg"),
    "core_linux": ("Orbit-Core-linux-amd64.tar.gz", "Orbit-Core-linux-arm64.tar.gz"),
}
ALL_FILES = {name for files in TARGETS.values() for name in files}


def gh(*args, data=None):
    return subprocess.check_output(["gh", *args], input=data)


def api(path, method="GET", **fields):
    args = ["api", f"repos/{REPO}/{path}", "--method", method]
    if method == "GET":
        return json.loads(gh(*args))
    return json.loads(gh(*args, "--input", "-", data=json.dumps(fields).encode()))


def version(tag):
    return tuple(map(int, tag[1:].split(".")))


def selected_targets():
    inputs = json.loads(os.environ["RELEASE_INPUTS"])
    selected = [key for key in TARGETS if inputs.get(key) is True]
    if inputs.get("full") is True:
        if selected:
            raise SystemExit("Choose full alone or select individual targets")
        return list(TARGETS)
    if not selected:
        raise SystemExit("Select at least one target")
    return selected


def releases():
    # Partial releases deliberately do not advance GitHub Latest.
    pages = json.loads(gh("api", f"repos/{REPO}/releases?per_page=100", "--paginate", "--slurp"))
    history = {}
    for page in pages:
        for release in page:
            tag = release["tag_name"]
            if TAG == tag and (release["draft"] or release["prerelease"]):
                raise SystemExit(f"Draft or prerelease already exists for {TAG}")
            if not release["draft"] and not release["prerelease"] and TAG_PATTERN.fullmatch(tag):
                history[tag] = {a["name"]: a for a in release["assets"]}
    return history


def package(tag, name, digest):
    return {"version": tag[1:], "url": f"https://github.com/{REPO}/releases/download/{tag}/{name}",
            "sha256": digest}


def manifest_text(entries):
    return json.dumps({"schemaVersion": 1, "packages": entries}, indent=2, sort_keys=True) + "\n"


def remote_digest(asset):
    digest = asset.get("digest") or ""
    if (asset["state"] != "uploaded" or asset["size"] <= 0
            or not re.fullmatch(r"sha256:[a-f0-9]{64}", digest)):
        raise SystemExit(f"Missing or unverified asset: {asset['name']}")
    return digest.removeprefix("sha256:")


def snapshot(history, tag):
    """Verify the published snapshot against its original, version-specific assets."""
    assets = history[tag]
    if MANIFEST not in assets:
        # Bootstrap from the last release made before per-platform publishing.
        if not ALL_FILES.issubset(assets):
            raise SystemExit("No complete download index. Publish a full release first.")
        entries = {name: package(tag, name, remote_digest(assets[name])) for name in ALL_FILES}
    else:
        data = gh("release", "download", tag, "--pattern", MANIFEST, "--output", "-")
        if hashlib.sha256(data).hexdigest() != remote_digest(assets[MANIFEST]):
            raise SystemExit("Published download index digest mismatch")
        document = json.loads(data)
        entries = document["packages"]
        if document["schemaVersion"] != 1 or set(entries) != ALL_FILES:
            raise SystemExit("Unsupported or incomplete download index")

    for name, entry in entries.items():
        source = "v" + entry["version"]
        original = history.get(source, {}).get(name)
        if (not original or entry != package(source, name, remote_digest(original))
                or original["browser_download_url"] != entry["url"]
                or (name in assets and source != tag)):
            raise SystemExit(f"Cannot verify {name} from {source}")
    return entries


def preflight(files):
    refs = api(f"git/matching-refs/tags/{TAG}")
    if any(ref["ref"] == f"refs/tags/{TAG}" for ref in refs):
        raise SystemExit(f"Tag {TAG} already exists")
    history = releases()
    previous = max(history, key=version, default=None)
    if previous and version(TAG) <= version(previous):
        raise SystemExit(f"Version must exceed {previous}, including partial releases")
    if files == ALL_FILES:
        return {}
    if not previous:
        raise SystemExit("Publish a full release first")
    latest = api("releases/latest")
    if not (ALL_FILES | {SUMS}).issubset(a["name"] for a in latest["assets"]):
        raise SystemExit("Latest must remain a complete fallback release")
    return snapshot(history, previous)


def prepare(targets):
    matrix = []
    if "windows" in targets:
        matrix.append(dict(os="windows-2022", target="x86_64-pc-windows-msvc",
                           bundle="nsis", file=TARGETS["windows"][0]))
    if "macos" in targets:
        for arch in ("x86_64", "aarch64"):
            matrix.append(dict(os="macos-26", target=f"{arch}-apple-darwin",
                               bundle="app", file="Orbit.app.zip"))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("desktop_matrix=" + json.dumps({"include": matrix}), file=output)


def file_hash(path):
    if not path.is_file() or not path.stat().st_size:
        raise SystemExit(f"Missing or empty package: {path}")
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def publish(targets, files, entries):
    folder = Path("assets")
    actual = {p.name for p in folder.iterdir()}
    if actual != files:
        raise SystemExit(f"Missing files: {files - actual}, unexpected files: {actual - files}")
    hashes = {name: file_hash(folder / name) for name in sorted(files)}
    for name, digest in hashes.items():
        entries[name] = package(TAG, name, digest)
    (folder / MANIFEST).write_text(manifest_text(entries))
    hashes[MANIFEST] = file_hash(folder / MANIFEST)
    (folder / SUMS).write_text("".join(f"{digest}  {name}\n" for name, digest in hashes.items()))
    hashes[SUMS] = file_hash(folder / SUMS)

    run_url = f"https://github.com/{REPO}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    labels = {"android": "Android", "windows": "Windows 客户端", "macos": "macOS 客户端",
              "core_windows": "Windows Core", "core_macos": "macOS Core", "core_linux": "Linux Core"}
    scope = "全量发布" if files == ALL_FILES else "本次更新 " + "、".join(labels[t] for t in targets)
    notes = [f"Commit {SHA} · [Actions]({run_url})", "", scope]
    if files != ALL_FILES:
        notes.append("其他平台沿用之前的版本。下表列出各平台可用的安装包。")
    if "windows" in targets or "core_windows" in targets:
        notes.append("本次 Windows 包未签名。")
    if "macos" in targets or "core_macos" in targets:
        notes.append("本次 macOS 包已签名并通过 Apple 公证。Apple 芯片选 arm64，Intel 选 amd64。")
    notes.append("iOS 请从源码自行构建。")
    notes.append("\n| 安装包 | 版本 |\n| --- | --- |")
    for name, entry in sorted(entries.items()):
        notes.append(f"| [{name}]({entry['url']}) | v{entry['version']} |")

    gh("release", "create", TAG, "--draft", "--target", SHA, "--title", f"Orbit {TAG}",
       "--notes", "\n".join(notes), *(str(folder / name) for name in hashes))
    url = gh("release", "view", TAG, "--json", "apiUrl", "--jq", ".apiUrl").decode().strip()
    draft = json.loads(gh("api", url))
    remote = {a["name"]: remote_digest(a) for a in draft["assets"]}
    if (not draft["draft"] or draft["tag_name"] != TAG or draft["target_commitish"] != SHA
            or remote != hashes):
        raise SystemExit("Draft commit or asset digests differ. Inspect the draft before retrying.")
    result = api(f"releases/{draft['id']}", "PATCH", draft=False,
                 make_latest="true" if files == ALL_FILES else "false")
    if result["draft"] or result["prerelease"] or result["tag_name"] != TAG:
        raise SystemExit("Release publication not confirmed. Check its state before retrying.")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(result["html_url"], *notes, sep="\n", file=summary)


def update_branch(data):
    # Keep an independent root and fast-forward only. Never write to main or deploy Pages.
    ref = f"refs/heads/{BRANCH}"
    refs = api(f"git/matching-refs/heads/{BRANCH}")
    parent = next((r["object"]["sha"] for r in refs if r["ref"] == ref), None)
    if parent:
        old_tree = api(f"git/commits/{parent}")["tree"]["sha"]
        if [item["path"] for item in api(f"git/trees/{old_tree}")["tree"]] != [MANIFEST]:
            raise SystemExit(f"Unexpected files on {BRANCH}")
    tree = api("git/trees", "POST", tree=[
        dict(path=MANIFEST, mode="100644", type="blob", content=data)
    ])["sha"]
    if parent and tree == old_tree:
        return
    commit = api("git/commits", "POST", message="更新官网下载清单", tree=tree,
                 parents=[parent] if parent else [])["sha"]
    if parent:
        api(f"git/refs/heads/{BRANCH}", "PATCH", sha=commit, force=False)
    else:
        api("git/refs", "POST", ref=ref, sha=commit)


def downloads(files):
    # Release listings can lag immediately after publishing. Retry only reads.
    for delay in (0, 2, 5, 10):
        time.sleep(delay)
        history = releases()
        latest = api("releases/latest")["tag_name"] if TAG in history else None
        if latest and (latest == TAG) == (files == ALL_FILES):
            break
    if max(history, key=version, default=None) != TAG or api(f"commits/{TAG}")["sha"] != SHA:
        raise SystemExit("Refusing to index a stale release or a different commit")
    if set(history[TAG]) != files | {MANIFEST, SUMS}:
        raise SystemExit("Published assets do not match the selection")
    if (latest == TAG) != (files == ALL_FILES):
        raise SystemExit("Only a complete release may become Latest")
    entries = snapshot(history, TAG)
    document = manifest_text(entries)
    if hashlib.sha256(document.encode()).hexdigest() != remote_digest(history[TAG][MANIFEST]):
        raise SystemExit("Index must match the published snapshot exactly")
    update_branch(document)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print(f"https://raw.githubusercontent.com/{REPO}/{BRANCH}/{MANIFEST}", file=summary)


if __name__ == "__main__":
    if os.environ["GITHUB_REF"] != "refs/heads/main" or not TAG_PATTERN.fullmatch(TAG):
        raise SystemExit("Use main and a three-part numeric version")
    targets = selected_targets()
    files = {name for target in targets for name in TARGETS[target]}
    print(f"{TAG} — {', '.join(targets)}", flush=True)
    if sys.argv[1:] == ["prepare"]:
        preflight(files)
        prepare(targets)
    elif sys.argv[1:] == ["publish"]:
        publish(targets, files, preflight(files))
    elif sys.argv[1:] == ["downloads"]:
        downloads(files)
    else:
        raise SystemExit("Expected prepare, publish or downloads")
