#!/usr/bin/env python3
"""The stable release gate: a stable meta chart release (vX.Y.Z) installs
stable component releases only, unless its defaults say otherwise.

gitops.prereleases (false by default) is what admits release candidates on an
installation. A components.<name>.versionRange that carries a prerelease itself
-- an rc floor (">=1.34.0-rc.4 <1.35.0-0") or a `-0` bound (">=0.5.0 <0.6.0-0")
-- bypasses it: Masterminds semver (what Flux evaluates the range with)
evaluates prereleases for the whole AND group as soon as ONE comparator carries
one, so every installation on the release follows the component's candidates.
The customer BOM pins each component at its floor, so an rc floor is an rc pin
there as well; every versionRange in it is read whatever its YAML form, and one
the gate cannot read fails the gate. A range or pin that is no constraint the
gate can read fails it too.

On a release tag without a prerelease this FAILS naming every such range and
BOM pin, unless gitops.prereleases is true in the chart's values.yaml. A
release candidate tag (vX.Y.Z-rc.N) may carry them. Offline, stdlib-only.

Usage: verify-stable-release.py [CHART] --tag TAG
"""

import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import floors  # noqa: E402
import fluxsemver  # noqa: E402

_PRERELEASES = re.compile(r"^  prereleases:\s*(\S+)")
_BOM_KEY = re.compile(r"""^(\s*)(?:"([^"]+)"|'([^']+)'|([A-Za-z0-9_.-]+))\s*:""")
_BOM_PIN = re.compile(r"""["']?versionRange["']?\s*:\s*(?:"([^"]*)"|'([^']*)'|([^,}#'"]*?))\s*(?=,|}|\s#|$)""")


def gitops_prereleases(chart: str) -> bool:
    """gitops.prereleases from values.yaml (block layout: the key at two spaces)."""
    inside = False
    with open(f"{chart}/values.yaml", encoding="utf-8") as f:
        for line in f:
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if not line.startswith(" "):
                inside = line.startswith("gitops:")
            elif inside and (m := _PRERELEASES.match(line)):
                return m.group(1).lower() == "true"
    floors.fail(f"{chart}/values.yaml declares no gitops.prereleases")
    return False


def bom_pins(path: str) -> tuple[list[tuple[str, str]], list[str]]:
    """Every versionRange in the customer BOM, whatever YAML form it takes
    (flow or block mapping, double-, single- or unquoted), as (component, pin),
    and every line naming a versionRange this reader cannot take apart. The
    gate fails closed on the latter: a pin it cannot read is a pin it cannot
    clear. Stdlib-only, so line by line; the component is the key the pin sits
    under (on its line for a flow mapping, the nearest less indented key for a
    block one)."""
    pins, unread, parents = [], [], []
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            body = line.split(" #", 1)[0].rstrip()
            if not body.strip() or body.lstrip().startswith("#"):
                continue
            indent = len(body) - len(body.lstrip())
            key = None
            if m := _BOM_KEY.match(body):
                key = next(g for g in m.groups()[1:] if g is not None)
                if key != "versionRange":
                    parents = [p for p in parents if p[0] < indent] + [(indent, key)]
            if "versionRange" not in body:
                continue
            owner = key if key and key != "versionRange" else next(
                (k for i, k in reversed(parents) if i < indent), "?")
            found = list(_BOM_PIN.finditer(body))
            values = [next(g for g in m.groups() if g is not None).strip() for m in found]
            if len(found) != body.count("versionRange") or not all(values):
                unread.append(f"{floors.BOM}:{n} ({owner}): {line.strip()!r}")
                continue
            pins += [(owner, v) for v in values]
    return pins, unread


def admits_prereleases(rng: str) -> bool:
    """Whether Flux would consider any prerelease for `rng`: one of its AND
    groups has a comparator that carries a prerelease."""
    for alternative in rng.split("||"):
        terms = [t for t in re.split(r"[\s,]+", alternative.strip()) if t]
        if any(c.prerelease for t in terms for _, c in fluxsemver._comparators(t)):
            return True
    return False


def offenders(chart: str) -> list[str]:
    out = []
    for name, rng in sorted(floors.ranges(chart).items()):
        try:
            if admits_prereleases(rng):
                out.append(f"components.{name}.versionRange {rng!r}")
        except ValueError:
            out.append(f"components.{name}.versionRange {rng!r} is no constraint this gate can read")
    bom = f"{chart}/{floors.BOM}"
    if os.path.exists(bom):
        pins, unread = bom_pins(bom)
        for name, pin in pins:
            try:
                if admits_prereleases(pin):
                    out.append(f"{floors.BOM} pins {name} at {pin!r}")
            except ValueError:
                unread.append(f"{floors.BOM} pins {name} at {pin!r}, which is no constraint this gate can read")
        out += [f"cannot read the pin at {u}; write it `<name>: {{ versionRange: \"<version>\" }}`"
                if u.startswith(floors.BOM + ":") else u for u in unread]
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("chart", nargs="?", default=floors.CHART)
    parser.add_argument("--tag", required=True, help="the release tag, vX.Y.Z or vX.Y.Z-rc.N; empty on a branch build (passes)")
    args = parser.parse_args()

    if not args.tag:
        # verify-release-floors' job also runs on branch builds, where CircleCI sets no tag.
        print("ok: no release tag (a branch build); nothing to gate")
        return 0
    tag = fluxsemver.parse(args.tag)
    if tag is None:
        floors.fail(f"--tag {args.tag!r} is not a release tag (vX.Y.Z or vX.Y.Z-rc.N)")
    if tag.prerelease:
        print(f"ok: {args.tag} is a release candidate; its component ranges may admit release candidates")
        return 0
    if gitops_prereleases(args.chart):
        print(f"ok: {args.tag} sets gitops.prereleases: true by default; it follows release candidates on purpose")
        return 0
    bad = offenders(args.chart)
    if bad:
        print(f"FAIL: {args.tag} is a stable release, but these defaults admit release candidates "
              f"while gitops.prereleases is false:", file=sys.stderr)
        for b in bad:
            print(f"  - {b}", file=sys.stderr)
        print("A stable release selects stable component releases only. Raise each floor to the "
              "component's stable release (or back to the last stable one), drop the `-0` from the "
              "ceiling, `make golden-update`, and tag again; or tag a release candidate (vX.Y.Z-rc.N).",
              file=sys.stderr)
        return 1
    print(f"ok: {args.tag} admits stable component releases only ({len(floors.ranges(args.chart))} ranges)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
