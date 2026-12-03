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
there as well.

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
_BOM_PIN = re.compile(r'^\s*([A-Za-z0-9_.-]+):\s*\{\s*versionRange:\s*"([^"]+)"\s*\}', re.M)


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


def admits_prereleases(rng: str) -> bool:
    """Whether Flux would consider any prerelease for `rng`: one of its AND
    groups has a comparator that carries a prerelease."""
    for alternative in rng.split("||"):
        terms = [t for t in re.split(r"[\s,]+", alternative.strip()) if t]
        if any(c.prerelease for t in terms for _, c in fluxsemver._comparators(t)):
            return True
    return False


def offenders(chart: str) -> list[str]:
    out = [f"components.{name}.versionRange {rng!r}"
           for name, rng in sorted(floors.ranges(chart).items()) if admits_prereleases(rng)]
    bom = f"{chart}/{floors.BOM}"
    if os.path.exists(bom):
        with open(bom, encoding="utf-8") as f:
            out += [f"{floors.BOM} pins {name} at {pin!r}"
                    for name, pin in _BOM_PIN.findall(f.read()) if admits_prereleases(pin)]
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
