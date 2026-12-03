#!/usr/bin/env python3
"""Sanity-check an unsigned Erosion ipa produced by build_ipa.sh / CI.

Usage: python3 tools/verify_ipa.py Erosion-unsigned.ipa
"""
import hashlib
import plistlib
import sys
import zipfile

SILENT = {
    "StartDisclosureWithTone.m4a": "efcde5b82b4ec6e9716e34622350dfed288142cbe4692d216141f347c8369580",
    "StopDisclosure.caf": "c8ccb2c43e24cdd8ffb49bc33b6c523003158685d312cbb2c835d81ecbe8349e",
}


def main(path: str) -> int:
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        # "Payload/" itself is a directory entry; n.split("/")[1] would be "".
        app_dirs = sorted({p for n in names
                           for p in [n.split("/")[1] if n.count("/") >= 1 else ""]
                           if p.endswith(".app")})
        if len(app_dirs) != 1:
            print(f"FAIL payload: expected one .app, got {app_dirs}")
            return 1
        app = app_dirs[0]
        print(f"payload: Payload/{app}")

        info_name = f"Payload/{app}/Info.plist"
        if info_name not in names:
            print("FAIL missing Info.plist")
            return 1
        info = plistlib.loads(z.read(info_name))
        print(f"bundle:  {info.get('CFBundleIdentifier')}")
        print(f"version: {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')})")
        print(f"minimum: {info.get('MinimumOSVersion')}")

        exe = info.get("CFBundleExecutable")
        if f"Payload/{app}/{exe}" not in names:
            print(f"FAIL missing executable {exe}")
            return 1
        print(f"exe:     {exe} ({z.getinfo(f'Payload/{app}/{exe}').file_size} bytes)")

        found = 0
        for base, want in SILENT.items():
            hits = [n for n in names if n.split("/")[-1] == base and not n.endswith("/")]
            if not hits:
                print(f"FAIL missing silent asset {base}")
                return 1
            got = hashlib.sha256(z.read(hits[0])).hexdigest()
            mark = "OK  " if got == want else "BAD "
            print(f"{mark}{hits[0]}  {got[:16]}")
            found += got == want
        if found != len(SILENT):
            print("FAIL silent asset hash mismatch")
            return 1

        if info.get("MinimumOSVersion") is None:
            print("warn: MinimumOSVersion missing")
        print("PASS")
        return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__)
        raise SystemExit(2)
    raise SystemExit(main(sys.argv[1]))
