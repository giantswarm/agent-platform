#!/usr/bin/env python3
"""Assert agent-platform-operator's names have one source, and the meta chart
and the connectivity chart agree on every name they share for the operator
(giantswarm/agent-platform#1278).

The two charts are separate Helm charts: neither can include the other's
templates, and only the meta chart hands values to the other. So:

One source. The meta chart installs the operator and makes its names in one
helper (agent-platform.organizations.operator): its ServiceAccount
(serviceAccountName, the operator chart's name), its pods' selector labels
(podLabels), with RustFS the Secret of RustFS's keys rendered for it
(snapshotSecret) and with the Crossplane AWS store its IRSA role
(awsRoleName, <store role>-operator). It tells the operator these names and
derives them onto the connectivity release (agentPlatformOrganizations.operator),
whose templates hold no copy:
- the operator chart at the floor of components.agent-platform-operator
  .versionRange names its ServiceAccount and its pods' selector label as the
  meta chart derives them (network: gsoci.azurecr.io);
- off, the connectivity release carries no agentPlatformOrganizations.operator;
  on, exactly the derivation (snapshotSecret only with RustFS, awsRoleName only
  with the AWS store);
- tests/fixtures/organizations-operator-values.yaml, which the tests that
  render the connectivity chart alone pass, equals the derivation;
- an own agentPlatformOrganizations.operator value fails the meta chart's
  render, naming it; a store role name with no room for -operator in IAM's 64
  characters fails it naming kagent.harness.snapshotStore.crossplane.aws.roleName
  (55 characters fit);
- the connectivity chart with the switch on and without the derived names fails
  its render naming the key, and its templates write none of the operator's
  names as a literal.

Cross-check. The other names the two charts share for the operator belong to
the objects of another chart (Substrate, kagent, the connectivity chart's own
platform objects) or to the operator's API (its labels): the meta chart tells
the operator them and the connectivity chart renders or matches them. For
each shape (both network-policy flavors, the Crossplane AWS store, RustFS,
the connectivity release in another namespace) the meta chart is rendered,
then the connectivity chart with the values that render hands it, and the two
must agree on:
- the operator's namespace: its release's targetNamespace is the connectivity
  release's; the erasure and everyone ClusterRoleBindings, the IRSA trust and
  the admission policies name system:serviceaccount:<that namespace>:<serviceAccountName>;
- its pods: the kagent release admits podLabels in that namespace, and the
  connectivity chart's operator network policies select podLabels;
- the RustFS Secret the operator reads (snapshots.credentials.existingSecret)
  renders in its namespace; the IRSA role its ServiceAccount names
  (eks.amazonaws.com/role-arn) is the IAM Role the connectivity chart renders;
- the workers' network policies it copies (networkPolicy.names) are policies
  the connectivity chart renders in the kagent namespace, of its flavor;
- the ServiceAccounts it binds to their readers (additionalRoleBindings: the
  credential providers' Secret readers and, with tool approval on in the CI
  shape, agent-manager's release reader) are the pairs the admission policy
  admits;
- the ClusterTrustBundles it trusts (erasure.substrate.caClusterTrustBundle)
  are the signer and label the connectivity chart's bootstrap publishes;
- the kagent controller's API port and ate-api-server's port it calls
  (erasure.*.target) are the ports its egress policy opens;
- the agent chart's OCIRepository name (the last segment of agentChart.ociUrl)
  is the one the admission policy admits; commit mode's source, path prefix
  and SOPS key Secret are the ones it holds the Kustomizations to; the Helm
  ServiceAccount (helmReleaseServiceAccount) is the one the HelmRelease lock
  names;
- the organization label kagent's authorizer selects namespaces by is the
  label the connectivity chart's policies select them by;
- the installation's "everyone" the operator binds in every public namespace
  (publicNamespace.everyone, giantswarm/giantswarm#39702) is, as RBAC
  identities, exactly the everyone of the admission policy its binding
  agent-platform:everyone must pass (agent-platform-organization-rolebinding-
  subjects), each identity once, a ServiceAccount resolved as admission
  resolves it (no namespace: the public namespace's), and in the shape the
  operator parses (a namespace on every ServiceAccount, on no User or Group).
  One more shape gives tenants.platform.users an OIDC group, ServiceAccounts
  with and without a namespace, a Group with a namespace and duplicates, and
  the operator chart at its floor renders --everyone-subjects with exactly the
  forwarded list;
- the platform public namespace the operator keeps (platformPublicNamespace,
  giantswarm/giantswarm#39702) is the Namespace the connectivity chart makes,
  with no organization label, and the namespace its operator scope, its
  ServiceAccount exception and the workers' policy pair name; the
  ServiceAccount that exception admits there is the one the platform
  WorkerPool's workers run as, and the Harnesses the operator copies are the
  ones the kagent release renders (both read from the kagent chart at the
  floor of components.kagent.versionRange, rendered with the forwarded values;
  network: gsoci.azurecr.io); the operator chart at its floor renders the
  three flags of the forwarded values.
Each check reads the one object that must match (the named policy, rule or
CEL variable), never a string anywhere in the render. Teeth: on a copy of the
kubernetes shape's connectivity render, a changed ate-api-server egress port,
ingress namespace, swapped Secret-reader roles, a renamed workers' policy,
other operator pod labels, another commit-mode source and another everyone
each fail it.

The platform public namespace's gate: nothing is forwarded below the first
operator release that takes it (0.7.0-rc.2: a pin at 0.7.0-rc.1 forwards the
everyone and no platformPublicNamespace); an own value that differs fails the
render, one equal to the derived renders.

The everyone's gate: nothing is forwarded below the first operator release
that takes the key (gazelle's own pin `>=0.6.0 <0.7.0`: the 0.6 chart's
closed schema refuses it) nor with an empty tenants.platform.users (the
operator's default, no binding); a pin at that release forwards it; an own
agent-platform-operator.publicNamespace.everyone that differs fails the render,
an empty list's included, and one equal to the derived list renders. With the
organizations off no operator release renders at all
(verify-organization-namespaces).

Needs PyYAML. HELM selects the binary. Network: gsoci.azurecr.io (the operator
chart).

Usage: verify-operator-names.py META_CHART CONNECTIVITY_CHART
"""

