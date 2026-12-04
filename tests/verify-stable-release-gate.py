#!/usr/bin/env python3
"""Assert tests/verify-stable-release.py, the stable release gate, both ways on
small charts written to a scratch directory: a stable tag is refused on an rc
floor, a `-0` ceiling, an rc pin and an rc pin in the customer BOM, each named;
it passes on stable ranges, with gitops.prereleases: true and on a release
candidate tag and without a tag (a branch build); a tag that is no release
is an error. Offline, stdlib-only."""

import os
import subprocess
import sys
import tempfile

GATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "verify-stable-release.py")

VALUES = """\
gitops:
  engine: flux
  # prereleases: true in a comment is no setting
  prereleases: {prereleases}
  namespace: ""
components:
  stable-one:
    versionRange: ">=1.2.0 <2.0.0"
  x-range:
    versionRange: "0.3.x"
  candidate:
    versionRange: "{candidate}"
other:
  versionRange: ">=9.0.0-rc.1 <10.0.0-0"
"""

BOM = """\
components:
  stable-one:                    {{ versionRange: "1.2.0" }}
  candidate:                     {{ versionRange: "{pin}" }}
"""


def run(tmp: str, tag: str, candidate: str, prereleases: str = "false", pin: str | None = None):
    chart = tempfile.mkdtemp(dir=tmp)
    with open(f"{chart}/values.yaml", "w", encoding="utf-8") as f:
        f.write(VALUES.format(prereleases=prereleases, candidate=candidate))
    if pin is not None:
        os.makedirs(f"{chart}/examples")
        with open(f"{chart}/examples/customer-bom.yaml", "w", encoding="utf-8") as f:
            f.write(BOM.format(pin=pin))
    return subprocess.run([sys.executable, GATE, chart, "--tag", tag], capture_output=True, text=True)


def expect(name: str, r, code: int, *needles: str, absent: tuple[str, ...] = ()) -> None:
    out = r.stdout + r.stderr
    if r.returncode != code or any(n not in out for n in needles) or any(a in out for a in absent):
        print(f"FAIL: {name}: exit {r.returncode} (want {code}), want {needles}, not {absent}\n{out}")
        sys.exit(1)
    print(f"ok: {name}")


def main() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        expect("stable tag, stable ranges",
               run(tmp, "v1.0.0", ">=0.5.0 <0.6.0", pin="0.5.0"), 0, "stable component releases only",
               absent=("other",))
        expect("stable tag, rc floor",
               run(tmp, "v1.0.0", ">=1.34.0-rc.4 <1.35.0-0"), 1,
               "components.candidate.versionRange '>=1.34.0-rc.4 <1.35.0-0'", absent=("stable-one", "x-range"))
        expect("stable tag, -0 ceiling on a stable floor",
               run(tmp, "v1.0.0", ">=0.5.0 <0.6.0-0"), 1, "components.candidate.versionRange '>=0.5.0 <0.6.0-0'")
        expect("stable tag, exact rc pin",
               run(tmp, "v1.0.0", "0.30.0-rc.23"), 1, "components.candidate.versionRange '0.30.0-rc.23'")
        expect("stable tag, x-range widened by hand",
               run(tmp, "v1.0.0", "0.x-0"), 1, "components.candidate.versionRange '0.x-0'")
        expect("stable tag, one OR alternative admits candidates",
               run(tmp, "v1.0.0", ">=1.0.0 <2.0.0 || >=2.0.0-0 <3.0.0"), 1, "components.candidate.versionRange")
        expect("stable tag, rc pin in the customer BOM",
               run(tmp, "v1.0.0", ">=0.5.0 <0.6.0", pin="0.5.0-rc.1"), 1,
               "examples/customer-bom.yaml pins candidate at '0.5.0-rc.1'", absent=("versionRange '",))
        expect("stable tag, gitops.prereleases: true",
               run(tmp, "v1.0.0", ">=1.34.0-rc.4 <1.35.0-0", prereleases="true"), 0, "gitops.prereleases: true")
        expect("release candidate tag, rc floor",
               run(tmp, "v1.0.0-rc.2", ">=1.34.0-rc.4 <1.35.0-0", pin="1.34.0-rc.4"), 0, "release candidate")
        expect("no tag (a branch build)",
               run(tmp, "", ">=1.34.0-rc.4 <1.35.0-0"), 0, "no release tag")
        expect("not a release tag",
               run(tmp, "main", ">=0.5.0 <0.6.0"), 1, "is not a release tag")
    print("the stable release gate refuses release candidates on a stable tag, and only there.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
