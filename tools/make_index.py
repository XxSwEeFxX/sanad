#!/usr/bin/env python3
"""Rebuild the Sileo/APT index from pool/ - no hand editing, no other inputs.

Layout is a flat repo: Packages at the root, debs under pool/<package id>/.
Sileo reads it as an APT source; the .deb filenames carry the version, so the
index is the only thing that has to be regenerated for a new build.
"""
import bz2, gzip, hashlib, os, subprocess, sys, datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
POOL = os.path.join(ROOT, "pool")
ORIGIN = "Sanad"
LABEL = "Sanad"
SUITE = "stable"
CODENAME = "ios"
ARCHS = "iphoneos-arm64 iphoneos-arm64e"

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def main():
    if not os.path.isdir(POOL):
        sys.exit("no pool/ directory")
    debs = []
    for base, _, files in os.walk(POOL):
        for name in sorted(files):
            if name.endswith(".deb"):
                debs.append(os.path.relpath(os.path.join(base, name), ROOT))
    if not debs:
        sys.exit("no .deb under pool/")

    # Stanzas are built here, one per deb, instead of leaning on
    # dpkg-scanpackages: that tool's handling of several versions of the same
    # package differs between dpkg builds, and the rollback copy has to stay in
    # the index whatever the runner ships. dpkg-deb only reads the control file.
    def md5(path):
        h = hashlib.md5()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        return h.hexdigest()

    def sha1(path):
        h = hashlib.sha1()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        return h.hexdigest()

    def stanza(rel):
        ctl = subprocess.run(["dpkg-deb", "-f", rel], cwd=ROOT,
                             capture_output=True, text=True, check=True).stdout
        path = os.path.join(ROOT, rel)
        lines = [ctl.rstrip("\n")]
        lines.append("Filename: %s" % rel)
        lines.append("Size: %d" % os.path.getsize(path))
        lines.append("MD5sum: %s" % md5(path))
        lines.append("SHA1: %s" % sha1(path))
        lines.append("SHA256: %s" % sha256(path))
        return "\n".join(lines) + "\n"

    def version_key(rel):
        name = os.path.basename(rel)[:-4]
        pkg, _, ver = name.rpartition("_")
        pkg = pkg.rpartition("_")[0] or pkg
        return (pkg, [int(p) if p.isdigit() else p for p in ver.replace("-", ".").split(".")])

    packages = "\n".join(stanza(rel) for rel in sorted(debs, key=version_key))

    pkgs_path = os.path.join(ROOT, "Packages")
    with open(pkgs_path, "w", encoding="utf-8") as f:
        f.write(packages)
    # mtime=0 keeps the gz byte-identical between runs, so a rebuild that
    # changed nothing does not produce an index commit.
    with open(pkgs_path + ".gz", "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as f:
            f.write(packages.encode("utf-8"))
    with bz2.open(pkgs_path + ".bz2", "wb") as f:
        f.write(packages.encode("utf-8"))

    release = [
        "Origin: %s" % ORIGIN,
        "Label: %s" % LABEL,
        "Suite: %s" % SUITE,
        "Codename: %s" % CODENAME,
        "Version: 1.0",
        "Architectures: %s" % ARCHS,
        "Components: main",
        "Description: Sanad - the assistant layer for the phone",
        # Date follows the newest deb, not the clock, so regenerating an
        # unchanged pool produces an identical Release.
        "Date: %s" % datetime.datetime.fromtimestamp(
            max(os.path.getmtime(os.path.join(ROOT, d)) for d in debs),
            datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S UTC"),
        "MD5Sum:",
    ]
    files = []
    for name in ("Packages", "Packages.gz", "Packages.bz2"):
        p = os.path.join(ROOT, name)
        size = os.path.getsize(p)
        md5 = hashlib.md5(open(p, "rb").read()).hexdigest()
        files.append((name, size, md5, sha256(p)))
    for name, size, md5, _ in files:
        release.append(" %s %16d %s" % (md5, size, name))
    release.append("SHA256:")
    for name, size, _, sha in files:
        release.append(" %s %16d %s" % (sha, size, name))

    with open(os.path.join(ROOT, "Release"), "w", encoding="utf-8") as f:
        f.write("\n".join(release) + "\n")

    print("indexed %d package(s)" % len(debs))
    for d in debs:
        print("  " + d)

if __name__ == "__main__":
    main()
