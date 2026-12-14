"""Copy only the pinned runtime, ACP entry point and their licenses into a package."""
import base64
import hashlib
import io
from pathlib import Path
import sys
import tarfile
from urllib.request import urlopen
import zipfile

NODE = "24.24.0"
NODE_DIGESTS = {
    "win-x64": "97cde0e6f2bfc44422cdb37ea507ca06f257b8bd70852ee532d44684e46561fc",
    "darwin-arm64": "a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14",
    "darwin-x64": "584e8ea7a28ae61bd74d550c23883026b6febf7c0def35588a0ff62128875272",
}
ACP = "2.13.0"
ACP_DIGEST = "qOQd2/H2o7vILcjkSome6njdXgBym5wg8csZCucDuPzgyuy4zkLpuGjrgM+XvpkLEt7zEizXg8bMKOhXhsV4ZQ=="


def download(url, expected):
    with urlopen(url, timeout=90) as response:
        data = response.read()
    digest = hashlib.sha256 if len(expected) == 32 else hashlib.sha512
    if digest(data).digest() != expected:
        raise ValueError(f"Checksum mismatch for {url}")
    return io.BytesIO(data)


platform = sys.argv[1]
bin_dir, resources = map(Path, sys.argv[2:])
windows = platform == "win-x64"
name = f"node-v{NODE}-{platform}"
file = name + (".zip" if windows else ".tar.gz")
node = download(f"https://nodejs.org/dist/v{NODE}/{file}", bytes.fromhex(NODE_DIGESTS[platform]))
if windows:
    with zipfile.ZipFile(node) as z:
        (bin_dir / "node.exe").write_bytes(z.read(f"{name}/node.exe"))
        (resources / "node-LICENSE").write_bytes(z.read(f"{name}/LICENSE"))
else:
    with tarfile.open(fileobj=node) as tar:
        executable = bin_dir / "node"
        executable.write_bytes(tar.extractfile(f"{name}/bin/node").read())
        executable.chmod(0o755)
        (resources / "node-LICENSE").write_bytes(tar.extractfile(f"{name}/LICENSE").read())

archive = download(f"https://registry.npmjs.org/@agentclientprotocol/codex-acp/-/codex-acp-{ACP}.tgz",
                   base64.b64decode(ACP_DIGEST))
with tarfile.open(fileobj=archive) as tar:
    (resources / "codex-acp.mjs").write_bytes(tar.extractfile("package/dist/index.js").read())
    (resources / "codex-acp-LICENSE").write_bytes(tar.extractfile("package/LICENSE").read())