import copy
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import floors  # noqa: E402

_spec = importlib.util.spec_from_file_location("components_charts", os.path.join(HERE, "verify-components-charts.py"))
cc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cc)

HELM = os.environ.get("HELM", "helm")
FIXTURE = os.path.join(HERE, "fixtures", "organizations-operator-values.yaml")
RELEASE_NS = "agent-platform"
MAP_API = ["--api-versions", "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy"]
ON = ["--set", "agentPlatformOrganizations.enabled=true", "--set", "agentPlatformOrganizations.fluxNamespace=flux-giantswarm",
      "--set", "agentPlatformOrganizations.fluxSource.name=giantswarm-config"]
RUSTFS = ["--set", "substrate.rustfs.enabled=true", "--set", "substrate.rustfs.accessKey=proof-access",
          "--set", "substrate.rustfs.secretKey=proof-secret"]
RBAC = "rbac.authorization.k8s.io"
# An installation's "everyone" of every kind the operator binds: an OIDC group
# (forwarded like system:authenticated, Q68), a ServiceAccount without a
# namespace (the kagent namespace's) and one with, a Group written with a
# namespace (RBAC ignores it; the operator refuses one), and duplicates of the
# same RBAC identities (the Group without its apiGroup, the ServiceAccount as
# its User name), which appear once.
USERS = [{"apiGroup": RBAC, "kind": "Group", "name": "customer:everyone"},
         {"kind": "ServiceAccount", "name": "portal"},
         {"kind": "ServiceAccount", "name": "bot", "namespace": "automation"},
         {"apiGroup": RBAC, "kind": "Group", "name": "customer:staff", "namespace": "kagent"},
         {"kind": "Group", "name": "customer:everyone"},
         {"apiGroup": RBAC, "kind": "User", "name": "system:serviceaccount:kagent:portal"}]
EVERYONE = ["--set-json", f"tenants.platform.users={json.dumps(USERS)}"]
# The release whose chart and binary take publicNamespace.everyone.
EVERYONE_FLOOR = "0.7.0-rc.1"
# The release whose chart and binary take platformPublicNamespace.
PUBLIC_FLOOR = "0.7.0-rc.2"
# Two further Harnesses beside the platform's (kagent.harnesses), and a
# worker count of its own: what the operator copies into public-agents.
HARNESSES = ["--set-json", 'kagent.harnesses=[{"name":"claude","runtime":"claude","snapshotLocation":"s3://ci-agent-snapshots/claude"},'
             '{"name":"codex","runtime":"codex","snapshotLocation":"s3://ci-agent-snapshots/codex"}]',
             "--set", "platformPublicNamespace.workers.replicas=2"]


def grants(bindings):
    """The operator's additionalRoleBindings, {clusterRoleName, subjects}, as one
    {clusterRole, serviceAccount} grant per ServiceAccount subject."""
    return [{"clusterRole": b["clusterRoleName"], "serviceAccount": {"name": s["name"], "namespace": s["namespace"]}}
            for b in bindings for s in b["subjects"] if s["kind"] == "ServiceAccount"]


def fail(msg):
    sys.exit(f"FAIL: {msg}")


def ok(msg):
    print(f"ok: {msg}")


def expect(cond, what):
    if not cond:
        fail(what)
    ok(what)


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def docs(r, what):
    if r.returncode != 0:
        fail(f"{what}: the render failed:\n{r.stderr}")
    return [d for d in yaml.safe_load_all(r.stdout) if isinstance(d, dict)]


def find(objs, kind, name):
    return next((d for d in objs if d.get("kind") == kind and d["metadata"]["name"] == name), None)


def release(objs, name):
    hr = find(objs, "HelmRelease", name)
    return hr["spec"] if hr else None


def meta(chart, *extra):
    return run([HELM, "template", "t", chart, "-n", RELEASE_NS, "-f", f"{chart}/ci/ci-values.yaml",
                "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "llmRouting.enabled=true",
                "--set", "global.domain=ci.example.com", *MAP_API, *extra])


def aws_store(conn):
    """The Crossplane AWS store of the connectivity chart's ci/test-substrate-store-aws-values.yaml (its bucket, no role name)."""
    aws = yaml.safe_load(open(f"{conn}/ci/test-substrate-store-aws-values.yaml"))["kagent"]["harness"]["snapshotStore"]["crossplane"]
    return ["--set", "kagent.harness.snapshotLocation=", "--set", "kagent.harness.snapshotStore.crossplane.enabled=true",
            "--set", "kagent.harness.snapshotStore.crossplane.provider=aws", "--set", "kagent.harness.snapshotStore.crossplane.providerConfigRef=ci",
            "--set", "kagent.harness.snapshotStore.crossplane.region=eu-west-1",
            "--set", f"kagent.harness.snapshotStore.crossplane.aws.bucketName={aws['aws']['bucketName']}",
            "--set-string", "kagent.harness.snapshotStore.crossplane.aws.accountId=123456789012",
            "--set", "kagent.harness.snapshotStore.crossplane.aws.oidcProvider=irsa.ci.example.com"]


