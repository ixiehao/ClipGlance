#!/usr/bin/env python3
"""Stage the fixed architecture-specific compatibility runtime into a new app bundle."""
import argparse
import hashlib
import plistlib
import subprocess
import tempfile
from pathlib import Path

RUNTIME_IDENTITIES = {
    "arm64": ("79ba902f32b68bd3f98f8c16827c49067e5f3850226f70eafda3d4bedca113c5", "e30feca676e955a8445d3f450fc279032f6ed0856d763da37d01b3337679a2f5"),
    "x86_64": ("0ecba2a30a0fccd4cdd58e99603c9a8152fdab0cab798c50d908cab64cd5e33c", "27922f6e88352532e15a21389fb37bec98aa2a1d73e94946412961cc3393320a"),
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
