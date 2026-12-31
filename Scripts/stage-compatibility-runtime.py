#!/usr/bin/env python3
"""Stage the fixed architecture-specific compatibility runtime into a new app bundle."""
import argparse
import hashlib
import plistlib
import subprocess
import tempfile
from pathlib import Path

RUNTIME_IDENTITIES = {
    "arm64": ("79be078b1d2bd3ef570997cfd586b451d248d27b7ec84423f81d7bf9c5dc2e28", "32b04a696010d0f2e173c5cf320392a2202274b377fccfa649942165964cba8b"),
    "x86_64": ("82e5a1ba25db2e89fc4d584f5b666adb279ce3e4951e8bddcd07da925260539a", "ff3db4353f508e5632e26cbb57be5fc03c9dd3bdd9d90904e1cf14dba4c3152c"),
}
RUNTIME_MINIMUM_OS = "13.0"



def sha256(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def stage(archive: Path, app: Path) -> None:
    contents = app / "Contents"
    resources = contents / "Resources"
    with (contents / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    binary = contents / "MacOS" / info["CFBundleExecutable"]
    arch = subprocess.check_output(["/usr/bin/lipo", "-archs", str(binary)], text=True).strip()
    if arch not in RUNTIME_IDENTITIES:
        raise ValueError("Expected a single supported runtime architecture")
    archive_sha, manifest_sha = RUNTIME_IDENTITIES[arch]
    if sha256(archive) != archive_sha:
        raise ValueError("Unrecognized compatibility archive for App architecture")
    if manifest_sha.encode() not in binary.read_bytes():
        raise ValueError("App was not compiled against the fixed compatibility manifest")
    for name in ("G0Runtime", "G0Distribution"):
        dest = resources / name
        if dest.exists() or dest.is_symlink():
            raise ValueError(f"Compatibility destination already exists: {name}")
    with tempfile.TemporaryDirectory(prefix="nfp-compatibility-stage-") as scratch:
        subprocess.run(["/usr/bin/ditto", "-x", "-k", str(archive), scratch], check=True)
        source = Path(scratch) / "release-runtime"
        runtime = source / "G0Runtime"
        if sha256(runtime / "bin" / "trusted-manifest.txt") != manifest_sha:
            raise ValueError("Embedded manifest mismatch")
        for name in ("G0Runtime", "G0Distribution"):
            subprocess.run(["/usr/bin/ditto", str(source / name), str(resources / name)], check=True)
        note = resources / "G0Distribution" / "Compatibility-README.md"
        note.write_text(
            f"# NextFramePlayer optional compatibility runtime\n\n"
            f"Host: {info['CFBundleName']} ({info['CFBundleIdentifier']}).\n\n"
            f"Runtime manifest SHA-256: `{manifest_sha}`.\n\n"
            f"This fixed {arch} runtime has a Mach-O deployment floor of macOS {RUNTIME_MINIMUM_OS}.\n\n"
            "The accompanying release distribution record documents the fixed source runtime and its qualification. "
            "The same signed runtime, licenses and third-party source archives are staged here byte-for-byte. "
            "The separate distribution build-tools archive accompanies the release distribution.\n",
            encoding="utf-8",
        )
        subprocess.run([str(resources / "G0Runtime/bin/trusted-launcher"), "--verify"], check=True)
    print("COMPATIBILITY_RUNTIME_STAGED")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    stage(args.archive.resolve(strict=True), args.app.resolve(strict=True))