def connectivity_of(conn, objs, what):
    """The connectivity chart, rendered with the values the meta render hands its release."""
    hr = release(objs, "agent-platform-connectivity")
    with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
        yaml.safe_dump(hr["values"], f)
    try:
        # The meta chart's CI shape leaves the edge and the platform client to
        # the installation; the connectivity chart refuses to render without them.
        return docs(run([HELM, "template", "agent-platform-connectivity", conn, "-n", hr["targetNamespace"],
                         "-f", f"{conn}/ci/ci-values.yaml", "-f", f.name,
                         "--set", "global.identity.clientId=ci", "--set", "global.identity.existingSecret=ci",
                         "--set", "gatewayApi.gateway.create=true", "--set", "gatewayApi.gateway.tls.secretName=ci",
                         "--api-versions", "kyverno.io/v2/PolicyException", *MAP_API]), f"connectivity ({what})")
    finally:
        os.unlink(f.name)


def operator_artifact(meta_chart):
    component = cc.roster(meta_chart)["agent-platform-operator"]
    url = f"{component['repository']}/{component['chart']}"
    return url, cc.floor_chart("agent-platform-operator", url, component["versionRange"])


def operator_chart(meta_chart):
    """The operator chart's ServiceAccount name and pod selector labels."""
    url, floor = operator_artifact(meta_chart)
    objs = docs(run([HELM, "template", "operator", url, "--version", floor, "-n", RELEASE_NS]),
                f"the operator chart {floor}")
    dep = next(d for d in objs if d.get("kind") == "Deployment")
    sa = next(d for d in objs if d.get("kind") == "ServiceAccount")
    return floor, sa["metadata"]["name"], dep["spec"]["template"]["spec"]["serviceAccountName"], dep["spec"]["selector"]["matchLabels"], dep["spec"]["template"]["metadata"]["labels"]


def operator_args(meta_chart, values):
    """The operator container's args with the values forwarded by the meta chart."""
    url, floor = operator_artifact(meta_chart)
    with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
        yaml.safe_dump(values, f)
    try:
        objs = docs(run([HELM, "template", "operator", url, "--version", floor, "-n", RELEASE_NS, "-f", f.name]),
                    f"the operator chart {floor} with the forwarded values")
    finally:
        os.unlink(f.name)
    dep = next(d for d in objs if d.get("kind") == "Deployment")
    return floor, dep["spec"]["template"]["spec"]["containers"][0]["args"]


def identity(subject, namespace):
    """A RoleBinding subject in `namespace` as the RBAC identity agent-platform-organization-rolebinding-subjects compares (its `subjects`)."""
    if subject["kind"] == "ServiceAccount":
        return f"User/system:serviceaccount:{subject.get('namespace') or namespace}:{subject['name']}"
    return f"{subject['kind']}/{subject['name']}"


def derived(objs):
    return (release(objs, "agent-platform-connectivity")["values"].get("agentPlatformOrganizations") or {}).get("operator")


# ---- one source ---------------------------------------------------------------

