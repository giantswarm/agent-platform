#!/usr/bin/env python3
"""Render connectivity and the model-manager policies owned by its component chart."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


LIBRARY_VERSION = "0.4.0"
POLICY_TEMPLATE = '''{{- if not .Values.gitops }}{{ $_ := set .Values "gitops" dict }}{{ end }}
{{- $native := include "agent-platform.modelManager.networkPolicyValues" . | fromJson }}
{{- $values := mergeOverwrite (deepCopy (index .Values "model-manager" | default dict)) $native }}
{{- $_ := set $values "global" .Values.global }}
{{- $release := deepCopy .Release }}
{{- $_ := set $release "Name" "model-manager" }}
{{- $context := dict "Values" $values "Release" $release "Chart" .Chart "Capabilities" .Capabilities "Template" .Template "Files" .Files }}
{{ include "helm-mcp-lib.networkPolicy" $context }}
---
{{ include "helm-mcp-lib.ciliumNetworkPolicy" $context }}
'''


def run(command, **kwargs):
    result = subprocess.run(command, **kwargs)
    if result.returncode or "template" not in command:
        return result
    position = command.index("template")
    chart = Path(command[position + 2])
    if chart.name != "agent-platform-connectivity":
        return result
    meta = chart.with_name("agent-platform")
    scratch = Path(os.environ.get("TMPDIR", str(Path.home() / ".cache/tmp")))
    scratch.mkdir(parents=True, exist_ok=True)
    library_cache = scratch / f"model-manager-policy-library-{LIBRARY_VERSION}"
    library_cache.mkdir(exist_ok=True)
    archive = library_cache / f"helm-mcp-lib-{LIBRARY_VERSION}.tgz"
    with (library_cache / ".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not archive.exists():
            pulled = subprocess.run([command[0], "pull", "oci://gsoci.azurecr.io/charts/giantswarm/helm-mcp-lib",
                                     "--version", LIBRARY_VERSION, "--destination", str(library_cache)],
                                    capture_output=True, text=True, check=False)
            if pulled.returncode:
                return pulled
    with tempfile.TemporaryDirectory(prefix="model-manager-policy-", dir=scratch) as directory:
        fixture = Path(directory)
        (fixture / "templates").mkdir()
        (fixture / "charts").mkdir()
        (fixture / "Chart.yaml").write_text(json.dumps({"apiVersion": "v2", "name": "model-manager", "version": "0.1.0"}))
        shutil.copyfile(chart / "values.yaml", fixture / "values.yaml")
        for name in ("_helpers.tpl", "_model-manager-networking.tpl"):
            shutil.copyfile(meta / "templates" / name, fixture / "templates" / name)
        shutil.copyfile(archive, fixture / "charts" / archive.name)
        (fixture / "templates/policy.yaml").write_text(POLICY_TEMPLATE)
        policy_command = list(command)
        policy_command[position + 2] = str(fixture)
        policy = subprocess.run(policy_command, **kwargs)
        if policy.returncode:
            return policy
        result.stdout += "\n---\n" + policy.stdout
        return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--helm", default=os.environ.get("HELM", "helm"))
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args()
    result = run([arguments.helm, *arguments.command], capture_output=True, text=True, check=False)
    print(result.stdout, end="")
    print(result.stderr, end="", file=sys.stderr)
    return result.returncode


if __name__ == "__main__":
    raise SystemExit(main())
