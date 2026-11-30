#!/usr/bin/env python3
"""Prints the UDID of an available iPad simulator on the newest iOS runtime.

Reads `xcrun simctl list devices available -j` itself. Runtimes are compared by version number
(so iOS 26.10 beats iOS 26.9), and the script fails with a message, not a traceback, when no
iPad simulator is installed. Shared by the Makefile and CI.
"""
import json
import re
import subprocess
import sys


def runtime_version(identifier):
    """`com.apple.CoreSimulator.SimRuntime.iOS-26-1` -> (26, 1); None if it isn't iOS."""
    match = re.search(r"\.iOS-([0-9-]+)$", identifier)
    if not match:
        return None
    return tuple(int(part) for part in match.group(1).split("-") if part)


def main():
    listing = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "-j"],
        check=True, capture_output=True, text=True,
    ).stdout
    devices = json.loads(listing)["devices"]
    runtimes = sorted(
        ((version, runtime) for runtime in devices if (version := runtime_version(runtime))),
        reverse=True,
    )
    for _, runtime in runtimes:
        ipads = [d for d in devices[runtime] if d.get("name", "").startswith("iPad")]
        if ipads:
            # Prefer a Pro (the largest screen), then by name for a stable choice.
            ipads.sort(key=lambda d: ("iPad Pro" not in d["name"], d["name"]))
            print(ipads[0]["udid"])
            return 0
    print("No available iPad simulator. Install an iOS simulator runtime in Xcode > Settings > Components.",
          file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
