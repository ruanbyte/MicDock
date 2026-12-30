#!/usr/bin/env python3
"""Verify and export reviewed sources. Never edit the index, commit or publish."""
import argparse
import hashlib
import os
import plistlib
import posixpath
import re
import tempfile
import zipfile
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
FILES = {
    ".gitignore", ".github/ISSUE_TEMPLATE/bug_report.md", "Package.swift", "LICENSE",
    "README.md", "README.zh-CN.md", "CHANGELOG.md", "CONTRIBUTORS.md", "THIRD_PARTY_NOTICES.md",
    "Docs/assets/desktop-en.png", "Docs/assets/desktop-zh.png", "Docs/assets/install.png",
    "Docs/assets/review-en.gif", "Docs/assets/review-zh.gif",
    "Vendor/liblc3/LICENSE", "Vendor/liblc3/UPSTREAM.md", "script/dmg/requirements.txt",
}
FILES.update("Docs/" + name + ".md" for name in (
    "Desktop", "Installation", "Licensing", "Models", "Recording", "Release", "Remote", "Updates"
))
TREES = {
    "Sources": {".swift"}, "Tests": {".swift", ".sh"},
    "Driver": {".c", ".m", ".h", ".sh", ".plist"},
    "Installer": {".swift", ".sh"}, "Vendor/liblc3": {".c", ".h"},
    "Resources": {".svg", ".png", ".plist", ".entitlements", ".strings"},
    "script": {".swift", ".sh", ".html", ".py"},
}
# Developer-only tools never belong in the public tree or source archive.
LOCAL_ONLY = {"script/export_models.sh", "Tests/MicDeskStudioTests/ModelExport.swift"}

# Avoid printing matching lines. They may contain a credential.
PRIVATE = {
    "home path": rb"/Users[/][^/\s'\x22]+/",
    "key material": rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----",
    "access token": rb"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{60,}|sk-[A-Za-z0-9_-]{28,})",
    "embedded URL credentials": rb"https?://(?!user:pass@example[.]invalid/)[^/\s@]+:[^/\s@]+@",
    "device address": rb"(?i)\b[0-9a-f]{2}(?::[0-9a-f]{2}){5}\b",
    "personal signing identity": rb"Apple Development: [^\s'\x22][^\n]{3,}\([A-Z0-9]{10}\)",
}
# Some test suffixes start with "2" to exercise ambiguity with Mini 2.
EXAMPLE_IDS = set(b"""000000 000001 000002 123456 654321 ABC123 ABCDEF DEF456 CBA123 123ABC
                     2ABCDE A1B2C3 A1BC23 11FF33 2AAC99 217700 100099 BC321A""".split())


def require(value, message):
    if not value:
        raise SystemExit(message)


def paths():
    names = FILES.copy()
    for tree, extensions in TREES.items():
        base = ROOT / tree
        require(base.is_dir() and not base.is_symlink(), f"Missing or linked directory: {tree}")
        for directory, folders, files in os.walk(base):
            folders[:] = [f for f in folders if f != "__pycache__"]
            for f in folders + files:
                p = Path(directory) / f
                name = p.relative_to(ROOT).as_posix()
                require(not p.is_symlink(), f"Symlink in source tree: {name}")
                if f in folders or f == ".DS_Store" or name in FILES or name in LOCAL_ONLY:
                    continue
                require(p.suffix in extensions and not f.startswith("."), f"Review unexpected file: {name}")
                names.add(name)
    require(not names.intersection(LOCAL_ONLY), "Private tooling in source list")
    return sorted(names)


def read_sources():
    sources = {}
    for name in paths():
        p = ROOT / name
        require(p.is_file() and p.resolve() == p and p.stat().st_size <= 5_000_000, f"Invalid source file: {name}")
        data = p.read_bytes()
        for kind, pattern in PRIVATE.items():
            require(not re.search(pattern, data), f"Review {kind} in {name}")
        if name.startswith("Tests/"):
            ids = re.findall(rb"(?i)\bDJI[- ]MIC[A-Z0-9 -]*?[- ]([A-F0-9]{6})\b", data)
            require(all(i.upper() in EXAMPLE_IDS for i in ids), f"Use synthetic device names in {name}")
        if name.endswith(".png"):
            require(data.startswith(b"\x89PNG\r\n\x1a\n"), f"Unexpected image format: {name}")
        elif name.endswith(".gif"):
            require(data.startswith(b"GIF89a") and data.endswith(b";") and b"NETSCAPE2.0" in data,
                    f"Expected a looping GIF: {name}")
        else:
            require(b"\x00" not in data, f"Unexpected binary file: {name}")
            data.decode("utf-8")
        sources[name] = data
    return sources


def check_links(sources):
    count = 0
    for name, data in sources.items():
        if not name.endswith(".md"):
            continue
        links = re.findall(r'(?:\]\(|(?:href|src)=")([^)"\s]+)', data.decode())
        for link in links:
            if link.startswith("https://"):
                continue
            path, _, anchor = unquote(link).partition("#")
            target = posixpath.normpath(posixpath.join(posixpath.dirname(name), path)) if path else name
            require(target in sources, f"Unpublished link from {name} to {target}")
            if anchor:
                titles = re.findall(r"^#+\s+(.+)$", sources[target].decode(), re.M)
                slugs = {re.sub(r"[^\w -]", "", t.lower()).replace(" ", "-") for t in titles}
                require(anchor in slugs, f"Missing section in {target}: {anchor}")
            count += 1
    return count


def export(sources, version, destination):
    require(not destination.exists() and not destination.is_symlink(), "Choose a new export directory")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        folder = Path(tmp) / "export"
        root = folder / "MicDock"
        root.mkdir(parents=True)
        archive = folder / f"MicDock-{version}-source.zip"
        with zipfile.ZipFile(archive, "w") as z:
            for name, data in sources.items():
                p = root / name
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(data)
                mode = 0o755 if (ROOT / name).stat().st_mode & 0o111 else 0o644
                p.chmod(mode)
                entry = zipfile.ZipInfo("MicDock/" + name, date_time=(1980, 1, 1, 0, 0, 0))
                entry.create_system = 3
                entry.external_attr = (0o100000 | mode) << 16
                z.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED)
        with zipfile.ZipFile(archive) as z:
            require(z.namelist() == ["MicDock/" + n for n in sources], "Archive manifest mismatch")
            for name, data in sources.items():
                require(z.read("MicDock/" + name) == data == (root / name).read_bytes(), f"Mismatch: {name}")
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        (folder / "SHA256SUMS").write_text(f"{digest}  {archive.name}\n")
        folder.rename(destination)
    print(f"Local snapshot only: {destination}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--export", type=Path, help="New folder for the source tree, ZIP and checksum")
    args = parser.parse_args()
    sources = read_sources()
    links = check_links(sources)
    version = plistlib.loads(sources["Resources/Desk-Info.plist"])["CFBundleShortVersionString"]
    for page in ("README.md", "README.zh-CN.md", "CHANGELOG.md"):
        require(version in sources[page].decode(), f"Check version in {page}")
    print(f"MicDock {version}: {len(sources)} candidate files, {links} relative links checked")
    if args.export:
        export(sources, version, args.export.absolute())