def check_source(chart, conn):
    off = docs(meta(chart), "meta, off")
    expect(derived(off) is None, "off, the connectivity release carries no agentPlatformOrganizations.operator")

    on = docs(meta(chart, *ON), "meta, on")
    d = derived(on)
    name = yaml.safe_load(open(os.path.join(chart, "values.yaml")))["components"]["agent-platform-operator"]["chart"]
    expect(d == {"serviceAccountName": name, "podLabels": {"app.kubernetes.io/name": name}},
           f"on, the connectivity release carries the operator's ServiceAccount and pod labels, from its chart's name {name} ({d})")
    rustfs = derived(docs(meta(chart, *ON, *RUSTFS), "meta, RustFS"))
    aws = derived(docs(meta(chart, *ON, *aws_store(conn)), "meta, AWS store"))
    expect(rustfs.get("snapshotSecret") and "awsRoleName" not in rustfs, f"with RustFS, snapshotSecret and no awsRoleName ({rustfs})")
    expect(aws.get("awsRoleName") and "snapshotSecret" not in aws, f"with the AWS store, awsRoleName and no snapshotSecret ({aws})")

    fixture = yaml.safe_load(open(FIXTURE))["agentPlatformOrganizations"]["operator"]
    want = {**d, "snapshotSecret": rustfs["snapshotSecret"], "awsRoleName": aws["awsRoleName"]}
    expect(fixture == want, f"{os.path.relpath(FIXTURE)} equals the meta chart's derivation ({want})")

    floor, sa, dep_sa, selector, pod_labels = operator_chart(chart)
    expect(sa == dep_sa == d["serviceAccountName"],
           f"the operator chart {floor} runs as the ServiceAccount the meta chart derives ({sa})")
    expect(selector == {**selector, **d["podLabels"]} and pod_labels == {**pod_labels, **d["podLabels"]},
           f"the operator chart {floor} selects and labels its pods with the derived podLabels ({selector})")

    for key, value in (("serviceAccountName", "mine"), ("podLabels.team", "a")):
        r = meta(chart, *ON, "--set", f"agentPlatformOrganizations.operator.{key}={value}")
        expect(r.returncode != 0 and f"agentPlatformOrganizations.operator.{key.split('.')[0]} is set" in r.stderr,
               f"an own agentPlatformOrganizations.operator.{key} fails the render, naming it")
    r = meta(chart, *ON, *aws_store(conn), "--set", f"kagent.harness.snapshotStore.crossplane.aws.roleName={'r' * 56}")
    expect(r.returncode != 0 and "kagent.harness.snapshotStore.crossplane.aws.roleName" in r.stderr,
           "a store role name with no room for -operator in IAM's 64 characters fails the render, naming the key")
    long = derived(docs(meta(chart, *ON, *aws_store(conn), "--set", f"kagent.harness.snapshotStore.crossplane.aws.roleName={'r' * 55}"), "meta, 55"))
    expect(long["awsRoleName"] == "r" * 55 + "-operator", "a store role name of 55 characters gives <name>-operator")

    base = [HELM, "template", "t", conn, "-n", RELEASE_NS, "-f", f"{conn}/ci/test-substrate-values.yaml",
            "-f", f"{conn}/ci/test-llm-routing-values.yaml", "--set", "agentPlatformOrganizations.enabled=true",
            "--set", "kagent.fluxServiceAccountName=kagent-flux", "--set", "global.domain=ci.example.com", *MAP_API]
    r = run(base)
    expect(r.returncode != 0 and "agentPlatformOrganizations.operator.serviceAccountName is required" in r.stderr,
           "the connectivity chart with the switch on and without the derived names fails, naming the key")
    r = run([*base, "--set", "agentPlatformOrganizations.operator.serviceAccountName=x"])
    expect(r.returncode != 0 and "agentPlatformOrganizations.operator.podLabels is required" in r.stderr,
           "the connectivity chart without the derived pod labels fails, naming the key")
    r = run([*base, "-f", FIXTURE, "-f", f"{conn}/ci/test-substrate-store-aws-values.yaml", "--set", "kagent.harness.snapshotLocation=",
             "--set", "agentPlatformOrganizations.operator.awsRoleName="])
    expect(r.returncode != 0 and "agentPlatformOrganizations.operator.awsRoleName is required" in r.stderr,
           "the connectivity chart with the AWS store and without the derived role fails, naming the key")

    literals = ['"agent-platform-operator"', "name: agent-platform-operator", "substrate-rustfs-operator", '"%s-operator"']
    found = []
    for root, _, files in os.walk(os.path.join(conn, "templates")):
        for f in files:
            text = open(os.path.join(root, f)).read()
            found += [f"{os.path.relpath(os.path.join(root, f), conn)}: {lit}" for lit in literals if lit in text]
    expect(not found, f"the connectivity chart's templates write none of the operator's names ({found})")


# ---- cross-check --------------------------------------------------------------

def policies(objs, namespace):
    return {d["metadata"]["name"] for d in objs
            if d["kind"] in ("NetworkPolicy", "CiliumNetworkPolicy") and d["metadata"].get("namespace") == namespace}


def check_shape(chart, conn, what, extra):
    m = docs(meta(chart, *ON, *extra), f"meta ({what})")
    c = connectivity_of(conn, m, what)
    results = agreement(m, c)
    for good, msg in results:
        expect(good, f"{what}: {msg}")
    return m, c


def flat(obj):
    """An object as YAML on one line, one space between words: the CEL of folded scalars compares as written."""
    return " ".join(yaml.safe_dump(obj, width=1 << 20).split())


def peers(rule, key, flavor):
    """The (namespace, labels) peers and the ports of a network-policy rule, in either flavor."""
    out = set()
    if flavor == "cilium":
        for e in rule.get(f"{key}Endpoints", []):
            labels = dict(e["matchLabels"])
            out.add((labels.pop("io.kubernetes.pod.namespace", None), frozenset(labels.items())))
        ports = {str(p["port"]) for tp in rule.get("toPorts", []) for p in tp.get("ports", [])}
    else:
        for e in rule.get(key, []):
            ns = (e.get("namespaceSelector") or {}).get("matchLabels", {}).get("kubernetes.io/metadata.name")
            if "podSelector" in e:
                out.add((ns, frozenset(e["podSelector"].get("matchLabels", {}).items())))
        ports = {str(p["port"]) for p in rule.get("ports", [])}
    return out, ports


def target(url):
    """grpc(s)://<service>.<namespace>.svc:<port> -> (namespace, port)."""
    host, port = re.match(r"^\w+://([^/:]+):(\d+)$", url).groups()
    return host.split(".")[1], port


