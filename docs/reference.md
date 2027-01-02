# Operator reference

How the Agent Platform charts are installed, configured and operated. New here? Start with the [README](../README.md) and the [installation guide](install.md). Every value is documented in [`values.yaml`](../helm/agent-platform/values.yaml); this page explains the ones that need more than a comment.

## How the chart works

To install, follow [docs/install.md](install.md). It covers cluster shapes, prerequisites, the identity provider and the `global.*` inputs.

`agent-platform` is an app-of-apps chart. For each enabled `components.<name>` entry it renders a Flux `OCIRepository` and a `HelmRelease`. `agent-platform-connectivity` is one of those entries: it holds the wiring (routes, gateway, network policies, kagent catalog, Postgres). Agents are separate releases of the [`agent` chart](https://github.com/giantswarm/agent).

- **Versions are ranges.** `components.<name>.versionRange` is re-resolved on every reconcile, so components roll forward without a chart release. For a customer bill-of-materials, pin exact versions: [`examples/customer-bom.yaml`](../helm/agent-platform/examples/customer-bom.yaml).
- **Connectivity matches the chart.** `agent-platform-connectivity` is released from the same tag (`releasedWithChart: true`), so its version is this chart's version.
- **CRDs come with their components.** A consumer `dependsOn` the component that owns the CRDs it uses. A dependency on a disabled component is dropped. See [CRD lifecycle](#crd-lifecycle).
- **Values.** Each component reads its own values block, named by `components.<name>.valuesFrom`.

### Dev channel

Every branch push publishes both charts as `X.Y.Z-r<branch-hash>t<YYYYMMDDHHMMSS>h<sha7>`. Component repositories, the kagent line included, publish dev builds in the same shape. To follow a branch:

- Set `components.<name>.semverFilter` to `^.*-r<branch-hash>t[0-9]{14}h[0-9a-f]{7}$`. Combine it with a range that admits prereleases, such as `>=3.0.0-0 <4.0.0-0`.
- Set `gitops.self.semverFilter` to do the same for the chart's own source.
- Get `<branch-hash>` from `gitsemver branch-hash <branch>`.
- Or pin the exact dev tag as `versionRange`, with no filter.

By default there is no filter and no prerelease.

### Enabling and disabling components

`components.<name>.enabled` is the only switch. The connectivity release receives the same roster, so its wiring always matches what is installed.

| Component | Key | Default |
|---|---|---|
| muster | `components.muster.enabled` | `true` |
| dicebear (avatars) | `components.dicebear.enabled` | `true` |
| agentgateway controller | `components.agentgateway.enabled` | `true` |
| Valkey | `components.valkey.enabled` | `true` |
| model-manager | `components.model-manager.enabled` | `true` |
| bundled Flux engine (feature switch) | `components.flux.enabled` | `true` |
| MCP server CRs | `components.agent-platform-mcps.enabled` | `false` |
| kagent | `components.kagent.enabled` | `false` |
| kagent CRDs, Agent Substrate and its CRDs, the Google access-token credential provider | `components.kagent-crds.enabled`, `components.substrate.enabled`, `components.substrate-crds.enabled`, `components.google-access-token-credential-provider.enabled` | follow `components.kagent` |
| klaus-gateway | `components.klaus-gateway.enabled` | `false` |
| agent-sandbox | `components.agent-sandbox.enabled` | `false` |
| agent-manager | `components.agent-manager.enabled` | `false` |
| skill-manager | `components.skill-manager.enabled` | follows `components.agent-manager` |
| vm-manager | `components.vm-manager.enabled` | `false` |
| cluster-manager | `components.cluster-manager.enabled` | `false` |
| workspace-manager | `workspaces.enabled` (`components.workspace-manager` follows it) | `false` |
| toolchain-manager | `components.toolchain-manager.enabled` | `false` |
| connector-manager | `components.connector-manager.enabled` | `false` |
| Backstage | `components.backstage.enabled` | `false` |
| mcp-kubernetes | `components.mcp-kubernetes.enabled` | `false` |
| CloudNativePG operator | `components.cloudnative-pg.enabled` | `false` |
| LLMInferenceService CRDs | `components.kserve-llmisvc-crd.enabled` | `false` |
| LLMInferenceService controller | `components.kserve-llmisvc-resources.enabled` | `false` |
| Well-known LLMInferenceServiceConfigs | `components.kserve-runtime-configs.enabled` | `false` |
| Model serving (feature switch) | `components.modelServing.enabled` | `false` |
| NVIDIA GPU operator | `components.gpu-operator.enabled` | `false` |
| Gateway API CRDs | `components.gateway-api-crds.enabled` | `false` |

Notes on the table:

- `agent-platform-connectivity` has no switch and is always installed.
- `flux` and `modelServing` have no chart. `flux` controls the `flux-engine` subchart. `modelServing` controls the serving objects that connectivity renders.
- If kagent is on, you cannot set the kagent CRDs or Substrate to `false`. The render fails.
- **Timeouts and remediation.** Every component release reconciles on `gitops.interval` and retries a failed install or upgrade `gitops.retries` times, rolling back between attempts. `components.<name>.timeout` sets the release's `spec.timeout` (helm-controller's default is 5m). `components.<name>.upgradeRemediation` overrides `spec.upgrade.remediation` key by key. `components.<name>.upgradeStrategy` sets `spec.upgrade.strategy` (helm-controller v1.4 or later). With `name: RetryOnFailure`, a failed upgrade is attempted again every `retryInterval` and never rolled back, and no `spec.upgrade.remediation` is rendered. The `substrate` release sets `timeout: 15m`, because rolling atelet across 20+ nodes takes longer than 5m. It also sets `RetryOnFailure` every 5m: Flux's rollback remediation stalls a release for good when Helm's history holds no deployed revision to return to, and then everything that depends on Substrate stalls with it until someone forces a reconcile ([#1367](https://github.com/giantswarm/agent-platform/issues/1367)). Set `components.substrate.upgradeStrategy: null` to put it back on rollback remediation with `gitops.retries`.

## Prerequisites

The per-shape details are in [install.md](install.md#2-prerequisites).

- **Kubernetes ≥ 1.36.** The charts do not check the version; an older cluster fails at apply time. kagent also needs the `ClusterTrustBundle`, `ClusterTrustBundleProjection` and `PodCertificateRequest` feature gates. See [Agent Substrate](#agent-substrate).
- **Gateway API v1 CRDs.** Install them, or set `components.gateway-api-crds.enabled: true`.
- **Flux is optional.** The chart brings its own engine. On a cluster that already runs Flux, set `components.flux.enabled: false`.
- **Kyverno and Cilium are optional.** `kyvernoPolicies.enabled` and `networkPolicy.flavor` default to `auto` and follow what the cluster serves. See [Cluster shape](#cluster-shape-auto).
- **Cilium with kube-proxy replacement.** With kagent on, set `socketLB.hostNamespaceOnly: true`.
- **cert-manager.** Needed only for `components.kserve-llmisvc-resources`.

## Installing

Run `helm install --wait` on a cluster without Flux. The result is a running platform. The command and example values are in [install.md §4](install.md#4-install).

### The engine

With `components.flux.enabled: true`, the `flux-engine` subchart installs the following:

- The Flux Operator.
- One `FluxInstance` named `flux` (Flux `2.x`, running source-controller and helm-controller, with `cluster.multitenant: true`).
- The tenant ServiceAccount `agent-platform-flux`, bound to `cluster-admin`. Platform releases run as this account.

The operator keeps Flux current within `2.x`. A pre-install/pre-upgrade hook re-applies the operator's CRDs on every upgrade. Engine settings go under `flux-engine:`, for example a mirror for `instance.distribution.registry`. A default install needs no settings. See the [flux-engine README](../helm/agent-platform/charts/flux-engine/README.md).

### Self-management

When the engine is on, the chart also manages itself. `gitops.self.enabled: auto` follows `components.flux.enabled`.

- **What it renders.** The release renders its own `OCIRepository` and `HelmRelease`, which follow `<gitops.self.repository>/agent-platform`.
- **Version range.** By default the range is `>=<installed> <next major>.0.0`. Override it with `gitops.self.versionRange`.
- **Update timing.** New patch and minor versions apply within `gitops.self.interval` (`10m`). Your values carry over.
- **First adoption.** At install time the self `HelmRelease` is created suspended. A `<release>-self-resume` Job resumes it once the install is `deployed`. Because of this, `helm template` output shows `suspend: true`.

**The Helm CLI is for day 0 only.** After the install, a `ValidatingAdmissionPolicy` (`<release>-self-managed-<namespace>`) refuses `helm upgrade` and `helm rollback`. The refusal happens before Helm writes a revision, and the error message says what to do instead. For `helm uninstall`, first suspend self-management as described in [Uninstalling](#uninstalling).

**On day 2, change values through the Secret.** Secret `agent-platform-values` (key `values.yaml`) holds the release's user-supplied values. Rewrite it with your complete values file. A partial file resets everything it leaves out to the chart defaults.

```bash
kubectl -n agent-platform create secret generic agent-platform-values \
  --from-file=values.yaml=values.yaml --dry-run=client -o yaml \
  | kubectl apply --server-side --force-conflicts -f -
```

To move to the next major version, set `gitops.self.versionRange` (for example `">=4.0.0 <5.0.0"`) in that file.

**Escape hatch: hand the release back to the Helm CLI.**

First suspend and drain the self HelmRelease using the maintenance preparation in [Uninstalling](#uninstalling). A CLI upgrade must not overlap an active controller reconciliation.

```bash
kubectl annotate namespace agent-platform agent-platform.giantswarm.io/helm-cli=allow
helm upgrade agent-platform oci://gsoci.azurecr.io/charts/giantswarm/agent-platform \
  --namespace agent-platform -f values.yaml --set gitops.self.enabled=false --force-conflicts --wait
```

Keep `gitops.self.enabled: false` in your values file afterwards. Otherwise the next upgrade puts the release back under self-management.

**Traps.**

- **Failed install.** If an install fails, the self `HelmRelease` stays suspended. Either `helm uninstall --wait` and reinstall, or write the Secret yourself and patch the `HelmRelease` with `spec.suspend: false`.
- **Rollback.** Never run `helm rollback` on a self-managed release.
- **Testing unreleased charts.** Set `gitops.self.enabled: false`. Otherwise the published chart replaces the one under test.

### Clusters that run Flux

On a cluster that already runs Flux (every Giant Swarm management cluster), set `components.flux.enabled: false` and install the chart through that Flux. No engine object, engine hook or tenant identity is rendered, and self-management is off.

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata: { name: agent-platform, namespace: flux-giantswarm }
spec:
  interval: 1h
  url: oci://gsoci.azurecr.io/charts/giantswarm/agent-platform
  layerSelector: { mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip, operation: copy }
  ref: { semver: ">=1.0.0" }   # pin a tag for a customer release
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata: { name: agent-platform, namespace: flux-giantswarm }
spec:
  interval: 10m
  timeout: 12m          # the 5m default is too short for a first install with kagent
  chartRef: { kind: OCIRepository, name: agent-platform }
  install: { createNamespace: true }
  values:
    components: { flux: { enabled: false } }
    gitops:
      namespace: flux-giantswarm       # exempt from the tenancy policy
      targetNamespace: agent-platform
  valuesFrom: [{ kind: Secret, name: agent-platform-values }]
```

The render refuses these cases:

- `components.flux.enabled: true` on a cluster where it finds a foreign helm-controller or `FluxInstance`. The error is `this cluster runs Flux; set components.flux.enabled=false or install the chart through it`.
- `gitops.namespace` combined with the bundled engine.
- Switching the engine off on an installation that runs it. Uninstall instead.

On upgrade, helm-controller applies `crds/` before the guard runs. Set `upgrade.crds: Skip` to avoid that.

**Uninstalling through that Flux.**

1. Delete the agents' `HelmRelease`s first, while the kagent controller still runs.
2. Delete the chart's `HelmRelease`. The component releases are then removed concurrently.

The CRD charts keep their CRDs, so this order is safe. What survives is the same as in [Uninstalling](#uninstalling).

### Uninstalling

For a self-managed release, suspend its HelmRelease **before** invoking Helm. Flux suspension prevents new reconciliations but does not cancel one already running. Wait for any `Reconciling=True` condition to clear and the Helm release to leave a pending state. The pre-delete hook alone is too late: Helm marks the release `uninstalling` before running hooks, and Flux can recover that state by starting an upgrade. See the upstream [suspension API](https://fluxcd.io/flux/components/helm/api/v2/).

Set `cluster_context` to the intended Kubernetes context. For a healthy self-managed release:

```bash
set -euo pipefail
kubectl --context "$cluster_context" -n agent-platform delete job agent-platform-self-resume --ignore-not-found --wait=true
kubectl --context "$cluster_context" -n agent-platform patch helmrelease agent-platform --type=merge -p '{"spec":{"suspend":true}}'
kubectl --context "$cluster_context" -n agent-platform wait helmrelease/agent-platform --for=condition=Ready --timeout=5m
helm --kube-context "$cluster_context" status agent-platform --namespace agent-platform
```

Confirm that the Helm release is `deployed`, no `Reconciling=True` condition remains, and `spec.suspend` is still `true`. A failed install may be `failed` instead; resolve an active reconciliation before proceeding. Remove any resumer created by that reconciliation, then uninstall:

```bash
kubectl --context "$cluster_context" -n agent-platform delete job agent-platform-self-resume --ignore-not-found --wait=true
helm --kube-context "$cluster_context" uninstall agent-platform --namespace agent-platform --wait --timeout 5m
```

With self-management disabled, only the Helm uninstall command is needed. On a cluster running its own Flux, use [Uninstalling through that Flux](#clusters-that-run-flux).

Hook Jobs tear the platform down in order, using `gitops.hooks.image` (`gsoci.azurecr.io/giantswarm/kubectl`) and `gitops.hooks.helmImage` (`gsoci.azurecr.io/giantswarm/alpine-k8s`):

1. Suspend and delete the self `HelmRelease`.
2. Delete the platform `HelmRelease`s in reverse dependency order.
3. Delete the `FluxInstance`, then the operator. The operator removes Flux and its CRDs, so every `HelmRelease` in the cluster goes too, agents included.

**What stays behind:**

- the kagent namespace, with the agents' `AgentTemplate`s and `RemoteMCPServer`s
- the `api.kagent.dev` and `ate.dev` CRDs
- Substrate's `ate-system` and `podcertificate-controller-system` namespaces and the two `podcert.ate.dev` `ClusterTrustBundle`s
- the four `fluxcd.controlplane.io` CRDs

A reinstall reuses all of these. For a clean slate, run `kubectl delete namespace ate-system podcertificate-controller-system` and delete those two bundles. To keep your agents running, do not uninstall.

**Recovery.**

- **Failed pre-delete hook.** The release is left untouched. Retry `helm uninstall`.
- **After `--no-hooks`.** The engine keeps running. Delete the `FluxInstance`, then the operator's `Deployment`, `ServiceAccount` and `ClusterRoleBinding` (`agent-platform-flux-operator`).

**Model serving teardown.** While `kserve-llmisvc-resources` and `kserve-runtime-configs` are on, a `<release>-serving-teardown` hook removes the llm-d controller, then the `LLMInferenceServiceConfig`s. It runs on uninstall and when the slice is switched off. You cannot turn `kserve-runtime-configs` off while `kserve-llmisvc-resources` stays on. With `gitops.target.kubeConfig`, no hook renders: tear the slice down in the target cluster in that same order.

### Helm versions

Helm 4 is required for `helm install --wait` to wait on the component `HelmRelease`s. Helm 3 returns before they are Ready. CI renders with Helm 3.17.3. Installing through a cluster's own Flux (helm-controller 1.5 or later) is verified on every release.

## Configuration

These are the main non-component settings. Component switches are in [Enabling and disabling components](#enabling-and-disabling-components). The full list is in the [chart README](../helm/agent-platform/README.md#values) and [`values.schema.json`](../helm/agent-platform/values.schema.json).

| Key | Default | Purpose |
|---|---|---|
| `global.domain` | `""` | Base domain. The public hostnames (`muster.`, `kagent.`, `agentgateway.`) derive from it. |
| `global.identity.{issuerUrl,clientId,existingSecret}` | `""` | The platform's one OIDC provider. See [install.md §2](install.md#the-identity-provider). |
| `global.gatewayApi.parentRefs` | `[]` | The public Gateway that routes attach to by default. |
| `global.registry` | `gsoci.azurecr.io` | Container image registry. |
| `ingress.mode` | `agentgateway-muster` | Deprecated and inert: the name of the one request topology, agentgateway in front of muster, and the only value the schema accepts. Drop it from installation values. See [Ingress topology](#ingress-topology). |
| `ingress.parentRefs` / `ingress.hostnames` | `[]` | Overrides for muster's route. Empty means `global.gatewayApi.parentRefs` (or the chart-owned edge) and `muster.<global.domain>`. |
| `ingress.backendTrafficPolicy.enabled` | `false` | Route-scoped `BackendTrafficPolicy` (keeps `WWW-Authenticate`, sets `requestTimeout: 0s`). |
| `gateway.name` / `gateway.gatewayClassName` | `agentgateway` | Name and class of the data-plane `Gateway`. |
| `gateway.listeners` | `[{name: http, port: 8080, protocol: HTTP}]` | Data-plane listeners. |
| `gateway.parameters.serviceType` | `ClusterIP` | Data-plane Service type. |
| `networkPolicy.enabled` | `true` | Master switch for network policies. The substrate chart's own stay on; with the switch off, only agent-platform-operator's way in to the pods they isolate still renders. |
| `networkPolicy.flavor` | `auto` | `cilium` where `cilium.io/v2` is served, otherwise `kubernetes`. muster and Valkey follow. |
| `networkPolicy.envoyGateway.proxyNamespace` | `envoy-gateway-system` | The namespace where the network policies look for a front Gateway's Envoy proxy pods (by the owning-Gateway labels). Change it when Envoy Gateway runs in another namespace; set it empty when Envoy Gateway runs in its `GatewayNamespace` mode, which puts each proxy in its Gateway's own namespace. The mcp-* server charts admit the proxies through their own `ciliumNetworkPolicy.ingress.gatewayPeers`: set the same namespace there ([MCP backend network policy](mcp-backend-network-policy.md)). |
| `networkPolicy.identityProvider.inClusterPeers` | derived | Cilium flavour: the in-cluster pods the services that validate the login's tokens reach the identity provider at, each a namespace, optional `matchLabels` and `ports`. Unset, the proxy pods of the public Gateway muster's route attaches to on 443 and 10443, and, for an issuer host `<service>.<namespace>.svc`, that namespace on the URL's port. A list replaces them; `[]` renders no in-cluster leg. A wrong peer cuts the login: OIDC discovery times out and the managers stop at start. |
| `kyvernoPolicies.enabled` | `auto` | Renders the Kyverno objects where `kyverno.io/v1` is served. |
| `kyvernoPolicyExceptions.cel.enabled` | `auto` | Follows `kyvernoPolicies.enabled`. Left at `auto` there, renders the `policies.kyverno.io/v1` PolicyExceptions where `policies.kyverno.io/v1/PolicyException` is served. |
| `global.observability.metrics.serviceMonitor.enabled` | `auto` | Renders monitors where `monitoring.coreos.com/v1` is served. See [Observability](#observability). |
| `agentManager.route.enabled` | `false` | Exposes agent-manager's REST API at `https://agentgateway.<domain>/agent-manager`. |
| `agentManager.route.timeouts` | `request: 100s` | Gateway API rule timeouts of both agent-manager routes, in place of `ingress.httpRoute.timeouts`. The request bound is above agent-manager's limit on a credential save (90 s) and below the portal backend's wait (120 s). Override it by key (`request`, `backendRequest`) on the meta chart. |
| `kagent.controllerRoute.enabled` | `false` | Exposes the kagent controller's gRPC API as a `GRPCRoute` on the data plane. The route requires a JWT (`Strict`, on by default). See [Authentication](authentication.md#5-the-kagent-controller-route). |
| `dicebear.route.enabled` | `auto` | The avatar route. Renders where `gateway.envoyproxy.io/v1alpha1` is served. When it renders, `dicebear.route.parentRefs` and `dicebear.route.hostnames` (for example `avatars.<domain>`) are required. |
| `muster.muster.oauth.server.enabled` | `true` | OAuth protection on the muster API. Storage defaults to the bundled Valkey (`valkey:6379`). |
| `muster.muster.oauth.server.resourceIdentifier` | `baseUrl` + `/mcp` | The resource muster names in its protected resource metadata (RFC 9728) and binds tokens to. Set it only when clients reach muster's MCP endpoint at another URL. Changing it ends existing sign-ins: refresh answers `invalid_grant` and people sign in again. |
| `agent-platform-mcps.mcpServers` | `[]` | MCP servers rendered as `MCPServer` / `AgentgatewayBackend` CRs. |
| `extraObjects` | `[]` | Extra manifests, rendered through `tpl`. |
| `gitops.hooks.image` / `gitops.hooks.helmImage` | `gsoci.azurecr.io/giantswarm/kubectl` / `alpine-k8s` | Images for the hook Jobs. |

## Components

### Model manager and agent manager

Each one is a component release. `components.model-manager` is on by default and `components.agent-manager` is off. The chart values go in the `model-manager:` / `agent-manager:` blocks and are forwarded verbatim. The connectivity chart renders the wiring from the `modelManager:` / `agentManager:` blocks:

- `route.*`: an optional path-prefixed `HTTPRoute` on the agentgateway data plane, with an optional JWT policy.
- `networkPolicy.*`: network policies in both flavours.
- Render guards that fail the install, with a message, when an input is missing.

**[model-manager](https://github.com/giantswarm/model-manager)** manages model inventory, downloads, serving, and deletion. It can also register a served model as an Agent Platform model.

- `model-manager.backend` selects the driver: `ollama`, `lemonade`, `lmstudio` or `kserve`. Each driver except `kserve` needs its `model-manager.<backend>.endpoint`, as reached from pods.
- `kserve` needs the `serving.kserve.io` API on the cluster. The render fails without it unless `modelManager.kserve.requireApi: false`.
- Backends can also be registered at runtime (the `add_serving_backend` tool in model-manager 2.1, the portal, or cluster-manager). List their destinations in `modelManager.networkPolicy.registeredBackends`, one `{cidr, port}` or (cilium only) `{fqdn, port}` per backend. Otherwise the egress policy blocks them.
- ModelConfigs land in `model-manager.kagent.namespace`, which must be the kagent component's namespace. Without kagent, the meta chart sets `model-manager.kagent.disableWiring: true` by itself.

**[agent-manager](https://github.com/giantswarm/agent-manager)** is the agent write surface. It writes each agent as a Flux `HelmRelease` of the [agent chart](https://github.com/giantswarm/agent) and validates the values against the chart's schema first.

- It needs the kagent component and Flux's helm and source controllers.
- The HelmReleases it writes run as the `kagent-flux` tenant identity (`kagent.fluxServiceAccountName`, see [Tenant identity](#tenant-identity)).
- It refuses to update or delete an agent owned by a GitOps Kustomization unless forced.

Both services register with muster through their own `MCPServer` CR, so their tools appear as `x_model-manager_*` / `x_agent-manager_*`. Both **act as the user**:

- muster forwards the user's id_token.
- The service presents that token to the Kubernetes API.
- The user's RBAC decides Kubernetes writes. model-manager's ServiceAccount retains namespace-scoped ConfigMap reads for backend discovery; organization isolation is tracked in giantswarm/giantswarm#39787.

The OAuth issuer, client, secret and base URL come from the block, else from `global.identity` / `global.domain`. Anything still unset is filled from muster's OAuth server block (`muster.muster.oauth.server.dex.*`, `.existingSecret`). The render fails if anything is still missing. Both use mcp-oauth's values layout, so the meta chart fills `oauth.authorizationServer.upstream.issuer`, `.upstream.client.id`, `.upstream.client.secretKeyRef` and `oauth.authorizationServer.issuer` (agent-manager's is its route's URL, `https://<agentManager.route.hostname, else agentgateway.<global.domain>><pathPrefix>`). agent-manager still accepts the deprecated `oauth.dex.*`, `oauth.existingSecret` and `oauth.baseURL`. model-manager 2.0 accepts the shared chart OAuth keys only. Their egress also reaches the issuer and key set hosts of their `oauth.resourceServer.trustedIssuers`. With muster on, model-manager's Cilium egress also reaches muster's host (`muster.muster.oauth.server.baseUrl`), where it fetches muster's Client ID Metadata Document when a person signs in. Further egress destinations go in `modelManager.networkPolicy.egress` / `agentManager.networkPolicy.egress`.

model-manager renders its policy through helm-mcp-lib. The meta chart converts `modelManager.networkPolicy` inputs into native `model-manager.networkPolicy` or `model-manager.ciliumNetworkPolicy` rules. Connectivity retains its policies during the ownership transition so existing pods stay isolated if the component upgrade is delayed. Policies are additive: native overrides cannot revoke the retained grants, including cluster-wide metrics access, until cleanup after rollout proof (giantswarm/giantswarm#39788).

During the transition to resource-bound MCP access tokens, `components.<name>.dexIDTokenCompatibility.enabled: true` lets the manager accept Dex ID tokens with Muster's login client ID as an audience. The resource server checks the token against the issuer and allowed audiences regardless of how the token reaches it. `acceptKubernetesAudiences: true` also accepts Dex ID tokens carrying the installation's Kubernetes audiences. MCP requires access tokens issued for the MCP server, so remove both settings once its callers use those tokens. Both are on for model-manager, whose chart trusts no issuer of its own accord from 2.1.0. They have no effect while `model-manager.oauth.resourceServer.requireResourceAccessTokens` is `true`.

A manager's explicit `oauth.resourceServer.trustedIssuers` takes precedence. When a component's `valuesFromRefs` can set its sign-in (a reference without `targetPath`, or one under `oauth`, `global` or `muster`), configure the trust list and compatibility setting in the referenced values, which Flux resolves after the platform chart renders.

With a dedicated OpenID Provider client, `model-manager.oauth.resourceServer.requireResourceAccessTokens` serves Model Manager's authorization server at `https://model-manager.<global.domain>`. Muster signs in there for a Model Manager access token. Register a confidential Dex client named `model-manager` with redirect URI `<issuer>/oauth/callback`. Set `model-manager.oauth.authorizationServer.openIDProvider.client.id` to the registered ID and its `secretKeyRef` to the Secret name and key. Add the client to the trusted peers of the Dex clients in `global.identity.kubernetes.audiences` so Model Manager can authenticate to Kubernetes as the caller.

`make verify-managers` covers the wiring and the guards.

### Default agent and skills

The default agent is `default-agent` in the platform namespace (the kagent namespace, the platform public namespace `public-agents` after the change-over, below), shown as `defaultAgent.displayName` ("General Assistant" by default) with `defaultAgent.description`, labelled `agent-platform.giantswarm.io/default: "true"`. It does one-off tasks with the person's connectors (`preset:full`), points to or helps create specialist agents, and serves every portal role. Its prompt is in [`agents/default-agent/values.yaml`](../agents/default-agent/values.yaml) and its skills are in [`skills/`](../skills).

| Value | Default | Effect |
|---|---|---|
| `components.default-agent.enabled` | `true` | Deploys the agent while kagent, muster and agent-manager are on. The portal's meta-agent features use it. |
| `klausGateway.a2a.defaultAgent` | `""` | The agent Slack's agent picker preselects. Empty: the default agent (`<platform namespace>/default-agent`) while it is on. |
| `default.model.name` | `""` | Name of the platform ModelConfig in the platform agent namespace. The General Assistant uses this name unless it has an explicit override. |
| `models` | `{}` | Platform ModelConfigs installed with kagent, keyed by resource name. Provide a provider, model identifier and any existing credential reference. A bundled model whose name matches `default.model.name` carries the platform default annotation. Change Helm-owned models through these values. |
| `egressPolicies` | `{}` | Platform EgressPolicies installed with kagent in the kagent namespace, keyed by resource name; each value is kagent's EgressPolicy spec, which an Agent names in `spec.egressPolicyRefs`. The chart derives `chatgpt` while the [ChatGPT login](chatgpt-login.md) is on, and one per `workspace-manager.providers` instance with sign-in, named after it ([the forge EgressPolicies](cli-environment.md#the-forge-egresspolicies)). An entry replaces the derived one of its name, and `false` removes it. |
| `default.agent.modelName` | `""` | ModelConfig name override for the General Assistant. Organization agents use their own model selection. |
| `defaultAgent.modelConfig` | `""` | Deprecated alias for `default.agent.modelName`. If neither override nor the platform model name is set, agent-manager can fill the assistant's empty reference from the namespace default. |
| `components.default-agent.labels` | `managed-by`, `default` | Labels on its HelmRelease and Agent. Entries add to `managed-by` and `default` on the Agent, never drop them. |
| `backstage.metaAgents.<role>` | unset | The agent behind a portal role, as `<installation>/<namespace>/<name>`. Roles: `generalInformation`, `agentManagement`, `workflowManagement`, `platformOperations`, `skillEvaluation`, `skillCreation`. Unset roles use the default agent while it is on. |
| `skillManager.sources` | `[giantswarm/agent-skills]` | Skill sources for the skill-manager and the portal, as URLs or `{url, ref, path, readOnly}`. |
| `skills.platformSource.enabled` | `true` | Lists the platform's `skills/` first, read-only, at the release tag (a dev build: its commit). Set `false` where GitHub is unreachable. |
| `skills.platformSource.ref` | `""` | A full commit id of this repository, e.g. a skills branch's head. Pins the platform source and the default agent's skills to it. |
| `agent-manager.skills.repositories`, `backstage.skillsRepositories` | `[]` | Deprecated. When set, replaces `skillManager.sources` for that consumer. From `agent-platform.backstage.skillManagerFloor` on, with the skill-manager on, the portal reads its skills from the skill-manager and a `backstage.skillsRepositories` fails the render. |

- A release pins the skills to the tag's commit. A branch build deploys the agent without skills.
- The portal gets the platform source and object entries from `agent-platform.backstage.skillSourcesFloor` in `_helpers.tpl`. Below it, URLs only.

### Skill manager

**[skill-manager](https://github.com/giantswarm/skill-manager)** owns the skill sources. It lists their skills and pins a skill to a commit as the person: MCP through muster (`x_skill-manager_*`), REST for agent-manager.

- `components.skill-manager` follows `components.agent-manager`. `enabled: false` leaves it out. `dependsOn: [muster]`. Nothing waits for it: agent-manager and the default agent install while it fails.
- Its `sources` are derived: the platform source, then `skillManager.sources`. An own `skill-manager.sources` fails the render.
- Its OAuth is on helm-mcp-lib's layout. muster signs in at skill-manager's own authorization server, `https://skill-manager.<global.domain>`, and files the grant under the person. People sign in there at Dex as skill-manager's own client: client ID `skill-manager`, redirect URI `<issuer>/oauth/callback`, secret in the Secret `skill-manager-dex-client` (key `dex-client-secret`). The installation registers that client at Dex and creates the Secret. The Dex issuer comes from `skill-manager.oauth`, else `global.identity`, else muster's login; an own issuer that differs from `global.identity` fails the render, because the platform has one login.
- agent-manager and the portal forward the person's ID token of muster's client. The chart derives the trusted issuer that accepts it (`oauth.resourceServer.trustedIssuers`): the Dex issuer, its `/keys`, muster's client as the audience, and the Dex host in `allowPrivateIPJWKSHosts` for a private installation. An own list replaces it.
- The connectivity chart serves the authorization server's host: the data plane's route to skill-manager's Service, and on an installation with an edge Gateway, the edge's route to the data plane (`skillManager.route`, derived). Both HTTPRoute names start with the connectivity release name so they can coexist with the route owned by skill-manager 0.5 during an upgrade. If the Service is in a separate namespace, a ReferenceGrant there authorizes access to that Service from HTTPRoutes in the connectivity namespace.
- Its egress to that login is the managers' (Cilium): its MCP backend entry carries the issuer (`networkPolicy.mcpBackends.skill-manager.identityProvider`), and the connectivity chart allows its pods the issuer's host by name on 443 and the `cluster` entity on 443 and 10443, the path to a Dex behind an in-cluster Gateway on a private installation.
- GitHub access goes in `skill-manager.github`: `app.secretName`, a read-only GitHub App, or `tokenSecret.name`, a static token (deprecated). Empty reads public repositories anonymously. With `github.oauth.tokenExchange` a private repository is read with the person's grant of skill-manager's GitHub App, fetched from muster's broker for that call.
- GitLab instances go in `skill-manager.gitHosts`: `name`, `type: gitlab`, `url`, `caSecretRef` for a private CA, and `gitlab.oauth.client` (`id`, `secretKeyRef`), an OAuth application of that instance with the scope `read_api` and the redirect URI `https://skill-manager.<global.domain>/connect/<name>/callback`. A project of any group depth on such an instance is then a source in `skillManager.sources` like a GitHub repository. A private or internal project is read with the person's own GitLab authorization, which skill-manager asks for and keeps; without `gitlab.oauth` only public projects are read. A source on a host that is not configured fails the skill-manager release. See skill-manager's [Git hosts](https://github.com/giantswarm/skill-manager/blob/main/docs/git-hosts.md). This takes skill-manager 0.9; an earlier chart refuses `gitHosts`, and the default `components.skill-manager.versionRange` stays below 0.9, so an installation that uses GitLab raises it.
- agent-manager gets `skillManager.url`, the skill-manager's Service, from `agent-platform.agentManager.skillManagerFloor` on, `installation` (`backstage.installationName`), which `get_info` reports for the default agent's start links, and `defaultAgentModel.agent: default-agent` while the default agent is on. Below it, or with the skill-manager off, agent-manager gets `skills.repositories` as URLs, without the platform source. `agent-manager.skills.repositories` set while agent-manager uses the skill-manager fails the render.
- Its NetworkPolicy's ingress is derived unless `skill-manager.networkPolicy.ingress` is set: muster, agentgateway and agent-manager in its namespace and its callers' namespaces (muster's, the portal's, agent-manager's) on `http`, alloy-metrics on `metrics`. The connectivity chart registers it as muster's MCP backend and opens agent-manager's egress to it.
- Its tokens, clients and people's GitHub grants are in memory until the installation declares its Valkey user at `valkey.valkey.auth.aclUsers.skill-manager`. Supply its password from a dedicated Secret using a Valkey HelmRelease `valuesFromRefs` entry targeting `valkey.auth.aclUsers.skill-manager.password`, with a copy of that Secret in the skill-manager namespace if the HelmRelease lives elsewhere. Installations can also set `passwordKey` in the ACL user to read a key from `valkey.valkey.auth.usersExistingSecret`. The chart grants the user access to keys under `<namespace>:skill-manager:` and the commands mcp-oauth's storage uses. The skill-manager and Valkey workloads must share a namespace.

`make verify-default-agent` covers it.

### Workspace-manager GitHub authorization

Enable direct GitHub consent with `workspace-manager.github.oauth.client` on
a Workspace Manager release that supports it. Set `providerName`, `id`, and
`secretKeyRef`. Existing releases from `0.20.0-rc.1` accept `workspace-manager.githubOAuth`. Use its own GitHub App. Register
`<workspace-manager issuer>/connect/<providerName>/callback` with that App
(`<workspace-manager issuer>/connect/github-<clientID>/callback` for
workspace-manager up to `0.20.0-rc.5`)
and `<workspace-manager issuer>/oauth/callback` with the Dex client configured
under `workspace-manager.oauth.authorizationServer.openIDProvider`.
Configure `workspace-manager.oauth.resourceServer.trustedIssuers` for the
platform's forwarded Dex identity tokens.

Reference a dedicated encryption key at `workspace-manager.oauth.encryptionKey`.
Declare `valkey.valkey.auth.aclUsers.workspace-manager` with a password
reference in the platform's Valkey users Secret. The chart derives the OAuth
store and the Valkey connection policies. Keys use
`<namespace>:workspace-manager:`, and both workloads must share a namespace.

The public route permits the connect page and the two callbacks on the
workspace-manager issuer. The MCP endpoint stays internal. Validate the rollout
by authorizing a private workspace without a forwarded grant, restarting a
workspace-manager pod, and repeating the call without a second sign-in.

### Cluster manager

**[cluster-manager](https://github.com/giantswarm/cluster-manager)** is the cluster write surface. It lists clusters and node pools, creates and deletes GPU node pools, and switches model serving on a cluster.

- Every write takes `dryRun` and `mode: apply | commit`. `commit` writes a pull request into the cluster's GitOps repository.
- MCP is its only surface: no REST API and no route. The portal calls `x_cluster-manager_*` through muster as the signed-in user.
- Where a cluster has none, it composes [the GPU operator](#the-gpu-operator) and the serving slice. It registers the cluster's `kserve` backend with model-manager.

Configuration:

- `components.cluster-manager` is off by default and `dependsOn: [muster]`. The chart values go in the `cluster-manager:` block. The connectivity wiring goes in `clusterManager:`.
- Egress to the workload clusters' API servers is `clusterManager.networkPolicy.workloadClusters`: FQDN patterns (cilium) or CIDRs, on ports 443 and 6443.
- It acts as the person, like the managers above. The ServiceAccount has no RBAC.
- `cluster-manager.installation.name` names the installation's own `Cluster`.
- `cluster-manager.modelManager.namespace` is derived from the platform's namespace. A different value fails the render.
- The connectivity chart ships the `PriorityClass` `agent-platform-prewarm-placeholder` that prewarmed pools use (`clusterManager.prewarmPriorityClass`). See the connectivity chart README, [The prewarm placeholder's PriorityClass](../helm/agent-platform-connectivity/README.md#the-prewarm-placeholders-priorityclass).

`make verify-cluster-manager` covers it.

### Workspaces

A workspace is an Organization's set of repositories, mirrored on one shared read-write-many volume in the kagent namespace, with a directory per Session. **[workspace-manager](https://github.com/giantswarm/workspace-manager)** serves workspaces as MCP tools through muster (`x_workspace-manager_*`).

- **One switch.** `workspaces.enabled` (default `false`) installs `components.workspace-manager` (`dependsOn: [muster, agent-platform-connectivity]`) and gates every other workspace piece. Workspaces need kagent; the render fails with `components.kagent.enabled` off. The roster entry follows the switch, and an explicit value that disagrees fails the render. With the switch off, the render is identical to a chart without workspaces (`make verify-workspace-manager`).
- **Organizations.** `workspaces.organizations[]` takes a `name` and its members: any of `memberGroups`, `memberEmails` and `memberDomains`, at least one. Write a group as it appears in the token's groups claim: the Dex connector id, a colon, then the group, for example `giantswarm-github:acme:developers`. An identity provider that sends no groups claim (Google) admits by verified email (`jane@example.com`) or email domain (`example.com`, no subdomain), which need workspace-manager 0.12.0 or later.
- **Storage.** `workspaces.storage.storageClassName` names the class (default `workspaces-rwx`); an empty value fails the render. The class must keep POSIX semantics, file modes and symbolic links, because the volumes hold git repositories: Amazon EFS, Azure Files over NFS 4.1 (not SMB), or an NFS server. Bring your own class, or let the connectivity chart render one with `storageClass.create: true` and a `storageClass.preset` of `efs` (needs `efs.fileSystemId`), `azureFiles` or `nfs` (needs `nfs.server`). On EFS, set the CSI driver's `controller.deleteAccessPointRootDir: true`, or deleted volumes leave their data behind. `make verify-workspace-storage` covers the presets.
- **Substrate's driver.** `workspaces.substrate.csiDriver` (`name`, `controllerEndpoint`, optional `tls`) renders the `CSIDriverConfig` Substrate mounts workspaces with. The driver must be the provisioner of the workspace StorageClass. Without it, a Session cannot mount a workspace (`make verify-workspace-substrate`).
- **Providers.** `workspace-manager.providers[]` lists the provider instances (`name`, `kind`, `values`), for example GitHub and GitLab side by side. Every credential is a Secret reference `{name, key}`. An inline value fails the render.
- **The person's provider token is muster's grant.** The meta chart pins the manager's `MCPServer` to one provider instance's App. A person grants that App once in muster, and muster forwards the person's token on every call. The App's callback URL is `<muster base URL>/oauth/proxy/callback`. The manager stores no token.
- **Grants and their key set.** The connectivity chart creates the grant signing key Secret (`workspaceManager.grantKey`, default `workspace-manager-grant-keys`). To rotate, add a new entry and name it in `grantKey.key`. Remove the old one after the last grant expires. The key set is public at `https://workspace-manager.<global.domain>/.well-known/jwks.json` (`workspace-manager.oauth.baseURL`). Only that path is routed, and MCP stays cluster-internal.
- **Session admission.** kagent admits a Session that names a workspace volume only with a valid grant. The meta chart derives `kagent.controller.session.admission.jwt` (key set, issuer, audience) from the manager's settings. `kagent.controller.auth.userIdClaim` must stay `email`.
- **Session lifetime.** kagent deletes a Session idle for `kagent.config.sessions.idleTtl` (`1209600s`, 14 days, here), and the manager deletes its directory with it. Until then the directory stays, and with `0s` it stays until the Session is deleted by hand. `workspace-manager.sessions.unknownTtl` (default `336h`) is for a directory whose Session kagent does not know.
- **Network policies.** The `workspaceManager:` block admits muster, the kagent controller and the kubelet probes in, and DNS, the API server, the identity provider and each provider's hosts out. Extra hosts go in `workspaceManager.networkPolicy.egress`.

### Toolchains

**[toolchain-manager](https://github.com/giantswarm/toolchain-manager)** serves the toolchains coding agents mount: the toolchain sources an installation offers, package search, the binaries and the Dockerfile a toolchain is built from. MCP is its only surface, through muster as the signed-in person (`x_toolchain-manager_*`).

- `components.toolchain-manager` is off by default and `dependsOn: [muster]`: toolchains are an installation's opt-in. The chart values go in the `toolchain-manager:` block.
- The chart renders through helm-mcp-lib (toolchain-manager 0.8.0 or later). The login is derived as `toolchain-manager.oauth.resourceServer.trustedIssuers`: the Dex issuer from `global.identity` (else muster's `muster.muster.oauth.server.dex`), its audiences the login's client and the cross-client audiences muster requests (`muster.mcpServer.auth.requiredAudiences`, default `global.identity.kubernetes.audiences`), the issuer's CA from `global.identity.ca`. The render fails without an issuer or a client, and on the earlier `toolchain-manager.auth` and `muster.mcpServer.requiredAudiences`. Where the issuer's public name does not resolve in the cluster, set your own `trustedIssuers` list with an in-cluster `jwksURI`.
- With workspaces on, the manager's `MCPServer` names the workspace-manager's github provider App (`toolchain-manager.github.grantApp`), so a person grants the installation's agents GitHub App once for workspaces and toolchains, and muster attaches it in `X-Muster-Grant-<instance>` beside the person's Dex ID token. An own `toolchain-manager.github.grantApp` takes precedence. Remove any `toolchain-manager.muster.mcpServer.auth.authorizationServer` GitHub App pin. Set `toolchain-manager.github.appInstallURL` to the App's `https://github.com/apps/<slug>/installations/new`.
- The manager holds each person's GitHub App grant itself once the installation sets `toolchain-manager.github.oauth.client` (`id`, and `secretKeyRef` to the App's client secret in the manager's namespace); muster's grant then stays only as the fallback of an older chart. The chart derives the manager's own authorization server on `https://<toolchain-manager.fullnameOverride, else toolchain-manager>.<global.domain>`, which signs the person in at the platform's Dex with its own client, `toolchain-manager`, whose secret is in the Secret `toolchain-manager-dex-client` (key `dex-client-secret`). Register `<issuer>/oauth/callback` and `<issuer>/connect/github` with that Dex client and `<issuer>/connect/github/callback` with the GitHub App. The grants go to the platform Valkey as the ACL user `toolchain-manager` (`toolchain-manager.oauth.storage`) once the installation declares `valkey.valkey.auth.aclUsers.toolchain-manager`, as for the model-manager and the skill-manager; without it they stay in memory and a restart loses them. The connectivity chart routes `<issuer>/connect/github` and `<issuer>/oauth/callback` to the manager and opens the data plane's egress to it. Own `oauth.authorizationServer` and `oauth.storage` keys stand.
- `toolchain-manager.owners` (Dex `groups`, verified `emails`) approve a source a person adds. Without owners, an added source is never approved.
- `toolchain-manager.sources` offers giantswarm/agent-toolchains. The installation's own go in `additionalSources`, offered after it. A repository named twice fails the render.
- agent-manager's `toolchains.repository` is the first source's registry. `toolchain-manager.registryPullSecret` names one `kubernetes.io/dockerconfigjson` Secret, present in agent-manager's and Substrate's namespaces, with read credentials for the private ones: agent-manager reads with it (`toolchains.registryConfig.secretName`, agent-manager 2.16.0 or later) and atelet pulls with it (`atelet.imagePullSecrets`, Substrate 1.18.0 or later). Own entries stand; a differing own `registryConfig.secretName` fails the render.
- The connectivity chart admits muster to the manager's pods only (an MCP backend entry, derived while the component is on).
- agent-manager's `start_session` starts a toolchain only at a version `list_toolchains` lists for the caller: the chart sets `agent-manager.muster.toolchainsToolsPrefix` to `x_<toolchain-manager.muster.mcpServer.name>_` while the component is on (agent-manager 2.14.0 or later). A different own value fails the render.
- An outdated toolchain's notice goes to the source's `team` in its Slack channel (`slackChannel`, the channel's ID) through klaus-gateway's team-review endpoint. While klaus-gateway runs with `klausGateway.reviews.enabled`, the chart sets `toolchain-manager.klausGateway.url` and `.audience` and adds the manager's ServiceAccount to `klausGateway.reviews.allowedCallers`, after the callers the block lists (toolchain-manager 0.4.0 or later). Without reviews the manager posts nothing: the mark stays in its tools. An update is a pull request reviewed like any other: no `approve_update`, no major-update ask (toolchain-manager 0.5.0 or later).

`make verify-toolchain-manager` covers it.

### Connectors

**[connector-manager](https://github.com/giantswarm/connector-manager)** creates, changes, suspends, restarts and removes the connectors muster serves (muster `MCPServer`s), as the signed-in person at the Kubernetes API. MCP through muster is its only surface here (`x_connector-manager_*`): its REST port stays closed and no route renders until the portal moves to it (giantswarm/giantswarm#39282).

- `components.connector-manager` is off by default and `dependsOn: [muster]`. The chart values go in the `connector-manager:` block. With muster off, its registration is off and the release waits for nothing.
- The version range is `>=0.6.1 <0.7.0`. With `gitops.prereleases` it also admits the 0.6 line's release candidates. From 0.2.0 the connector-manager chart takes mcp-oauth's settings in helm-mcp-lib's `oauth` layout (`oauth.authorizationServer.openIDProvider`, `oauth.resourceServer`, `oauth.encryptionKey`) and its schema refuses the 0.1.x `oauth.idp`. 0.2.0 also added `set_connector_approval` (approval settings are required on create), lets `update_connector` change only the spec fields it is sent, and writes nothing after a cancelled credential entry.
- What changes for a caller from 0.3.0 ([giantswarm/connector-manager#81](https://github.com/giantswarm/connector-manager/pull/81)): every tool takes `organization` and `public` in place of `namespace`, as agent-manager's organization tools do, and refuses a call that still sends `namespace`. With `organization` a tool acts in that organization's namespace, or with `public: true` in its public namespace, for a caller the organization admits; `public: true` without `organization` is refused. Without `organization` it acts on the platform's Public connectors: those of muster's namespace, and of `public-agents` from the change-over (`namespaces.public`, below). A new one goes to `public-agents` while `namespaces.public` is set, else to muster's namespace; one that forwards the person's identity (the fields muster allows in its own namespace only) goes to muster's namespace either way. `list_connectors` reads each of the two places where the caller may list connectors, and is refused only where it may list in neither. A call on one connector needs `get` in both places and finds the connector where it is; a name used in both places refuses every such call until one of the two is renamed. In `public-agents` a connector names only a `tenant-credential-*` Secret of its namespace, unless its writer may `get` the Secret it names (the credential-reference rule of [the platform public namespace](#agent-platform-organizations); no rule changes): connector-manager writes as the person, and the connector admins there read none of its Secrets. A Platform server (an `MCPServer` labelled `agent-platform.giantswarm.io/tool-group`) is not a connector: the tools neither list, show nor write it. `get_info` is gone; the build stays in the MCP `serverInfo`. A client that sends `namespace` or calls `get_info` breaks.
- What 0.4.0 adds ([giantswarm/connector-manager#83](https://github.com/giantswarm/connector-manager/pull/83)): `get_connector` and `list_connectors` give each connector `permissions.updateConnector` and `permissions.deleteConnector`, and `list_connectors` also gives `permissions.createConnectors` for the place the call names. Each value is a SelfSubjectAccessReview asked as the caller; a review that fails leaves its key out (not known). Nothing else changes for a caller from 0.3.0.
- From 0.5.0, pass a connector's `etag` to `update_connector` or `set_connector_approval` to guard the write. A stale `etag` returns `conflict`. Read the connector again before retrying. The platform leaves `namespaces.flux` unset by default. [connector-manager v0.5.0](https://github.com/giantswarm/connector-manager/releases/tag/v0.5.0)
- With connector-manager and muster on, connector-manager is the only writer of connectors: muster's `core_mcpserver_*` write tools are hidden and refuse a direct call (`muster.coreTools.mcpserver.readOnly`), and agent-manager refuses `set_organization_connector` and `delete_organization_object` with `kind: connector` (`agent-manager.tenants.connectors.readOnly`, from agent-manager 4.12.0). Both answer with the same message naming connector-manager's `create_connector`, `update_connector` and `delete_connector`. Enable connector-manager once the installation's portal writes connectors through it (Backstage from 3.72.0-rc.1).
- The login is derived in helm-mcp-lib's layout. connector-manager is an OAuth resource server only: it validates the person's ID token against the issuer. The issuer is `oauth.authorizationServer.openIDProvider.issuer`, else `global.identity.issuerUrl`, else muster's login (`muster.muster.oauth.server.dex.issuerUrl`); `oauth.resourceServer.authorizationServers` is `[that issuer]` unless the block lists its own. `oauth.authorizationServer.openIDProvider.issuer` and `.client.id` are filled from muster's login only where `global.identity` leaves them unset: the connector-manager chart reads `global.identity` itself, the issuer's CA (`global.identity.ca`) included. No client Secret is derived. `muster.mcpServer.auth.requiredAudiences` comes from `global.identity.kubernetes.audiences`, the audience the Kubernetes API accepts. With `oauth.enabled` (the default) and no issuer, the render fails. An own `connector-manager.oauth.idp`, the 0.1.x layout, fails the render.
- With connector-manager and its OAuth enabled, the meta chart sets `connector-manager.oauth.resourceServer.trustedIssuers` for Dex ID tokens. The single entry uses the issuer without its trailing slash, `jwksURI: <issuer>/keys`, `openIDProvider: true`, `acceptedTypHeaders: ["", "JWT"]`, and the issuer's hostname in `allowPrivateIPJWKSHosts`. The default advertised authorization server uses the same issuer, including when connector-manager has its own identity settings. Its audiences are the OpenID Provider client ID and the Kubernetes audiences from the identity forwarded to connector-manager. Its `certificateAuthority.secretKeyRef` comes from the component's OpenID Provider CA, then `global.identity.ca.secretName` and `.key` (default `ca.crt`), including overrides in `connector-manager.global.identity`. With inline values alone, the render fails when a Muster audience requested by `muster.mcpServer.auth.requiredAudiences` is missing from this derived trust. An installation's `trustedIssuers` list replaces the default, including when set to `[]`.
- With `components.connector-manager.valuesFromRefs`, the meta chart still derives Dex trust when every reference sets `literal: true` and targets a dotted path, including list indexes and qualified keys, outside the settings that affect OAuth trust, such as the issuer, client ID, CA, or audiences. Examples include `image.repository`, `image.registry`, or `muster.mcpServer.description`. Other references can affect OAuth settings after the meta chart renders. For those releases, supply `trustedIssuers` in the referenced or inline values before upgrading to a connector-manager release on helm-mcp-lib 0.10.
- `namespaces.default` is muster's namespace (`muster.muster.namespace`, else muster's release namespace, also with `components.muster.inKagentNamespace`). `namespaces.selector` is the organizations' selector while they are on (muster's single `mcpServerNamespaceSelector`, or the first entry of its derived `mcpServerNamespaceSelectors` from muster 5.75.0-rc.1), else an own `muster.muster.mcpServerNamespaceSelector`, else none. `namespaces.public` is `public-agents` while `platformPublicNamespace.changeOver` is on and muster serves `public-agents` (a floor of `components.muster.versionRange` at 5.75.0-rc.1 or later, the same condition as muster's list), else unset: new Public connectors then stay in muster's namespace. An own value that differs fails the render (an empty `namespaces.default` or `namespaces.public` counts as unset), because the manager would then write connectors that muster does not serve, or the Public connectors in another place than the change-over's.
- While muster's `oauth.mcpClient` is on, `muster.url` and `muster.oauthCallbackPath` are its `publicUrl` and `callbackPath`: the redirect URI a connector's OAuth client registers.
- Commit mode (`github.tokenExchange`) is derived while muster's token broker (`muster.muster.oauth.server.tokenExchangeBroker`) has a broker client `connector-manager`: the endpoint `<muster.muster.oauth.server.baseUrl>/oauth/token`, the client's one `clientAudiences` entry, the client ID `connector-manager` (muster registers the client under that key) and the Secret of its `clientCredentialsSecretRef` (key `client-secret`, in the reference's namespace, else muster's). Without that client, commit mode stays off. More than one audience, another secret key, no base URL or a Secret in another namespace than the manager's fail the render. giantswarm-platform-manager renders no such client yet.
- Each key the block sets stands, the namespaces excepted.
- The chart's own NetworkPolicy admits muster's pods on the MCP port (`networkPolicy.musterPeers`, derived: muster's pods in muster's namespace). The connectivity chart opens muster's egress to that port (an MCP backend entry, `networkPolicy.mcpBackends.connector-manager`) and renders no ingress policy that admits other pods (`ingressPolicy: false`): on Cilium it admits the kubelet's probes alone, and with `connector-manager.networkPolicy.enabled: false` also muster, in muster's namespace, on the MCP port. On Cilium, where the chart's `ipBlock` egress matches no in-cluster endpoint, the entry also opens the pods' egress to the Kubernetes API (`kubernetesAPI`) and to the login and muster's token broker (`identityProvider`). With `connector-manager.networkPolicy.enabled: false` on the Kubernetes flavour nothing fences the pods: every pod reaches its MCP and REST ports.
- It is a governed server (`governedServers.connector-manager`, role `connectorManager`, keyed by its `MCPServer` in muster's namespace): `create_connector`, `update_connector` and `set_connector_approval` are muster's floors for the role and ask an agent in both modes; on `governed` every other tool asks too, except the reads `list_connectors` and `get_connector`. Its registration's own approval (rule Ask, reads Allow) applies on top.
- The chart derives none of its credential-api settings: see [credential-api](credential-api.md#connectors).

`make verify-connector-manager` covers it.

### The kagent line

`components.kagent.enabled: true` installs **kagent API v2** (`api.kagent.dev/v1alpha3`). Agents run as [Agent Substrate](#agent-substrate) actors in gVisor worker pods. The build comes from the line Giant Swarm maintains, [giantswarm/kagent-upstream](https://github.com/giantswarm/kagent-upstream) (branch `giantswarm`, ledger in `FORK.md`). It publishes the charts `kagent` and `kagent-crds` to `oci://gsoci.azurecr.io/giantswarm/kagent/helm`, under the line's own semver.

- **Two components.** `components.kagent` and `components.kagent-crds`. `kagent-crds`, `substrate-crds` and `substrate` follow `components.kagent` unless switched explicitly. The render refuses kagent without them.
- **One version range.** `components.kagent.versionRange` and `components.kagent-crds.versionRange` are always equal. The range shape is `>=X.Y.Z <X.(Y+1).0`, with no `-0`, because a prerelease bound makes Flux consider dev builds.
- **Re-pinning.** A new kagent release is a values change: move both floors to the release's version. Take it from [`builds.md`](https://github.com/giantswarm/kagent-upstream/blob/ledger/builds.md) on the fork's `ledger` branch. Move `components.substrate*` too when the line's own Substrate pin moved.
- **Image references travel inside the chart.** The controller and UI tag and the Go ADK digest of the platform `Harness` are stamped into the chart at publish time. The meta chart forwards none of them.
  - `kagent.harness.image` is an override, by digest. It is forwarded only when set.
  - `kagent.substrateWorkerPool.workerImage` is **derived from the floor of `components.substrate.versionRange`**, never taken from the kagent chart's stamp. An own value must carry that tag, or the render fails. See the meta chart README, [One source of the Substrate version](../helm/agent-platform/README.md#one-source-of-the-substrate-version-componentssubstrateversionrange-giantswarmagent-platform466-giantswarmagent-platform822).
- **The `kagent:` block** uses upstream's chart shape, keys at the root. The connectivity keys are dropped before the values reach the kagent release (`components.kagent.omitKeys`): `controllerRoute`, `controller.vpa`, `fluxServiceAccountName`, `harness.snapshotStore`, `oauth2ProxyIngress`, `remoteMcpServers`, `uiRoute`, `substrateWorkerPool.podDisruptionBudget`, `substrateWorkerPool.priorityClass`.
- **Models.** The chart declares no model, and the kagent release always carries `providers: false`, so the kagent chart renders no `default-model-config`. An installation declares its ModelConfigs as plain objects in GitOps next to its agents; the namespace's default carries the annotation `agent-platform.giantswarm.io/is-default-model-config: "true"`. `kagent.providers`, `kagent.defaultModelConfig` and `kagent.modelConfigs` fail the render.
- **Drift detection.** The kagent, muster and kserve-runtime-configs releases set `spec.driftDetection.mode: enabled` (`components.<name>.driftDetection`). helm-controller re-applies anything that drifted on every reconcile. An object can opt out with `helm.toolkit.fluxcd.io/driftDetection: disabled`. If you turn on `muster.autoscaling.enabled`, add an `ignore` rule for the Deployment's `spec.replicas`.

`make verify-meta`, `make verify-components-charts` and `make verify-kagent-crds` hold the pin and the forwarded blocks.

**Private skill repositories.** The credential belongs to each source on the `AgentTemplate` (`spec.skills[].source.git.credentialRef`, and the same under `spec.plugins[]`), never on the `Harness`.

- The Secret lives in the template's namespace. Its key holds `base64("<username>:<token>")`; on GitHub that is `x-access-token:<token>`.
- The source URL must be `https://`.
- Use one credential per host. An agent with sources on several hosts names each host's Secret (the agent chart's `skillsGitAuthSecretRefs`, from 2.9.0 on its 2.x line), and no host is sent another's.
- On a GitLab instance the username is `oauth2` and the token a project, group or personal access token with `read_repository`. The Secret is the instance's (`agent-manager.skills.gitHosts`, below) or the agent's own (agent-manager's `gitAuthSecretName`); the credential agent-manager keeps itself is a GitHub token. The agents' egress gateway must trust a private CA of the instance (`substrate.atenetEgress.upstreamTrust.caBundle`) and, for an instance on a private address with the `kubernetes` network policy flavor, be allowed to reach it (`networkPolicy.substrate.egressGateway.privateCIDRs`).
- An agent clones a GitLab project at `<project>.git`. A skill pinned through agent-manager gets that URL; write it so in an agent's values by hand. GitLab redirects a clone of the URL without `.git`, and the egress gateway refuses the redirect's target, so the agent never gets ready.
- With a Substrate below 1.19 an agent cannot reach a Git host on port 8443: the egress gateway listens on that port itself and answers the connection with its own certificate. skill-manager reads such a host, but an agent that mounts a skill from it never gets ready. Serve the instance on another port.
- The label `ui.giantswarm.io/agent-skills-git-auth: "true"` makes the portal offer the Secret.
- Any other namespace than `kagent` also needs an entry in `substrate.credentialProvider.namespacePolicies`. With `agentPlatformOrganizations.enabled`, the chart adds the organizations' namespaces itself.
- To rotate, replace the Secret's contents and keep its name.
- An agent of the kagent namespace names at most two distinct Secrets, so its private git sources are on at most two hosts (`agent-platform-platform-tenant-credential-refs`).
- agent-manager can keep a Secret named `agent-manager-skills-token` filled with its GitHub App's token (`agent-manager.skills.mintGitAuthSecret`). It belongs to the installation, so a tenant's Organization namespace refuses it.
- **Shared skills credential** (`skillManager.sharedCredential.enabled`, off by default): explicitly shared private repositories for all Organization namespaces. See [shared private skills](shared-private-skills.md) for admission, token retirement, the release gate and live proof requirements.

**One clone Secret per GitLab instance.** An agent clones its skills when nobody is signed in, so it needs a token of its own. `agent-manager.skills.gitHosts` names one Secret per instance, for every agent of the installation's own namespaces (`kagent`, `public-agents`):

```yaml
skill-manager:
  gitHosts:
    - name: gitlab
      type: gitlab
      url: https://gitlab.example.com
      # gitlab.oauth.client, caSecretRef: see the skill-manager above
agent-manager:
  skills:
    gitHosts:
      - url: https://gitlab.example.com
        cloneSecretName: gitlab-skills
```

- Every entry is a host of `skill-manager.gitHosts`, and takes its `caSecretRef`; the render fails for any other. The chart opens agent-manager's egress to the host's port. With `networkPolicy.flavor: kubernetes` a name cannot be selected, so an instance on a private address also needs its range in `networkPolicy.additionalEgressCIDRs`; without it the state of the token is `unknown`.
- The token is a **group access token** with the role Reporter and the scope `read_repository`. It reads every project of its group and subgroups, and every `internal` project of the instance, so **put it on a group that holds only skills**. Write `base64("oauth2:<token>")` to the key `token` of a Secret of that name in each of those namespaces. The chart renders no such Secret.
- agent-manager attaches it to git sources on that host only, and only after skill-manager confirmed that the person reads them. An agent that names its own Secret for the host keeps it.
- The policy `agent-platform-platform-helmreleases` holds the same: the Secret passes for its own host only. It sees who writes a `HelmRelease`, not what they read on GitLab. Someone who may write `HelmRelease`s in those namespaces directly, past agent-manager, can have an agent clone whatever the token reads. This is the second reason for a group that holds only skills.
- **The token expires**; GitLab sets an expiry date on every group access token. From then on new and restarted agents cannot clone. agent-manager reports the state and the expiry date per host (`get_info`, `skillsGitHosts`), refuses a create with `clone_credential_unusable`, and names the rejected token in `get_agent_status`. To renew it, write a new token to the same Secret. An agent that already runs needs nothing; one whose new revision failed to start in the meantime starts with its next update.
- Agents of an organization and on a workload cluster never get it. They name a `tenant-credential-*` Secret of their own.

`make verify-skills-git-hosts` and `make verify-platform-helmreleases` assert this. agent-manager's [skill-manager page](https://github.com/giantswarm/agent-manager/blob/main/docs/skill-manager.md) lists the states and what each means.
- A missing or wrong credential fails only the templates that name it: `Ready=False`, `ActorTemplateRetrying`, then `ActorTemplateFailed`.

**Prerequisites.** Those of [Agent Substrate](#agent-substrate). Upgrading: [UPGRADE.md](../UPGRADE.md).

### Agent Substrate

kagent API v2 runs every agent as a Substrate *actor* in a gVisor *worker* pod of a `WorkerPool`. The chart ships Substrate from the [Giant Swarm Substrate line](https://github.com/giantswarm/substrate) as two components in `ate-system`:

- `components.substrate-crds`: the `ate.dev` CRDs.
- `components.substrate`: the control plane, the per-node `atelet` DaemonSet and the `podcertificate-controller`.

What it changes on a cluster, the Pod Security exceptions and the compensating controls: [docs/substrate-security.md](substrate-security.md).

- **Version.** Both components carry the same `versionRange`, of the shape `>=X.Y.Z <X.(Y+1).0`, or an exact version. Any other shape fails the render. Stable releases only. The range is the only source of the Substrate version: the control plane and the workers both run the release Flux resolves from it (`ateController.gvisorWorker.followRelease`), so a patch within the range rolls both with no chart release. The WorkerPool's `spec.workerImage` is derived from the floor. `make verify-worker-image` checks that workers and atelet run the same release. Capacity, worker image and failure domain: [Agent Substrate: worker capacity](../helm/agent-platform/README.md#agent-substrate-worker-capacity) in the meta chart README.
- **Order.** `substrate-crds` and `kagent-crds` first, then `agent-platform-connectivity`, then `substrate`, then `kagent`, then the managers. The connectivity release's pre-install hook creates any missing CA and JWT pools and the authentication ConfigMap that Substrate mounts. It never touches a pool that already exists.
- **Database.** `substrate.postgres.enabled: auto`. With the platform's CNPG Cluster on (`postgres.enabled`), Substrate uses the CNPG database named by `postgres.substrateDatabase` (default `substrate`, an entry of `postgres.databases`), and the meta chart derives its DSN and the roles ate-api-server switches to. Otherwise the bundled StatefulSet runs. For an external database, set `substrate.postgres.readWriteConnectionString` (or `connectionStringSecretRef`) plus `readWriteRole` and `ownerRole`, roles its user may assume. The old `substrate.postgres.connectionString` fails the render.
- **Snapshot store.** `kagent.harness.snapshotLocation` is **required whenever kagent is on**. It is an object-store URL such as `s3://<bucket>/<prefix>`.
  - `kagent.harness.snapshotStore.crossplane` provisions the store and derives the location. On CAPA that is an S3 bucket plus an IRSA role. On CAPZ (`provider: capz`) it is an Azure Blob container behind the s3proxy façade.
  - Without it, bring your own bucket and credentials (`substrate.atelet.extraEnv`, `substrate.ateApiServer.extraEnv`).
  - A lab can use `substrate.rustfs.enabled: true`.
  - Nothing in the store expires by age. Every object is a live snapshot, so do not add age-based lifecycle rules.
- **Scheduling.**
  - `substrate.atelet.{nodeSelector,tolerations,affinity}` place atelet.
  - Pin `kagent.substrateWorkerPool.template.nodeSelector` to one CPU vendor and generation, not just `kubernetes.io/arch`. A snapshot does not restore on a CPU that lacks a feature it recorded. On CAPA, for example: `karpenter.k8s.aws/instance-cpu-manufacturer: amd`, `karpenter.k8s.aws/instance-generation: "6"`.
  - A `PodDisruptionBudget` (`kagent.substrateWorkerPool.podDisruptionBudget`, on by default) drains workers one at a time.
- **Kyverno.** The connectivity chart ships one `PolicyException` per Substrate workload, mapped through `kyvernoPolicies.rules`. `make verify-kyverno` holds them to the rendered pod specs.
- **Network policies** (`networkPolicy.flavor`) cover Substrate's internal hops. They also cover the actors' destinations on the egress gateway: muster, the kagent controller, the LLM provider and DNS. Workers reach only the egress gateway and DNS. `make verify-kagent-netpol` checks them.
- **Credential providers.** `components.google-access-token-credential-provider` follows kagent and serves Google access tokens, from a service-account key in a Secret, to the actors of a Vertex AI ModelConfig. Its grants follow `substrate.credentialProvider.namespacePolicies`.
- **Images.** The substrate chart's third-party images come from its own `images:` map, including the gVisor sandbox's `pause` image. The router and egress data plane follow the Substrate release, so the meta chart forwards no `substrate.images.agentgateway`. `make verify-substrate-images` checks every release the range admits.

**Prerequisites** (also in [install.md](install.md#agents-managed-cloud)):

- **Kubernetes 1.36** with the feature gates `ClusterTrustBundle`, `ClusterTrustBundleProjection` and `PodCertificateRequest` on kube-apiserver, kube-controller-manager and every kubelet. A live render refuses a cluster that does not serve `certificates.k8s.io/v1beta1` `PodCertificateRequest`.
- **Cilium with kube-proxy replacement needs `socketLB.hostNamespaceOnly: true`** (`bpf-lb-sock-hostns-only: "true"`; the Giant Swarm default). Without it, actors cannot resolve DNS from their nested network namespace, and git-sourced skills fail with `Could not resolve host`.
- **A proxied installation** mirrors:
  - `oci://gsoci.azurecr.io/giantswarm/substrate/helm` (`components.substrate.repository`);
  - the images (`substrate.image.registry`);
  - the hook images (`hooks.kubectlImage`, `hooks.opensslImage`);
  - the gVisor release asset that `atelet` fetches from `storage.googleapis.com` (override `spec.assets` on the `SandboxConfig`).

Upgrading: [UPGRADE.md](../UPGRADE.md).

### Backstage, mcp-kubernetes, CloudNativePG and KServe

Optional components for a cluster that has none of these. All are **off by default**: a management cluster runs them as its own apps. Each renders as one `OCIRepository` + `HelmRelease`. Its values block, named after the component, is forwarded with `global` injected. The current `versionRange` of each is in [`values.yaml`](../helm/agent-platform/values.yaml) under `components.<name>`.

| Component | Chart source | `dependsOn` |
|---|---|---|
| `backstage` | `oci://gsoci.azurecr.io/charts/giantswarm` | `cloudnative-pg`, `agent-platform-connectivity` |
| `mcp-kubernetes` | `oci://gsoci.azurecr.io/charts/giantswarm` | — |
| `cloudnative-pg` | `oci://gsoci.azurecr.io/giantswarm/cloudnative-pg/charts` (one chart minor = one operator line; moving it rolls every instance) | — |
| `kserve-llmisvc-crd` | `oci://gsoci.azurecr.io/charts/giantswarm` (the three kserve charts move together) | — |
| `kserve-llmisvc-resources` | `oci://gsoci.azurecr.io/charts/giantswarm` | `kserve-llmisvc-crd` |
| `kserve-runtime-configs` | `oci://gsoci.azurecr.io/charts/giantswarm` | `kserve-llmisvc-crd` |

- **Inputs.**
  - Backstage and mcp-kubernetes need `global.domain` and `global.identity` (`issuerUrl`, `clientId`, `existingSecret` with `dex-client-secret`, plus `backstage-session-secret` for Backstage).
  - `kserve-llmisvc-resources` needs cert-manager and is the platform's one KServe controller.
  - On a cluster without Cilium, set `mcp-kubernetes.ciliumNetworkPolicy.enabled: false`.
  - The bundled mcp-kubernetes registration uses its in-cluster Service URL. Its canonical OAuth resource can differ from that transport URL. The Muster warning release accepts valid cross-origin resource identifiers with a `DEPRECATED:` warning for operator-managed backends; operators must verify the backend's ownership and tunnel mapping. This is an RFC 9728 compatibility exception, not exact resource validation. Tenant and discovered subject-scoped token-binding checks remain enforced. See [Muster browser origins and discovery](https://github.com/giantswarm/muster/blob/main/docs/reference/configuration.md#browser-origins-and-mcp-discovery).
- **Order.**
  - `agent-platform-connectivity` dependsOn `cloudnative-pg` (for the CNPG `Cluster`) and `muster` (for the `MCPServer` CRD).
  - `model-manager` dependsOn `kserve-llmisvc-resources`.
  - A reference to a component that is off is dropped at render time.
- **CRDs** are ordinary templates, with no `crds:` policy. See [CRD lifecycle](#crd-lifecycle).

The wiring is in the connectivity chart: [Wiring for the optional components](#wiring-for-the-optional-components). `make verify-components` and `make verify-components-charts` check the roster and the forwarded values.

### The serving slice and the models Gateway

Model serving on a GPU cluster is its own release of this chart: the **serving slice**, values profile [`examples/serving-slice.yaml`](../helm/agent-platform/examples/serving-slice.yaml).

- It renders only `kserve-llmisvc-crd`, `kserve-llmisvc-resources`, `kserve-runtime-configs` and the `modelServing` switch. It sets `modelServing.serving.runtimeClassName: nvidia` and `modelServing.modelsGateway.enabled: true`.
- Deploy one release per target cluster. See [One release per target cluster](../helm/agent-platform/README.md#one-release-per-target-cluster).
  - Beside the platform's own release: use the profile as is.
  - On a workload cluster: add `gitops.target.kubeConfig.secretRef` and `components.agentgateway.enabled: true`.

**The well-known configs.** `kserve-runtime-configs` installs the `LLMInferenceServiceConfig`s every served model composes from, into the release namespace. `kserve-runtime-configs.kserve.llmisvcConfigs.imageRegistry` is the prefix of every runtime image; the default is `gsoci.azurecr.io/giantswarm/llm-d-fast/`. If you change it, change the `llm-d-cuda` entry of `modelServing.prepull.images` to match; `make verify-serving-slice` holds the two in step. Image pulls and the pre-pull: [docs/model-serving-image-pulls.md](model-serving-image-pulls.md) and [Pre-pulling the runtime image](../helm/agent-platform-connectivity/README.md#pre-pulling-the-runtime-image).

**The cache claim.** `modelServing.cache.pvc` (`hf-cache`, `100Gi`, gp3) is applied by a post-install/post-upgrade hook, not as a release resource. It is kept on uninstall. An existing claim keeps its size and class. See [The claim's StorageClass](../helm/agent-platform-connectivity/README.md#the-claims-storageclass) and [The claim's tier](../helm/agent-platform-connectivity/README.md#the-claims-tier).

**The models Gateway.** `modelServing.modelsGateway` is off by default; the slice turns it on. It is one agentgateway `Gateway` named `models` on `<hostPrefix>.<global.domain>`.

- TLS comes from `gatewayApi.gateway.tls.secretName`, or a cert-manager `Certificate` via `tls.issuerRef.name`.
- The LoadBalancer Service is `internet-facing` by default (`service.annotations`). Set the scheme to `internal` for a private host.
- KServe's ingress gateway is derived onto `kserve-llmisvc-resources`, so every model route attaches to this Gateway. A model answers at:

```
https://models.<global.domain>/<namespace>/<model>/v1/chat/completions
```

A `Strict` `AgentgatewayPolicy` on the Gateway verifies the bearer against `global.identity.issuerUrl` and accepts only the audience `dex-k8s-authenticator`. No route can weaken it. See [Authentication: the models Gateway](authentication.md#6-the-models-gateway).

**Presets.** The connectivity chart ships the presets as files under [`files/model-serving/presets/`](../helm/agent-platform-connectivity/files/model-serving/presets/), one ConfigMap each. Add or replace presets under `modelServing.presets`. Recipes, sizing, GPU generation (`requirements.minComputeCapability`) and the checks a new preset needs (`make verify-preset-weights`, `make verify-serving-slice`): [docs/serving-presets.md](serving-presets.md). Rules the render enforces:

- Every served model is an `LLMInferenceService` that model-manager composes on the well-known configs. The chart renders no `ClusterServingRuntime` and no `InferenceService`. A preset with `spec.runtime` or `spec.predictor` fails the render.
- Preset arguments must not contain whitespace, quotes or shell metacharacters outside single quotes. A JSON value goes single-quoted inside one argument.
- `--disable-fastapi-docs` is refused. model-manager discovers a model's APIs from its `/openapi.json`, so presets never declare them.
- `spec.router.scheduler` (boolean) switches the llm-d endpoint picker for one preset.
- `resources.gpus` must equal the preset's `--tensor-parallel-size` (1 without the flag).

**codex on a person's own ChatGPT subscription.** What a person connects in the Dev Portal, the switch and the ModelConfig an installation adds, and what the chart derives: [docs/chatgpt-login.md](chatgpt-login.md).

**Models as OCI images.** A preset whose `spec.model.storageUri` is `oci://…` is served from a model image (KServe's modelcar). The node pulls the image, and the cache claim is not used.

- The image is busybox-based, with the weights under `/models`.
- The runtime runs as a non-root uid, so set `HOME`, `HF_HOME` and `VLLM_CACHE_ROOT` under `/tmp`.
- `modelServing.modelImages.registry` swaps the registry host of every `oci://` preset and keeps the path.
- `modelServing.prepull.modelPresets` pre-pulls the listed presets' images onto every serving node.
- `make verify-model-images` checks the rewrite.

**Verifying model images.** `modelServing.imageVerification` is on by default. It renders one Kyverno `verifyImages` ClusterPolicy over the model pods of the serving namespace, wherever Kyverno is served.

- The defaults admit images under `gsoci.azurecr.io/giantswarm/*` signed by Giant Swarm's CircleCI keyless identity (Sigstore bundle). They pin the image to its digest and enforce.
- An image matching no pattern is not checked. If you serve from your own registry, add its pattern and signer under `images` / `attestors`.
- If your model pods run an image under the pattern that no attestor signed, add the signer or turn verification off before you upgrade. Attestor entries are Kyverno's, passed through as written.

**Network policies.** model-manager's egress reaches the serving namespace's workload port. A GPU node pool's slice admits model-manager through `modelServing.networkPolicy.additionalIngressNamespaces`. `make verify-model-serving-policies` checks both.

```bash
helm template r helm/agent-platform -f helm/agent-platform/examples/serving-slice.yaml \
  --set global.domain=wc01.example.com --set global.identity.issuerUrl=https://dex.mc.example.com \
  --set gatewayApi.gateway.tls.secretName=wildcard-tls --set 'ingress.parentRefs[0].name=x'
make verify-serving-slice
make live-serving-slice NAMESPACE=<the slice's>   # on a cluster: the models-jwt policy and the controller's JWKS fetch
```

### The runtime slice on workload clusters

A CPU workload cluster runs agents managed from the installation: the **runtime slice**, values profile [`examples/runtime-slice.yaml`](../helm/agent-platform/examples/runtime-slice.yaml).

- **What it renders.** `kagent-crds`, `substrate-crds`, `substrate`, `google-access-token-credential-provider`, `kagent`, `cloudnative-pg` (the operator for kagent's and Substrate's databases; kagent bundles no Postgres), `agentgateway` and the connectivity release. No muster, dicebear, Valkey, model-manager or Flux engine. The agents' tools come from the installation's muster.
- **How it is delivered.** One `<cluster>-agent-platform` release per target cluster, a `HelmRelease` in the cluster's organization namespace on the installation, with `gitops.target.kubeConfig.secretRef` naming `<cluster>-kubeconfig`. The installation's Flux installs everything, and no hook of this chart renders. See [One release per target cluster](../helm/agent-platform/README.md#one-release-per-target-cluster).
- **Placement.** The slice never runs beside the platform's own release: `components.kagent-crds.ownedCrds` refuses a second owner of kagent's CRDs. A GPU cluster that also serves models turns the serving toggles on in the same release.

Preconditions on the workload cluster:

- **Identity.** `global.identity` is the installation's Dex issuer, and the workload cluster's apiserver trusts that issuer too.
- **Egress.** The installation's muster host and the agents' model endpoints are reachable on 443.
- **Substrate.** Its [prerequisites](#agent-substrate) apply, and `kagent.harness.snapshotLocation` needs its own prefix per cluster.

```bash
helm template r helm/agent-platform -f helm/agent-platform/examples/runtime-slice.yaml \
  --set global.domain=wc01.example.com --set global.identity.issuerUrl=https://dex.mc.example.com
make verify-runtime-slice
```

### Wiring for the optional components

The connectivity chart renders the platform wiring for the optional components when their toggles are on. With every toggle off, nothing renders.

You need:

- the Gateway API CRDs and a public Gateway (`global.gatewayApi.parentRefs`, or `gatewayApi.gateway.create: true`);
- `global.identity` (`issuerUrl`, `clientId`, `existingSecret`; `global.identity.ca.secretName` for a private CA);
- `global.domain`.

| Toggle | What the connectivity chart renders | Inputs |
|---|---|---|
| `components.backstage.enabled` | The app-config ConfigMap `agent-platform-backstage-app-config`, the `HTTPRoute` `backstage.<domain>`, and a config-reload hook that rolls the Deployment when the config changes. | `backstage.{hostname, parentRefs, installationName, extraScopes, startUrlSearchParams, enabledExtensions, disabledExtensions, skillsRepositories, skillPullRequests, metaAgents, configReload}`, dropped before the backstage chart (`components.backstage.omitKeys`). |
| `components.mcp-kubernetes.enabled` | The `MCPServer` registering the server with muster using per-server OAuth consent and an access token issued by mcp-kubernetes. OAuth uses the platform's existing Valkey and encryption Secret by default. Needs muster. `mcp-kubernetes.mcpServer.managementCluster: <name>` makes it a member of muster's `kubernetes` family; `enabled: false` renders no CR. | `mcp-kubernetes.kubernetesAudience` (default `dex-k8s-authenticator`, `""` for Google), `mcp-kubernetes.mcpServer`. |
| `components.modelServing.enabled` (with the three kserve components) | The serving presets and the discovery ConfigMap `agent-platform-model-serving`, the serving `Namespace`, the cache claim, the Kyverno cache policies (`modelServing.policies.enabled: auto`) and the serving namespace's network policies. Fails without the kserve components or the `serving.kserve.io` API (`modelServing.kserve.requireApi`). | `modelServing.*` |
| `components.kserve-llmisvc-resources.enabled` | The llm-d controller's network policy, and guards: `kserve.controller.deploymentMode: Standard`, `kserve.createSharedResources: true`. The removed `components.kserve-crd` / `components.kserve-resources` are refused. | the component's own block |

```bash
make verify-wiring
```

### The GPU operator

NVIDIA's GPU operator runs **once per cluster**. It reaches a cluster in one of two ways:

- **`components.gpu-operator.enabled: true`.** This is the catalog's `gpu-operator` wrapper chart into `kube-system`, with `crds: CreateReplace` and no `dependsOn`. Its values go in the `gpu-operator:` block. It is off by default and independent of model serving.
- **`<cluster>-gpu-operator`, created by cluster-manager** with the first GPU pool where no operator runs, and removed with the last pool if cluster-manager created it.

The `gpu-operator:` block supports two configurations:

| Nodes | `gpu-operator.driver.enabled` | `gpu-operator.toolkit.enabled` |
|---|---|---|
| Flatcar: every Giant Swarm CAPA / CAPZ node (the default) | `false` | `false` |
| Pre-installed driver (`nvidia.com/gpu.deploy.driver` pre-set to anything but `true`, e.g. Ubuntu) | `false` | `true` |

- The operator creates the `nvidia` RuntimeClass in both configurations, and GPU pods use `runtimeClassName: nvidia`.
- The operator's chart renders `CiliumNetworkPolicy` objects with no switch, so it needs Cilium.
- **One owner per cluster.** With the toggle on, a live render refuses a cluster whose operator belongs to another release: cluster-manager's, or one installed by hand. To hand it over, delete that release, then turn the toggle on. `helm template` does not check this. The negative test fixture is `tests/fixtures/gpu-operator-foreign-owner.yaml`.

`make verify-gpu-operator` covers the offline half.

## Identity and secrets

### Tenant identity

Agents are Flux `HelmRelease`s in the kagent namespace. Under a Flux multi-tenancy lockdown, a `HelmRelease` runs as the ServiceAccount it names. Whenever kagent is on, the connectivity chart renders that ServiceAccount: `kagent-flux`, bound to the Role `kagent-flux-agent-releases` in the kagent namespace: the Generic agent chart's Agents and RemoteMCPServers and the Secret verbs of Helm's release storage, nothing else. A HelmRelease that installs another chart as `kagent-flux` fails; it needs a ServiceAccount and Role of its own.

`kagent.fluxServiceAccountName` (default `kagent-flux`) is the single name. The meta chart derives agent-manager's `flux.helmReleaseServiceAccount` and the portal's setting from it. A different value set in the `agent-manager:` block fails the render. `make verify-identity` asserts this.

The platform's own component `HelmRelease`s need no tenant identity in an exempt namespace (`gitops.namespace: flux-giantswarm` on Giant Swarm management clusters). With the bundled Flux engine they run as `agent-platform-flux`.

The admission policy `agent-platform-platform-helmreleases` holds every `HelmRelease` written into the kagent namespace to the shape of an agent release: the agent chart, run as `kagent-flux`, with no `valuesFrom`, `postRenderers` or `targetNamespace`. As a git credential it names a Secret its writer may `get`, or the installation's skills credential; an entry of the agent chart's `skillsGitAuthSecretRefs`, one credential per git host, names the latter for github.com only and the clone Secret of a GitLab instance (`agent-manager.skills.gitHosts`) for that instance only. The meta chart keeps kagent's own `HelmRelease` in its own namespace with `targetNamespace: kagent`, so the policy never sees it. A deployer that puts each workload's `HelmRelease` in its target namespace puts kagent's in the kagent namespace, where the policy would refuse its upgrades. For that layout, set `tenants.platform.kagentRelease`: `name` is that `HelmRelease`'s name, and `writers` lists the identities that write it, as RBAC subjects of kind `User`, `Group` or `ServiceAccount`. The policy admits that one name from those writers. That name from anyone else, and any other `HelmRelease` from those writers, it still holds to an agent release's shape. Set both keys or neither; the render fails otherwise. `make verify-platform-helmreleases` asserts this.

### An organization's own model

An organization brings its own model key: no ModelConfig of the platform is copied into an organization namespace. This comes with `agentPlatformOrganizations.enabled` (and kagent). It needs `llmRouting.enabled` and `llmRouting.modelConfigPolicy.enabled`; the render fails otherwise. In every organization namespace:

- A ModelConfig's provider must be one the listener serves (Anthropic, OpenAI or Mistral in `llmRouting.models`). Its `baseUrl` is filled in with the listener URL, and any other `baseUrl` or provider (Bedrock included) is refused. Every model call of the organization is metered on the listener, and its own key passes through untouched.
- `apiKeySecret` must name a Secret prefixed `tenant-credential-`, of type `Opaque`.

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: tenant-credential-anthropic
  namespace: agents-acme-x7k2q
type: Opaque
stringData:
  ANTHROPIC_API_KEY: <the tenant's key>
---
apiVersion: api.kagent.dev/v1alpha3
kind: ModelConfig
metadata:
  name: acme-sonnet
  namespace: agents-acme-x7k2q
spec:
  provider: Anthropic
  model: claude-sonnet-5-5
  apiKeySecret: tenant-credential-anthropic
  apiKeySecretKey: ANTHROPIC_API_KEY
```

- **Turning routing off** needs `agentPlatformOrganizations.enabled` off first. Then repoint or delete the organization namespaces' ModelConfigs annotated `agent-platform.giantswarm.io/llm-routing-base-url` ([UPGRADE.md](../UPGRADE.md)).
- An organization's key Secret is written by reference; agent-manager's organization tools, which come with the agent-platform release that moves agent-manager's range to giantswarm/agent-manager#294, write it this way, and the Dev Portal's credential form fills the Secret.

### Agent Platform organizations

Credential forms use the explicit `agent-manager.credentials.uiURL` template containing `{operation}` and `{namespace}`; this chart derives no form URL. See [organization credentials](organization-credentials.md) for the release floor, GitOps writes and network policy.

With `components.backstage.enabled`, the connectivity chart writes `agentPlatform.organizations.enabled` in the portal's app-config from `agentPlatformOrganizations.enabled`. One switch controls the operator, agent-manager's organization tools and the portal's Organizations pages. The default `false` also overrides a saved browser opt-in. This needs the Backstage config bridge in [backstage#3393](https://github.com/giantswarm/backstage/pull/3393); earlier images ignore the key. A portal deployed separately needs its own `agentPlatform.organizations.enabled` configuration. Navigation still requires an installation that reports organization support.

`agentPlatformOrganizations.enabled` (off by default; [giantswarm/giantswarm#38891](https://github.com/giantswarm/giantswarm/issues/38891)) installs [agent-platform-operator](https://github.com/giantswarm/agent-platform-operator) (`components.agent-platform-operator`, which follows the switch) into the connectivity release's namespace. The operator reconciles each `Organization` (`security.giantswarm.io/v1alpha1`, cluster-scoped) whose `spec.capabilities.agentPlatform.enabled` is true into the organization namespace `agents-<name>`, labelled `agent-platform.giantswarm.io/organization`, with read-only copies of the curated objects of the kagent namespace, and cleans up a deleted organization behind a finalizer. The operator's [glossary](https://github.com/giantswarm/agent-platform-operator/blob/main/GLOSSARY.md) defines deletion, cleanup and orphaning; existing `erasure.*` Helm keys retain their names for compatibility.

- **The label.** Every policy of the organizations' namespaces and kagent's authorizer select `agent-platform.giantswarm.io/organization`: Substrate's credential-provider grants, the workers' PolicyException, admission policies and network peers, the egress, credential and ModelConfig admission policies, the `llm` listener's base-URL policy, and the namespaces a person's agent list ranges over (`kagent.controller.authorization.namespaceSelector`, derived). Nothing selects the Giant Swarm Organization label `giantswarm.io/organization` for agents, and agent-manager serves the organization tools only while the switch is on. The connectivity chart renders the ClusterRole `agent-platform-tenant-flux` the operator binds an organization's Helm ServiceAccount to.
- **The `Organization` CRD.** A management cluster gets it from the KaaS stack. On a cluster without KaaS, set `agentPlatformOrganizations.organizationCRD.enabled: true` and the meta chart installs it (organization-operator's CRD). It is a value, not detection, and off by default: where the CRD exists under another owner, the release fails. Helm keeps the CRD when the value turns off or the release is uninstalled, because its removal deletes every `Organization`.
- **Who does what to an `Organization`.** `agent-platform:organizations-admin`, bound by a ClusterRoleBinding, creates, changes and deletes them and binds members to `agent-platform:user` or `agent-platform:editor` in the organization namespaces. The operator adds and removes its finalizer and writes the status, and changes nothing else of it. One with the Agent Platform enabled is deleted only with `kustomize.toolkit.fluxcd.io/prune: enabled`. One applied from git is deleted only once its delete pull request merged (`AgentPlatformOrphaned`, reason `DeleteMerged`): agent-manager in mode commit opens that pull request, and where agent-manager does not write its file, a person sets the annotation `agent-platform.giantswarm.io/delete-pull-request` to the URL of the merged pull request that removed the file. Its name must make `public-agents-<name>` a namespace name: at most 49 characters, no dot (an organization enabled before with a longer name is not held). Only the operator creates a namespace named `agents-*` or `public-agents-*` and sets the organization labels and `agent-platform.giantswarm.io/space`. It updates only a namespace that carries both organization labels, with one exception: it brings the organization label back on a namespace whose stored object lost it or has it empty, when the namespace keeps the organization's UID label, the update keeps that UID, and the namespace is `agents-<name>` or `public-agents-<name>` for the label it gets (`agent-platform-organization-operator-namespaces`; agent-platform-operator from 0.7.2, which brings back the `space` label in the same update, [giantswarm/giantswarm#39715](https://github.com/giantswarm/giantswarm/issues/39715)). A namespace without the UID label is not the organization's, and the operator's update of it is refused. A person, a cluster-admin too, still sets none of these labels.
- **The public namespace's admission** ([giantswarm/giantswarm#39641](https://github.com/giantswarm/giantswarm/issues/39641)). An organization's public namespace is `public-agents-<name>`, labelled like `agents-<name>` and with `agent-platform.giantswarm.io/space: public`; the operator writes that label on it and on no other namespace, and a namespace is public only with it. A RoleBinding in an organization namespace binds no `system:` subject, with one exception (`agent-platform-organization-rolebinding-subjects`): the operator's `agent-platform:everyone`, to `agent-platform:platform-user`, with exactly the installation's "everyone" (`tenants.platform.users`, `system:authenticated` by default), in a public namespace. Subjects compare as RBAC identities: a Group or User by its name, a ServiceAccount as its User name. An OIDC group in `tenants.platform.users` stays an ordinary group: admins, member bindings and an organization's files in git may bind it. The connectivity chart grants the operator `bind` on `agent-platform:platform-user` (`agent-platform:organization-everyone`). From agent-platform-operator 0.7.0 the operator keeps `public-agents-<name>` for every organization with the Agent Platform enabled, with no switch, and the meta chart forwards it the list as its `publicNamespace.everyone` ([giantswarm/giantswarm#39702](https://github.com/giantswarm/giantswarm/issues/39702)): every subject of `tenants.platform.users`, an OIDC group too, each with its kind, name and apiGroup, a ServiceAccount without a namespace in the kagent namespace, each RBAC identity once, so the binding passes this admission. An empty `tenants.platform.users` forwards nothing, and the operator binds nobody there. An operator range whose floor is below 0.7.0-rc.1 gets nothing forwarded: the 0.6 chart's schema refuses the key. `agent-platform:platform-user` does not change.
- **Commit mode of the public namespace** ([giantswarm/giantswarm#39707](https://github.com/giantswarm/giantswarm/issues/39707)). With `agentPlatformOrganizations.fluxNamespace` set, the operator keeps a Kustomization and a Flux ServiceAccount for each of an organization's two namespaces, named after it in the Flux namespace. Admission holds both pairs alike, and the path follows the name: `agents-<name>` applies `<fluxPathPrefix><name>` and `public-agents-<name>` applies `<fluxPathPrefix><name>/public`, each as the ServiceAccount of its name into the namespace of its name, from the installation source and key only. A Kustomization's name must be the one of the organization in its `agent-platform.giantswarm.io/organization` label. `agent-platform-organization-flux-writes` holds the `public-agents-*` Flux ServiceAccounts as it holds the `agents-*` ones. Admission does not see the files in git. The private path's own `kustomization.yaml` keeps its `public/` subdirectory out of the private Kustomization, because it lists what Kustomize builds. agent-manager starts each new content path with one. A path without a `kustomization.yaml` gets Flux's generated kustomization, which includes every subdirectory, so the private Kustomization would also apply the public files into `agents-<name>`. That file must not list `public` either: gitops-commit's `layout.Build` adds a written subdirectory to its parent's `kustomization.yaml`, so the writer of `public/` must leave the private path's list as it is. Nothing checks this today.
- **agent-manager reads an organization's Kustomization** ([giantswarm/giantswarm#39600](https://github.com/giantswarm/giantswarm/issues/39600)). With `agentPlatformOrganizations.fluxNamespace` set and agent-manager on (not with a remote target, where the organizations are not proven), the connectivity chart binds agent-manager's ServiceAccount in the Flux namespace to the Role `agent-manager-kustomization-reader`: `get` on Kustomizations and nothing else (no `list`, no `watch`, no other kind). In commit mode agent-manager takes the target of a write in an organization namespace from the organization's own Kustomization (`agents-<name>` or `public-agents-<name>`) only for a release in its inventory. A member (`agent-platform:editor`) may not read that Kustomization, so agent-manager reads it with its ServiceAccount where the member's read is refused, and keeps the member's answer while it may not ([giantswarm/agent-manager#544](https://github.com/giantswarm/agent-manager/pull/544)). RBAC cannot narrow a Role to names by prefix, so the ServiceAccount may read any Kustomization of the Flux namespace by its name, the installation's own ones too. People get no new right. The meta chart derives the ServiceAccount (`agentPlatformOrganizations.kustomizationReader`; an own value fails the render), and `agent-manager.serviceAccount.create: false` without `agent-manager.serviceAccount.name` fails the render, as for the release reader below. From a floor of `components.agent-manager.versionRange` of 4.2.0-rc.20 (its prerelease included, and after `gitops.prereleases` widens the range, which makes `>=4.2.0` admit the earlier release candidates), the meta chart also derives `agent-manager.tenants.fluxNamespace` from `agentPlatformOrganizations.fluxNamespace` while the reader is on ([giantswarm/agent-manager#556](https://github.com/giantswarm/agent-manager/pull/556)): agent-manager then takes an organization's own Kustomization only in the Flux namespace, and its ServiceAccount reads nowhere else, whatever namespace a release's Flux namespace label names. Below that floor, and for a branch build's floor (`X.Y.Z-r<hash>t<time>h<sha>`, whose prerelease says nothing about the values its chart takes), nothing is derived and the render does not fail: the earlier charts refuse the key, and agent-manager takes the Kustomization in the namespace that the label names. An own `agent-manager.tenants.fluxNamespace` fails the render, so there is no other way to set it.
- **connector-manager follows the organizations' Kustomizations** ([giantswarm/agent-platform#1709](https://github.com/giantswarm/agent-platform/issues/1709)). From connector-manager 0.5.0, commit mode commits an organization's connector to the organization's own path ([giantswarm/connector-manager#86](https://github.com/giantswarm/connector-manager/pull/86)). connector-manager finds that path by following the Kustomizations in the Flux namespace (`agents-<name>`, `public-agents-<name>`) into an organization namespace by `spec.targetNamespace`. With connector-manager and muster on, `agentPlatformOrganizations.fluxNamespace` set, no remote target and a floor of `components.connector-manager.versionRange` of 0.5.0 or later, the meta chart derives `connector-manager.namespaces.flux` from `agentPlatformOrganizations.fluxNamespace`. connector-manager's own release then passes `--flux-namespace` and renders a Role in the Flux namespace that lists Kustomizations, bound to connector-manager's ServiceAccount. It runs as the same tenant identity as the connectivity release, which renders agent-manager's reader there. That identity (`gitops.serviceAccountName`, else `agent-platform-flux` with the bundled engine, else the installation's helm-controller) must create Roles and RoleBindings in the Flux namespace and itself hold `list` on Kustomizations there, since Kubernetes lets it grant only rights it holds. `agent-platform-flux` and the fleet's helm-controller are cluster-admin. A custom `gitops.serviceAccountName` without those rights makes the connector-manager release fail. Below that floor nothing is derived and the render does not fail, and an organization namespace has no commit target, as in 0.4.x. An own `connector-manager.namespaces.flux` that differs from the derived value fails the render. Commit mode also needs `github.tokenExchange`, which the chart derives from muster's broker client for connector-manager.
- **agent-manager migrate reads the Kustomizations of its releases** ([giantswarm/giantswarm#39600](https://github.com/giantswarm/giantswarm/issues/39600)). From agent-manager 4.2.0-rc.16 ([giantswarm/agent-manager#546](https://github.com/giantswarm/agent-manager/pull/546)), the migrate run holds a release or chart source as GitOps-owned, and never writes it, only where the Kustomization that its Flux labels name lists it in its inventory. It names the repository of its file from that Kustomization's GitRepository. Labels the run cannot confirm, because the Kustomization is gone, has no inventory yet or may not be read, leave the object unwritten. The run's image is the floor of `components.agent-manager.versionRange`; while that floor is a release without #546, the run counts the labels alone and does not use the right below. The connectivity chart binds the run's ServiceAccount to the Role `<chart>-agent-manager-migrate-flux-reader` in each namespace where those Kustomizations live: `get` on Kustomizations and on GitRepositories, nothing else (no `list`, no `watch`, no other kind, nothing cluster-wide). The namespaces are each of `agentManager.migration.gitopsNamespaces`, where the GitOps-owned agents, the Kustomizations that apply them and their GitRepository live (the fleet: `flux-giantswarm`), and the Flux namespace while the run reads the organization namespaces: the 3.x preflight (`agentManager.migration.preflightSemver`) or the 3.x cut-over (`agentManager.migration.cutover`), not with a remote target. A Kustomization in another namespace stays unread, and its releases stay unwritten. RBAC cannot narrow a Role to the Kustomizations the labels name, so the run may read any Kustomization and GitRepository of those namespaces by name. The pair renders only with the migrate run, and the run's pod template does not change.
- **The run by hand of a connector move** ([giantswarm/giantswarm#39880](https://github.com/giantswarm/giantswarm/issues/39880)). When connectors move from muster's namespace to `public-agents`, agent-manager migrate renames their `server:` selectors (`--moved-connectors`, agent-manager 4.4.0-rc.1 on 4.x and 5.0.0-rc.16 on 5.x). With `agentManager.migration.connectorMove.movedConnectors` set, the connectivity chart renders two suspended CronJobs in the kagent namespace, `<chart>-moved-connectors-dry-run` and `<chart>-moved-connectors`, which only a person starts with `kubectl create job --from=cronjob/…`. They run the main migrate run's pod template with `--moved-connectors` (the dry run also with `--dry-run`), `--organization-namespaces`, from `connectorMove.organizationNamespaces` (`none` when empty), and `--report-configmap=agent-manager-moved-connectors-report`: agent-platform-operator reads only the cut-over's report `agent-manager-migrate-report` for its ready mark, so a move run never sets or removes that mark, and the meta chart fails the render while the operator's `agentChart.migrationReport` names the move's report. The start hook never starts them, and the main run never carries the input: a writing run with it between step 1 of a move and the move would drop a copied `Block` or `Ask`. While the input names organization namespaces (on the agent chart 3.x line only: on 2.x the render fails), the migration's ClusterRole holds the cut-over's writes, with the move's report in place of the cut-over's, and `agent-platform-organization-migrate-scope` holds them to the named namespaces (and the kagent namespace and `public-agents`), to `spec.values` and to the report; outside a cut-over it admits the cut-over's report in the kagent namespace and `public-agents` only. Before migrate starts, an init container asks for a server-side dry run of a ConfigMap of another name in the kagent namespace, and the run stops unless that policy refuses it. The run may read the organizations' Kustomizations in the Flux namespace. The render fails while the input is set and `agentManager.migration.image.tag` is a release without the flag. Where muster's release gets `platformNamespaces` (the organizations on, muster 5.78.0-rc.1 or later on 5.x, 6.0.0-rc.76 or later on 6.x), the meta chart passes the same list to both runs as `--platform-namespaces` ([#1696](https://github.com/giantswarm/agent-platform/issues/1696)): muster keeps the tool names in `public-agents`, so the runs rename only the `server:` selectors and keep every `tool:` selector. They then need agent-manager 4.10.0-rc.1 or later on 4.x, 5.0.0-rc.37 or later on 5.x; a release below that fails the meta render and the connectivity render. UPGRADE.md gives the order of the runs around a move.
- **The switch goes on, not off.** Once `spec.capabilities.agentPlatform.enabled` is true, admission refuses every write that sets it to false or removes it, `spec.capabilities.agentPlatform` or `spec.capabilities`, a cluster-admin's and a git change applied by Flux too (`agent-platform-organization-switch-off`): the Agent Platform cannot be switched off for an organization yet. Nothing erases an organization's Agent Platform and keeps the organization yet: a delete of the `Organization` erases both.
- **The admins.** An organization's admins are the Users and Groups of its `spec.admins`. The operator binds them to `agent-platform:admin` by the RoleBinding `organization-admins` in `agents-<name>`, and deletes that binding when the list is empty. In an organization namespace only the operator writes a RoleBinding to `agent-platform:admin` (`agent-platform-organization-admin-bindings`, a cluster-admin held too): an admin, `agent-platform:organizations-admin` and the organization's files in git bind `agent-platform:user` and `agent-platform:editor` only.
- **Connectors.** In an organization namespace `agent-platform:admin` writes muster's `MCPServer`s (create, update, patch, delete), their approval settings included: the admin is the organization's connector admin. `agent-platform:user` and `agent-platform:editor` only read them. The organization's Flux role, `agent-platform:organization-flux`, writes them too, so a connector committed in commit mode is applied. The Helm role `agent-platform-tenant-flux`, which runs the HelmReleases editors write, does not: no agent chart renders a connector. With the switch on, the render needs muster `5.68.0-rc.1` or later (`agent-platform.muster.outboundSafetyFloor`), which calls an organization's connectors through its outbound guard (giantswarm/giantswarm#39603).
- **The rollout gate.** The switch is off by default for now. It turns on by default once the capz and s3proxy snapshot stores give the operator access.
- **The wiring.** The chart derives the operator's values from the platform's (the `agent-platform-operator` block in `values.yaml` lists them; an own value that differs fails the render): the curated copies, the workers' policies of the network flavour, the agent chart line, the snapshot bucket, the cleanup process's kagent target with its audience (from agent-platform-operator 0.4.0 the worker replica rule also asks the kagent target whether an organization with a ModelConfig and no Agent has a session), `agentPlatformOrganizations.fluxNamespace`, the installation's "everyone" (`publicNamespace.everyone`, from `tenants.platform.users`, above), the platform public namespace (`platformPublicNamespace`, below), and with the Crossplane AWS snapshot store the IRSA role `<store role>-operator`. The snapshot endpoint, path addressing, signing region and credential Secret references follow the configured store. RustFS requires explicit `substrate.rustfs.accessKey` and `substrate.rustfs.secretKey` values when organizations are enabled; the connectivity chart places the pair in a Secret in the operator namespace. The s3proxy credential Secret is available there too. Network policies admit the operator to the selected store API in both flavors.
- **ServiceAccounts of other namespaces.** A RoleBinding in an organization namespace names no ServiceAccount of another namespace (`agent-platform-organization-rolebinding-subjects`), with two exceptions that only the operator writes: the organization's Flux ServiceAccount, and the entries of the operator's `additionalRoleBindings` (derived; the connectivity chart's policies admit each pair from the operator alone). The list is short on purpose: every entry has a written reason and rights on one kind only, so it never becomes a general door into organization namespaces. Each ServiceAccount is bound to one of its own ClusterRoles, by a RoleBinding named after that ClusterRole whose other subjects hold the same ClusterRole:
  - Substrate's credential provider (`k8s-credential-provider`) and the Google access-token plugin, in `ate-system`, each to its Secret reader: they read the Secret an actor's credential names ([giantswarm/agent-platform#1269](https://github.com/giantswarm/agent-platform/issues/1269)).
  - agent-manager's ServiceAccount to `agent-manager-helmrelease-reader`, `get` on HelmReleases only, while agent-manager's tool approval is on and the floor of `components.agent-manager.versionRange` is 4.1.6 or later (not with a remote target): it reads an agent's tool approval settings in the agent's release before it starts a Session, which a member with `agent-platform:user` only or an A2A caller may not read ([giantswarm/giantswarm#39706](https://github.com/giantswarm/giantswarm/issues/39706)). The connectivity chart renders the ClusterRole. People get no new right. `agent-manager.serviceAccount.create: false` without `agent-manager.serviceAccount.name` fails the render: the binding would name the namespace's `default` ServiceAccount, which other pods may use.
  - agent-manager's and connector-manager's ServiceAccounts to `credential-api:manager`, by one RoleBinding, `create` on `operations.credential.giantswarm.io` only, each while it and credential-api are on (not with a remote target): credential-api opens an operation for an organization's model, egress or connector key only where the manager holds that rule in the target namespace ([giantswarm/giantswarm#39284](https://github.com/giantswarm/giantswarm/issues/39284)). The API server serves no such resource, so the binding grants no Kubernetes access; the person still writes the Secret with their own rights. credential-api's chart renders the ClusterRole ([docs/credential-api.md](credential-api.md)).
  - muster's ServiceAccount to `muster-secret-reader`, `get` on Secrets only, while muster is on (not with a remote target): muster reads the key a connector of the organization names in `headersFrom` or a `clientCredentialsSecretRef` and sends it to the connector. Which Secret a connector may name stays with `agent-platform-tenant-credential-refs`; muster's chart grants its read in its own namespace only.
- **The operator's reach.** RBAC cannot select namespaces by label, so `agent-platform-organization-operator-scope` holds the operator's writes of network policies, ResourceQuotas, OCIRepositories, HelmReleases, Agents, AgentTemplates, Harnesses, RemoteMCPServers and WorkerPools to namespaces labelled `agent-platform.giantswarm.io/organization`, and in the platform public namespace `public-agents` (below) to its Harness, WorkerPool, network policy and OCIRepository copies; the platform namespace is read-only to it.
- **The platform public namespace** ([giantswarm/giantswarm#39639](https://github.com/giantswarm/giantswarm/issues/39639)). With the switch on, every installation gets the namespace `public-agents`, a fixed name, where the platform's editors write the agents the platform offers to every person, apart from the kagent namespace, which runs the kagent components and holds the platform's own Secrets. The connectivity chart makes it, with no organization label (no organization policy selects it), kept by Helm. It binds `agent-platform:editor` there for `tenants.platform.editors` and `tenants.platformTeam`, and `agent-platform:admin` for muster's connector admins: the subjects of muster's mcpserver-editor binding (`muster.rbac.mcpServerEditor.subjects` with `tenants.platformTeam` appended, each once; a ServiceAccount without a namespace is of muster's own namespace, `muster.muster.namespace`, else muster's release namespace), which the meta chart derives as `agentPlatformOrganizations.platformPublicAdmins` (an own value fails the render; [giantswarm/giantswarm#39879](https://github.com/giantswarm/giantswarm/issues/39879)). Nobody else: every person (`tenants.platform.users`) is bound there only from the change-over (`platformPublicNamespace.changeOver`, below). The agents' Helm ServiceAccount (`kagent.fluxServiceAccountName`) and agent-manager migrate are bound there as in the kagent namespace. The HelmRelease lock (`agent-platform-platform-helmreleases`), the credential-reference rule (`agent-platform-platform-tenant-credential-refs`) and the `llm` listener's base-URL policy select it by name beside the kagent namespace, and the routing reconcile hook reads both; kagent's own release (`tenants.platform.kagentRelease`) passes in the kagent namespace only. The admins write the shared agents' models, egress policies, credentials and members there and read none of its Secrets; muster serves its `MCPServer`s, the platform team's connectors, from a floor of `components.muster.versionRange` at `5.75.0-rc.1` ([giantswarm/giantswarm#39882](https://github.com/giantswarm/giantswarm/issues/39882)): the chart then derives muster's list `muster.mcpServerNamespaceSelectors`, the organization label and `public-agents` by its name, in place of the single selector, and an own `muster.muster.mcpServerNamespaceSelector` or a list that differs fails the render. muster calls them through its outbound guard and refuses identity fields on them, as in an organization namespace. The connectivity chart binds muster's ServiceAccount to `muster-secret-reader` there (the RoleBinding `agent-platform:muster-secret-reader`) whenever that ClusterRole renders. With the change-over on as well, `tenants.platformTeam` is no longer added to muster's mcpserver-editor binding, and the render fails while `muster.rbac.mcpServerEditor.subjects` names one of its subjects: muster calls the servers of its own namespace without its outbound guard. connector-manager (from 0.3.0) then writes new Public connectors in `public-agents` too (`connector-manager.namespaces.public`, [Connectors](#connectors)), each naming only a `tenant-credential-*` Secret of `public-agents` unless its writer may `get` the Secret (the credential-reference rule below). Below that floor the connectors stay in muster's namespace. A writer without `get` on its Secrets (the admins; not cluster-admins, Flux, the agents' Helm ServiceAccount or this chart's writer) creates or replaces only `tenant-credential-*` Secrets, of type Opaque for every writer (`agent-platform-platform-public-secrets`; its deletes stay allowed; agent-manager's ServiceAccount also updates the installation's skills credential and workspace-manager's applies its `workspace-<name>-sync-credentials`, each by name); binds only `agent-platform:user` and `agent-platform:editor`, no `system:` subject and no ServiceAccount of another namespace, creates no RoleBinding named `agent-platform*`, and changes or deletes no other RoleBinding, none labelled `app.kubernetes.io/managed-by: Helm` (`agent-platform-platform-public-rolebindings`; an `agent-platform:organizations-admin` binds members there only as such an admin); writes no EgressPolicy below the organizations' egress floor (`agent-platform-platform-public-egress-floor`), none that sends a Session's credential (`agent-platform-platform-tenant-session-credentials`) and no Vertex ModelConfig without a Google project ID, location and `apiKeySecret` (`agent-platform-platform-public-vertex`). There a reference passes the credential-reference rule also when it names a `tenant-credential-*` Secret of its namespace other than the installation's skills credential, and that rule holds muster's `MCPServer`s too (`headersFrom` and `clientCredentialsSecretRef`); in the kagent namespace `get` stays the only way. In both namespaces only the platform writes an EgressPolicy that sends a credential of the Session, from a `credentialProvider` or as an `actorJwt`, on a destination or an override (`agent-platform-platform-tenant-session-credentials`): the author has to be allowed to update ValidatingAdmissionPolicies, as the identity that applies this release is, and in `public-agents` agent-platform-operator writes its copies. Agents reference such a policy by name. A Session's muster binding names no provider, so this rule and the organizations' own decide where a person's credential goes. The listener routing rule of organization namespaces does not hold it. agent-platform-operator (from 0.7.0-rc.2, `platformPublicNamespace`) keeps there copies of every Harness of the kagent namespace (`kagent.harness.name` and each `kagent.harnesses[].name`), of the WorkerPool with its ServiceAccount (`platformPublicNamespace.workers.replicas` workers, default 4, while the namespace holds a ModelConfig and an Agent or a session, else 0), of the workers' network policies, and the agent chart's OCIRepository; it writes no binding there. Its workers are held as an organization's: `agent-platform-public-agents-workers` and `-workerpool-copy` select it by name, `substrate-workers-tenants` excepts them for Substrate's controller chain only, and atenet-router, atenet-egress and Substrate's DNS admit them by the namespace's name. The meta chart adds it to kagent's `authorization.includeNamespaces`, agent-manager's `kagent.additionalNamespaces`, and Substrate's credential grants (an atespace `public-agents` entry, `ate-golden`'s `allowedNamespaces`, and the Secret readers' `rbac.namespaces`). The worker parts go once a kagent fork rebase carries a cross-namespace WorkerPool reference ([kagent-dev/kagent#3631](https://github.com/kagent-dev/kagent/pull/3631)).
- **The change-over** ([giantswarm/giantswarm#39703](https://github.com/giantswarm/giantswarm/issues/39703)). `platformPublicNamespace.changeOver` (`false` by default; a later major release makes it the default and removes it) makes `public-agents` the platform's shared place. Both charts take that namespace from one helper, `agent-platform.platformNamespace`: the kagent namespace before the change-over, `public-agents` after it; a place that names the kagent namespace for the kagent components or the curated sources keeps it (`make verify-platform-change-over` lists each). With it on, the default agent's release installs into `public-agents` (Flux uninstalls the one in the kagent namespace); agent-manager's `kagent.namespace`, its managed namespaces, its tool approval entries of the default agent and agent-manager migrate's `KAGENT_NAMESPACE`, kagent's `authorization.includeNamespaces`, klaus-gateway's `a2a.namespace` and derived `a2a.defaultAgent`, the portal's meta agents, model-manager's `kagent.namespace`, workspace-manager's `workspaces.namespace` and `grant.agentNamespace`, the workers' PodDisruptionBudget and `kagent.remoteMcpServers` all name `public-agents`; `agent-platform:everyone` binds `tenants.platform.users` to `agent-platform:platform-user` there and the kagent namespace keeps no binding for people; the kagent namespace's pool runs 0 workers whatever `kagent.substrateWorkerPool.replicas` says. The connectivity chart gets its own `platformPublicNamespace.changeOver` and the managers' `kagent.namespace` derived, only while on, and its guards of `agent-manager.kagent.namespace` and `model-manager.kagent.namespace`, like the meta chart's of `workspace-manager.workspaces.namespace`, compare with the shared place. The render fails with the value on and the organizations off, or an agent-platform-operator floor below 0.7.0-rc.2. UPGRADE.md lists what the installation moves in the same change.
- **The API hostnames.** An organization's EgressPolicy may not name `api.<global.domain>` or an entry of `agentPlatformOrganizations.apiHostnames`.
- **Curated objects.** The operator copies the curated Agents, AgentTemplates and RemoteMCPServers unchanged, and in an organization namespace a skill's `credentialRef`, a `headersFrom` Secret or a muster `MCPServer`'s `clientCredentialsSecretRef` must be a `tenant-credential-*` Secret of the object's namespace for every writer, the operator included (`agent-platform-tenant-credential-refs`). A curated object that names another Secret (the installation's skills credential, say) is refused there, and that organization's reconcile reports it: keep curated objects free of such references.
- **RemoteMCPServers go through muster.** In an organization namespace a `RemoteMCPServer` points at muster's in-cluster MCP URL (scheme, host and port compared exactly) and sends no Secret or ConfigMap value as a header; a literal header such as `X-Muster-Toolset` is fine. For now `agent-platform-tenant-remotemcpserver-target` only audits and warns: any other `RemoteMCPServer` is admitted, its writer gets a warning, the API server's audit log records the request with the `validation.policy.admission.k8s.io/validation_failure` annotation (where the audit policy logs `remotemcpservers.api.kagent.dev`), and `apiserver_validating_admission_policy_check_total{policy="agent-platform-tenant-remotemcpserver-target",enforcement_action="audit"}` counts it. A later release refuses it ([giantswarm/giantswarm#39276](https://github.com/giantswarm/giantswarm/issues/39276)): add such a backend as a muster connector through connector-manager. The kagent namespace is not held.
- **Where a credential may be sent** ([giantswarm/giantswarm#39475](https://github.com/giantswarm/giantswarm/issues/39475)). Kubernetes RBAC decides it: in an organization namespace only `agent-platform:admin` and the organization's Flux write the objects that send a `tenant-credential-*` Secret to a destination, kagent's `ModelConfig`s and `EgressPolicy`s and muster's `MCPServer`s, and the person who writes one decides where its key goes. An `MCPServer` names only `tenant-credential-*` Secrets of its own namespace as `headersFrom` and as either `clientCredentialsSecretRef` (`agent-platform-tenant-credential-refs`, refused for every writer). There is no destination list and no admission policy that compares destinations. A key enters through credential-api's page ([docs/credential-api.md](credential-api.md)), which opens an operation only where the manager's ServiceAccount is bound to `credential-api:manager`.
- **Before you turn it on:** kagent, Agent Substrate, `kagent.fluxServiceAccountName`, `llmRouting.enabled` with a model whose provider the listener serves (Anthropic, Mistral or OpenAI), `llmRouting.modelConfigPolicy.enabled` on an API server that serves `admissionregistration.k8s.io/v1` MutatingAdmissionPolicy, and `global.domain` or `agentPlatformOrganizations.apiHostnames`. The organizations run on agent-platform-operator 0.7 and agent-manager 4, which the default ranges admit (an installation without `gitops.prereleases` gets them with their stable releases), and on klaus-gateway 4.18.10 or later, which starts an organization's Session by the organization's name ([giantswarm/klaus-gateway#616](https://github.com/giantswarm/klaus-gateway/pull/616)). The Dev Portal's organization pages need the portal release of [giantswarm/backstage#3651](https://github.com/giantswarm/backstage/pull/3651).

Model routing also includes dynamically served keyless models, whose bare public virtual names
can take precedence over a provider route. Their concrete workload models must remove
`Authorization`, `X-API-Key` and `Api-Key` through agentgateway's model header policy
([model-manager#494](https://github.com/giantswarm/model-manager/pull/494)). Deploy a release carrying
that fix and raise the model-manager floor before relying on model credential isolation. Static
admission alone does not cover virtual model targets; keep the destinations policy in warning
mode until the installation's prerequisites are met.

### OAuth secrets

The platform Secret `global.identity.existingSecret` carries muster's OAuth keys: `dex-client-secret`, `registration-token`, `oauth-encryption-key` and `valkey-password`. See [install.md](install.md) for its keys and the Dex client. Pre-create the Secret, or ship it in the same release through the top-level `extraObjects: []` list. Inline credentials end up in the `HelmRelease` values. `gitops.forbidInlineSecrets: true` refuses them.

## Bundled components

Every component is switched by `components.<name>.enabled`. The old `valkey.enabled`, `agentgateway.enabled`, `agentSandbox.enabled`, `kagent.enabled` and `klausGateway.enabled` keys fail the render.

### Valkey

`components.valkey.enabled` is on by default. It runs one pod behind the `valkey` Service, which muster's storage URL already points at. Valkey and muster read the password from the same Secret and key (`valkey-password`). Valkey reads the password only at start: when you rotate the Secret, change `valkey.valkey.auth.usersExistingSecretChecksum` in the same change to restart the pod. For an external Valkey, turn the component off and set `muster.muster.oauth.server.storage.valkey.url`.

Model-manager can keep its OAuth state in the platform Valkey. To opt in,
provision a password in `valkey.valkey.auth.usersExistingSecret` and set
`valkey.valkey.auth.aclUsers.model-manager.passwordKey` to its key, or supply
the password through a Secret reference targeting
`valkey.auth.aclUsers.model-manager.password` in
`components.valkey.valuesFromRefs`. Model-manager and Valkey must share a
namespace. The chart derives a separate user, the `<namespace>:model-manager:`
key prefix, and network access to Valkey. The default ACL restricts reads,
writes, and deletes to that prefix. `SCAN` can reveal key names from other
prefixes. The platform sets `model-manager.oauth.storage` when the model-manager
version range starts at `2.2.0-rc.13` or later. Ranges that admit older releases
keep using `model-manager.oauth.authorizationServer.storage`. Explicit storage
settings take precedence. When moving from memory storage, users need to sign
in again.

From `2.2.0-rc.26`, the platform sets `model-manager.jobs.shared` when the
version range excludes older releases, OAuth is enabled, and multiple replicas
use Valkey with a dedicated username and key prefix. Set
`model-manager.jobs.shared: false` to keep jobs local to each replica.

klaus-gateway and the bundled mcp-kubernetes move off Valkey's default user the
same way: declare `valkey.valkey.auth.aclUsers.klaus-gateway` or
`valkey.valkey.auth.aclUsers.mcp-kubernetes` with its `passwordKey` in
`valkey.valkey.auth.usersExistingSecret`, and the client logs in as that user
from the same Secret. klaus-gateway's user reaches only the keys under the base
of its routing prefix (`klaus-gateway:` for the default `klaus-gateway:route:`),
where its reviews, delivery records and Slack locks sit next to the routes, so
an own `klausGateway.routing.valkey.keyPrefix` must end in `route:`. It applies
while `klausGateway.routing.store` is `valkey` on the platform Valkey.
mcp-kubernetes's user reaches only its OAuth store's prefix
(`<namespace>:mcp-kubernetes:`). Below mcp-kubernetes 1.18.0, which has no
named user, mcp-kubernetes stays on the default user and its declared user is
denied everything. Neither user gets pub/sub channels. Add the password to the
Secret before declaring the user: Valkey does not start with a user whose
password is missing.

muster moves the same way: declare `valkey.valkey.auth.aclUsers.muster` with
its `passwordKey`, and muster logs in as `muster` from the same Secret
(`muster.muster.oauth.server.storage.valkey.username`, `existingSecret` and
`secretKeyPassword`; an own username stands). Its user reaches the keys under
its `keyPrefix` (default `muster:`), the one channel
`<keyPrefix>approval:{a}:completed` and the commands muster's installation
guide lists. It applies while muster's store is the platform Valkey and
`components.muster.versionRange` starts at 5.80.0-rc.8 or later; below it
muster stays on the default user and its declared user is denied everything.

credential-api's user is declared the same way,
`valkey.valkey.auth.aclUsers.credential-api` with its `passwordKey`. It reaches
the keys under `credential-api:` and its session store's commands. credential-api
runs in its own namespace and reads its Valkey URL from its own Secret.

The chart sets the permissions of every one of these users: an installation
declares only the user and its `passwordKey`. The metrics exporter still uses
the default user.

For direct GitHub authorization, set `model-manager.github.oauth.client.id` and
`model-manager.github.oauth.client.secretKeyRef.name`.
The referenced Secret key defaults to `clientSecret`. Skill Manager and Workspace
Manager use the same `github.oauth.client` values under their own chart keys. Register
`<model-manager issuer>/connect/github/callback` on that App and
`<model-manager issuer>/connect/github` on the OpenID Provider client.
The default issuer with this option is `https://model-manager.<global.domain>`.
The connectivity chart exposes the connect path and its callback. Tool calls
continue through Muster. Provision a dedicated Valkey user for durable grants.
The legacy broker can stay enabled during the grant overlap on installations
that still use forwarded Dex ID tokens.

The store holds client registrations, deletions and revocations as well as sessions, so it saves every change to an append-only file, written to disk once a second, besides its snapshots (`valkey.valkey.valkeyConfig`). A crash loses at most about a second of changes; with snapshots alone it could lose an hour, and a deleted client or a revoked sign-in would work again after the restart. Valkey started with the append-only file on and none on disk would load nothing, so the `append-only-conversion` init container builds the file from `dump.rdb` first, when the file is missing: the first deploy with it, or after a snapshot is restored onto the volume. It runs the server's own image, `valkey.valkey.image`, whose tag the chart pins. An installation that replaces `valkeyConfig` keeps the append-only file only if its own fragment sets `appendonly yes`.

Neither file survives losing the volume: back it up. Restoring a backup brings back the clients, tokens and revocations of the time it was taken. Keep muster stopped until the state after the backup is established. The audit log is best-effort evidence, not a journal: re-apply the deletions and revocations recorded since the backup only when you can prove the log is complete for that interval (mcp-oauth [snapshot and rollback recovery](https://github.com/giantswarm/mcp-oauth/blob/main/docs/client-management.md#snapshot-and-rollback-recovery)). Otherwise start muster on a new `muster.muster.oauth.server.storage.valkey.keyPrefix` without importing the old records: every client registers again with new credentials and every person signs in again.

### MCP servers

`components.agent-platform-mcps.enabled: true` renders the platform's MCP server CRs from `agent-platform-mcps.mcpServers`. It renders nothing while that list is empty. Everything under `agent-platform-mcps.*` is passed to the [chart](https://github.com/giantswarm/agent-platform-mcps) verbatim, and its schema is strict.

```yaml
components:
  agent-platform-mcps:
    enabled: true
agent-platform-mcps:
  mcpServers:
    - cluster: <cluster>
      group: kubernetes
      url: https://mcp.<cluster>.<base-domain>/mcp
```

### Toolset presets

The chart ships three presets, `infrastructure`, `agent-platform` and `default` (what an agent on chart 4.x gets without a list of its own), under `muster.muster.toolsetPresets`. muster adds `read-only`, `none` and `full` itself. See [toolset-presets.md](toolset-presets.md). `make verify-presets` asserts them.

### Postgres backups

`postgres.enabled` renders the CloudNativePG `Cluster` for kagent. The CNPG operator is a prerequisite. Without `postgres.backup.enabled: true` the database has no backup, and NOTES warns about it.

- `method: plugin` (default) uses the Barman Cloud plugin, which you install next to the operator. It gives continuous WAL archiving and a daily `ScheduledBackup` to `postgres.backup.objectStore`.
- `method: volumeSnapshot` takes CSI snapshots and keeps no WAL archive.
- `postgres.backup.crossplane.*` provisions the object store on AWS or Azure.
- AWS stores retain their bucket, public access block and TLS-only bucket policy on uninstall. Helm keeps their managed resources, and Crossplane management policies exclude `Delete`. This applies to PostgreSQL backups and Substrate snapshots. Bucket lifecycle configurations and IAM roles follow the release lifecycle.
- To restore, bootstrap a second Cluster named `<clusterName>-restore` from the same store. The network policies, the AWS role and the ImageVolume PolicyException expect that name.

`make verify-postgres` checks backup wiring; `make verify-s3-retention` checks AWS retention and the remediation guards.

For a public access block stuck deleting because an SCP denies `s3:PutBucketPublicAccessBlock`, run `hack/orphan-s3-public-access-block.sh --context <context> --bucket <bucket>`. It checks the retained bucket and the block's last observed protection settings, then performs a server-side dry run. Add `--apply` to orphan the AWS block and wait for Crossplane to release its finalizer. The script leaves the bucket and its data in place. It requires `kubectl` and `jq`; verify the AWS block directly with authenticated AWS access after it finishes.

### Agent sandbox

`components.agent-sandbox.enabled: true` installs the agent-sandbox controller and its `Sandbox*` CRDs. The controller has no `securityContext` knob, so a Kyverno mutate policy injects restricted-PSS fields (`agentSandbox.podSecurity.*`, default `auto`, which follows Kyverno). `agentSandbox.podSecurity.enabled: true` without Kyverno fails the render. Where restricted PSS is enforced without Kyverno, leave the component off.

## Ingress topology

The platform has one request path: the agentgateway data plane in front of muster. For the full auth flow, see [authentication.md](authentication.md).

| Path on `muster.<domain>` | Route |
|---|---|
| `/mcp` | public Gateway → agentgateway data plane (`:8080`) → route `agent-platform-mcps` → muster `/mcp` |
| everything else (`/.well-known/*`, `/oauth/*`) | public Gateway → muster |

The data plane's route to muster comes from the agent-platform-mcps component: set `components.agent-platform-mcps.enabled: true` and leave `agent-platform-mcps.agentgateway.viaMuster` at `true`. It renders the route even while `agent-platform-mcps.mcpServers` is empty. The render fails when the agentgateway component is off while muster is on, or when `viaMuster` is `false` while agent-platform-mcps is on. `ingress.mode: muster-direct` still renders but is deprecated and goes in a major release; plan an installation without it.

The two public routes attach to `ingress.parentRefs`. If that is empty they fall back to the chart-owned edge (`gatewayApi.gateway.create`), then to `global.gatewayApi.parentRefs`. With none set, the render fails. Hostnames are `ingress.hostnames`, or `muster.<global.domain>` when unset. `ingress.httpRoute` labels and annotations apply to both routes, with per-route overrides under `muster` and `mcp`.

## Observability

All exporters send to `global.observability.traces.otlp`. By default that is `http://otlp-gateway.kube-system.svc:4317` over gRPC with tenant `giantswarm`. The tenant goes out as the `X-Scope-OrgID` header, or as the pod label `observability.giantswarm.io/tenant` for Substrate and the agentgateway data plane. A component key left at `auto` takes the global value, and an explicit value wins. Egress policies follow the resolved endpoints.

- An empty `endpoint` exports nothing.
- An `X-Scope-OrgID` in `headers` that differs from `tenant` fails the render.
- klaus-gateway and Substrate speak only gRPC, so `http/protobuf` fails while either one takes the endpoint.

`make verify-otlp-global` asserts this.

The kagent controller serves Prometheus metrics on `:8080` (`kagent.controller.metrics`). The kagent chart's own ServiceMonitor follows `global.observability.metrics.serviceMonitor.enabled`.

## Private registry overrides

`global.registry` (default `gsoci.azurecr.io`) and `global.imagePullSecrets` are injected into every component release that takes `global`. These components are not injected (`injectGlobal: false`), and you set their own image keys:

- agent-platform-mcps, kagent-crds, substrate-crds, substrate, google-access-token-credential-provider, agent-sandbox, gpu-operator, gateway-api-crds and dicebear.
- Substrate: `substrate.image.registry`, plus `components.substrate.repository` for its chart.
- agent-sandbox: no image key is forwarded (its release carries no values); mirror its chart with `components.agent-sandbox.repository`.

These charts read their own `image.registry` keys:

- muster: `muster.image.registry`.
- agentgateway controller: `agentgateway.controller.image` in both charts.
- agentgateway data plane: `agentgateway.proxy.image` in the connectivity chart. Move it together with the controller.

To mirror the charts themselves, set `components.<name>.repository`. `make verify-images` asserts that every default image reference is on gsoci.

### The agent chart from a private registry

`agent-manager.agentChart.ociUrl` names the chart every agent renders from. It may be on a private registry with its own port, for example `oci://registry.example.com:5000/charts/agent`. `gitops.mirror.registry` moves it with the other sources.

A registry with a private CA or credentials needs agent-manager 5.0.0 or later. An earlier agent-manager chart refuses `registryConfig`, and its release fails.

```yaml
agent-manager:
  agentChart:
    ociUrl: oci://registry.example.com:5000/charts/agent
    registryConfig:
      secretName: agent-chart-pull   # kubernetes.io/dockerconfigjson
      caSecretName: agent-chart-ca   # key ca.crt
```

The values only name the Secrets. You create them, under the same names, in each namespace that reads them; the chart copies none:

| Namespace | Read by |
|---|---|
| agent-manager's (the release namespace by default) | agent-manager |
| the kagent namespace | the `agent-manager migrate` run, which runs there |
| every namespace with agents | Flux, through the `secretRef` and `certSecretRef` you set on the namespace's agent `OCIRepository` |

In the kagent namespace the run and Flux can share them. If one is missing there, the run goes on as when the registry is unreachable: it validates against the chart built into agent-manager, and its log names the missing file. Create the Secret, then start the run again with `kubectl -n <kagent namespace> create job agent-manager-migrate-rerun-1 --from=cronjob/agent-platform-connectivity-agent-manager-migrate`.

The network policies of agent-manager and of the migrate run open the registry's port:

- **`cilium`**: to the registry alone, by name, or by address when the URL holds an IP address.
- **`kubernetes`**: to the registry alone when the URL holds an IP address. A name cannot be selected in this flavor, so the port opens to the destinations port 443 opens to. For a registry on a private address, use the address in the URL, or list its block in `agentManager.networkPolicy.egress.cidrs`. That list replaces every public destination, so it also needs GitHub's blocks where agents take skills from there.

The chart renders no policy for Flux's source-controller. If your cluster restricts it, open the registry's port there too.

`make verify-agent-chart-registry` asserts this.

## Security

The controller renders the agentgateway data-plane pod, not Helm. The chart patches it through `AgentgatewayParameters` with restricted-PSS `securityContext` fields and `gateway.parameters.serviceType: ClusterIP`. Set `LoadBalancer` there when no front Gateway exposes the data plane.

## CRD lifecycle

CRDs are app-owned. Each component ships its own CRDs, and they upgrade with its release (`components.<name>.versionRange`). The meta chart installs no CRDs.

| CRDs | Shipped by |
|---|---|
| Gateway API | a cluster prerequisite; optional `components.gateway-api-crds` (off by default) |
| `agentgateway.dev` | agentgateway |
| `muster.giantswarm.io` | muster |
| `api.kagent.dev` | kagent-crds, which follows `components.kagent` |
| `ate.dev` | substrate-crds, which follows `components.kagent` |
| `agents.x-k8s.io` | agent-sandbox |
| `serving.kserve.io` | kserve-llmisvc-crd (off by default) |
| `postgresql.cnpg.io` | cloudnative-pg (off by default) |
| `nvidia.com` | gpu-operator (off by default) |

Charts that ship a `crds/` directory get `crds: CreateReplace` on their `HelmRelease`. kagent-crds, substrate-crds, kserve-llmisvc-crd and cloudnative-pg render CRDs as templates instead. The CRDs carry `helm.sh/resource-policy: keep`. Uninstalling a component leaves its CRDs and CRs in place, so delete a CRD explicitly. `helm uninstall` of the meta chart removes no CRD. For migrations from the old standalone CRD chart, see [UPGRADE.md](../UPGRADE.md).

## Compatibility

The platform needs Kubernetes 1.36 or later. Agent Substrate also needs the PodCertificateRequest API, and the render checks for it. The `kubernetes` NetworkPolicy flavor works on any CNI, but it has no entity selectors and no FQDN egress.

### Cluster shape (`auto`)

These knobs default to `auto` and resolve from the API groups the cluster serves:

- `kyvernoPolicies.enabled`: on when `kyverno.io/v1` is served.
- `kyvernoPolicyExceptions.cel.enabled`: on when `policies.kyverno.io/v1/PolicyException` is served, with or without `kyverno.io/v1`. An explicit `kyvernoPolicies.enabled` sets it too.
- `networkPolicy.flavor`: `cilium` when `cilium.io/v2` is served, otherwise `kubernetes`.
- `global.observability.metrics.serviceMonitor.enabled`: on when `monitoring.coreos.com/v1` is served.
- `dicebear.route.enabled`: on when Envoy Gateway's `gateway.envoyproxy.io/v1alpha1` is served.
- `agentSandbox.podSecurity.enabled`: follows Kyverno.

The meta chart resolves them once and passes the answer to every component. An explicit value wins. `helm template` sees only Helm's built-in APIs, so add `--api-versions` for each group to render the fleet shape offline. `make verify-auto` asserts this.

### Kyverno

The connectivity chart renders Kyverno objects only where Kyverno is enabled:

- the agent-sandbox pod-security policy
- five Substrate PolicyExceptions
- the model-serving policies and exception
- the Postgres exception, when `postgres.vector.extensionImage.reference` is set

Exceptions name policies this chart does not own. `kyvernoPolicies.rules` maps each rule to its ClusterPolicy, using the default Giant Swarm names. A cluster with other policy names overrides the map, and a rule missing from it fails the render. Exceptions go to `kyvernoPolicies.policyExceptionNamespace` (default `kube-system`).

Each `kyverno.io/v2` PolicyException has a `policies.kyverno.io/v1` sibling of the same name and match, which applies to the CEL (ValidatingPolicy) versions of the policies. A CEL exception references whole policies, not rules: where a workload violates only some rules of a policy, its CEL sibling excepts the whole policy. Both are release resources, so Helm deletes them when they are no longer rendered. `kyvernoPolicyExceptions.enabled: false` renders neither; `kyvernoPolicyExceptions.legacy.enabled: false` renders the CEL ones alone. Under `auto`, each API group renders where the cluster serves it: the `kyverno.io/v2` exceptions with `kyverno.io/v1`, the CEL ones with `policies.kyverno.io/v1/PolicyException`.

## Development

`make verify-all` runs every offline render assertion, as CI's `test-ingress-modes` job does. Use Helm 3.17.3: `make pinned-helm` downloads it and prints the `HELM=` to pass. `pre-commit run -a` regenerates the schemas and READMEs. The kind-cluster ATS, a required CI check (`execute-chart-tests`), is described in [tests/ats/README.md](../tests/ats/README.md).

The `gitleaks` workflow scans every commit of a pull request, not only the final tree. A literal PEM private-key marker in any commit fails the PR, so tests build PEM-like fixtures from fragments at runtime (see `tests/verify-workspace-grant-key.py`).
