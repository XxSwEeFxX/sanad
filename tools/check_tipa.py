#!/usr/bin/env python3
"""Check a .tipa before it is published: right layout, right plist, signed.

    python3 tools/check_tipa.py dist/Sanad-0.1.0.tipa [--ldid /tmp/ldid]

Prints the sha256 and the size so the workflow log and the report agree.
"""
import argparse
import hashlib
import os
import plistlib
import subprocess
import sys
import tempfile
import zipfile

EXECUTABLE = "Sanad"
BUNDLE_ID = "com.abdullah.sanad.app"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("tipa")
    ap.add_argument("--ldid", default="ldid")
    args = ap.parse_args()

    problems = []
    names = []
    with zipfile.ZipFile(args.tipa) as z:
        names = z.namelist()
        with tempfile.TemporaryDirectory() as tmp:
            z.extractall(tmp)
            app = os.path.join(tmp, "Payload", EXECUTABLE + ".app")
            binary = os.path.join(app, EXECUTABLE)
            plist = os.path.join(app, "Info.plist")
            if not os.path.isfile(binary):
                problems.append("no Payload/" + EXECUTABLE + ".app/" + EXECUTABLE + " in the zip")
            if not os.path.isfile(plist):
                problems.append("no Info.plist in the app")
            if not problems:
                info = plistlib.load(open(plist, "rb"))
                if info.get("CFBundleExecutable") != EXECUTABLE:
                    problems.append("CFBundleExecutable is " + repr(info.get("CFBundleExecutable")))
                if info.get("CFBundleIdentifier") != BUNDLE_ID:
                    problems.append("CFBundleIdentifier is " + repr(info.get("CFBundleIdentifier")))
                if info.get("MinimumOSVersion") is None:
                    problems.append("no MinimumOSVersion")
                try:
                    ent = subprocess.run([args.ldid, "-e", binary], capture_output=True, text=True)
                    if "platform-application" not in ent.stdout:
                        problems.append("binary is not signed with platform-application")
                except FileNotFoundError:
                    problems.append("ldid not found at " + args.ldid + ", cannot check the signature")
                print("version: " + str(info.get("CFBundleShortVersionString")))

    print("files:   " + str(len(names)) + " in the zip")
    if "Payload/" + EXECUTABLE + ".app/" + EXECUTABLE not in names:
        problems.append("the zip has no Payload/" + EXECUTABLE + ".app/" + EXECUTABLE + " entry")

    size = os.path.getsize(args.tipa)
    digest = hashlib.sha256(open(args.tipa, "rb").read()).hexdigest()
    print("size:    " + str(size) + " bytes")
    print("sha256:  " + digest)

    if problems:
        for p in problems:
            print("FAIL: " + p, file=sys.stderr)
        sys.exit(1)
    print("ok")


if __name__ == "__main__":
    main()
