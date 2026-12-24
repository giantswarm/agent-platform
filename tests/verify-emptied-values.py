#!/usr/bin/env python3
"""Assert no HelmRelease value that the previous chart renders as a filled map
renders empty now (tests/golden/ at GOLDEN_REF against the committed goldens).

Helm applies the meta chart server-side. A map that was filled and is applied
as {} loses its children and stays in the live object as null, and a null in a
HelmRelease's values deletes the component chart's defaults below it. A key
that is left out is removed cleanly, so a default that goes away is removed
from values.yaml, not set to {}. A fresh install never shows the difference.

Usage: verify-emptied-values.py <golden ref>
"""
import glob
import os
import subprocess
import sys

import yaml

GOLDEN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "golden")


def releases(text: str) -> dict:
    return {(d["metadata"].get("namespace"), d["metadata"]["name"]): d["spec"].get("values") or {}
            for d in yaml.safe_load_all(text) if d and d.get("kind") == "HelmRelease"}


def emptied(old, new, path: str = ""):
    """The dotted paths of the maps filled in old and empty or null in new; the
    values as a whole may go empty, which deletes no default."""
    if not isinstance(old, dict) or not old:
        return
    if new is None or new == {}:
        if path:
            yield path
    elif isinstance(new, dict):
        for key in old.keys() & new.keys():
            yield from emptied(old[key], new[key], f"{path}.{key}" if path else key)


def self_test() -> None:
    old = {"images": {"a": "x"}, "b": {"c": {"d": 1}}, "e": {}, "f": 1}
    for new, want in (({"images": {}}, ["images"]), ({"images": None}, ["images"]), ({"b": {"c": {}}}, ["b.c"]),
                      ({}, []), ({"images": {"z": "y"}, "e": {}, "f": 2}, [])):
        got = sorted(emptied(old, new))
        if got != want:
            sys.exit(f"FAIL: self-test: {new} reports {got}, want {want}")


def main(ref: str) -> int:
    self_test()
    if not ref:
        print("ok: GOLDEN_REF is empty, nothing to compare with")
        return 0
    failures, compared = [], 0
    for path in sorted(glob.glob(os.path.join(GOLDEN, "meta-*.yaml"))):
        name = os.path.basename(path)
        old = subprocess.run(["git", "-C", GOLDEN, "show", f"{ref}:./{name}"], capture_output=True, text=True)
        if old.returncode:
            sys.exit(f"FAIL: {name} at {ref}: {old.stderr.strip()}")
        with open(path, encoding="utf-8") as f:
            now = releases(f.read())
        for key, values in releases(old.stdout).items():
            if key in now:
                compared += 1
                failures += [f"{name}: HelmRelease {key[1]}: {p}" for p in emptied(values, now[key])]
    if not compared:
        sys.exit(f"FAIL: no HelmRelease in common with the goldens at {ref}")
    if failures:
        sys.exit("FAIL: a map the previous chart fills renders empty; an upgrade leaves it null in the live HelmRelease. "
                 "Leave the key out instead:\n  " + "\n  ".join(sorted(failures)))
    print(f"ok: {compared} HelmReleases, none empties a map that is filled at {ref[:12]}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