def agreement(m, c):
    """(holds, what) for every name the meta render tells the operator and the connectivity render must match."""
    out = []
    op = release(m, "agent-platform-operator")
    ov = op["values"]
    names = derived(m)
    ns = op["targetNamespace"]
    out.append((ns == release(m, "agent-platform-connectivity")["targetNamespace"],
                f"the operator installs into the connectivity release's namespace ({ns})"))
    user = f"system:serviceaccount:{ns}:{names['serviceAccountName']}"
    for binding, what in (("agent-platform:organization-erasure", "the erasure binding"),
                          ("agent-platform:organization-everyone", "the binding of its bind on agent-platform:platform-user")):
        b = find(c, "ClusterRoleBinding", binding)
        out.append((bool(b) and b["subjects"] == [{"kind": "ServiceAccount", "name": names["serviceAccountName"], "namespace": ns}],
                    f"{what} names the operator's ServiceAccount in its namespace"))
    vaps = {d["metadata"]["name"]: d for d in c if d["kind"] == "ValidatingAdmissionPolicy"}
    for name in ("agent-platform-organization-operator-scope", "agent-platform-organization-operator-objects",
                 "agent-platform-organization-labels", "agent-platform-organization-copies",
                 "agent-platform-organization-namespace-names", "agent-platform-organization-target-namespaces",
                 "agent-platform-organization-operator-organizations",
                 "agent-platform-organization-rolebinding-subjects"):
        out.append((name in vaps and f"'{user}'" in flat(vaps[name]), f"{name} names the operator as {user}"))

    peer = {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": ns}}, "podSelector": {"matchLabels": names["podLabels"]}}
    out.append((peer in release(m, "agent-platform-connectivity")["values"]["kagent"]["controller"]["networkPolicy"]["from"],
                "the connectivity release admits the operator's pods to kagent by podLabels in its namespace"))
    flavor = ov["networkPolicy"]["flavor"] or "kubernetes"
    kind = "CiliumNetworkPolicy" if flavor == "cilium" else "NetworkPolicy"
    egress = find(c, kind, "agent-platform-connectivity-operator-egress")
    selector = (egress or {}).get("spec", {}).get("endpointSelector" if flavor == "cilium" else "podSelector", {}).get("matchLabels")
    out.append((bool(egress) and egress["metadata"]["namespace"] == ns and selector == names["podLabels"],
                "the connectivity chart's operator egress policy selects podLabels in its namespace"))
    operator = (ns, frozenset(names["podLabels"].items()))
    for call, policy, whom in ((ov["erasure"]["kagent"]["target"], "operator-to-kagent-controller", "the kagent controller"),
                               (ov["erasure"]["substrate"]["target"], "operator-to-ate-api", "ate-api-server")):
        callee_ns, port = target(call)
        ingress = find(c, kind, f"agent-platform-connectivity-{policy}")
        callee = None
        admitted = False
        if ingress and ingress["metadata"]["namespace"] == callee_ns:
            callee = (callee_ns, frozenset(ingress["spec"]["endpointSelector" if flavor == "cilium" else "podSelector"]["matchLabels"].items()))
            for rule in ingress["spec"].get("ingress", []):
                p, ports = peers(rule, "from", flavor)
                admitted |= operator in p and ports == {port}
        out.append((admitted, f"{whom}'s ingress in {callee_ns} admits the operator's pods on {port}, where it calls ({call})"))
        opened = any(callee in p and port in ports for p, ports in (peers(r, "to", flavor) for r in (egress or {}).get("spec", {}).get("egress", [])))
        out.append((callee is not None and opened, f"the operator's egress opens {whom} in {callee_ns} on {port}, where it calls"))

    kagent_ns = ov["platformNamespace"]
    copied = ov["networkPolicy"]["names"]
    out.append((bool(copied) and not set(copied) - policies(c, kagent_ns),
                f"the workers' policies the operator copies ({copied}) render in {kagent_ns}"))

    bindings = next((v["expression"] for v in vaps.get("agent-platform-organization-operator-objects", {}).get("spec", {}).get("variables", [])
                    if v["name"] == "bindings"), "")
    admitted = {sa: re.findall(r"'([^']+)'", roles) for sa, roles in re.findall(r"'([^']+)':\s*\[([^\]]*)\]", bindings)}
    for b in grants(ov.get("additionalRoleBindings") or []):
        pair = f"{b['serviceAccount']['namespace']}/{b['serviceAccount']['name']}"
        out.append((b["clusterRole"] in admitted.get(pair, []), f"the admission policy admits the operator's binding {pair} -> {b['clusterRole']}"))

    ctb = ov["erasure"]["substrate"]["caClusterTrustBundle"]
    script = "\n".join(a for d in c if d["kind"] == "Job" and "substrate-bootstrap" in d["metadata"]["name"]
                       for ct in d["spec"]["template"]["spec"]["containers"] for a in ct.get("command", []) + ct.get("args", []))
    labels = "".join(f'"{k}": "{v}"' for k, v in ctb["matchLabels"].items())
    out.append((f" {ctb['signerName']}\n" in script + "\n" and f"labels: {{{labels}}}" in script,
                f"the bootstrap publishes ClusterTrustBundles of {ctb['signerName']} labelled {ctb['matchLabels']}, the ones the operator trusts"))

    helmreleases = flat(vaps.get("agent-platform-organization-helmreleases", {}))
    source = ov["agentChart"]["ociUrl"].rsplit("/", 1)[1]
    out.append((f"variables.chartRef.name == '{source}'" in helmreleases, f"the HelmRelease policy admits the agent chart's OCIRepository {source}"))
    helm_sa = ov["helmReleaseServiceAccount"]
    out.append((f"variables.spec.serviceAccountName == '{helm_sa}'" in helmreleases, f"the HelmRelease policy names the Helm ServiceAccount {helm_sa}"))
    cm = ov.get("commitMode")
    if cm:
        objects = flat(vaps.get("agent-platform-organization-operator-objects", {}))
        prefix = cm["path"].split("{name}")[0]
        for cel, which in ((f"object.spec.sourceRef.kind == '{cm['sourceRef']['kind']}'", "source kind"),
                           (f"object.spec.sourceRef.name == '{cm['sourceRef']['name']}'", "source name"),
                           (f"object.spec.path == '{prefix}' +", "path prefix"),
                           (f"object.spec.decryption.secretRef.name == '{cm['decryptionSecret']}'", "SOPS key Secret")):
            out.append((cel in objects, f"the admission policy holds the operator's Kustomizations to its {which} ({cel})"))

    # The installation's "everyone" the operator binds by agent-platform:everyone
    # in a public namespace, which admission admits with exactly these identities.
    rbs = vaps.get("agent-platform-organization-rolebinding-subjects", {}).get("spec", {}).get("variables", [])
    want = next((json.loads(v["expression"]) for v in rbs if v["name"] == "everyone"), None)
    forwarded = (ov.get("publicNamespace") or {}).get("everyone") or []
    got = [identity(s, "public-agents-ci") for s in forwarded]
    out.append((want is not None and len(got) == len(set(got)) and set(got) == set(want),
                f"the everyone the operator binds in a public namespace ({got}) is, each identity once, the everyone admission admits ({want})"))
    out.append((all(bool(s.get("namespace")) == (s["kind"] == "ServiceAccount") for s in forwarded),
                f"every ServiceAccount of the operator's everyone names its namespace, no User or Group one ({forwarded})"))

    label = (((release(m, "agent-platform-connectivity")["values"].get("kagent") or {}).get("controller") or {}).get("extensionsConfig") or {})["namespaceSelector"]
    # The platform public namespace the operator keeps: the connectivity
    # chart's Namespace, unlabelled, named by the policies that admit the
    # operator and hold the workers there.
    public = (ov.get("platformPublicNamespace") or {}).get("name")
    if public:
        namespace = find(c, "Namespace", public)
        out.append((bool(namespace) and label not in (namespace["metadata"].get("labels") or {}),
                    f"the platform public namespace the operator keeps ({public}) is a Namespace the connectivity chart makes, without the label {label}"))
        out.append((f"request.namespace == '{public}'" in flat(vaps.get("agent-platform-organization-operator-scope", {})),
                    f"agent-platform-organization-operator-scope admits the operator's copies in {public}"))
        objects = vaps.get("agent-platform-organization-operator-objects", {}).get("spec", {}).get("variables", [])
        account = next((v["expression"] for v in objects if v["name"] == "platformPublicServiceAccount"), "")
        out.append((f"'namespace': '{public}'" in account, f"agent-platform-organization-operator-objects admits a ServiceAccount in {public} ({account})"))
        for policy in ("workers", "workerpool-copy"):
            selector = vaps.get(f"agent-platform-{public}-{policy}", {}).get("spec", {}).get("matchConstraints", {}).get("namespaceSelector")
            out.append((selector == {"matchLabels": {"kubernetes.io/metadata.name": public}},
                        f"agent-platform-{public}-{policy} holds {public} by its name ({selector})"))
    held = vaps.get("agent-platform-organization-copies", {}).get("spec", {}).get("matchConstraints", {}).get("namespaceSelector", {})
    out.append(({"key": label, "operator": "Exists"} in held.get("matchExpressions", []),
                f"the connectivity chart selects organization namespaces by {label}, kagent's authorizer's label"))

    if names.get("snapshotSecret"):
        secret = (ov.get("snapshots", {}).get("credentials") or {}).get("existingSecret")
        s = find(c, "Secret", secret)
        out.append((secret == names["snapshotSecret"] and bool(s) and s["metadata"]["namespace"] == ns,
                    f"the RustFS Secret the operator reads ({secret}) renders in its namespace"))
    if names.get("awsRoleName"):
        arn = ov.get("serviceAccount", {}).get("annotations", {}).get("eks.amazonaws.com/role-arn") or ""
        role = find(c, "Role", names["awsRoleName"])
        out.append((arn.endswith(f":role/{names['awsRoleName']}") and bool(role) and role["apiVersion"].startswith("iam.aws"),
                    f"the IRSA role the operator's ServiceAccount names ({arn}) is the IAM Role the connectivity chart renders"))
        out.append((bool(role) and f'"{user}"' in role["spec"]["forProvider"]["assumeRolePolicy"], "the IAM role trusts the operator's ServiceAccount"))
    return out


def check_teeth(m, c):
    """Each disagreement, made on a copy of the kubernetes shape's connectivity render, fails the cross-check."""
    def mutated(edit):
        objs = copy.deepcopy(c)
        edit(objs)
        return [msg for good, msg in agreement(m, objs) if not good]

    def ate_egress_port(objs):
        for r in find(objs, "NetworkPolicy", "agent-platform-connectivity-operator-egress")["spec"]["egress"]:
            if any(p.get("podSelector", {}).get("matchLabels") == {"app": "ate-api-server"} for p in r.get("to", [])):
                r["ports"] = [{"port": 8443, "protocol": "TCP"}]

    def ate_ingress_namespace(objs):
        find(objs, "NetworkPolicy", "agent-platform-connectivity-operator-to-ate-api")["metadata"]["namespace"] = "ate-x"

    def swapped_bindings(objs):
        for v in find(objs, "ValidatingAdmissionPolicy", "agent-platform-organization-operator-objects")["spec"]["variables"]:
            if v["name"] == "bindings":
                roles = re.findall(r":\s*\[([^\]]*)\]", v["expression"])
                v["expression"] = re.sub(r":\s*\[([^\]]*)\]", lambda mt, it=iter(reversed(roles)): f": [{next(it)}]", v["expression"])

    def renamed_worker_policy(objs):
        next(d for d in objs if d["kind"] == "NetworkPolicy" and d["metadata"]["name"] == "substrate-workers-egress")["metadata"]["name"] = "workers-egress"

    def other_pod_labels(objs):
        find(objs, "NetworkPolicy", "agent-platform-connectivity-operator-egress")["spec"]["podSelector"]["matchLabels"] = {"app": "operator"}

    def other_source(objs):
        for v in find(objs, "ValidatingAdmissionPolicy", "agent-platform-organization-operator-objects")["spec"]["validations"]:
            v["expression"] = v["expression"].replace("'giantswarm-config'", "'other'")

    def other_public_namespace(objs):
        for d in objs:
            if d["kind"] == "Namespace" and d["metadata"]["name"] == "public-agents":
                d["metadata"]["name"] = "shared-agents"

    def other_everyone(objs):
        for v in find(objs, "ValidatingAdmissionPolicy", "agent-platform-organization-rolebinding-subjects")["spec"]["variables"]:
            if v["name"] == "everyone":
                v["expression"] = json.dumps(json.loads(v["expression"]) + ["Group/customer:other"])

    for what, edit in (("ate-api-server's egress port", ate_egress_port), ("ate-api-server's ingress namespace", ate_ingress_namespace),
                       ("the bindings' ClusterRoles swapped", swapped_bindings), ("a worker policy renamed", renamed_worker_policy),
                       ("the operator egress policy's pod labels", other_pod_labels), ("commit mode's source", other_source),
                       ("the everyone admission admits", other_everyone),
                       ("the platform public namespace the connectivity chart makes", other_public_namespace)):
        failed = mutated(edit)
        expect(failed, f"teeth: {what} changed in the connectivity render fails the cross-check ({failed[:1]})")


# ---- the everyone -------------------------------------------------------------

def check_everyone(chart, conn):
    """tenants.platform.users of every kind, forwarded as the operator's publicNamespace.everyone; and its gate."""
    m, c = check_shape(chart, conn, "an everyone of every kind", EVERYONE)
    values = release(m, "agent-platform-operator")["values"]
    want = [{"apiGroup": RBAC, "kind": "Group", "name": "customer:everyone"},
            {"kind": "ServiceAccount", "name": "portal", "namespace": "kagent"},
            {"kind": "ServiceAccount", "name": "bot", "namespace": "automation"},
            {"apiGroup": RBAC, "kind": "Group", "name": "customer:staff"}]
    expect(values.get("publicNamespace") == {"everyone": want},
           f"every subject of tenants.platform.users is forwarded with its kind, name and apiGroup, a ServiceAccount without a namespace in kagent, "
           f"no namespace on a Group, each RBAC identity once ({values.get('publicNamespace')})")
    bare = copy.deepcopy(m)
    del release(bare, "agent-platform-operator")["values"]["publicNamespace"]["everyone"][1]["namespace"]
    failed = [msg for good, msg in agreement(bare, c) if not good]
    expect(failed, f"teeth: a ServiceAccount forwarded without its namespace (admission reads the public namespace's) fails the cross-check ({failed[:1]})")
    floor, args = operator_args(chart, values)
    flag = [json.loads(a.split("=", 1)[1]) for a in args if a.startswith("--everyone-subjects=")]
    expect(flag == [want], f"the operator chart {floor} takes the forwarded everyone and runs with --everyone-subjects of exactly it ({flag})")

    def everyone(*extra):
        return release(docs(meta(chart, *ON, *extra), f"meta {' '.join(extra)}"), "agent-platform-operator")["values"].get("publicNamespace")

    authenticated = [{"apiGroup": RBAC, "kind": "Group", "name": "system:authenticated"}]
    expect(everyone("--set", "components.agent-platform-operator.versionRange=>=0.6.0 <0.7.0") is None,
           "gazelle's own pin >=0.6.0 <0.7.0: no publicNamespace forwarded (the 0.6 chart's closed schema refuses it)")
    expect(everyone("--set", f"components.agent-platform-operator.versionRange={EVERYONE_FLOOR}") == {"everyone": authenticated},
           f"a pin at {EVERYONE_FLOOR}, the first release that takes it, forwards the everyone")
    viewers = ["--set-json", 'musterMcpServerViewers=[{"kind":"Group","name":"customer:everyone"}]']
    expect(everyone("--set-json", "tenants.platform.users=[]", *viewers) is None,
           "an empty tenants.platform.users forwards nothing (the operator's default: no flag, no binding)")
    other = json.dumps([{"kind": "Group", "name": "customer:other"}], separators=(",", ":"))  # as the render prints it
    for what, extra, error in (
            ("an own everyone that differs", ["--set-json", f"agent-platform-operator.publicNamespace.everyone={other}"],
             f"agent-platform-operator.publicNamespace.everyone ({other}) differs from what the chart derives"),
            ("an own everyone beside an empty tenants.platform.users",
             ["--set-json", "tenants.platform.users=[]", *viewers, "--set-json", f"agent-platform-operator.publicNamespace.everyone={other}"],
             f"agent-platform-operator.publicNamespace.everyone ({other}) differs from what the chart derives ([])")):
        r = meta(chart, *ON, *extra)
        expect(r.returncode != 0 and error in r.stderr, f"{what} fails the render, naming the key ({r.stderr.strip()[-300:]})")
    r = meta(chart, *ON, "--set-json", f"agent-platform-operator.publicNamespace.everyone={json.dumps(authenticated)}")
    expect(r.returncode == 0, f"an own everyone equal to tenants.platform.users renders ({r.stderr.strip()[-300:]})")


# ---- the platform public namespace ----------------------------------------------

def kagent_chart(meta_chart, values):
    """The kagent chart at the floor of its range, rendered with the values the meta render forwards."""
    c = yaml.safe_load(open(os.path.join(meta_chart, "values.yaml")))["components"]["kagent"]
    floor = floors.floor("kagent", meta_chart)
    with tempfile.NamedTemporaryFile("w", suffix=".yaml", delete=False) as f:
        yaml.safe_dump(values, f)
    try:
        return floor, docs(run([HELM, "template", "kagent", f"{c['repository']}/{c['chart']}", "--version", floor, "-n", "kagent", "-f", f.name]),
                           f"the kagent chart {floor} with the forwarded values")
    finally:
        os.unlink(f.name)


def check_public_namespace(chart, conn):
    """platformPublicNamespace, forwarded to the operator from its floor: the
    namespace, every Harness the kagent release renders and the worker count;
    the kagent chart and the operator chart take it as forwarded; its gate."""
    for what, extra, want_harnesses in (("the platform public namespace", HARNESSES, ["kagent", "claude", "codex"]),
                                        ("the platform public namespace without the platform Harness",
                                         [*HARNESSES, "--set", "kagent.harness.create=false"], ["claude", "codex"])):
        m, c = check_shape(chart, conn, what, extra)
        values = release(m, "agent-platform-operator")["values"]
        want = {"name": "public-agents", "harnesses": want_harnesses, "workers": {"replicas": 2}}
        expect(values.get("platformPublicNamespace") == want,
               f"{what}: the operator keeps public-agents with the Harnesses the kagent release renders and platformPublicNamespace.workers.replicas "
               f"({values.get('platformPublicNamespace')})")
        floor, rendered = kagent_chart(chart, release(m, "kagent")["values"])
        harnesses = sorted(d["metadata"]["name"] for d in rendered if d.get("kind") == "Harness")
        expect(harnesses == sorted(want_harnesses), f"{what}: the kagent chart {floor} renders exactly the Harnesses the operator copies ({harnesses})")
        pools = [d for d in rendered if d.get("kind") == "WorkerPool"]
        objects = next(d for d in c if d["kind"] == "ValidatingAdmissionPolicy" and d["metadata"]["name"] == "agent-platform-organization-operator-objects")
        account = next(v["expression"] for v in objects["spec"]["variables"] if v["name"] == "platformPublicServiceAccount")
        worker_sa = pools[0]["spec"]["template"]["serviceAccountName"] if len(pools) == 1 else None
        expect(f"'name': '{worker_sa}'" in account,
               f"{what}: the ServiceAccount the operator may write in public-agents ({account}) is the one the kagent chart {floor} runs the workers as ({worker_sa})")
        floor, args = operator_args(chart, values)
        flags = [a for a in args if a.startswith("--platform-public-namespace")]
        expect(flags == ["--platform-public-namespace=public-agents", f"--platform-public-namespace-harnesses={','.join(want_harnesses)}",
                         "--platform-public-namespace-workers=2"],
               f"{what}: the operator chart {floor} takes the forwarded values and runs with their three flags ({flags})")

    def public(*extra):
        return release(docs(meta(chart, *ON, *extra), f"meta {' '.join(extra)}"), "agent-platform-operator")["values"]

    expect("platformPublicNamespace" not in public("--set", "components.agent-platform-operator.versionRange=>=0.6.0 <0.7.0"),
           "gazelle's own pin >=0.6.0 <0.7.0: no platformPublicNamespace forwarded (the 0.6 chart's closed schema refuses it)")
    at_everyone = public("--set", f"components.agent-platform-operator.versionRange={EVERYONE_FLOOR}")
    expect("platformPublicNamespace" not in at_everyone and "publicNamespace" in at_everyone,
           f"a pin at {EVERYONE_FLOOR}: the everyone is forwarded, no platformPublicNamespace (that chart's schema refuses it)")
    expect(public("--set", f"components.agent-platform-operator.versionRange={PUBLIC_FLOOR}").get("platformPublicNamespace", {}).get("name") == "public-agents",
           f"a pin at {PUBLIC_FLOOR}, the first release that takes it, forwards platformPublicNamespace")
    r = meta(chart, *ON, "--set", "agent-platform-operator.platformPublicNamespace.workers.replicas=7")
    expect(r.returncode != 0 and "agent-platform-operator.platformPublicNamespace.workers.replicas (7) differs from what the chart derives (4)" in r.stderr,
           f"an own platformPublicNamespace that differs fails the render, naming the key ({r.stderr.strip()[-300:]})")
    r = meta(chart, *ON, "--set", "agent-platform-operator.platformPublicNamespace.name=public-agents")
    expect(r.returncode == 0, f"an own platformPublicNamespace equal to the derived one renders ({r.stderr.strip()[-300:]})")


def main():
    chart, conn = sys.argv[1:3]
    check_source(chart, conn)
    first = None
    for what, extra in (("kubernetes", []),
                        ("cilium", ["--set", "networkPolicy.flavor=cilium"]),
                        ("AWS store", aws_store(conn)),
                        ("RustFS", RUSTFS),
                        ("connectivity in apo", ["--set", "components.agent-platform-connectivity.targetNamespace=apo"])):
        shape = check_shape(chart, conn, what, extra)
        first = first or shape
    check_teeth(*first)
    check_everyone(chart, conn)
    check_public_namespace(chart, conn)


if __name__ == "__main__":
    main()
