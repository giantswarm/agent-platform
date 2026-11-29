"""Render the platform and its connectivity release for the organization engine checks."""

import json
import os
import subprocess

import yaml

META = "helm/agent-platform"
CONNECTIVITY = "helm/agent-platform-connectivity"
MAP = "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"
CI = ["-f", f"{META}/ci/ci-values.yaml", "--api-versions", MAP, "--set",
      "global.domain=example.com,kagent.fluxServiceAccountName=kagent-flux,llmRouting.enabled=true"]
ORGS = ["--set", "agentPlatformOrganizations.enabled=true"]
FLUX = ["--set", "agentPlatformOrganizations.fluxNamespace=flux-example,agentPlatformOrganizations.fluxSource.name=example"]
PRINCIPAL = {"organization": "example", "namespace": "agents-example", "clientId": "example-principal",
             "clientSecret": {"name": "example-principal"}}
PRINCIPALS = "muster.muster.oauth.server.organizationPrincipals"


def value(key, data):
    return ["--set-json", f"{key}={json.dumps(data)}"]


def render(chart, *flags, values=None, refused=None):
    cmd = [os.environ.get("HELM", "helm"), "template", "t", chart, "-n", "agent-platform", *flags]
    if values is not None:
        cmd += ["-f", "-"]
    result = subprocess.run(cmd, input=json.dumps(values), text=True, capture_output=True)
    if refused:
        assert result.returncode and refused in result.stderr, f"expected {refused!r}: {result.stderr}"
        return
    assert result.returncode == 0, result.stderr
    docs = yaml.load_all(result.stdout, Loader=getattr(yaml, "CSafeLoader", yaml.SafeLoader))
    return {(doc["kind"], doc["metadata"]["name"]): doc for doc in docs if doc}


def release(docs, name):
    return docs["HelmRelease", name]["spec"]


def connectivity(docs):
    values = release(docs, "agent-platform-connectivity")["values"]
    return render(CONNECTIVITY, "--api-versions", MAP, "--api-versions", "kyverno.io/v2/PolicyException",
                  values={**values, "global": {**values["global"], "identity": {
                      **values["global"]["identity"], "clientId": "example", "existingSecret": "example"}},
                      "ingress": {**values["ingress"], "parentRefs": [{"name": "example"}]}})
