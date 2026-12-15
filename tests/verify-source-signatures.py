#!/usr/bin/env python3
"""Assert the signature check of the chart sources (gitops.verify).

Each case pins one promise:
  * off (the default), no OCIRepository carries spec.verify;
  * every chart entry of components, and gitops.self, names its signing
    project: a CircleCI project UUID (values.yaml, read as text);
  * on, every OCIRepository the chart renders (the components', the
    connectivity release's exact-version one and the self-management one)
    carries exactly one verify block: provider cosign, the CircleCI issuer and
    the subject of its own chart's signing project, any pipeline definition.
    Rendered for the default values and every ci/ and examples/ values file
    (over ci/ci-values.yaml), so the optional components, the slices, the
    target knob (ci/test-target-values.yaml) and the customer BOM are covered;
  * on, the render is the default render plus those blocks, nothing else;
  * on, verify stays on the mirror (gitops.mirror.registry);
  * on, an enabled component or the self-management source without a signing
    project, or with one that is not a UUID, fails the render naming the key;
    a disabled component without one, or the switch off, renders.

Deliberately stdlib-only: the CI image has no PyYAML.
"""

import os
import re
import subprocess
import sys

HELM = os.environ.get("HELM", "helm")
UUID = r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
ON = ["--set", "gitops.verify.enabled=true"]


def check(cond, msg):
    if not cond:
        sys.exit(f"FAIL: {msg}")
    print(f"ok: {msg}")


def render(chart, *args, ok=True):
    proc = subprocess.run([HELM, "template", "ap", chart, *args], capture_output=True, text=True)
    if ok and proc.returncode != 0:
        sys.exit(f"FAIL: helm template {chart} {' '.join(args)}:\n{proc.stderr}")
    return proc


def sources(text):
    return [d for d in text.split("\n---") if re.search(r"^kind: OCIRepository$", d, re.M)]


def signing_projects(values_path):
    """chart name -> signing project, from the components entries and gitops.self."""
    projects, section, key, entry = {}, None, None, {}

    def close():
        if section == "components" and "chart" in entry:
            projects[entry["chart"]] = entry.get("signingProject", "")

    for line in open(values_path, encoding="utf-8"):
        top = re.match(r"^(\S[^:]*):", line)
        if top:
            close()
            section, key, entry = top.group(1), None, {}
            continue
        if section == "components":
            m = re.match(r"^  ([A-Za-z0-9-]+):", line)
            if m:
                close()
                key, entry = m.group(1), {}
                continue
            m = re.match(r"^    (chart|signingProject): (\S+)", line)
            if m:
                entry[m.group(1)] = m.group(2)
        elif section == "gitops":
            m = re.match(r"^    signingProject: (\S+)", line)
            if m:
                projects["agent-platform"] = m.group(1)
    close()
    return projects


def verify_block(project):
    return (
        "  verify:\n"
        "    provider: cosign\n"
        "    matchOIDCIdentity:\n"
        "      - issuer: '^https://oidc\\.circleci\\.com$'\n"
        f"        subject: '^https://circleci\\.com/api/v2/projects/{project}/pipeline-definitions/([a-f0-9-]+|nil)$'"
    )


def assert_verified(text, projects, label):
    docs = sources(text)
    check(docs, f"{label}: renders OCIRepositories")
    for doc in docs:
        name = re.search(r"^  name: (\S+)", doc, re.M).group(1)
        chart = re.search(r"^  url: oci://\S+/([^/\s]+)$", doc, re.M).group(1)
        project = projects.get(chart)
        if not project:
            sys.exit(f"FAIL: {label}: OCIRepository {name} pulls chart {chart}, which no entry names")
        if doc.count("verify:") != 1 or verify_block(project) not in doc:
            sys.exit(f"FAIL: {label}: OCIRepository {name} ({chart}) lacks the verify block of project {project}:\n{doc}")
    print(f"ok: {label}: all {len(docs)} OCIRepositories verify their chart's signing project")


def strip_verify(text):
    return re.sub(r"\n  verify:\n(    .*\n|      .*\n)*?        subject: '[^']*'", "", text)


def main(chart):
    values = os.path.join(chart, "values.yaml")
    projects = signing_projects(values)
    bad = {c: p for c, p in projects.items() if not re.fullmatch(UUID, p)}
    check(not bad, f"every chart entry and gitops.self name a CircleCI project UUID ({len(projects)} charts; bad: {bad})")
    check("agent-platform" in projects and "agent-platform-connectivity" in projects,
          "the self-management source and the connectivity release have one")

    default = render(chart).stdout
    check(not any("verify:" in d for d in sources(default)), "off (the default), no OCIRepository carries verify")

    on = render(chart, *ON).stdout
    assert_verified(on, projects, "default values")
    check(any(re.search(r"^    app\.kubernetes\.io/component: self-management$", d, re.M) for d in sources(on)),
          "the self-management OCIRepository is among them")
    check(strip_verify(on) == default, "on, the render is the default render plus the verify blocks")

    # Every values file the chart ships, over ci/ci-values.yaml (the overlays
    # among them render only on it): the optional components, the slices, the
    # target knob and the customer BOM.
    base = os.path.join(chart, "ci", "ci-values.yaml")
    files = sorted(
        os.path.join(chart, d, f)
        for d in ("ci", "examples")
        for f in os.listdir(os.path.join(chart, d))
        if f.endswith(".yaml")
    )
    for path in files:
        assert_verified(render(chart, "-f", base, "-f", path, *ON).stdout, projects, os.path.relpath(path, chart))

    mirror = render(chart, *ON, "--set", "gitops.mirror.registry=mirror.fog.invalid:5000").stdout
    assert_verified(mirror, projects, "on the mirror")
    check(all("url: oci://mirror.fog.invalid:5000/" in d for d in sources(mirror)), "on the mirror, the sources pull from it")

    missing = render(chart, *ON, "--set", "components.muster.signingProject=", ok=False)
    check(missing.returncode != 0 and "components.muster.signingProject=\"\"" in missing.stderr,
          "on, an enabled component without a signing project fails naming its key")
    malformed = render(chart, *ON, "--set", "components.agentgateway.signingProject=giantswarm/agentgateway", ok=False)
    check(malformed.returncode != 0 and "components.agentgateway.signingProject=\"giantswarm/agentgateway\"" in malformed.stderr,
          "on, a signing project that is not a UUID fails naming its key")
    self_missing = render(chart, *ON, "--set", "gitops.self.signingProject=", ok=False)
    check(self_missing.returncode != 0 and "gitops.self.signingProject=\"\"" in self_missing.stderr,
          "on, the self-management source without a signing project fails naming its key")

    render(chart, *ON, "--set", "components.backstage.signingProject=")
    print("ok: on, a disabled component without a signing project renders")
    off = render(chart, "--set", "components.muster.signingProject=", "--set", "gitops.self.signingProject=").stdout
    check(not any("verify:" in d for d in sources(off)), "off, entries without a signing project render unverified")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: verify-source-signatures.py <chart dir>")
    main(sys.argv[1])
