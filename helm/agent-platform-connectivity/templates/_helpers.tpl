{{/* vim: set filetype=mustache: */}}
{{/*
Expand the name of the chart.
*/}}
{{- define "name" -}}
{{- .Chart.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- /*
The helm.sh/chart label: <name>-<version> as a valid label value. A label is at
most 63 characters and must end on an alphanumeric: Helm's `+` build metadata
(helm-controller appends the OCI digest to every chart version it installs,
`3.20.0+8c89e1be4cbf`) becomes `_`, and after the cut every trailing `-`, `.`
and `_` goes — a branch build's long prerelease version (the superseded abs
shape `3.19.1-dev.<branch>.<date>.h<sha>`; gitsemver 3's
`X.Y.Z-r<branch-hash>t<time>h<sha>` holds neither `.` nor `-`, so only the `_`
is left to land on) made the cut land on the `_` once, and the apiserver
rejected every object of the release. tests/verify-labels.py.
*/ -}}
{{- define "chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimAll "-._" -}}
{{- end -}}

{{/*
Common labels
*/}}
{{- define "labels.common" -}}
app: {{ include "name" . | quote }}
{{ include "labels.selector" . }}
app.kubernetes.io/managed-by: {{ .Release.Service | quote }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
application.giantswarm.io/team: {{ index .Chart.Annotations "io.giantswarm.application.team" | quote }}
helm.sh/chart: {{ include "chart" . | quote }}
{{- end -}}

{{/*
The common labels of a pod template: labels.common without helm.sh/chart and
app.kubernetes.io/version. Both change with every chart release; in a pod
template they rolled the workload on every release although nothing of it
changed, so they stay on the objects' own metadata. A workload merges its
selector labels over these.
*/}}
{{- define "labels.podTemplate" -}}
{{- omit (include "labels.common" . | fromYaml) "helm.sh/chart" "app.kubernetes.io/version" | toYaml -}}
{{- end -}}

{{/*
Selector labels
*/}}
{{- define "labels.selector" -}}
app.kubernetes.io/name: {{ include "name" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{/*
Whether a component has a release on this cluster — reads
`components.<name>.enabled`, the single on/off switch. The meta chart forwards
this map (see components: in values.yaml) with the same key path it reads
itself, so the two can never disagree. A component with no `enabled` key is
force-enabled. Emits "true" when on, empty string otherwise.
Usage: include "agent-platform.componentEnabled" (dict "root" $ "name" "kagent")
*/}}
{{- define "agent-platform.componentEnabled" -}}
{{- $root := .root -}}
{{- $c := index $root.Values.components .name -}}
{{- if $c -}}
{{- $on := true -}}
{{- if hasKey $c "enabled" }}{{- $on = $c.enabled }}{{- end }}
{{- if $on }}true{{- end -}}
{{- else -}}
true
{{- end -}}
{{- end -}}

{{/*
Whether an OPTIONAL component is on: "true" when `components.<name>` exists and
is enabled, empty otherwise — unlike componentEnabled, a name absent from the
roster is NOT force-on. For components a chart of this version may not carry
yet (the KServe control plane, model serving), so a guard can defer to them
without asserting they exist.
Usage: include "agent-platform.optionalComponentEnabled" (dict "root" $ "name" "kserve-resources")
*/}}
{{- define "agent-platform.optionalComponentEnabled" -}}
{{- if hasKey (.root.Values.components | default dict) .name -}}
{{- include "agent-platform.componentEnabled" . -}}
{{- end -}}
{{- end -}}

{{/*
The spec fields of a PodDisruptionBudget this chart renders from a knob of the
shape {enabled, minAvailable, maxUnavailable, unhealthyPodEvictionPolicy}
(agentManager.podDisruptionBudget, valkey.podDisruptionBudget,
vmManager.podDisruptionBudget, kagent.substrateWorkerPool.podDisruptionBudget),
with the knob's guards: exactly one of minAvailable / maxUnavailable (an int or a
percentage), and a policy inside the API's enum. The render fails naming the
knob (`path`) — a budget with both fields, or with neither, is refused by the
apiserver only on apply, long after a silent render. Rendered as YAML mapping
entries under `spec:`; the caller provides the indentation and the selector.
Usage: include "agent-platform.podDisruptionBudget.spec" (dict "path" "valkey.podDisruptionBudget" "pdb" .Values.valkey.podDisruptionBudget)
*/}}
{{- define "agent-platform.podDisruptionBudget.spec" -}}
{{- $pdb := .pdb -}}
{{- $hasMin := not (kindIs "invalid" $pdb.minAvailable) -}}
{{- $hasMax := not (kindIs "invalid" $pdb.maxUnavailable) -}}
{{- if and $hasMin $hasMax -}}
{{- fail (printf "%s sets both minAvailable and maxUnavailable; a PodDisruptionBudget takes exactly one" .path) -}}
{{- end -}}
{{- if not (or $hasMin $hasMax) -}}
{{- fail (printf "%s.enabled is true but neither minAvailable nor maxUnavailable is set; set exactly one" .path) -}}
{{- end -}}
{{- with $pdb.unhealthyPodEvictionPolicy -}}
{{- if not (has . (list "IfHealthyBudget" "AlwaysAllow")) -}}
{{- fail (printf "%s.unhealthyPodEvictionPolicy=%q is not a PodDisruptionBudget eviction policy (IfHealthyBudget, AlwaysAllow)" $.path .) -}}
{{- end -}}
{{- end -}}
{{- if $hasMin -}}
minAvailable: {{ $pdb.minAvailable }}
{{- else -}}
maxUnavailable: {{ $pdb.maxUnavailable }}
{{- end }}
{{- with $pdb.unhealthyPodEvictionPolicy }}
unhealthyPodEvictionPolicy: {{ . }}
{{- end }}
{{- end -}}

{{/*
The tenant identity of the agents' Flux HelmReleases: the ServiceAccount name
(kagent.fluxServiceAccountName) while the kagent component is on, "" otherwise.
ONE value, three consumers: templates/kagent/flux-service-account.yaml renders
the ServiceAccount and its RoleBinding from it, the meta chart derives
agent-manager's flux.helmReleaseServiceAccount from the same key, and the
portal's app-config (agentPlatform.fluxServiceAccountName) reads this helper.
Under a multi-tenancy lockdown (helm-controller with --no-cross-namespace-refs
and a rights-less default ServiceAccount; the Flux multi-tenancy admission
policy on Giant Swarm management clusters) a HelmRelease executes as the
ServiceAccount it names and fails without one.
Usage: include "agent-platform.kagent.fluxServiceAccountName" .
*/}}
{{- define "agent-platform.kagent.fluxServiceAccountName" -}}
{{- if (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- dig "fluxServiceAccountName" "" (.Values.kagent | default dict) -}}
{{- end -}}
{{- end -}}

{{/*
The kagent component's Helm release name — the value of the pods'
app.kubernetes.io/instance label the kagent chart stamps, and the name its
fullname helper falls back to when kagent.fullnameOverride is empty. The meta
chart names every component's release after its roster key (components.yaml:
`releaseName: <key>`; the kagent entry's key, chart and values block are all
`kagent`), and this chart is only ever installed by that meta chart. It is NOT
this chart's .Release.Name: under the retired standalone umbrella every subchart
shared one release name, so a selector on .Release.Name happened to match
kagent's pods; under the meta chart each component is its own release and such
a selector matches nothing (the kagent controller metrics Service had no
endpoints, giantswarm/agent-platform#305). Every selector, Service name or
hostname this chart derives for kagent's OWN objects goes through this helper
or agent-platform.kagent.fullname, never through .Release.Name.
Usage: include "agent-platform.kagent.releaseName" .
*/}}
{{- define "agent-platform.kagent.releaseName" -}}
kagent
{{- end -}}

{{/*
The kagent chart's fullname — what it prefixes its Services with
(`<fullname>-controller`, `<fullname>-ui`): kagent.fullnameOverride (pinned to
`kagent` in values.yaml), or, empty, the release name (the chart's fullname
helper collapses `<release>-<chart>` to the release name when the two match, as
they do under the meta chart).
Usage: include "agent-platform.kagent.fullname" .
*/}}
{{- define "agent-platform.kagent.fullname" -}}
{{- .Values.kagent.fullnameOverride | default (include "agent-platform.kagent.releaseName" .) -}}
{{- end -}}

{{/*
Fail the render when a component's on/off toggle is still set the old way, inside
the component's own values block. Those blocks are additionalProperties: true, so
a leftover `enabled` key validates and is then ignored — the component silently
falls back to the `components.<name>.enabled` default, which is off for five of
the six. This turns that into a loud failure naming the new key.
Neither this chart nor the meta chart has a Helm dependency, so no chart default
is ever coalesced into these blocks: a legacy key can only be the operator's and
is reported whatever its value, whether the component is on or off. (An umbrella
that feeds these blocks to real Helm dependencies sees klaus-gateway's own
`enabled: true` default coalesced in while that dependency is on and has to
special-case it; nothing here does.) The removed `mcps:` block needs no entry:
the root schema rejects it already.
*/}}
{{- define "agent-platform.validateLegacyToggles" -}}
{{- $moved := list
      (list "agentgateway" "components.agentgateway.enabled")
      (list "valkey" "components.valkey.enabled")
      (list "kagent" "components.kagent.enabled")
      (list "klausGateway" "components.klaus-gateway.enabled")
      (list "agentSandbox" "components.agent-sandbox.enabled") -}}
{{- $found := list -}}
{{- range $moved -}}
{{- if hasKey (index $.Values (first .) | default dict) "enabled" -}}
{{- $found = append $found (printf "%s.enabled -> %s" (first .) (last .)) -}}
{{- end -}}
{{- end -}}
{{- with $found -}}
{{- fail (printf "component toggles moved into components.<name>.enabled and the old keys are ignored; move %s (see UPGRADE.md)" (join ", " .)) -}}
{{- end -}}
{{- end -}}

{{/*
The kagent block takes any key (its schema skips properties), so a removed
model key would pass the schema and render nothing in silence; refused here
instead.
*/}}
{{- define "agent-platform.validateRemovedModelKeys" -}}
{{- $found := list -}}
{{- range list "providers" "modelConfigs" -}}
{{- if hasKey ($.Values.kagent | default dict) . -}}
{{- $found = append $found (printf "kagent.%s" .) -}}
{{- end -}}
{{- end -}}
{{- with $found -}}
{{- fail (printf "%s: removed, the chart declares no model. Declare each model as a ModelConfig object (api.kagent.dev/v1alpha3) in GitOps next to the agents, and annotate the namespace's default agent-platform.giantswarm.io/is-default-model-config: \"true\"; remove the keys from the values (see UPGRADE.md)" (join ", " .)) -}}
{{- end -}}
{{- end -}}

{{/*
Name of the AgentgatewayParameters CR — defaults to release name.
*/}}
{{- define "agent-platform.parametersName" -}}
{{- default .Release.Name .Values.gateway.parameters.name -}}
{{- end -}}

{{/*
Truthy (emits "true") when the release serves the platform's ingress through
agentgateway: muster is on. agentgateway in front of muster is the only
topology (#252); a release without muster (a serving or runtime slice) has no
ingress topology and renders no data plane. Otherwise emits nothing (empty
string = falsy). Gated templates use:
  {{- if (include "agent-platform.ingress.agentgateway" .) }}
*/}}
{{- define "agent-platform.ingress.agentgateway" -}}
{{- if (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}true{{- end -}}
{{- end -}}

{{/*
Truthy when the agentgateway controller runs in this release: muster's ingress,
or the component on with muster off — the serving slice on a
workload cluster (components.agentgateway.enabled: true, muster off, no edge
Gateway), whose controller serves the models
Gateway and fetches its JWKS. The controller's network policies follow this,
not muster's ingress: a controller without its policy has no egress rule for
the issuer, and one with the edge's policy alone has no route to the public
issuer either. Usage:
  {{- if (include "agent-platform.agentgateway.controller" .) }}
*/}}
{{- define "agent-platform.agentgateway.controller" -}}
{{- if or (include "agent-platform.ingress.agentgateway" .) (include "agent-platform.componentEnabled" (dict "root" . "name" "agentgateway")) -}}true{{- end -}}
{{- end -}}

{{/*
Fully-qualified name of the muster service. Single source of truth: the umbrella
pins muster.fullnameOverride (see values.yaml), which the muster sub-chart uses
verbatim for its Service name. Reading that same key here — rather than
re-deriving the sub-chart's release-name naming algorithm — guarantees the
public route's backendRef and the agent-platform-mcps musterUrl always target
the real muster Service, and turns a misconfiguration into a loud render-time
failure instead of a silent 503.
*/}}
{{- define "agent-platform.musterFullname" -}}
{{- required "muster.fullnameOverride must be set — the umbrella owns muster's public route and its backendRef targets this exact Service name" .Values.muster.fullnameOverride -}}
{{- end -}}

{{/*
Port muster listens on; defaults to 8090. nil-safe: the muster service tree is
owned by the muster release now (not merged into this chart's values), so
.Values.muster.service may be unset.
*/}}
{{- define "agent-platform.musterServicePort" -}}
{{- dig "service" "port" 8090 (.Values.muster | default dict) -}}
{{- end -}}

{{/*
The in-cluster MCP URL of the platform's muster, the endpoint every agent's own
RemoteMCPServer targets: http://<muster Service>.<muster namespace>.svc.cluster.local:<port>/mcp
while the muster component is on, "" otherwise; muster's namespace is
components.muster.targetNamespace, else this release's, which is the
platform's. One name in both charts: the meta chart derives agent-manager's
chart value muster.url from its copy (componentDerivedValues, next to
flux.helmReleaseServiceAccount), which also follows
components.muster.inKagentNamespace; agent-manager hands it to the Generic agent
chart 1.x as muster.url on every agent it composes and reports it in get_info.
The portal sends none (create_agent takes no muster argument), so the app-config
this chart renders carries no muster URL. The agent chart's own default is the
same URL on a default install (muster.fullnameOverride "muster", release
namespace agent-platform, port 8090) — the value exists so an installation
whose muster answers elsewhere changes it in one place.
muster.mcpUrl, when set, is the URL: the meta chart derives it with
agentPlatformOrganizations.enabled from its own copy, which also follows
components.muster.inKagentNamespace and the platform's namespace, so
agent-platform-tenant-remotemcpserver-target compares with the URL the agents
are given.
Usage: include "agent-platform.musterMcpUrl" .
*/}}
{{- define "agent-platform.musterMcpUrl" -}}
{{- if (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- with dig "mcpUrl" "" (.Values.muster | default dict) -}}
{{- . -}}
{{- else -}}
{{- $ns := dig "muster" "targetNamespace" "" (.Values.components | default dict) | default .Release.Namespace -}}
{{- printf "http://%s.%s.svc.cluster.local:%v/mcp" (include "agent-platform.musterFullname" .) $ns (include "agent-platform.musterServicePort" .) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Merged HTTPRoute labels for a named route. The shared base
(ingress.httpRoute.labels) applies to every route; optional per-route overrides
(ingress.httpRoute.<route>.labels) win on key collision, letting a downstream
diverge one route without forking the whole block. Emits nothing when both are
empty. Usage:
  {{- include "agent-platform.httpRouteLabels" (dict "ctx" . "route" "muster") }}
*/}}
{{- define "agent-platform.httpRouteLabels" -}}
{{- $h := .ctx.Values.ingress.httpRoute -}}
{{- $merged := merge (deepCopy (dig .route "labels" dict $h)) ($h.labels | default dict) -}}
{{- with $merged }}{{- toYaml . }}{{- end -}}
{{- end -}}

{{/*
Merged HTTPRoute annotations for a named route — same precedence as
httpRouteLabels (per-route ingress.httpRoute.<route>.annotations override the
shared ingress.httpRoute.annotations). Emits nothing when both are empty.
*/}}
{{- define "agent-platform.httpRouteAnnotations" -}}
{{- $h := .ctx.Values.ingress.httpRoute -}}
{{- $merged := merge (deepCopy (dig .route "annotations" dict $h)) ($h.annotations | default dict) -}}
{{- with $merged }}{{- toYaml . }}{{- end -}}
{{- end -}}

{{/*
Validate the ingress topology (agentgateway in front of muster) and the
dependent toggles it implies. Fails the render with an actionable message when
the configuration is inconsistent. Rendered exactly once via
templates/validate.yaml.
*/}}
{{- define "agent-platform.validateIngress" -}}
{{- $musterEnabled := include "agent-platform.componentEnabled" (dict "root" . "name" "muster") -}}
{{- /* The muster `/` route needs a Gateway; the helper fails the render when
neither ingress.parentRefs, the chart-owned edge nor global.gatewayApi.parentRefs
names one — an empty result would render a route bound to no Gateway, leaving
muster unreachable while install reports success. Only while muster is on: a
release without muster (the serving slice, examples/serving-slice.yaml) renders
no route that could be left unbound and has no edge of its own — its Gateway is
the models Gateway (#490). */ -}}
{{- if $musterEnabled -}}
{{- $_ := include "agent-platform.parentRefs" (dict "ctx" . "override" .Values.ingress.parentRefs "key" "ingress.parentRefs") -}}
{{- end -}}
{{- /* viaMuster is read by the agent-platform-mcps release, so the consistency
check is scoped to that component. */ -}}
{{- if (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-platform-mcps")) -}}
{{- $mcpsVals := index .Values "agent-platform-mcps" | default dict -}}
{{- $viaMuster := dig "agentgateway" "viaMuster" false $mcpsVals -}}
{{- if not (or (eq $viaMuster true) (eq (toString $viaMuster) "true")) -}}
{{- fail "agentgateway in front of muster is the only ingress topology: it requires agent-platform-mcps.agentgateway.viaMuster=true" -}}
{{- end -}}
{{- end -}}
{{- /* Without muster there is no muster ingress the agentgateway toggle has to
agree with: the serving slice beside the platform's release runs no
agentgateway (the installation's own serves it) and on a workload cluster runs
it (the target has no controller of its own). */ -}}
{{- if and $musterEnabled (not (include "agent-platform.componentEnabled" (dict "root" . "name" "agentgateway"))) -}}
{{- fail "components.agentgateway.enabled must be true while muster is on: agentgateway in front of muster is the only ingress topology" -}}
{{- end -}}
{{- /* The public /mcp reaches the data plane, whose only route to muster is
the agent-platform-mcps release's hostless HTTPRoute (viaMuster): without it
/mcp reaches nothing. */ -}}
{{- if and $musterEnabled (not (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-platform-mcps"))) -}}
{{- fail "components.agent-platform-mcps.enabled must be true while muster is on: its HTTPRoute is the agentgateway data plane's only route to muster, so /mcp would reach nothing" -}}
{{- end -}}
{{- end -}}

{{/*
global.domain, or a render failure naming the override key the caller could set
instead. Usage: include "agent-platform.domain" (dict "ctx" . "for" "ingress.hostnames")
*/}}
{{- define "agent-platform.domain" -}}
{{- required (printf "global.domain is empty and %s is not set: set global.domain (hostnames derive from it) or %s" .for .for) .ctx.Values.global.domain -}}
{{- end -}}

{{/*
A public hostname: the per-component override when set, else <prefix>.<global.domain>.
Usage: include "agent-platform.hostname" (dict "ctx" . "prefix" "kagent" "override" $h "key" "kagent.uiRoute.hostname")
*/}}
{{- define "agent-platform.hostname" -}}
{{- if .override -}}
{{- .override -}}
{{- else -}}
{{- printf "%s.%s" .prefix (include "agent-platform.domain" (dict "ctx" .ctx "for" .key)) -}}
{{- end -}}
{{- end -}}

{{/*
Truthy when the chart-owned agentgateway Gateway is also the public edge
(gatewayApi.gateway.create). Every public route then attaches to its HTTPS
listener, and the layer-1 routes that forward a front Gateway to the
agentgateway Service are not rendered: the data plane would proxy to itself.
*/}}
{{/*
The namespaces whose routes the edge's HTTPS listener admits, as a JSON list:
the release namespace, the kagent namespace while kagent.uiRoute renders its
route there (templates/kagent/ui-httproute.yaml), credential-api's namespace
while the component is on (its chart routes its page to this listener), and
gatewayApi.gateway.routeNamespaces.
Usage: include "agent-platform.edgeRouteNamespaces" .
*/}}
{{- define "agent-platform.edgeRouteNamespaces" -}}
{{- $namespaces := list .Release.Namespace -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) .Values.kagent.uiRoute.enabled -}}
{{- $namespaces = append $namespaces (.Values.kagent.namespaceOverride | default .Release.Namespace) -}}
{{- end -}}
{{- if include "agent-platform.optionalComponentEnabled" (dict "root" . "name" "credential-api") -}}
{{- $namespaces = append $namespaces .Values.credentialApi.namespace -}}
{{- end -}}
{{- range $i, $ns := .Values.gatewayApi.gateway.routeNamespaces | default list -}}
{{- if not (and (kindIs "string" $ns) $ns) -}}
{{- fail (printf "gatewayApi.gateway.routeNamespaces[%d] must be a nonempty namespace name" $i) -}}
{{- end -}}
{{- $namespaces = append $namespaces $ns -}}
{{- end -}}
{{- $namespaces | uniq | toJson -}}
{{- end -}}

{{- define "agent-platform.edgeIsDataPlane" -}}
{{- if .Values.gatewayApi.gateway.create -}}true{{- end -}}
{{- end -}}

{{/*
The parentRefs of a public route, as a YAML list: the per-route override when
set, else the chart-owned edge Gateway, else global.gatewayApi.parentRefs.
The edge ref pins the route to the HTTPS listener via sectionName so the
plaintext :8080 listener never serves public hostnames through the edge's
LoadBalancer Service.
Usage: include "agent-platform.parentRefs" (dict "ctx" . "override" $list "key" "ingress.parentRefs")
*/}}
{{- define "agent-platform.parentRefs" -}}
{{- if .override -}}
{{- toYaml .override -}}
{{- else if (include "agent-platform.edgeIsDataPlane" .ctx) -}}
- name: {{ .ctx.Values.gateway.name }}
  namespace: {{ .ctx.Release.Namespace }}
  group: gateway.networking.k8s.io
  kind: Gateway
  sectionName: https
{{- else if .ctx.Values.global.gatewayApi.parentRefs -}}
{{- toYaml .ctx.Values.global.gatewayApi.parentRefs -}}
{{- else -}}
{{- fail (printf "no public Gateway for %s: set global.gatewayApi.parentRefs (the cluster's Gateway), or gatewayApi.gateway.create: true (the chart creates the edge), or %s" .key .key) -}}
{{- end -}}
{{- end -}}

{{/*
HTTPRoute rule timeouts shared by the umbrella-owned routes (ingress.httpRoute.timeouts).
Emits nothing when unset. Usage:
  {{- with (include "agent-platform.routeTimeouts" .) }}
  {{- . | nindent 6 }}
  {{- end }}
*/}}
{{- define "agent-platform.routeTimeouts" -}}
{{- with .Values.ingress.httpRoute.timeouts }}
timeouts:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
HTTPRoute rule timeouts of the agent-manager routes: agentManager.route.timeouts,
else the shared ingress.httpRoute.timeouts. The whole map replaces the shared one,
so a shared backendRequest never meets a shorter request of this route. Usage as
agent-platform.routeTimeouts.
*/}}
{{- define "agent-platform.agentManager.routeTimeouts" -}}
{{- with (.Values.agentManager.route.timeouts | default .Values.ingress.httpRoute.timeouts) }}
timeouts:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
=== Cluster shape ===

The knobs that describe what the cluster can admit — Kyverno policies, the
network-policy flavor, ServiceMonitors/PodMonitors, the agent-sandbox
pod-security policy — accept `auto` (the default): the object renders when its
API group is served. `.Capabilities.APIVersions` is the live discovery under
helm-controller, the Helm CLI and `--dry-run=server`; under `helm template` it
is Helm's built-in set unless `--api-versions` names more, so an offline render
resolves every `auto` to the vanilla shape. An explicit `true|false` (or
`cilium|kubernetes`) always wins over detection.

Under the meta chart (agent-platform) these knobs arrive resolved: it detects
once with the same helpers and forwards concrete values, so the wiring rendered
here and every component's own copy come from one answer. The helpers below
are what a render of this chart on its own uses; on the same cluster they give
the same answer. Templates read the truthy wrappers underneath
(agent-platform.kyvernoPolicies, .kyvernoCelPolicyExceptions,
.networkPolicyFlavor, .serviceMonitor, .agentSandboxPodSecurity,
.modelServingPolicies), never the raw values.
*/}}

{{/*
Resolve one `auto|true|false` knob to the string "true" or "false". `auto`
follows whether .api is served; an explicit boolean (or its string form from
--set-string) is returned as is; anything else fails the render naming .key.
Usage: include "agent-platform.shape.resolve" (dict "root" $ "key" "kyvernoPolicies.enabled" "value" .Values.kyvernoPolicies.enabled "api" "kyverno.io/v1")
*/}}
{{- define "agent-platform.shape.resolve" -}}
{{- $v := .value -}}
{{- if or (kindIs "invalid" $v) (and (kindIs "string" $v) (eq $v "auto")) -}}
{{- if .root.Capabilities.APIVersions.Has .api }}true{{ else }}false{{ end -}}
{{- else if kindIs "bool" $v -}}
{{- if $v }}true{{ else }}false{{ end -}}
{{- else if or (eq (toString $v) "true") (eq (toString $v) "false") -}}
{{- toString $v -}}
{{- else -}}
{{- fail (printf "%s must be one of auto, true, false (got %v)" .key $v) -}}
{{- end -}}
{{- end -}}

{{/*
kyvernoPolicies.enabled resolved: "true" when Kyverno policies render (auto:
kyverno.io/v1 served).
*/}}
{{- define "agent-platform.shape.kyvernoPolicies" -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "kyvernoPolicies.enabled" "value" .Values.kyvernoPolicies.enabled "api" "kyverno.io/v1") -}}
{{- end -}}

{{/*
kyvernoPolicyExceptions.cel.enabled resolved: "true" when the
policies.kyverno.io/v1 PolicyExceptions render. `auto` follows
kyvernoPolicies.enabled: an explicit true / false there forces these too; left
at `auto`, they render when policies.kyverno.io/v1/PolicyException is served,
whether or not kyverno.io/v1 is (Kyverno serves the two APIs independently).
Under the meta chart this arrives resolved, next to kyvernoPolicies.enabled.
*/}}
{{- define "agent-platform.shape.kyvernoCelPolicyExceptions" -}}
{{- $v := dig "cel" "enabled" "auto" (.Values.kyvernoPolicyExceptions | default dict) -}}
{{- if or (kindIs "invalid" $v) (and (kindIs "string" $v) (eq $v "auto")) -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "kyvernoPolicies.enabled" "value" .Values.kyvernoPolicies.enabled "api" "policies.kyverno.io/v1/PolicyException") -}}
{{- else -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "kyvernoPolicyExceptions.cel.enabled" "value" $v "api" "policies.kyverno.io/v1/PolicyException") -}}
{{- end -}}
{{- end -}}

{{/*
networkPolicy.flavor resolved: "cilium" or "kubernetes" (auto: cilium when
cilium.io/v2 is served, else kubernetes).
*/}}
{{- define "agent-platform.shape.networkPolicyFlavor" -}}
{{- $f := .Values.networkPolicy.flavor -}}
{{- if or (kindIs "invalid" $f) (eq (toString $f) "auto") -}}
{{- if .Capabilities.APIVersions.Has "cilium.io/v2" }}cilium{{ else }}kubernetes{{ end -}}
{{- else if or (eq (toString $f) "cilium") (eq (toString $f) "kubernetes") -}}
{{- toString $f -}}
{{- else -}}
{{- fail (printf "networkPolicy.flavor must be one of auto, cilium, kubernetes (got %v)" $f) -}}
{{- end -}}
{{- end -}}

{{/*
global.observability.metrics.serviceMonitor.enabled resolved: "true" when the
monitor objects render (auto: monitoring.coreos.com/v1 served).
*/}}
{{- define "agent-platform.shape.serviceMonitor" -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "global.observability.metrics.serviceMonitor.enabled" "value" .Values.global.observability.metrics.serviceMonitor.enabled "api" "monitoring.coreos.com/v1") -}}
{{- end -}}

{{/*
agentSandbox.podSecurity.enabled resolved: "true" when the agent-sandbox
pod-security ClusterPolicy renders. It is a Kyverno mutate policy, so `auto`
follows the RESOLVED kyvernoPolicies.enabled (an explicit
kyvernoPolicies.enabled: false switches it off with the rest; the
"podSecurity requires kyvernoPolicies" guard then never fires on auto).
*/}}
{{- define "agent-platform.shape.agentSandboxPodSecurity" -}}
{{- $v := dig "podSecurity" "enabled" "auto" (.Values.agentSandbox | default dict) -}}
{{- if or (kindIs "invalid" $v) (and (kindIs "string" $v) (eq $v "auto")) -}}
{{- include "agent-platform.shape.kyvernoPolicies" . -}}
{{- else -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "agentSandbox.podSecurity.enabled" "value" $v "api" "kyverno.io/v1") -}}
{{- end -}}
{{- end -}}

{{/*
modelServing.policies.enabled resolved: "true" when the model-serving Kyverno
cache policies render. They are Kyverno mutate policies, so `auto` follows the
RESOLVED kyvernoPolicies.enabled, like the agent-sandbox pod-security policy;
an explicit true with kyvernoPolicies.enabled false fails the render
(templates/model-serving/validate.yaml).
*/}}
{{- define "agent-platform.shape.modelServingPolicies" -}}
{{- $v := dig "policies" "enabled" "auto" (.Values.modelServing | default dict) -}}
{{- if or (kindIs "invalid" $v) (and (kindIs "string" $v) (eq $v "auto")) -}}
{{- include "agent-platform.shape.kyvernoPolicies" . -}}
{{- else -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "modelServing.policies.enabled" "value" $v "api" "kyverno.io/v1") -}}
{{- end -}}
{{- end -}}

{{/*
kagent.controller.vpa.enabled resolved: "true" when the kagent controller's
VerticalPodAutoscaler renders (templates/kagent/controller-vpa.yaml). `auto`
follows whether autoscaling.k8s.io/v1 is served — the VPA CRD is not part of
Kubernetes conformance; an explicit true / false wins.
*/}}
{{- define "agent-platform.shape.kagentControllerVpa" -}}
{{- $vpa := dig "controller" "vpa" nil (.Values.kagent | default dict) -}}
{{- /* The block itself is the switch: an installation that deletes
kagent.controller.vpa — or the whole kagent.controller block — has no knob to
resolve and gets no object, the same answer as enabled: false. A null set at
either layer deletes the key rather than passing it on, so this is the shape
the chart sees, and reading .enabled off it would dereference nothing. */ -}}
{{- if not (kindIs "map" $vpa) -}}
false
{{- else -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "kagent.controller.vpa.enabled" "value" (dig "enabled" "auto" $vpa) "api" "autoscaling.k8s.io/v1") -}}
{{- end -}}
{{- end -}}

{{/*
Truthy (emits "true") when the kyverno.io objects render. Gated templates use:
  {{- if (include "agent-platform.kyvernoPolicies" .) }}
*/}}
{{- define "agent-platform.kyvernoPolicies" -}}
{{- if eq (include "agent-platform.shape.kyvernoPolicies" .) "true" -}}true{{- end -}}
{{- end -}}

{{/*
Truthy (emits "true") when the policies.kyverno.io/v1 PolicyExceptions render.
Gated templates use:
  {{- if (include "agent-platform.kyvernoCelPolicyExceptions" .) }}
*/}}
{{- define "agent-platform.kyvernoCelPolicyExceptions" -}}
{{- if eq (include "agent-platform.shape.kyvernoCelPolicyExceptions" .) "true" -}}true{{- end -}}
{{- end -}}

{{/*
The network-policy flavor every policy template branches on: "cilium" or
"kubernetes". Gated templates use:
  {{- if eq (include "agent-platform.networkPolicyFlavor" .) "cilium" }}
*/}}
{{- define "agent-platform.networkPolicyFlavor" -}}
{{- include "agent-platform.shape.networkPolicyFlavor" . -}}
{{- end -}}

{{/*
Truthy when the umbrella renders its ServiceMonitor / PodMonitor objects
(global.observability.metrics.serviceMonitor.enabled, default auto). The
per-component keys underneath (kagent.serviceMonitor.*) keep working.
*/}}
{{- define "agent-platform.serviceMonitor" -}}
{{- if eq (include "agent-platform.shape.serviceMonitor" .) "true" -}}true{{- end -}}
{{- end -}}

{{/*
Truthy when the agent-sandbox pod-security ClusterPolicy renders
(agentSandbox.podSecurity.enabled, default auto).
*/}}
{{- define "agent-platform.agentSandboxPodSecurity" -}}
{{- if eq (include "agent-platform.shape.agentSandboxPodSecurity" .) "true" -}}true{{- end -}}
{{- end -}}

{{/*
Truthy when the model-serving Kyverno cache policies render
(modelServing.policies.enabled, default auto).
*/}}
{{- define "agent-platform.modelServingPolicies" -}}
{{- if eq (include "agent-platform.shape.modelServingPolicies" .) "true" -}}true{{- end -}}
{{- end -}}

{{/*
Truthy when the kagent controller's VerticalPodAutoscaler renders
(kagent.controller.vpa.enabled, default auto).
*/}}
{{- define "agent-platform.kagentControllerVpa" -}}
{{- if eq (include "agent-platform.shape.kagentControllerVpa" .) "true" -}}true{{- end -}}
{{- end -}}

{{/*
The data-plane container's env as a JSON list: gateway.parameters.dataPlaneEnv,
in order, with the `auto` value of OTEL_EXPORTER_OTLP_ENDPOINT and
OTEL_EXPORTER_OTLP_PROTOCOL taken from global.observability.traces.otlp (the
endpoint entry dropped when that endpoint is empty; an empty protocol is grpc),
and OTEL_EXPORTER_OTLP_HEADERS from its headers appended when they are set and
the list names no such entry. An entry set to anything else wins. The tenant is
not a header here: the data plane's tenant is its pod label
(gateway.parameters.podLabels). The meta chart resolves the same `auto` values
before it forwards the list (agent-platform.shape.otlp there).
Usage: include "agent-platform.dataPlaneEnv" . | fromJsonArray
*/}}
{{- define "agent-platform.dataPlaneEnv" -}}
{{- $otlp := dig "observability" "traces" "otlp" dict (.Values.global | default dict) | default dict -}}
{{- $derived := dict "OTEL_EXPORTER_OTLP_ENDPOINT" (dig "endpoint" "" $otlp | default "" | toString | trim) "OTEL_EXPORTER_OTLP_PROTOCOL" (dig "protocol" "" $otlp | default "grpc" | toString) -}}
{{- $env := list -}}
{{- $names := dict -}}
{{- range (.Values.gateway.parameters.dataPlaneEnv | default list) -}}
{{- $name := toString .name -}}
{{- $_ := set $names $name true -}}
{{- if and (hasKey $derived $name) (eq (toString .value) "auto") -}}
{{- with (index $derived $name) -}}{{- $env = append $env (dict "name" $name "value" .) -}}{{- end -}}
{{- else -}}
{{- $env = append $env . -}}
{{- end -}}
{{- end -}}
{{- $headers := dig "headers" dict $otlp | default dict -}}
{{- if and $headers (not (hasKey $names "OTEL_EXPORTER_OTLP_HEADERS")) -}}
{{- $pairs := list -}}
{{- range $key, $value := $headers -}}{{- $pairs = append $pairs (printf "%s=%s" $key $value) -}}{{- end -}}
{{- $env = append $env (dict "name" "OTEL_EXPORTER_OTLP_HEADERS" "value" (join "," $pairs)) -}}
{{- end -}}
{{- $env | toJson -}}
{{- end -}}

{{/*
The OTLP endpoint and protocol the data plane exports to, as JSON
{endpoint, protocol}: the OTEL_EXPORTER_OTLP_ENDPOINT / _PROTOCOL entries of the
data-plane env (agent-platform.dataPlaneEnv). An empty endpoint means no export.
Usage: include "agent-platform.dataPlaneOtlp" . | fromJson
*/}}
{{- define "agent-platform.dataPlaneOtlp" -}}
{{- $endpoint := "" -}}
{{- $protocol := "" -}}
{{- range (include "agent-platform.dataPlaneEnv" . | fromJsonArray) -}}
{{- if eq .name "OTEL_EXPORTER_OTLP_ENDPOINT" -}}{{- $endpoint = .value | default "" -}}{{- end -}}
{{- if eq .name "OTEL_EXPORTER_OTLP_PROTOCOL" -}}{{- $protocol = .value | default "" -}}{{- end -}}
{{- end -}}
{{- dict "endpoint" ($endpoint | toString | trim) "protocol" ($protocol | default "grpc" | toString | lower) | toJson -}}
{{- end -}}

{{/*
global.identity.issuerUrl, or a render failure. Usage:
  include "agent-platform.issuerUrl" (dict "ctx" . "for" "the kagent JWT policy")
*/}}
{{- define "agent-platform.issuerUrl" -}}
{{- required (printf "global.identity.issuerUrl is empty but %s needs the login issuer" .for) .ctx.Values.global.identity.issuerUrl -}}
{{- end -}}

{{/*
Guards on the global.* contract. Rendered once via templates/validate.yaml.
*/}}
{{- define "agent-platform.validateGlobal" -}}
{{- if .Values.gatewayApi.gateway.create -}}
{{- if not (include "agent-platform.ingress.agentgateway" .) -}}
{{- fail "gatewayApi.gateway.create is true but muster is off: the chart-owned edge is the agentgateway data-plane Gateway in front of muster" -}}
{{- end -}}
{{- if not .Values.gatewayApi.gateway.tls.secretName -}}
{{- fail "gatewayApi.gateway.create is true but gatewayApi.gateway.tls.secretName is empty: the HTTPS listener for *.<global.domain> needs the wildcard certificate Secret" -}}
{{- end -}}
{{- $_ := include "agent-platform.domain" (dict "ctx" . "for" "gatewayApi.gateway.create") -}}
{{- end -}}
{{- /* The muster chart reads its own OIDC keys; a value that disagrees with
global.identity would give two components two different logins. Checked only
where both sides are set, so installs that ignore global.identity are
untouched. */ -}}
{{- if .Values.muster.enabled -}}
{{- $server := dig "muster" "oauth" "server" dict (.Values.muster | default dict) -}}
{{- if and ($server.enabled | default false) .Values.global.identity.issuerUrl -}}
{{- $dex := $server.dex | default dict -}}
{{- if and $dex.issuerUrl (ne $dex.issuerUrl .Values.global.identity.issuerUrl) -}}
{{- fail (printf "muster.muster.oauth.server.dex.issuerUrl (%s) differs from global.identity.issuerUrl (%s); the platform has one OpenID Provider" $dex.issuerUrl .Values.global.identity.issuerUrl) -}}
{{- end -}}
{{- if and $dex.clientId .Values.global.identity.clientId (ne $dex.clientId .Values.global.identity.clientId) -}}
{{- fail (printf "muster.muster.oauth.server.dex.clientId (%s) differs from global.identity.clientId (%s)" $dex.clientId .Values.global.identity.clientId) -}}
{{- end -}}
{{- if and $server.existingSecret .Values.global.identity.existingSecret (ne $server.existingSecret .Values.global.identity.existingSecret) -}}
{{- fail (printf "muster.muster.oauth.server.existingSecret (%s) differs from global.identity.existingSecret (%s)" $server.existingSecret .Values.global.identity.existingSecret) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Cilium DNS egress rule for kube-dns and node-local-dns.
CoreDNS is labeled k8s-app: kube-dns upstream (kubeadm) and k8s-app: coredns
on Giant Swarm clusters; match both so either fleet shape resolves.
Rendered as a YAML list item; the caller must provide the surrounding `egress:` key.
*/}}
{{- define "agent-platform.dnsEgress" -}}
- toEndpoints:
    - matchLabels:
        io.kubernetes.pod.namespace: kube-system
        k8s-app: kube-dns
    - matchLabels:
        io.kubernetes.pod.namespace: kube-system
        k8s-app: coredns
    - matchLabels:
        io.kubernetes.pod.namespace: kube-system
        k8s-app: k8s-dns-node-cache
  toPorts:
    - ports:
        - port: "1053"
          protocol: UDP
        - port: "1053"
          protocol: TCP
        - port: "53"
          protocol: UDP
        - port: "53"
          protocol: TCP
{{- end -}}

{{/*
Truthy (emits "true") when LLM routing is on, i.e. the chart renders the `llm`
listener and the routing resources that carry agent inference traffic to the
provider. Otherwise emits nothing (empty string = falsy). Gated templates use:
  {{- if (include "agent-platform.llmRouting" .) }}
*/}}
{{- define "agent-platform.llmRouting" -}}
{{- if .Values.llmRouting.enabled -}}true{{- end -}}
{{- end -}}

{{/*
Truthy when this chart routes ModelConfigs through the LLM listener, routing on
or off: kagent is a component, the modelconfig-llm-routing policies are wanted
(llmRouting.modelConfigPolicy) and the API server serves their GA group. With
routing on the policies render (templates/llm/modelconfig-policy.yaml); either
way the reconcile hook runs (templates/llm/modelconfig-routing-hook.yaml),
which takes a baseUrl the policies wrote back off a ModelConfig once the
listener no longer serves it.
*/}}
{{- define "agent-platform.llmRouting.modelConfigs" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) .Values.llmRouting.modelConfigPolicy.enabled (.Capabilities.APIVersions.Has "admissionregistration.k8s.io/v1/MutatingAdmissionPolicy") -}}true{{- end -}}
{{- end -}}

{{/*
The annotation that marks a ModelConfig's baseUrl as the listener URL this
chart wrote (the modelconfig-llm-routing policies, the reconcile hook), with the
URL as its value: the hook removes exactly such a baseUrl once routing is off,
and never one an operator set.
*/}}
{{- define "agent-platform.llmRouting.baseUrlMark" -}}agent-platform.giantswarm.io/llm-routing-base-url{{- end -}}

{{/*
Truthy when the LLM endpoint is also published outside the cluster
(llmRouting.external).
*/}}
{{- define "agent-platform.llmRouting.external" -}}
{{- if and (include "agent-platform.llmRouting" .) .Values.llmRouting.external.enabled -}}true{{- end -}}
{{- end -}}

{{/*
Truthy when the external LLM route needs a data-plane listener of its own
(llmRouting.external.listener): behind a public Gateway, which forwards the
hostname there. The external route matches `/` (a root model route), and the
agentgateway controller refuses one on a listener with directly attached
models (ModelRoutingConflict), which the LLM listener has. With the chart's
own edge the route is on the HTTPS listener instead, and this is empty.
*/}}
{{- define "agent-platform.llmRouting.externalListener" -}}
{{- if and (include "agent-platform.llmRouting.external" .) (not (include "agent-platform.edgeIsDataPlane" .)) -}}true{{- end -}}
{{- end -}}

{{/*
The public hostname of the external LLM endpoint: <llmRouting.external.hostPrefix>.<global.domain>.
*/}}
{{- define "agent-platform.llmRouting.externalHost" -}}
{{- include "agent-platform.hostname" (dict "ctx" . "prefix" .Values.llmRouting.external.hostPrefix "override" "" "key" "llmRouting.external.hostPrefix") -}}
{{- end -}}

{{/*
A rate-limit list (dict "root" . "limits" <list>) as YAML, each entry's key
rendered through tpl so it may name the chart's own predicates
(agent-platform.substrate.egressCall).
*/}}
{{- define "agent-platform.llmRouting.rateLimits" -}}
{{- $out := list -}}
{{- range .limits -}}
{{- $entry := deepCopy . -}}
{{- with $entry.key -}}
{{- $_ := set $entry "key" (tpl . $.root) -}}
{{- end -}}
{{- $out = append $out $entry -}}
{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
What a model of the LLM endpoint attaches to, as a YAML list of parent
references: the data-plane Gateway's LLM listener directly (no path prefix: a
listener-attached model matches the serving endpoints, /v1/messages,
/v1/chat/completions, ..., and those outrank the agent-platform-mcps
catch-all), and the external route with llmRouting.external — the same list
the LLMEndpoint document hands model-manager for the served models
(templates/llm/llm-endpoint.yaml, spec.parentRefs).
*/}}
{{- define "agent-platform.llmRouting.modelParents" -}}
- group: gateway.networking.k8s.io
  kind: Gateway
  name: {{ .Values.gateway.name }}
  namespace: {{ .Release.Namespace }}
  sectionName: {{ .Values.llmRouting.listener.name }}
{{- if (include "agent-platform.llmRouting.external" .) }}
- group: gateway.networking.k8s.io
  kind: HTTPRoute
  name: {{ include "name" . }}-llm-external
  namespace: {{ .Release.Namespace }}
{{- end }}
{{- end -}}

{{/*
The API-key source of the external LLM endpoint's policy, as YAML: the set ones
of llmRouting.external.apiKeys (secretRef with a name, a selector with labels);
validateLlmRouting holds it to exactly one.
*/}}
{{- define "agent-platform.llmRouting.apiKeySource" -}}
{{- $k := .Values.llmRouting.external.apiKeys | default dict -}}
{{- $out := dict -}}
{{- with (dig "secretRef" "name" "" $k) }}{{- $_ := set $out "secretRef" (dict "name" .) -}}{{- end -}}
{{- with (dig "secretSelector" "matchLabels" dict $k) }}{{- $_ := set $out "secretSelector" (dict "matchLabels" .) -}}{{- end -}}
{{- with (dig "configMapSelector" "matchLabels" dict $k) }}{{- $_ := set $out "configMapSelector" (dict "matchLabels" .) -}}{{- end -}}
{{- toYaml $out -}}
{{- end -}}

{{/*
The providers whose ModelConfigs ride the LLM listener, as a JSON list: every
llmRouting.models entry's provider that has a baseUrl in ModelConfigSpec
(agent-platform.modelConfigBaseUrlKey), lower-cased, once each, in the entries'
order (["anthropic","openai"]). The MutatingAdmissionPolicies point a
ModelConfig of such a provider at the listener; a ModelConfig of any other
provider keeps its own path.
Usage: include "agent-platform.llmRouting.providers" . | fromJsonArray
*/}}
{{- define "agent-platform.llmRouting.providers" -}}
{{- $out := list -}}
{{- range .Values.llmRouting.models -}}
{{- $p := lower .provider -}}
{{- if and (include "agent-platform.modelConfigBaseUrlKey" $p) (not (has $p $out)) -}}
{{- $out = append $out $p -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The baseUrl a ModelConfig of a provider (any case) reaches the LLM listener at:
agent-platform.llmBaseUrl plus the path the provider's client expects in its
base URL. The OpenAI clients (the kagent runtime's and codex's) append
`/responses` or `/chat/completions` to a base that ends in its version, as
https://api.openai.com/v1 does, so an OpenAI ModelConfig takes `/v1`; the
Anthropic client appends `/v1/messages` and the Gemini client
`/v1beta/models/<model>:generateContent` to the bare origin, paths the
listener's model router classifies.
*/}}
{{- define "agent-platform.llmListenerUrl" -}}
{{- $root := .root -}}
{{- $suffix := dict "openai" "/v1" -}}
{{- printf "%s%s" (include "agent-platform.llmBaseUrl" $root) (dig (lower .provider) "" $suffix) -}}
{{- end -}}

{{/*
Truthy (emits "true") when a policy of this chart verifies a bearer JWT on a
route of the data-plane Gateway: the kagent controller route's or agent-manager's
(each template's own gate, repeated here). Only such a
request carries `jwt.<claim>` when the metric labels are evaluated.
*/}}
{{- define "agent-platform.jwtRouteRendered" -}}
{{- $k := dig "controllerRoute" dict (.Values.kagent | default dict) -}}
{{- $a := dig "route" dict (.Values.agentManager | default dict) -}}
{{- if or (and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (dig "enabled" false $k) (dig "jwtAuthentication" "enabled" false $k)) (and (include "agent-platform.agentManager.enabled" .) (dig "enabled" false $a) (dig "jwtAuthentication" "enabled" false $a)) -}}true{{- end -}}
{{- end -}}

{{/*
The `add` list of the Gateway's one frontend.metrics policy
(templates/agentgateway/metrics-policy.yaml), as YAML, from gateway.metricLabels:
a map keyed by label name, each entry {expression, enabled}, in name order. The
expression goes through tpl (the default `user` entry includes
agent-platform.kagent.userIdClaim, which refuses a claim that is no CEL
identifier). An entry whose expression reads `jwt` — `jwt.<claim>` or
`jwt["<claim>"]` — is kept only while a route of the Gateway verifies a bearer
(agent-platform.jwtRouteRendered). The schema holds every entry's shape; the
guards here fail the render naming the entry: a missing, empty or multi-line
expression, a name that is not a Prometheus label name, one the data plane's
own series carry (a duplicate label name fails the whole scrape), one the
scrape adds (stored as exported_<name>) or one starting with __ — checked on
held entries too — and more than 16 enabled entries (the CRD's limit).
Usage: include "agent-platform.metricLabels" . | fromYamlArray
*/}}
{{- define "agent-platform.metricLabels" -}}
{{- $root := . -}}
{{- $jwtRoute := include "agent-platform.jwtRouteRendered" . -}}
{{- $apiKeyRoute := include "agent-platform.llmRouting.external" . -}}
{{- /* The data plane's own labels (agentgateway telemetry/metrics.rs) and the scrape's. */ -}}
{{- $reserved := list "bind" "gateway" "listener" "route" "route_rule" "backend" "protocol" "method" "status" "reason" "gen_ai_operation_name" "gen_ai_system" "gen_ai_request_model" "gen_ai_response_model" "gen_ai_token_type" "resource_type" "server" "resource" -}}
{{- $scrape := list "namespace" "pod" "instance" "job" "container" "service" "endpoint" -}}
{{- $labels := list -}}
{{- $enabled := 0 -}}
{{- range $name, $entry := (.Values.gateway.metricLabels | default dict) -}}
{{- $entry = $entry | default dict -}}
{{- if dig "enabled" true $entry -}}
{{- $enabled = add1 $enabled -}}
{{- if not (regexMatch "^[a-zA-Z_][a-zA-Z0-9_]*$" $name) -}}
{{- fail (printf "metric label %q (gateway.metricLabels) is not a Prometheus label name ([a-zA-Z_][a-zA-Z0-9_]*); the scrape of the data plane would fail and every metric of it be lost" $name) -}}
{{- end -}}
{{- if hasPrefix "__" $name -}}
{{- fail (printf "metric label %q (gateway.metricLabels) starts with __, which Prometheus reserves for its internals and drops after relabeling; the label would never be stored" $name) -}}
{{- end -}}
{{- if has $name $reserved -}}
{{- fail (printf "metric label %q (gateway.metricLabels) is one the data plane already puts on its series (%s); a duplicate label name fails the whole scrape and every metric of the data plane is lost" $name (join ", " $reserved)) -}}
{{- end -}}
{{- if has $name $scrape -}}
{{- fail (printf "metric label %q (gateway.metricLabels) is one the scrape adds to every series (%s); Prometheus would keep its own and store the policy's as exported_%s" $name (join ", " $scrape) $name) -}}
{{- end -}}
{{- $raw := toString (dig "expression" "" $entry) -}}
{{- if not $raw -}}
{{- fail (printf "gateway.metricLabels.%s has no expression; every entry is {expression: <one-line CEL>, enabled: <bool>}" $name) -}}
{{- end -}}
{{- $expr := tpl $raw $root -}}
{{- if not $expr -}}
{{- fail (printf "gateway.metricLabels.%s: the expression %q renders empty (it goes through tpl); every entry is {expression: <one-line CEL>, enabled: <bool>}" $name $raw) -}}
{{- end -}}
{{- if contains "\n" $expr -}}
{{- fail (printf "gateway.metricLabels.%s spans more than one line; write the CEL expression on one line" $name) -}}
{{- end -}}
{{- $held := or (and (regexMatch "(^|[^A-Za-z0-9_.])jwt\\s*[.\\[]" $expr) (not $jwtRoute)) (and (regexMatch "(^|[^A-Za-z0-9_.])apiKey\\s*[.\\[]" $expr) (not $apiKeyRoute)) -}}
{{- if not $held -}}
{{- $labels = append $labels (dict "name" $name "expression" $expr) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if gt $enabled 16 -}}
{{- fail (printf "%d metric labels enabled (gateway.metricLabels; a held jwt entry counts — it renders with the first route that verifies a bearer); the AgentgatewayPolicy CRD takes at most 16" $enabled) -}}
{{- end -}}
{{- toYaml $labels -}}
{{- end -}}

{{/*
In-cluster URL of the LLM listener on the data-plane Gateway. The host is
gateway.name: the agentgateway controller provisions the data-plane Service
under the Gateway's own name. It is the fully qualified name: a Substrate 2.x
sandbox resolves only the names its egress policy lists and expands no search
domain (kagent helm/README.md).
*/}}
{{- define "agent-platform.llmBaseUrl" -}}
{{- printf "http://%s.%s.svc.cluster.local:%d" .Values.gateway.name .Release.Namespace (.Values.llmRouting.listener.port | int) -}}
{{- end -}}

{{/*
Key of the ModelConfigSpec provider block that carries baseUrl, for a
spec.provider value in any case (the CRD's spelling from a catalog entry, the
lower-cased provider of agent-platform.llmRouting.provider). The key is not
the lower-cased provider name (openAI, sapAICore), and only five of the eleven
providers have a baseUrl at all: Ollama names its host, AzureOpenAI and Foundry
an endpoint, the rest a region or a project. A block the CRD does not know is
pruned at admission and the model would keep the direct path in silence.
Emits nothing for every other provider (empty string = falsy).
*/}}
{{- define "agent-platform.modelConfigBaseUrlKey" -}}
{{- $keys := dict "anthropic" "anthropic" "gemini" "gemini" "mistral" "mistral" "openai" "openAI" "sapaicore" "sapAICore" -}}
{{- if hasKey $keys (lower .) -}}{{- index $keys (lower .) -}}{{- end -}}
{{- end -}}

{{/*
Name of the model-price ConfigMap — defaults to <release>-model-catalog.
*/}}
{{- define "agent-platform.modelCatalogName" -}}
{{- default (printf "%s-model-catalog" .Release.Name) .Values.llmRouting.modelCatalog.name -}}
{{- end -}}

{{/*
Truthy when the model-price ConfigMap is rendered and referenced: LLM routing
is on, the block is enabled, and it names at least one provider. An empty
provider map would add a source that changes nothing over the built-in catalog.
*/}}
{{- define "agent-platform.modelCatalog" -}}
{{- if and (include "agent-platform.llmRouting" .) .Values.llmRouting.modelCatalog.enabled .Values.llmRouting.modelCatalog.providers -}}true{{- end -}}
{{- end -}}

{{/*
Validate the LLM routing block. Rendered exactly once via templates/validate.yaml.

The feature has no data plane of its own: it adds a listener to the
agentgateway Gateway and models the agentgateway controller reconciles. With
the component off, or no muster to front, the
listener would exist in values only, kagent's base URL would point at nothing,
and every agent would lose inference at the cutover. Fail the render instead.
*/}}
{{- define "agent-platform.validateLlmRouting" -}}
{{- if (include "agent-platform.llmRouting" .) -}}
{{- if not (include "agent-platform.ingress.agentgateway" .) -}}
{{- fail "llmRouting.enabled requires the agentgateway data plane, which runs in front of muster: muster is off" -}}
{{- end -}}
{{- if not (include "agent-platform.componentEnabled" (dict "root" . "name" "agentgateway")) -}}
{{- fail "llmRouting.enabled requires components.agentgateway.enabled: true; the LLM listener is reconciled by the agentgateway controller" -}}
{{- end -}}
{{- /* Every listener the LLM path adds takes a port of its own: the LLM
listener, and behind a public Gateway the external route's. */ -}}
{{- $own := list (dict "key" "llmRouting.listener.port" "port" (.Values.llmRouting.listener.port | int)) -}}
{{- if (include "agent-platform.llmRouting.externalListener" .) -}}
{{- $own = append $own (dict "key" "llmRouting.external.listener.port" "port" (.Values.llmRouting.external.listener.port | int)) -}}
{{- end -}}
{{- range $own -}}
{{- $o := . -}}
{{- range $.Values.gateway.listeners -}}
{{- if eq (.port | int) $o.port -}}
{{- fail (printf "%s %d is already taken by the %s listener in gateway.listeners" $o.key $o.port .name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and (eq (len $own) 2) (eq (index $own 0).port (index $own 1).port) -}}
{{- fail (printf "llmRouting.external.listener.port %d is the LLM listener's (llmRouting.listener.port); the external route matches / and the agentgateway controller refuses such a route on a listener with directly attached models" (index $own 1).port) -}}
{{- end -}}
{{- if (include "agent-platform.llmRouting.external" .) -}}
{{- $set := keys (include "agent-platform.llmRouting.apiKeySource" . | fromYaml) -}}
{{- if ne (len $set) 1 -}}
{{- fail (printf "llmRouting.external.apiKeys sets %d key sources (%s); set exactly one of secretRef.name, secretSelector.matchLabels or configMapSelector.matchLabels — the external LLM endpoint admits a request only with one of the installation's API keys" (len $set) (join ", " ($set | sortAlpha))) -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" (toString .Values.llmRouting.external.hostPrefix)) -}}
{{- fail (printf "llmRouting.external.hostPrefix %q must be a DNS label; the endpoint's hostname is <hostPrefix>.<global.domain>" (toString .Values.llmRouting.external.hostPrefix)) -}}
{{- end -}}
{{- end -}}
{{- /* The model router tries its candidates in name order and takes the
first whose match fits, so two entries of one name would be one object and a
wildcard must be the CRD's shape (`*`, `gpt-*`, `*-latest`). */ -}}
{{- if not .Values.llmRouting.models -}}
{{- fail "llmRouting.models must list at least one model; the model router of an empty list answers 404 model_not_found to every agent" -}}
{{- end -}}
{{- $names := dict -}}
{{- range .Values.llmRouting.models -}}
{{- if not (and .name .provider .baseURL) -}}
{{- fail (printf "llmRouting.models: every entry names its AgentgatewayModel (name), a managed provider (provider) and the provider's API origin with its version path (baseURL, e.g. https://api.anthropic.com/v1: the upstream path is the baseURL's path plus the format's suffix); got %v" .) -}}
{{- end -}}
{{- if hasKey $names .name -}}
{{- fail (printf "llmRouting.models names %q twice; every entry is one AgentgatewayModel of that name" .name) -}}
{{- end -}}
{{- $_ := set $names .name true -}}
{{- $m := .match | default "" -}}
{{- if and (contains "*" $m) (not (or (eq $m "*") (and (hasPrefix "*" $m) (eq (len (splitList "*" $m)) 2)) (and (hasSuffix "*" $m) (eq (len (splitList "*" $m)) 2)))) -}}
{{- fail (printf "llmRouting.models[%s].match %q: a wildcard is `*`, a suffix like `gpt-*` or a prefix like `*-latest`, one `*` at an end" .name $m) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Guards on the platform Postgres Cluster's operator-supplied blocks. Both keys
reach the CNPG Cluster verbatim, where a wrong shape is a rejected apply with
the CRD's own message; these fail the render instead, naming the key.
*/}}
{{- define "agent-platform.validatePostgres" -}}
{{- range $i, $secret := .Values.postgres.imagePullSecrets -}}
{{- if not (dig "name" "" $secret) -}}
{{- fail (printf "postgres.imagePullSecrets[%d] has no name: every entry is {name: <Secret in the Cluster's namespace>}" $i) -}}
{{- end -}}
{{- end -}}
{{- $affinityKeys := list "additionalPodAffinity" "additionalPodAntiAffinity" "enablePodAntiAffinity" "nodeAffinity" "nodeSelector" "podAntiAffinityType" "tolerations" "topologyKey" -}}
{{- range $key, $_ := .Values.postgres.affinity -}}
{{- if has $key (list "podAffinity" "podAntiAffinity") -}}
{{- fail (printf "postgres.affinity.%s is a core Kubernetes Affinity key, which Cluster.spec.affinity rejects: it is CNPG's AffinityConfiguration. Use enablePodAntiAffinity, topologyKey and podAntiAffinityType for the operator's own anti-affinity, or additionalPodAffinity / additionalPodAntiAffinity to pass a core term through" $key) -}}
{{- else if not (has $key $affinityKeys) -}}
{{- fail (printf "postgres.affinity.%s is not a key of CNPG's AffinityConfiguration, which accepts %s" $key (join ", " $affinityKeys)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Cilium DNS egress rule with the DNS proxy clause. Same selectors as dnsEgress,
plus `rules.dns` so Cilium learns the name -> address mappings the policy's
toFQDNs selectors need; without the clause a toFQDNs rule matches nothing on a
cluster that has no cluster-wide DNS visibility policy. Rendered as a YAML list
item; the caller must provide the surrounding `egress:` key.
*/}}
{{- define "agent-platform.dnsEgressWithProxy" -}}
- toEndpoints:
    - matchLabels:
        io.kubernetes.pod.namespace: kube-system
        k8s-app: kube-dns
    - matchLabels:
        io.kubernetes.pod.namespace: kube-system
        k8s-app: coredns
    - matchLabels:
        io.kubernetes.pod.namespace: kube-system
        k8s-app: k8s-dns-node-cache
  toPorts:
    - ports:
        - port: "1053"
          protocol: UDP
        - port: "1053"
          protocol: TCP
        - port: "53"
          protocol: UDP
        - port: "53"
          protocol: TCP
      rules:
        dns:
          - matchPattern: "*"
{{- end -}}

{{/*
Kubernetes NetworkPolicy DNS egress rule (kube-dns / coredns / node-local cache
in kube-system on 53 and 1053), the kubernetes flavor of dnsEgress. Rendered as
a YAML list item; the caller must provide the surrounding `egress:` key.
*/}}
{{- define "agent-platform.dnsEgress.kubernetes" -}}
- to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kube-system
      podSelector:
        matchExpressions:
          - key: k8s-app
            operator: In
            values: [kube-dns, coredns, k8s-dns-node-cache]
  ports:
    - port: 53
      protocol: UDP
    - port: 53
      protocol: TCP
    - port: 1053
      protocol: UDP
    - port: 1053
      protocol: TCP
{{- end -}}

{{/*
The host of an issuer URL (scheme and port stripped); empty when the URL is
empty or has no host. Usage: include "agent-platform.urlHost" $url
*/}}
{{- define "agent-platform.urlHost" -}}
{{- if . -}}
{{- $u := urlParse . -}}
{{- regexReplaceAll ":[0-9]+$" ($u.host | default "") "" -}}
{{- end -}}
{{- end -}}

{{/*
Truthy ("true") when an issuer URL is Google's: its host is accounts.google.com
in any case. Usage: include "agent-platform.openIDProvider.isGoogle" $url
*/}}
{{- define "agent-platform.openIDProvider.isGoogle" -}}
{{- if eq (include "agent-platform.urlHost" . | lower) "accounts.google.com" -}}true{{- end -}}
{{- end -}}

{{/*
The JWKS endpoint an issuer publishes (its discovery document's jwks_uri), as
JSON { "host": <host>, "port": <int>, "path": <path> }; empty while the URL is
unset or has no host. Google serves its key set on www.googleapis.com:443 at
/oauth2/v3/certs, not on the issuer host. Every other issuer (Dex) serves it
from its own host and port (the URL's port, else 443); path is then empty and
the caller keeps its own (Dex's /keys).
Usage: include "agent-platform.openIDProvider.jwks" $url | fromJson
*/}}
{{- define "agent-platform.openIDProvider.jwks" -}}
{{- if include "agent-platform.openIDProvider.isGoogle" . -}}
{{- dict "host" "www.googleapis.com" "port" 443 "path" "/oauth2/v3/certs" | toJson -}}
{{- else if . -}}
{{- $u := urlParse . -}}
{{- $port := regexFind ":[0-9]+$" ($u.host | default "") | trimPrefix ":" | default "443" | int -}}
{{- with $u.hostname -}}
{{- dict "host" . "port" $port "path" "" | toJson -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The hosts a platform service that validates tokens itself (mcp-oauth) reaches
at its login identity provider, as a JSON list: the discovery document, the
JWKS (validating the id_tokens muster and the portal forward), userinfo and
the token endpoint. The dex provider serves all of them from the issuer host.
Google spreads them over four hosts: accounts.google.com (the issuer:
discovery, authorization), www.googleapis.com (JWKS /oauth2/v3/certs),
openidconnect.googleapis.com (userinfo, mcp-oauth's fallback when an ID token
does not validate) and oauth2.googleapis.com (token, revocation). The Google
list applies to the google provider and to any issuer on accounts.google.com,
whatever provider the caller names: the issuer is what the service validates
against, and a provider that defaults to dex must not narrow Google's egress
to the issuer host. Empty for the dex provider without an issuer.
Usage: include "agent-platform.openIDProviderHosts" (dict "provider" "dex" "issuerUrl" $url)
*/}}
{{- define "agent-platform.openIDProviderHosts" -}}
{{- if or (eq (.provider | default "dex") "google") (include "agent-platform.openIDProvider.isGoogle" .issuerUrl) -}}
{{- list "accounts.google.com" "www.googleapis.com" "openidconnect.googleapis.com" "oauth2.googleapis.com" | toJson -}}
{{- else -}}
{{- $hosts := list -}}
{{- with (include "agent-platform.urlHost" .issuerUrl) }}{{- $hosts = list . -}}{{- end -}}
{{- $hosts | toJson -}}
{{- end -}}
{{- end -}}

{{/*
True when a public route that proxies straight to its Service attaches to the
chart-owned data plane, in the precedence agent-platform.parentRefs resolves
the route's parents with: the route's own parentRefs win over
gatewayApi.gateway.create, so a pinned route keeps the front Gateway as its
peer even while the chart owns the edge.
Usage: include "agent-platform.route.toDataPlane" (dict "ctx" . "parentRefs" $refs)
*/}}
{{- define "agent-platform.route.toDataPlane" -}}
{{- if not .parentRefs -}}
{{- include "agent-platform.edgeIsDataPlane" .ctx -}}
{{- end -}}
{{- end -}}

{{/*
The front Gateways such a route attaches to, as a JSON list of
{name, namespace, proxyNamespace}, in the order the route names its parents:
its own parentRefs when pinned, else `global.gatewayApi.parentRefs`. A
parentRef without a namespace attaches to a Gateway of the route's own
namespace (Gateway API), so that is what an absent or empty key means here
too: `routeNamespace` when the caller names it, else this release's namespace.
`proxyNamespace` is where Envoy Gateway runs the Gateway's proxy pods, the
namespace a network policy selects them in
(agent-platform.route.envoyProxyNamespace).
Empty when the route attaches to the chart-owned data plane — the data plane
is then the peer, selected by the Gateway's own name. A network policy selects
each one's proxy pods with agent-platform.route.envoyPeer.
Usage: include "agent-platform.route.edgeGateways" (dict "ctx" . "parentRefs" $refs ["routeNamespace" $ns]) | fromJsonArray
*/}}
{{- define "agent-platform.route.edgeGateways" -}}
{{- $ctx := .ctx -}}
{{- $routeNamespace := .routeNamespace | default $ctx.Release.Namespace -}}
{{- $refs := .parentRefs | default $ctx.Values.global.gatewayApi.parentRefs | default list -}}
{{- $gateways := list -}}
{{- if not (include "agent-platform.route.toDataPlane" .) -}}
{{- range $refs -}}
{{- $namespace := dig "namespace" "" . | default $routeNamespace | toString -}}
{{- $gateways = append $gateways (dict "name" (toString .name) "namespace" $namespace "proxyNamespace" (include "agent-platform.route.envoyProxyNamespace" (dict "ctx" $ctx "namespace" $namespace))) -}}
{{- end -}}
{{- end -}}
{{- $gateways | uniq | toJson -}}
{{- end -}}

{{/*
The namespace Envoy Gateway runs a Gateway's proxy pods in:
`networkPolicy.envoyGateway.proxyNamespace` (default envoy-gateway-system, the
controller's namespace under Envoy Gateway's default deploy mode,
ControllerNamespace), or the Gateway's own namespace when that value is empty
(the GatewayNamespace deploy mode).
Usage: include "agent-platform.route.envoyProxyNamespace" (dict "ctx" . "namespace" $gatewayNamespace)
*/}}
{{- define "agent-platform.route.envoyProxyNamespace" -}}
{{- dig "envoyGateway" "proxyNamespace" "envoy-gateway-system" (.ctx.Values.networkPolicy | default dict) | default .namespace -}}
{{- end -}}

{{/*
The pod labels that select one front Gateway's proxy pods, as a JSON map: the
labels Envoy Gateway stamps on the data-plane pods it runs for a Gateway
(app.kubernetes.io/name: envoy, gateway.envoyproxy.io/owning-gateway-name and
-namespace). Every network policy that admits or reaches the Envoy edge
selects its peer through this one helper, so a policy never admits the proxy
of another Gateway of the same namespace (giantswarm/agent-platform#1292);
`make verify-envoy-peers` fails a render that selects Envoy pods without the
owning Gateway. The caller selects the pods in the Gateway's proxyNamespace
(agent-platform.route.edgeGateways), not in the Gateway's own namespace: in
Envoy Gateway's default deploy mode the proxies of every Gateway run in the
controller's namespace (giantswarm/agent-platform#1393).
Usage: include "agent-platform.route.envoyPeer" (dict "name" $name "namespace" $ns) | fromJson
*/}}
{{- define "agent-platform.route.envoyPeer" -}}
{{- dict "app.kubernetes.io/name" "envoy" "gateway.envoyproxy.io/owning-gateway-name" .name "gateway.envoyproxy.io/owning-gateway-namespace" .namespace | toJson -}}
{{- end -}}

{{/*
The pods a public route's Gateway runs, as a JSON list of {namespace,
matchLabels}: the chart-owned agentgateway data plane (gateway.name in this
release's namespace) when the route attaches to it
(agent-platform.route.toDataPlane), else the proxy pods of each front Gateway
it attaches to (agent-platform.route.edgeGateways, agent-platform.route.envoyPeer).
Usage: include "agent-platform.route.edgePeers" (dict "ctx" . "parentRefs" $refs ["routeNamespace" $ns]) | fromJsonArray
*/}}
{{- define "agent-platform.route.edgePeers" -}}
{{- $peers := list -}}
{{- if include "agent-platform.route.toDataPlane" . -}}
{{- $peers = append $peers (dict "namespace" .ctx.Release.Namespace "matchLabels" (dict "gateway.networking.k8s.io/gateway-name" .ctx.Values.gateway.name)) -}}
{{- else -}}
{{- range (include "agent-platform.route.edgeGateways" . | fromJsonArray) -}}
{{- $peers = append $peers (dict "namespace" .proxyNamespace "matchLabels" (include "agent-platform.route.envoyPeer" . | fromJson)) -}}
{{- end -}}
{{- end -}}
{{- $peers | toJson -}}
{{- end -}}

{{/*
A kagent route's own parents (kagent.<route>.parentRef, route uiRoute or
controllerRoute), as a JSON list: one Gateway ref when the parentRef names
one, else empty, which leaves the choice to agent-platform.parentRefs. The
routes (kagent/ui-httproute.yaml, kagent/controller-route.yaml) and the
policies that follow them (the oauth2-proxy ingress in kagent/netpol.yaml,
agent-platform.backstage.appConfigEdge) all read it, so a policy admits the
Gateway its route attaches to.
Usage: include "agent-platform.kagent.routeParentRefs" (dict "ctx" . "route" "uiRoute") | fromJsonArray
*/}}
{{- define "agent-platform.kagent.routeParentRefs" -}}
{{- $ref := dig .route "parentRef" dict (.ctx.Values.kagent | default dict) | default dict -}}
{{- if $ref.name -}}
{{- list (dict "name" $ref.name "namespace" $ref.namespace "group" "gateway.networking.k8s.io" "kind" "Gateway") | toJson -}}
{{- else -}}
{{- list | toJson -}}
{{- end -}}
{{- end -}}

{{/*
True when the portal's route attaches to the chart-owned data plane
(agent-platform.route.toDataPlane with `backstage.parentRefs`).
Usage: include "agent-platform.backstage.routeToDataPlane" .
*/}}
{{- define "agent-platform.backstage.routeToDataPlane" -}}
{{- include "agent-platform.route.toDataPlane" (dict "ctx" . "parentRefs" (dig "parentRefs" list (.Values.backstage | default dict))) -}}
{{- end -}}

{{/*
The edge the portal's app-config reaches by public hostname, as a JSON object
`{"dataPlane": bool, "gateways": [{name, namespace}, ...]}`: the parents of the
routes that serve those hostnames — muster (`ingress.parentRefs`) and the
kagent controller (its own `parentRef`, counted only while its route is
enabled) — resolved in the precedence agent-platform.parentRefs uses. A route
that resolves to the chart-owned data plane sets `dataPlane`; every other one
contributes its front Gateways (agent-platform.route.edgeGateways), sorted by
namespace and name. `backstage.parentRefs` is not among them: it moves the
portal's own route, not the routes the portal calls.
Usage: include "agent-platform.backstage.appConfigEdge" . | fromJson
*/}}
{{- define "agent-platform.backstage.appConfigEdge" -}}
{{- $overrides := list (.Values.ingress.parentRefs | default list) -}}
{{- if dig "controllerRoute" "enabled" false (.Values.kagent | default dict) -}}
{{- $overrides = append $overrides (include "agent-platform.kagent.routeParentRefs" (dict "ctx" . "route" "controllerRoute") | fromJsonArray) -}}
{{- end -}}
{{- $dataPlane := false -}}
{{- $byKey := dict -}}
{{- range $refs := $overrides -}}
{{- if include "agent-platform.route.toDataPlane" (dict "ctx" $ "parentRefs" $refs) -}}
{{- $dataPlane = true -}}
{{- else -}}
{{- range (include "agent-platform.route.edgeGateways" (dict "ctx" $ "parentRefs" $refs) | fromJsonArray) -}}
{{- $_ := set $byKey (printf "%s/%s" .namespace .name) . -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $gateways := list -}}
{{- range (keys $byKey | sortAlpha) -}}
{{- $gateways = append $gateways (get $byKey .) -}}
{{- end -}}
{{- dict "dataPlane" $dataPlane "gateways" $gateways | toJson -}}
{{- end -}}

{{/*
The front Gateways the portal's route attaches to
(agent-platform.route.edgeGateways with `backstage.parentRefs`).
Usage: include "agent-platform.backstage.edgeGateways" . | fromJsonArray
*/}}
{{- define "agent-platform.backstage.edgeGateways" -}}
{{- include "agent-platform.route.edgeGateways" (dict "ctx" . "parentRefs" (dig "parentRefs" list (.Values.backstage | default dict))) -}}
{{- end -}}

{{/*
The in-cluster pods a platform service reaches the login identity provider at,
as a JSON list of {namespace, matchLabels or serviceName, ports}
(giantswarm/agent-platform#1383). An issuer served through an in-cluster
Gateway whose LoadBalancer address Cilium translates (a private installation)
is, at policy time, that Gateway's proxy pods on their own port (the Envoy edge
listens on 10443), not the issuer's name; an in-cluster issuer Service is its
pods. networkPolicy.identityProvider.inClusterPeers, when set, is the list
([] renders no in-cluster leg). Unset, the list is derived:
- the pods of the public Gateway muster's route attaches to
  (ingress.parentRefs, else the chart-owned edge, else
  global.gatewayApi.parentRefs; agent-platform.route.edgePeers), on 443 and
  10443: the Gateway that serves the platform's own hostnames, the one the
  actors' egress reaches (agent-platform.substrate.egressEdge);
- for an issuer host that names an in-cluster Service
  (<service>.<namespace>.svc[.cluster.local], agent-platform.jwks.inCluster),
  that Service's backends on the URL's port (443 for https, 80 for http).
Usage: include "agent-platform.openIDProviderEgress.inClusterPeers" (dict "ctx" $ "issuerUrl" $url) | fromJsonArray
*/}}
{{- define "agent-platform.openIDProviderEgress.inClusterPeers" -}}
{{- $ctx := .ctx -}}
{{- $set := dig "identityProvider" "inClusterPeers" nil ($ctx.Values.networkPolicy | default dict) -}}
{{- $peers := list -}}
{{- if not (kindIs "invalid" $set) -}}
{{- range $set -}}
{{- $peers = append $peers (dict "namespace" .namespace "matchLabels" (.matchLabels | default dict) "ports" .ports) -}}
{{- end -}}
{{- else -}}
{{- range (include "agent-platform.route.edgePeers" (dict "ctx" $ctx "parentRefs" ($ctx.Values.ingress.parentRefs | default list)) | fromJsonArray) -}}
{{- $peers = append $peers (dict "namespace" .namespace "matchLabels" .matchLabels "ports" (list 443 10443)) -}}
{{- end -}}
{{- $url := urlParse (toString (.issuerUrl | default "")) -}}
{{- $host := include "agent-platform.jwks.normalizeHost" ($url.hostname | default "") -}}
{{- if include "agent-platform.jwks.inCluster" $host -}}
{{- $port := regexFind ":[0-9]+$" ($url.host | default "") | trimPrefix ":" | default (ternary "80" "443" (eq $url.scheme "http")) | int -}}
{{- $peers = append $peers (dict "namespace" (index (splitList "." $host) 1) "serviceName" (first (splitList "." $host)) "ports" (list $port)) -}}
{{- end -}}
{{- end -}}
{{- $peers | toJson -}}
{{- end -}}

{{/*
Cilium egress rules from a platform service to the login identity provider:
the hosts of agent-platform.openIDProviderHosts (discovery, JWKS, userinfo, token) by
name on the issuer URL's port (Google endpoints use 443), plus the in-cluster
peers of agent-platform.openIDProviderEgress.inClusterPeers, selected by Service or
namespace and optional pod labels on their backend ports.
Rendered as YAML list items; the caller provides `egress:` and the indentation.
Usage: include "agent-platform.openIDProviderEgress.cilium" (dict "ctx" $ "provider" "dex" "issuerUrl" $url)
*/}}
{{- define "agent-platform.openIDProviderEgress.cilium" -}}
{{- $port := "443" -}}
{{- if and (eq .provider "dex") (not (include "agent-platform.openIDProvider.isGoogle" .issuerUrl)) -}}
{{- $url := urlParse (toString (.issuerUrl | default "")) -}}
{{- $port = regexFind ":[0-9]+$" ($url.host | default "") | trimPrefix ":" | default "443" -}}
{{- end -}}
{{- with (include "agent-platform.openIDProviderHosts" . | fromJsonArray) }}
- toFQDNs:
    {{- range . }}
    - matchName: {{ . }}
    {{- end }}
  toPorts:
    - ports:
        - port: {{ $port | quote }}
          protocol: TCP
{{- end }}
{{- range (include "agent-platform.openIDProviderEgress.inClusterPeers" . | fromJsonArray) }}
{{- if .serviceName }}
- toServices:
    - k8sService:
        serviceName: {{ .serviceName }}
        namespace: {{ .namespace }}
{{- else }}
- toEndpoints:
    - matchLabels:
        {{- with .matchLabels }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
        io.kubernetes.pod.namespace: {{ .namespace }}
{{- end }}
  toPorts:
    - ports:
        {{- range .ports }}
        - port: {{ . | toString | quote }}
          protocol: TCP
        {{- end }}
{{- end }}
{{- end -}}

{{/*
A JWKS host in the one form every classifier and every selector reads: lower
case, with the root label's trailing dot removed. DNS names are
case-insensitive, and a Cilium toFQDNs matchName is matched in this form too.
Usage: include "agent-platform.jwks.normalizeHost" $host
*/}}
{{- define "agent-platform.jwks.normalizeHost" -}}
{{- . | toString | lower | trimSuffix "." -}}
{{- end -}}

{{/*
Truthy ("true") when a JWKS host is served from inside the cluster, so
gateway.jwksEgress covers it and no external rule is needed: a qualified Service
name, whose third dot-separated label is `svc` and whose remaining labels are
empty, `cluster` or `cluster.local`. Every other host is external, a public name
that carries an `svc` label elsewhere (a.b.svc.example.com) included.
Usage: include "agent-platform.jwks.inCluster" $host
*/}}
{{- define "agent-platform.jwks.inCluster" -}}
{{- $labels := splitList "." (include "agent-platform.jwks.normalizeHost" .) -}}
{{- if ge (len $labels) 3 -}}
{{- if eq (index $labels 2) "svc" -}}
{{- $tail := join "." (slice $labels 3 (len $labels)) -}}
{{- if or (eq $tail "") (eq $tail "cluster") (eq $tail "cluster.local") -}}true{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Truthy ("true") when a JWKS host is an address literal rather than a name: four
all-digit labels, or any host carrying a colon. No FQDN selector matches an
address, and this chart selects external issuers by name only, so the render
guard refuses one and points at gateway.jwksEgress.external.cidrs.
Usage: include "agent-platform.jwks.addrLiteral" $host
*/}}
{{- define "agent-platform.jwks.addrLiteral" -}}
{{- $host := include "agent-platform.jwks.normalizeHost" . | trimPrefix "[" | trimSuffix "]" -}}
{{- if or (contains ":" $host) (regexMatch "^[0-9]+([.][0-9]+){3}$" $host) -}}true{{- end -}}
{{- end -}}

{{/*
Truthy ("true") when a JWKS host carries a port (dex.example.com:5556,
[2001:db8::1]:443), the one malformed shape with an obvious repair: the port
belongs in jwks.port.
Usage: include "agent-platform.jwks.hostCarriesPort" $host
*/}}
{{- define "agent-platform.jwks.hostCarriesPort" -}}
{{- $host := include "agent-platform.jwks.normalizeHost" . -}}
{{- if or (regexMatch "^\\[[0-9A-Fa-f:.]+\\]:[0-9]+$" $host) (regexMatch "^[^:]+:[0-9]+$" $host) -}}true{{- end -}}
{{- end -}}

{{/*
Truthy ("true") when a JWKS host is not a valid hostname: a scheme or a path
glued on (accounts.google.com/keys), an empty label (a..b.example.com), a label
that starts or ends with a hyphen, a character no hostname carries, or a name
past 253 characters. Such a host resolves nothing and the matchName it renders
selects a name DNS never answers. Addresses are left to addrLiteral and
hostCarriesPort, which name their own repair. Underscores pass — Cilium's
matchName grammar carries them and no Service name can.
Usage: include "agent-platform.jwks.malformedName" $host
*/}}
{{- define "agent-platform.jwks.malformedName" -}}
{{- $host := include "agent-platform.jwks.normalizeHost" . -}}
{{- if not (include "agent-platform.jwks.addrLiteral" $host) -}}
{{- $label := "[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?" -}}
{{- if or (gt (len $host) 253) (not (regexMatch (printf "^%s([.]%s)*$" $label $label) $host)) -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Truthy ("true") when the controller must originate TLS to fetch a route's JWKS:
jwks.tls.enabled, or port 443, which serves no plain HTTP. Without it the fetch
speaks plain HTTP to a TLS endpoint and the controller holds no keys, which
reaches every caller as `401 token uses the unknown key`. The port wins:
jwks.tls.enabled false on 443 still originates TLS.
Usage: include "agent-platform.jwks.tlsEnabled" $jwks
*/}}
{{- define "agent-platform.jwks.tlsEnabled" -}}
{{- $jwks := . | default dict -}}
{{- if or ($jwks.tls).enabled (eq ($jwks.port | default 443 | int) 443) -}}true{{- end -}}
{{- end -}}

{{/*
The CA Secret the JWKS backend verifies the issuer's certificate against, empty
for the system trust of the agentgateway controller, which fetches the key set.
jwks.tls.caSecretName when set; otherwise global.identity.ca.secretName, but
only while jwks.tls.enabled asks for TLS.
The global key is the CA of ONE identity provider — the platform's — so it is
the right default only for a route pointed at that provider deliberately. TLS
implied by port 443 carries no such statement: a public issuer verified against
a private CA fails the fetch, which is the failure the implied-TLS rule removes.
Usage: include "agent-platform.jwks.caSecretName" (dict "ctx" . "jwks" $jwks)
*/}}
{{- define "agent-platform.jwks.caSecretName" -}}
{{- $jwks := .jwks | default dict -}}
{{- $ca := ($jwks.tls).caSecretName -}}
{{- if and (not $ca) ($jwks.tls).enabled -}}
{{- $ca = dig "identity" "ca" "secretName" "" .ctx.Values.global -}}
{{- end -}}
{{- $ca -}}
{{- end -}}

{{/*
The render guards on one route's jwtAuthentication.jwks. Each failure they catch
otherwise surfaces at runtime as `401 token uses the unknown key` on every
request, because the controller fetches no keys.

Always, because a host or port of the wrong shape reaches nothing with or
without a network policy: an empty host, an empty port, a host that carries its
port, an address literal, and a host that is no valid hostname.

Only under networkPolicy.enabled, which is what renders the controller policy
that carries the egress. With no policy rendered every destination is reachable
and neither key decides anything: a host of fewer than three labels, which is
neither a qualified Service name nor a public issuer; an in-cluster host while
gateway.jwksEgress is off, so nothing opens its port; and an in-cluster host in
a namespace or on a port gateway.jwksEgress does not name, so the one rule it
renders reaches a different endpoint. The last one stands down for a host
reached by address: gateway.jwksEgress.external.cidrs non-empty on
external.port equal to the route's jwks.port, which is the chart's one way to
carry a second in-cluster issuer.
Usage: include "agent-platform.jwks.validate" (dict "ctx" . "path" "kagent.controllerRoute.jwtAuthentication" "jwks" $jwks)
*/}}
{{- define "agent-platform.jwks.validate" -}}
{{- $ctx := .ctx -}}
{{- $jwks := .jwks | default dict -}}
{{- $host := $jwks.host | default "" -}}
{{- if not $host -}}
{{- fail (printf "%s.enabled is true but %s.jwks.host is empty. The JWKS backend renders no host, the controller fetches no keys and signature validation fails closed. Set %s.jwks.host to the issuer's JWKS host." .path .path .path) -}}
{{- end -}}
{{- if not $jwks.port -}}
{{- fail (printf "%s.enabled is true but %s.jwks.port is empty. The JWKS backend renders no port, the API server refuses it and the controller fetches no keys, so signature validation fails closed. Set %s.jwks.port to the port the issuer serves its JWKS on (443 for a public issuer, 5556 for the in-cluster Dex)." .path .path .path) -}}
{{- end -}}
{{- if include "agent-platform.jwks.hostCarriesPort" $host -}}
{{- fail (printf "%s.jwks.host is %q, which carries a port. The host and the port are separate keys, and both the JWKS backend and the controller's egress rule are built from the two. Set %s.jwks.host to the name alone and %s.jwks.port to the port." .path $host .path .path) -}}
{{- end -}}
{{- if include "agent-platform.jwks.addrLiteral" $host -}}
{{- fail (printf "%s.jwks.host is %q, an address literal. The controller selects an external issuer by name, so no rule reaches an address named here and signature validation fails closed. Set %s.jwks.host to the issuer's hostname; to reach it by address, name its blocks in gateway.jwksEgress.external.cidrs and open them on gateway.jwksEgress.external.port." .path $host .path) -}}
{{- end -}}
{{- if include "agent-platform.jwks.malformedName" $host -}}
{{- fail (printf "%s.jwks.host is %q, which is not a valid hostname: every dot-separated label is 1 to 63 characters of letters, digits, `-` or `_`, and neither starts nor ends with `-`. The JWKS backend resolves nothing and the controller's egress rule selects a name DNS never answers, so signature validation fails closed. Set %s.jwks.host to the issuer's host alone, with no scheme and no path; the JWKS path belongs in %s.jwks.path." .path $host .path .path) -}}
{{- end -}}
{{- if $ctx.Values.networkPolicy.enabled -}}
{{- $egress := $ctx.Values.gateway.jwksEgress -}}
{{- if lt (len (splitList "." (include "agent-platform.jwks.normalizeHost" $host))) 3 -}}
{{- fail (printf "%s.jwks.host is %q, which has fewer than three labels: it is neither a qualified Service name nor a public issuer. A short Service name resolves through the pod's search path, which the controller's egress rule cannot follow, so the controller would hold no keys and signature validation would fail closed. Write the Service's qualified name (<service>.<namespace>.svc.cluster.local) for an in-cluster issuer, or the issuer's full host for a public one." .path $host) -}}
{{- end -}}
{{- if and (include "agent-platform.jwks.inCluster" $host) (not $egress.enabled) -}}
{{- fail (printf "%s.enabled is true with an in-cluster jwks.host (%q) but gateway.jwksEgress.enabled is false. The agentgateway controller cannot reach the JWKS endpoint to fetch the keys, so signature validation fails closed. Set gateway.jwksEgress.enabled: true (and its namespace/port to the issuer's)." .path $host) -}}
{{- end -}}
{{- if include "agent-platform.jwks.inCluster" $host -}}
{{- /* gateway.jwksEgress renders one rule, for one namespace on one port. An
in-cluster host is qualified, so its second label is the namespace it resolves
in and a mismatch is decidable here rather than at runtime. An external.cidrs
block opened on the route's own port is the operator's statement that those
addresses are this issuer's, so it stands in for the rule and both checks step
aside. */ -}}
{{- $ns := index (splitList "." (include "agent-platform.jwks.normalizeHost" $host)) 1 -}}
{{- $egressNs := $egress.namespace | toString -}}
{{- $egressPort := $egress.port | int -}}
{{- $port := $jwks.port | int -}}
{{- $external := $egress.external | default dict -}}
{{- $byAddress := and ($external.cidrs | default list) (eq ($external.port | default 443 | int) $port) -}}
{{- if not $byAddress -}}
{{- if ne $ns $egressNs -}}
{{- fail (printf "%s.jwks.host is %q, which resolves in namespace %q, but gateway.jwksEgress.namespace is %q. The controller's only in-cluster JWKS rule opens the namespace that key names, so the fetch is denied and signature validation fails closed. Set gateway.jwksEgress.namespace: %s. This chart carries one in-cluster issuer: if another route already names an in-cluster host in a different namespace, reach this one by address instead, with its pod blocks in gateway.jwksEgress.external.cidrs on gateway.jwksEgress.external.port: %d." .path $host $ns $egressNs $ns $port) -}}
{{- end -}}
{{- if ne $port $egressPort -}}
{{- fail (printf "%s.jwks.port is %d but gateway.jwksEgress.port is %d. The controller's only in-cluster JWKS rule opens the port that key names, so the fetch is denied and signature validation fails closed. Set gateway.jwksEgress.port: %d." .path $port $egressPort $port) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The platform's identity provider as a JWKS target, { "host": "<host>", "port":
<int> }: the JWKS endpoint global.identity.issuerUrl publishes
(agent-platform.openIDProvider.jwks — www.googleapis.com:443 for Google, else the issuer's
host on the URL's port or 443, the port the models Gateway's default JWKS
source dials); empty while the URL is unset.
Usage: include "agent-platform.jwks.issuerTarget" .
*/}}
{{- define "agent-platform.jwks.issuerTarget" -}}
{{- with (include "agent-platform.openIDProvider.jwks" .Values.global.identity.issuerUrl) -}}
{{- $jwks := . | fromJson -}}
{{- dict "host" $jwks.host "port" $jwks.port | toJson -}}
{{- end -}}
{{- end -}}

{{/*
The external JWKS endpoints the agentgateway controller fetches, as a JSON list
of { "host": "<host>", "port": <int> }, deduplicated on host and port. The
controller fetches the JWKS of every jwtAuthentication policy of its
GatewayClass and pushes the keys to the data plane over xDS (a failed fetch
pushes an empty key set: every token is refused as "unknown key"), so its
egress needs each of them; the routes already name host and port, and no
second knob restates them. A route contributes while its policy renders: the
component, its route and its jwtAuthentication are all on. The platform's
identity provider (global.identity.issuerUrl on 443) contributes whatever the
routes name: the controller serves the JWT policies of every release in the
cluster, and the serving slice's models policy beside the platform's release
(giantswarm/agent-platform#505) takes the issuer's public host on 443 by
default — a release the platform's controller policy cannot see. In-cluster
hosts are absent — gateway.jwksEgress covers those. Each host is normalized,
the form a Cilium toFQDNs matchName is matched in.
*/}}
{{- define "agent-platform.jwks.externalTargets" -}}
{{- $out := list -}}
{{- $seen := dict -}}
{{- $sources := list -}}
{{- with (include "agent-platform.jwks.issuerTarget" .) -}}
{{- $sources = append $sources (. | fromJson) -}}
{{- end -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (.Values.kagent.controllerRoute).enabled (.Values.kagent.controllerRoute.jwtAuthentication).enabled -}}
{{- $sources = append $sources .Values.kagent.controllerRoute.jwtAuthentication.jwks -}}
{{- end -}}
{{- if and (include "agent-platform.agentManager.enabled" .) (.Values.agentManager.route).enabled (.Values.agentManager.route.jwtAuthentication).enabled -}}
{{- $sources = append $sources .Values.agentManager.route.jwtAuthentication.jwks -}}
{{- end -}}
{{- if (include "agent-platform.modelServing.modelsGateway.enabled" .) -}}
{{- $sources = append $sources (include "agent-platform.modelServing.modelsGateway.jwks" . | fromJson) -}}
{{- end -}}
{{- if include "agent-platform.klausGateway.a2aServerOn" . -}}
{{- range (dig "agentgatewayRoute" "a2aServer" "issuers" list .Values.klausGateway) -}}
{{- $sources = append $sources (.jwks | default dict) -}}
{{- end -}}
{{- end -}}
{{- range $sources -}}
{{- $host := include "agent-platform.jwks.normalizeHost" (.host | default "") -}}
{{- $port := .port | default 443 | int -}}
{{- $key := printf "%s:%d" $host $port -}}
{{- if and $host (not (include "agent-platform.jwks.inCluster" $host)) (not (hasKey $seen $key)) -}}
{{- $seen = set $seen $key true -}}
{{- $out = append $out (dict "host" $host "port" $port) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The distinct ports of agent-platform.jwks.externalTargets, as a JSON list of
ints. The kubernetes flavour has no FQDN selector, so those hosts share one
address-block rule and this is its port list.
*/}}
{{- define "agent-platform.jwks.externalPorts" -}}
{{- $ports := list -}}
{{- range (include "agent-platform.jwks.externalTargets" . | fromJsonArray) -}}
{{- $ports = append $ports (.port | int) -}}
{{- end -}}
{{- $ports | uniq | toJson -}}
{{- end -}}

{{/*
Postgres backup helpers (templates/postgres/*). backupEnabled is non-empty when
the Cluster renders AND postgres.backup.enabled is set.
*/}}
{{- define "agent-platform.postgres.backupEnabled" -}}
{{- if and .Values.postgres.enabled .Values.postgres.backup.enabled -}}true{{- end -}}
{{- end -}}

{{/*
The kagent 2.0 upgrade backup (templates/postgres/kagent-upgrade-backup.yaml):
a JSON object {namespace, cluster, method, deployment, timeout} while
backups, postgres.backup.kagentUpgradeGate, kagent and its kagent-v2 database
are on, else empty. postgres.namespace is the kagent namespace
(templates/kagent/validate.yaml), so the Cluster and the controller Deployment
share it.
*/}}
{{- define "agent-platform.postgres.kagentUpgradeGate" -}}
{{- $b := .Values.postgres.backup -}}
{{- if and (include "agent-platform.postgres.backupEnabled" .) (dig "kagentUpgradeGate" "enabled" false $b) (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- $kagentDb := false -}}
{{- range include "agent-platform.postgres.databases" . | fromJsonArray -}}
{{- if eq .key "kagent-v2" -}}{{- $kagentDb = true -}}{{- end -}}
{{- end -}}
{{- if $kagentDb -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- dict
      "namespace" (.Values.postgres.namespace | default .Release.Namespace)
      "cluster" .Values.postgres.clusterName
      "method" $b.method
      "deployment" (printf "%s-controller" ($kagent.fullnameOverride | default "kagent"))
      "timeout" (int (dig "kagentUpgradeGate" "timeoutSeconds" 3600 $b))
    | toJson -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* "aws" or "azure" while postgres.backup.crossplane renders the store, else "". */}}
{{- define "agent-platform.postgres.crossplane" -}}
{{- $b := .Values.postgres.backup -}}
{{- if and (include "agent-platform.postgres.backupEnabled" .) (eq $b.method "plugin") $b.crossplane.enabled -}}
{{- $b.crossplane.provider -}}
{{- end -}}
{{- end -}}

{{/* The ObjectStore the Cluster's plugin entry names. */}}
{{- define "agent-platform.postgres.objectStoreName" -}}
{{- .Values.postgres.backup.objectStore.existingName | default (printf "%s-backup" .Values.postgres.clusterName) -}}
{{- end -}}

{{/* The Secret the Crossplane Azure Account writes its connection strings to. */}}
{{- define "agent-platform.postgres.azureAccountSecret" -}}
{{- printf "%s-backup-store" .Values.postgres.clusterName -}}
{{- end -}}

{{/* arn:aws, or arn:aws-cn in the China partition. */}}
{{- define "agent-platform.postgres.awsPartition" -}}
{{- include "agent-platform.crossplane.awsPartition" (dict "xp" .Values.postgres.backup.crossplane) -}}
{{- end -}}

{{/* The IAM role the Crossplane AWS block renders. */}}
{{- define "agent-platform.postgres.awsRoleName" -}}
{{- $aws := .Values.postgres.backup.crossplane.aws -}}
{{- $aws.roleName | default $aws.bucketName -}}
{{- end -}}

{{- define "agent-platform.postgres.awsRoleArn" -}}
{{- printf "%s:iam::%s:role/%s" (include "agent-platform.postgres.awsPartition" .) .Values.postgres.backup.crossplane.aws.accountId (include "agent-platform.postgres.awsRoleName" .) -}}
{{- end -}}

{{/*
destinationPath: the explicit value, else derived from the Crossplane store
(s3://<bucket>/ or https://<account>.blob.core.windows.net/<container>/).
*/}}
{{- define "agent-platform.postgres.destinationPath" -}}
{{- $b := .Values.postgres.backup -}}
{{- $xp := include "agent-platform.postgres.crossplane" . -}}
{{- if $b.objectStore.destinationPath -}}
{{- $b.objectStore.destinationPath -}}
{{- else if eq $xp "aws" -}}
{{- printf "s3://%s/" $b.crossplane.aws.bucketName -}}
{{- else if eq $xp "azure" -}}
{{- printf "https://%s.blob.core.windows.net/%s/" $b.crossplane.azure.storageAccountName $b.crossplane.azure.containerName -}}
{{- end -}}
{{- end -}}

{{/*
Annotations for the Cluster's ServiceAccount: the values, plus the IRSA role
annotation when the Crossplane AWS block renders the role. YAML map or "".
*/}}
{{- define "agent-platform.postgres.serviceAccountAnnotations" -}}
{{- $ann := deepCopy (.Values.postgres.backup.serviceAccount.annotations | default dict) -}}
{{- if eq (include "agent-platform.postgres.crossplane" .) "aws" -}}
{{- $_ := set $ann "eks.amazonaws.com/role-arn" (include "agent-platform.postgres.awsRoleArn" .) -}}
{{- end -}}
{{- if $ann -}}{{- toYaml $ann -}}{{- end -}}
{{- end -}}

{{/*
Crossplane helpers shared by every store this chart provisions (the kagent-pg
backup bucket, postgres.backup.crossplane; Agent Substrate's snapshot store,
kagent.harness.snapshotStore.crossplane). Each takes the store's crossplane
block as `xp`; the postgres.* and substrateStore.* wrappers below bind it.
*/}}

{{/* Crossplane managementPolicies: everything, or Observe only. */}}
{{- define "agent-platform.crossplane.managementPolicies" -}}
{{- if .xp.observeOnly -}}
- Observe
{{- else -}}
- "*"
{{- end -}}
{{- end -}}

{{/* Same, for data-bearing objects: never Delete, so an uninstall keeps the data. */}}
{{- define "agent-platform.crossplane.managementPoliciesNoDelete" -}}
{{- if .xp.observeOnly -}}
- Observe
{{- else -}}
- Create
- Update
- LateInitialize
- Observe
{{- end -}}
{{- end -}}

{{/* arn:aws, or arn:aws-cn in the China partition. */}}
{{- define "agent-platform.crossplane.awsPartition" -}}
{{- if hasPrefix "cn-" .xp.region -}}arn:aws-cn{{- else -}}arn:aws{{- end -}}
{{- end -}}

{{/*
Tags on the cloud resources: the chart's (app, managed-by, name) under the
installation's own. Azure tag keys take no dash.
Usage: include "agent-platform.crossplane.tags" (dict "xp" $xp "app" "agent-platform-postgres" "name" $bucket)
*/}}
{{- define "agent-platform.crossplane.tags" -}}
{{- $tags := dict "app" .app "managed-by" "crossplane" "name" .name -}}
{{- $tags = merge (deepCopy (.xp.tags | default dict)) $tags -}}
{{- if has .xp.provider (list "azure" "capz") -}}
{{- $clean := dict -}}
{{- range $k, $v := $tags -}}{{- $_ := set $clean ($k | replace "-" "_") $v -}}{{- end -}}
{{- $tags = $clean -}}
{{- end -}}
{{- toYaml $tags -}}
{{- end -}}

{{- define "agent-platform.postgres.crossplaneManagementPolicies" -}}
{{- include "agent-platform.crossplane.managementPolicies" (dict "xp" .Values.postgres.backup.crossplane) -}}
{{- end -}}

{{- define "agent-platform.postgres.crossplaneManagementPoliciesNoDelete" -}}
{{- include "agent-platform.crossplane.managementPoliciesNoDelete" (dict "xp" .Values.postgres.backup.crossplane) -}}
{{- end -}}

{{- define "agent-platform.postgres.crossplaneTags" -}}
{{- include "agent-platform.crossplane.tags" (dict "xp" .Values.postgres.backup.crossplane "app" "agent-platform-postgres" "name" (include "agent-platform.postgres.crossplaneStoreName" .)) -}}
{{- end -}}

{{/* The bucket (aws) or container (azure) name. */}}
{{- define "agent-platform.postgres.crossplaneStoreName" -}}
{{- $xp := .Values.postgres.backup.crossplane -}}
{{- if eq $xp.provider "azure" -}}{{- $xp.azure.containerName -}}{{- else -}}{{- $xp.aws.bucketName -}}{{- end -}}
{{- end -}}

{{/*
Agent Substrate's snapshot store (templates/substrate/crossplane-aws.yaml):
kagent.harness.snapshotStore renders the S3 bucket and the IRSA role the
Harness's snapshotPolicy.location points at, the postgres.backup.crossplane
shape. The meta chart carries the same helpers: it derives
kagent.harness.snapshotLocation for the kagent release and the role annotation
for the substrate release's two ServiceAccounts from them.
*/}}

{{/* The provider while the Crossplane block renders the store (kagent on, crossplane on): aws or capz; else "". */}}
{{- define "agent-platform.substrateStore.crossplane" -}}
{{- $xp := dig "harness" "snapshotStore" "crossplane" dict (.Values.kagent | default dict) -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) $xp.enabled -}}
{{- range $p := list "aws" "capz" -}}
{{- if hasKey (index $xp $p | default dict) "lifecycleDays" -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.%s.lifecycleDays is gone: the store expires nothing, Substrate deletes what it replaces and every object left is a live snapshot (UPGRADE.md). Remove the key." $p) -}}
{{- end -}}
{{- end -}}
{{- $xp.provider -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.substrateStore.block" -}}
{{- dig "harness" "snapshotStore" dict (.Values.kagent | default dict) | toJson -}}
{{- end -}}

{{/*
How the platform reaches the snapshot store while kagent is on: "aws" (the
Crossplane S3 bucket, IRSA), "capz" (the Crossplane Azure account behind the
s3proxy façade, Workload Identity), "s3proxy" (the façade alone, in front of an
account provisioned by hand or a lab's Azurite, an account key); "" when the
installation names its own store.
*/}}
{{- define "agent-platform.substrateStore.mode" -}}
{{- $store := include "agent-platform.substrateStore.block" . | fromJson -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "kagent") -}}
{{- if dig "crossplane" "enabled" false $store -}}{{- $store.crossplane.provider -}}
{{- else if dig "s3proxy" "enabled" false $store -}}s3proxy{{- end -}}
{{- end -}}
{{- end -}}

{{/* Truthy while the s3proxy façade renders: mode capz or s3proxy. */}}
{{- define "agent-platform.substrateStore.s3proxy" -}}
{{- $mode := include "agent-platform.substrateStore.mode" . -}}
{{- if or (eq $mode "capz") (eq $mode "s3proxy") -}}true{{- end -}}
{{- end -}}

{{/*
The Azure Blob store behind the façade, as JSON {endpoint, account, container}:
with provider capz the Crossplane block's account and container
(https://<account>.blob.core.windows.net) — an explicit s3proxy.azure.* that
disagrees fails the render; with the façade alone, s3proxy.azure.* verbatim.
*/}}
{{- define "agent-platform.substrateStore.azure" -}}
{{- $store := include "agent-platform.substrateStore.block" . | fromJson -}}
{{- $own := dig "s3proxy" "azure" dict $store -}}
{{- $az := dict "endpoint" ($own.endpoint | default "") "account" ($own.account | default "") "container" ($own.container | default "") -}}
{{- if eq (include "agent-platform.substrateStore.mode" .) "capz" -}}
{{- $capz := $store.crossplane.capz -}}
{{- $derived := dict "endpoint" (printf "https://%s.blob.core.windows.net" $capz.storageAccountName) "account" $capz.storageAccountName "container" $capz.containerName -}}
{{- range $k, $v := $derived -}}
{{- $o := index $az $k -}}
{{- if and $o (ne $o $v) -}}
{{- fail (printf "kagent.harness.snapshotStore.s3proxy.azure.%s (%s) differs from what kagent.harness.snapshotStore.crossplane.capz renders (%s): the capz block names the account and the container — leave s3proxy.azure.%s unset" $k $o $v $k) -}}
{{- end -}}
{{- end -}}
{{- $az = $derived -}}
{{- end -}}
{{- $az | toJson -}}
{{- end -}}

{{/* The snapshot location the store implies: s3://<bucket, or the container behind the façade>/<prefix> (no prefix: s3://<name>). */}}
{{- define "agent-platform.substrateStore.location" -}}
{{- $store := include "agent-platform.substrateStore.block" . | fromJson -}}
{{- $prefix := $store.prefix | default "" | trimAll "/" -}}
{{- $name := "" -}}
{{- if include "agent-platform.substrateStore.s3proxy" . -}}
{{- $name = (include "agent-platform.substrateStore.azure" . | fromJson).container -}}
{{- else -}}
{{- $name = $store.crossplane.aws.bucketName -}}
{{- end -}}
{{- printf "s3://%s" $name -}}{{- with $prefix }}/{{ . }}{{- end -}}
{{- end -}}

{{/* The façade's one name: its Deployment, Service, ServiceAccount, PodDisruptionBudget and the key-pair Secret (in the release namespace and in ate-system). */}}
{{- define "agent-platform.substrateStore.s3proxyName" -}}substrate-s3proxy{{- end -}}

{{/* The URL Substrate reaches the façade at: its Service in the release namespace, port 80. */}}
{{- define "agent-platform.substrateStore.s3proxyUrl" -}}
{{- printf "http://%s.%s.svc:80" (include "agent-platform.substrateStore.s3proxyName" .) .Release.Namespace -}}
{{- end -}}

{{/*
The S3 environment Substrate's atelet and ate-api-server get for the façade —
the shape the substrate chart gives them for its bundled store (AWS_REGION
names the SigV4 scope only; s3proxy reads it from the request), the key pair
from the Secret in ate-system. A JSON list of EnvVars.
*/}}
{{- define "agent-platform.substrateStore.s3proxyEnv" -}}
{{- $secret := include "agent-platform.substrateStore.s3proxyName" . -}}
{{- list
  (dict "name" "AWS_REGION" "value" "us-east-1")
  (dict "name" "AWS_ENDPOINT_URL" "value" (include "agent-platform.substrateStore.s3proxyUrl" .))
  (dict "name" "AWS_S3_USE_PATH_STYLE" "value" "true")
  (dict "name" "AWS_ACCESS_KEY_ID" "valueFrom" (dict "secretKeyRef" (dict "name" $secret "key" "accessKeyId")))
  (dict "name" "AWS_SECRET_ACCESS_KEY" "valueFrom" (dict "secretKeyRef" (dict "name" $secret "key" "secretAccessKey")))
  | toJson -}}
{{- end -}}

{{/* The capz identity's name: workloadIdentity.identityName, else <containerName>-identity. */}}
{{- define "agent-platform.substrateStore.capzIdentityName" -}}
{{- $capz := (include "agent-platform.substrateStore.block" . | fromJson).crossplane.capz -}}
{{- $capz.workloadIdentity.identityName | default (printf "%s-identity" $capz.containerName) -}}
{{- end -}}

{{/* The Secret provider-kubernetes writes the identity's clientId and tenantId into; the s3proxy pods read it. */}}
{{- define "agent-platform.substrateStore.capzIdentitySecret" -}}
{{- printf "%s-azure-identity" (include "agent-platform.substrateStore.s3proxyName" .) -}}
{{- end -}}

{{/*
The store block's guards, the same in both charts: the provider, the inputs
each provider and the façade require, the account name's shape, the endpoint's
scheme, the bundled store off while the façade is on, an explicit
snapshotLocation agreeing with the derived one.
*/}}
{{- define "agent-platform.substrateStore.validate" -}}
{{- $store := include "agent-platform.substrateStore.block" . | fromJson -}}
{{- $xp := $store.crossplane | default dict -}}
{{- $mode := include "agent-platform.substrateStore.mode" . -}}
{{- if $xp.enabled -}}
{{- if not (has $xp.provider (list "aws" "capz")) -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.provider=%s is not supported; the chart provisions the snapshot store on aws (S3 + IRSA) and capz (Azure Blob behind the s3proxy façade, Workload Identity) — elsewhere name the store in kagent.harness.snapshotLocation and its access in substrate.objectStorePlugin.extraEnv, or front an Azure Blob account provisioned by hand with kagent.harness.snapshotStore.s3proxy" $xp.provider) -}}
{{- end -}}
{{- range $k := list "providerConfigRef" "region" -}}
{{- if not (index $xp $k) -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.%s is required when kagent.harness.snapshotStore.crossplane.enabled" $k) -}}
{{- end -}}
{{- end -}}
{{- if eq $xp.provider "aws" -}}
{{- range $k := list "bucketName" "accountId" "oidcProvider" -}}
{{- if not (index $xp.aws $k) -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.aws.%s is required for provider aws" $k) -}}
{{- end -}}
{{- end -}}
{{- if not (regexMatch "^[0-9]{12}$" (toString $xp.aws.accountId)) -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.aws.accountId (%v) must be the 12-digit AWS account id, quoted as a string" $xp.aws.accountId) -}}
{{- end -}}
{{- end -}}
{{- if eq $xp.provider "capz" -}}
{{- $capz := $xp.capz | default dict -}}
{{- range $k := list "storageAccountName" "containerName" "resourceGroup" "subscriptionId" -}}
{{- if not (index $capz $k) -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.capz.%s is required for provider capz" $k) -}}
{{- end -}}
{{- end -}}
{{- if not (regexMatch "^[a-z0-9]{3,24}$" $capz.storageAccountName) -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.capz.storageAccountName (%s) must be 3 to 24 lowercase letters and digits (an Azure storage account name)" $capz.storageAccountName) -}}
{{- end -}}
{{- if not (dig "workloadIdentity" "oidcIssuerUrl" "" $capz) -}}
{{- fail "kagent.harness.snapshotStore.crossplane.capz.workloadIdentity.oidcIssuerUrl is required for provider capz: the cluster's service-account issuer the FederatedIdentityCredential trusts (the apiserver's --service-account-issuer)" -}}
{{- end -}}
{{- if not (dig "workloadIdentity" "providerKubernetes" "providerConfigRef" "" $capz) -}}
{{- fail "kagent.harness.snapshotStore.crossplane.capz.workloadIdentity.providerKubernetes.providerConfigRef is required for provider capz: provider-kubernetes bridges the identity's generated ids into the RoleAssignment and into the s3proxy pods' Secret" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and $xp.enabled (eq $xp.provider "aws") (dig "s3proxy" "enabled" false $store) -}}
{{- fail "kagent.harness.snapshotStore.s3proxy.enabled is on next to crossplane.provider aws: the façade fronts Azure Blob and has no place in front of an S3 bucket — turn it off (it is on by itself with provider capz)" -}}
{{- end -}}
{{- if include "agent-platform.substrateStore.s3proxy" . -}}
{{- $az := include "agent-platform.substrateStore.azure" . | fromJson -}}
{{- $keyRef := dig "s3proxy" "azure" "accountKeySecretRef" dict $store -}}
{{- range $k := list "endpoint" "account" "container" -}}
{{- if not (index $az $k) -}}
{{- fail (printf "kagent.harness.snapshotStore.s3proxy.azure.%s is required while kagent.harness.snapshotStore.s3proxy is on without the capz Crossplane block: the façade needs the Azure Blob account it fronts" $k) -}}
{{- end -}}
{{- end -}}
{{- if eq $mode "capz" -}}
{{- if or $keyRef.name $keyRef.key -}}
{{- fail "kagent.harness.snapshotStore.s3proxy.azure.accountKeySecretRef is set next to crossplane.provider capz: the façade runs as the Workload Identity the capz block renders and never reads an account key — leave accountKeySecretRef unset" -}}
{{- end -}}
{{- else -}}
{{- if not (and $keyRef.name $keyRef.key) -}}
{{- fail "kagent.harness.snapshotStore.s3proxy.azure.accountKeySecretRef.name and .key are required while the façade runs without the capz Crossplane block: it reaches the account with an account key from that Secret (release namespace)" -}}
{{- end -}}
{{- end -}}
{{- if not (regexMatch "^https?://" $az.endpoint) -}}
{{- fail (printf "kagent.harness.snapshotStore.s3proxy.azure.endpoint (%s) must be an http(s) URL (https://<account>.blob.core.windows.net)" $az.endpoint) -}}
{{- end -}}
{{- if dig "rustfs" "enabled" false (.Values.substrate | default dict) -}}
{{- fail "substrate.rustfs.enabled is on while kagent.harness.snapshotStore.s3proxy renders the façade: the substrate chart sets the S3 environment for its bundled store and the derived one for the façade would repeat the variables — turn substrate.rustfs.enabled off" -}}
{{- end -}}
{{- end -}}
{{- if $mode -}}
{{- $explicit := dig "harness" "snapshotLocation" "" (.Values.kagent | default dict) -}}
{{- $derived := include "agent-platform.substrateStore.location" . -}}
{{- if and $explicit (ne $explicit $derived) -}}
{{- fail (printf "kagent.harness.snapshotLocation (%s) differs from the location kagent.harness.snapshotStore renders (%s): the store block names the bucket and the prefix — leave kagent.harness.snapshotLocation unset, or turn kagent.harness.snapshotStore.crossplane.enabled off and name an existing store" $explicit $derived) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* The IAM role the block renders: aws.roleName, else the bucket name. */}}
{{- define "agent-platform.substrateStore.awsRoleName" -}}
{{- $aws := (include "agent-platform.substrateStore.block" . | fromJson).crossplane.aws -}}
{{- $aws.roleName | default $aws.bucketName -}}
{{- end -}}

{{- define "agent-platform.substrateStore.awsRoleArn" -}}
{{- $xp := (include "agent-platform.substrateStore.block" . | fromJson).crossplane -}}
{{- printf "%s:iam::%s:role/%s" (include "agent-platform.crossplane.awsPartition" (dict "xp" $xp)) $xp.aws.accountId (include "agent-platform.substrateStore.awsRoleName" .) -}}
{{- end -}}

{{/*
The two Substrate ServiceAccounts that read and write snapshots, as the
substrate chart names them under the release the meta chart creates
(releaseName `substrate`, which the chart's fullname helper leaves unprefixed):
atelet (the node agent) and ate-api-server.
*/}}
{{- define "agent-platform.substrateStore.serviceAccounts" -}}
{{- list "atelet" "ate-api-server" | toJson -}}
{{- end -}}

{{/*
The public hostname of the kagent controller route: kagent.controllerRoute.hostname
when set, else agentgateway.<global.domain>; a render failure with neither. The
gRPC origin the Dev Portal dials (app-config apiBaseUrl) and the hostname of the
public GRPCRoute.
Usage: include "agent-platform.kagent.controllerHostname" .
*/}}
{{- define "agent-platform.kagent.controllerHostname" -}}
{{- include "agent-platform.hostname" (dict "ctx" . "prefix" "agentgateway" "override" .Values.kagent.controllerRoute.hostname "key" "kagent.controllerRoute.hostname") -}}
{{- end -}}

{{/*
The JWKS endpoint the kagent controller fetches to verify people's tokens, as
{ "host": "<host>", "port": <int>, "inCluster": <bool> }: in the
trusted-proxy mode (kagent.controller.auth.mode) with an issuer
(kagent.controller.auth.issuer, kagent.controllerRoute.jwtAuthentication
.issuer, else global.identity.issuerUrl), the host and port of
kagent.controller.auth.jwksURL, else of
kagent.controllerRoute.jwtAuthentication.jwks: the key set the meta chart
derives onto the kagent release (agent-platform.kagent.authentication there).
Emits {} otherwise and with kagent off.
Usage: include "agent-platform.kagent.authenticationJwks" . | fromJson
*/}}
{{- define "agent-platform.kagent.authenticationJwks" -}}
{{- $out := dict -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $auth := dig "controller" "auth" dict $kagent | default dict -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (eq (toString (dig "mode" "" $auth)) "trusted-proxy") -}}
{{- $jwt := dig "controllerRoute" "jwtAuthentication" dict $kagent | default dict -}}
{{- if $auth.issuer | default ($jwt.issuer | default (dig "identity" "issuerUrl" "" (.Values.global | default dict))) -}}
{{- $host := "" -}}
{{- $port := 0 -}}
{{- if $auth.jwksURL -}}
{{- $u := urlParse (toString $auth.jwksURL) -}}
{{- $host = $u.hostname -}}
{{- $port = regexFind ":[0-9]+$" ($u.host | default "") | trimPrefix ":" | default (ternary "80" "443" (eq $u.scheme "http")) | int -}}
{{- else -}}
{{- $host = dig "jwks" "host" "" $jwt -}}
{{- $port = dig "jwks" "port" 443 $jwt | int -}}
{{- end -}}
{{- $host = include "agent-platform.jwks.normalizeHost" $host -}}
{{- if $host -}}
{{- $out = dict "host" $host "port" $port "inCluster" (eq (include "agent-platform.jwks.inCluster" $host) "true") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The JWT claim the caller's identity is taken from — kagent.controller.auth.userIdClaim
(default email), the ONE value both authentication layers read: the controller's
KAGENT_AUTH_USER_ID_CLAIM (kagent chart) and the gateway's x-user-id transformation
(templates/kagent/controller-jwt-policy.yaml), so the two cannot disagree.
Fails the render on a claim that is not a bare identifier: every reader puts it
into CEL as jwt.<claim>, so the guard fires exactly where the claim is consumed.
Usage: include "agent-platform.kagent.userIdClaim" .
*/}}
{{- define "agent-platform.kagent.userIdClaim" -}}
{{- $claim := dig "controller" "auth" "userIdClaim" "email" (.Values.kagent | default dict) -}}
{{- if not (regexMatch "^[A-Za-z_][A-Za-z0-9_]*$" $claim) -}}
{{- fail (printf "kagent.controller.auth.userIdClaim %q is not a plain claim name ([A-Za-z_][A-Za-z0-9_]*); it is read as jwt.<claim> in CEL — the controller route's identity header, the user metric label — and a CEL expression that does not compile takes its whole policy down" $claim) -}}
{{- end -}}
{{- $claim -}}
{{- end -}}

{{/*
The rules of the kagent controller GRPCRoute (a `rules:` list), from
kagent.controllerRoute.grpc.services: one rule per service, forwarding to the
backend given as `.backendRefs` (a YAML string). A service with an EMPTY method
list gets one service-only match — every RPC of the service, translated by the
agentgateway controller (chart >= 2.1.1) into the path prefix "/<service>/";
a service with methods listed gets one exact service/method match per RPC — the
shape an older controller needs, and a way to expose a subset. Either shape
outranks the MCP catch-all's PathPrefix /.
Usage: include "agent-platform.kagent.grpcRules" (dict "ctx" . "backendRefs" $refs) | nindent 4
*/}}
{{- define "agent-platform.kagent.grpcRules" -}}
{{- $services := dig "controllerRoute" "grpc" "services" (dict) .ctx.Values.kagent }}
{{- if not $services }}
{{- fail "kagent.controllerRoute.grpc.services is empty: the controller GRPCRoute needs at least one service" }}
{{- end }}
{{- range $svc, $methods := $services }}
- matches:
{{- if $methods }}
{{- range $methods }}
    - method:
        type: Exact
        service: {{ $svc }}
        method: {{ . }}
{{- end }}
{{- else }}
    - method:
        type: Exact
        service: {{ $svc }}
{{- end }}
  backendRefs:
{{ $.backendRefs | indent 4 }}
{{- end }}
{{- end -}}

{{/*
=== Agent Substrate ===

Substrate's namespaces are fixed: the substrate chart's Roles, Service names and
the kagent controller's ate-api / atenet-router endpoints name ate-system
(upstream's canonical render), and the chart renders the
podcertificate-controller into podcertificate-controller-system. The meta chart
targets its two Substrate releases at the same names.
*/}}
{{- define "agent-platform.substrate.namespace" -}}ate-system{{- end -}}
{{- define "agent-platform.substrate.podcertNamespace" -}}podcertificate-controller-system{{- end -}}

{{/*
The user name of Substrate's conversion Job (ate-convert, ServiceAccount
ate-convert in Substrate's namespace), which the 1.x to 2.0 upgrade runs with
Substrate stopped: `crds prepare` exports and deletes every WorkerPool,
`crds restore` creates them again at ate.dev/v1. The WorkerPool policies of the
organization namespaces and the platform public namespace admit it next to
agent-platform-operator, for WorkerPools only.
*/}}
{{- define "agent-platform.substrate.conversionUser" -}}
system:serviceaccount:{{ include "agent-platform.substrate.namespace" . }}:ate-convert
{{- end -}}

{{/*
The Substrate egress gateway as the data plane sees it. A kagent API v2 agent is
a Substrate actor in the shared WorkerPool, and every actor connection leaves
the worker as a mTLS CONNECT through atenet-egress, which authenticates the
actor at CONNECT time and tunnels the bytes opaquely — so by source IP the
egress pod is the caller of every agent's model call, and the egress cannot add
a header. The ServiceAccount is the substrate chart's bare workload name: the
meta chart installs that chart as the release `substrate` (the component key),
under which its names carry no release prefix, into the fixed namespace above.
*/}}
{{- define "agent-platform.substrate.egressServiceAccount" -}}atenet-egress{{- end -}}

{{/*
The CEL predicate "this request came through the Substrate egress": the source
workload resolved by IP is the egress gateway's pod in its namespace. For
gateway.metricLabels, where it gates the one place a label may read the
identity headers the kagent runtime sends on an actor's model call
(x-kagent-agent, x-kagent-agent-namespace, x-kagent-user) — a caller that is
not the egress keeps its own ServiceAccount, header or not. Accounting, never
authorization: the predicate reads the unverified workload like the labels it
guards.
Usage: {{ include "agent-platform.substrate.egressCall" . }}
*/}}
{{- define "agent-platform.substrate.egressCall" -}}
{{- printf "(source.unverifiedWorkload.namespace == %q && source.unverifiedWorkload.serviceAccount == %q)" (include "agent-platform.substrate.namespace" .) (include "agent-platform.substrate.egressServiceAccount" .) -}}
{{- end -}}

{{/*
Truthy when the platform runs Agent Substrate: the substrate component is on
(absent from the roster = off, a chart that predates it renders none of this).
*/}}
{{- define "agent-platform.substrate.enabled" -}}
{{- include "agent-platform.optionalComponentEnabled" (dict "root" . "name" "substrate") -}}
{{- end -}}

{{/*
Where Substrate's control-plane database lives: "cnpg" (the platform's CNPG
Cluster, through the postgres.databases entry postgres.substrateDatabase names
and its derived Secret), "external" (substrate.postgres
.readWriteConnectionStringSecretRef names a Secret), or "" for none, which the
meta chart refuses and this chart's guard refuses on its own render.
*/}}
{{- define "agent-platform.substrate.postgresMode" -}}
{{- $sub := .Values.substrate | default dict -}}
{{- $pg := dig "postgres" dict $sub | default dict -}}
{{- if eq (toString (dig "enabled" "" $pg)) "true" -}}
{{- fail "substrate.postgres.enabled is true, but the Substrate chart deploys no PostgreSQL: run Substrate on the platform's CloudNativePG database (postgres.enabled with the postgres.databases entry postgres.substrateDatabase names), or name an external database in substrate.postgres.readWriteConnectionStringSecretRef and ownerConnectionStringSecretRef" -}}
{{- end -}}
{{- range $k := list "connectionString" "readWriteConnectionString" "connectionStringSecretRef" -}}
{{- if dig $k "" $pg -}}
{{- fail (printf "substrate.postgres.%s is gone from the Substrate chart, which reads each login's connection string from a Secret: name them in substrate.postgres.readWriteConnectionStringSecretRef and ownerConnectionStringSecretRef ({name, key})" $k) -}}
{{- end -}}
{{- end -}}
{{- $cnpg := and .Values.postgres.enabled (ne (dig "databases" (include "agent-platform.substrate.databaseKey" .) "enabled" true .Values.postgres) false) -}}
{{- if $cnpg -}}cnpg
{{- else if dig "name" "" (get $pg "readWriteConnectionStringSecretRef" | default dict) -}}external
{{- end -}}
{{- end -}}

{{/*
The derived CNPG connection Secret of the Substrate database entry, the DSN the
meta chart hands ate-api-server: <postgres.clusterName>-<postgres.substrateDatabase>-app.
*/}}
{{- define "agent-platform.substrate.databaseSecretName" -}}
{{- printf "%s-%s-app" .Values.postgres.clusterName (include "agent-platform.substrate.databaseKey" .) -}}
{{- end -}}

{{/*
The postgres.databases key of Substrate's control-plane database
(postgres.substrateDatabase).
*/}}
{{- define "agent-platform.substrate.databaseKey" -}}
{{- .Values.postgres.substrateDatabase | default "substrate" -}}
{{- end -}}

{{/*
Refuse a postgres.substrateDatabase that names no postgres.databases entry.
*/}}
{{- define "agent-platform.substrate.validateDatabaseKey" -}}
{{- $key := include "agent-platform.substrate.databaseKey" . -}}
{{- if not (hasKey (.Values.postgres.databases | default dict) $key) -}}
{{- fail (printf "postgres.substrateDatabase (%s) names no postgres.databases entry: add postgres.databases.%s (name, component substrate, secretNamespaces [ate-system]) or name an existing key" $key $key) -}}
{{- end -}}
{{- end -}}

{{/*
postgres.databases resolved: a JSON array of the enabled entries whose
component (if any) is on, while the platform Cluster renders — each with key,
name (spec.name; default the key with - as _), owner (the application role),
cluster, namespace (postgres.namespace), crName (<cluster>-<key>),
reclaimPolicy, extensions, secretNamespaces (postgres.namespace first, then the
entry's, deduplicated). Empty array otherwise. Consumers: the Database CRs, the
derived-Secret hook, the guards, the policies that open Postgres to a consumer.
Usage: include "agent-platform.postgres.databases" . | fromJsonArray
*/}}
{{- define "agent-platform.postgres.databases" -}}
{{- $out := list -}}
{{- if .Values.postgres.enabled -}}
{{- $pg := .Values.postgres -}}
{{- $ns := $pg.namespace | default .Release.Namespace -}}
{{- range $key, $db := ($pg.databases | default dict) -}}
{{- if not (kindIs "map" $db) -}}
{{- fail (printf "postgres.databases.%s must be a map (enabled, name, component, extensions, reclaimPolicy, secretNamespaces)" $key) -}}
{{- end -}}
{{- $component := dig "component" "" $db -}}
{{- $on := and (ne (dig "enabled" true $db) false) (or (not $component) (include "agent-platform.optionalComponentEnabled" (dict "root" $ "name" $component))) -}}
{{- if $on -}}
{{- $targets := list $ns -}}
{{- range (dig "secretNamespaces" list $db) -}}{{- if not (has . $targets) -}}{{- $targets = append $targets . -}}{{- end -}}{{- end -}}
{{- $out = append $out (dict
      "key" $key
      "name" (dig "name" (replace "-" "_" $key) $db)
      "owner" ($pg.applicationDatabase.owner | default "kagent")
      "cluster" $pg.clusterName
      "namespace" $ns
      "crName" (printf "%s-%s" $pg.clusterName $key)
      "reclaimPolicy" (dig "reclaimPolicy" "retain" $db)
      "extensions" (dig "extensions" list $db)
      "component" $component
      "secretNamespaces" $targets) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
=== Kyverno PolicyExceptions ===

The `exceptions:` list of a PolicyException from the rules one workload
violates: each rule is looked up in kyvernoPolicies.rules (rule → the
ClusterPolicy of the cluster's PSS set; a rule without an entry fails the
render naming it), the rules are grouped by policy, and each rule is cited
with its autogen-<rule> — the copy Kyverno generates for the controller kinds
(Deployment, DaemonSet, ...) a pod-level rule matches through. Rendered as YAML
list items; the caller provides the `exceptions:` key.
Usage: include "agent-platform.kyverno.exceptions" (dict "root" $ "rules" (list "host-path" "privileged-containers"))
*/}}
{{- define "agent-platform.kyverno.exceptions" -}}
{{- $root := .root -}}
{{- $byPolicy := dict -}}
{{- range .rules -}}
{{- $policy := index ($root.Values.kyvernoPolicies.rules | default dict) . -}}
{{- if not $policy -}}
{{- fail (printf "kyvernoPolicies.rules names no ClusterPolicy for the rule %q; add `%s: <policy>` (the PSS policy of the cluster's kyverno-policies chart that carries the rule)" . .) -}}
{{- end -}}
{{- $_ := set $byPolicy $policy (append (index $byPolicy $policy | default list) .) -}}
{{- end -}}
{{- range $policy, $rules := $byPolicy }}
- policyName: {{ $policy }}
  ruleNames:
  {{- range $rules }}
    - {{ . }}
    - autogen-{{ . }}
  {{- end }}
{{- end }}
{{- end -}}

{{/*
The `policyRefs:` list of a CEL PolicyException (policies.kyverno.io/v1), from
the same rules agent-platform.kyverno.exceptions takes: each rule is looked up
in kyvernoPolicies.rules (a rule without an entry fails the render the same
way) and each policy is referenced once, as the ValidatingPolicy of the same
name, in the order the kyverno.io/v2 exception lists them. A CEL exception
names policies, not rules: it excepts every rule of each policy it
references. Rendered as YAML list items; the caller provides the
`policyRefs:` key.
Usage: include "agent-platform.kyverno.policyRefs" (dict "root" $ "rules" (list "host-path" "privileged-containers"))
*/}}
{{- define "agent-platform.kyverno.policyRefs" -}}
{{- $root := .root -}}
{{- $policies := dict -}}
{{- range .rules -}}
{{- $policy := index ($root.Values.kyvernoPolicies.rules | default dict) . -}}
{{- if not $policy -}}
{{- fail (printf "kyvernoPolicies.rules names no ClusterPolicy for the rule %q; add `%s: <policy>` (the PSS policy of the cluster's kyverno-policies chart that carries the rule)" . .) -}}
{{- end -}}
{{- $_ := set $policies $policy true -}}
{{- end -}}
{{- range $policy, $_ := $policies }}
- name: {{ $policy }}
  kind: ValidatingPolicy
{{- end }}
{{- end -}}

{{/*
A label selector of a kyverno.io/v2 PolicyException's match (matchLabels, and
matchExpressions with In or Exists) as the CEL condition of a CEL
PolicyException's matchConditions over the labels of .object: "object" (the
resource under admission, a controller's OWN labels at its admission, as
Kyverno matches a selector) or "namespaceObject" (its namespace, for a
namespaceSelector). One line, the clauses AND-ed, every access guarded so the
condition never errors; another operator fails the render.
Usage: include "agent-platform.kyverno.celLabels" (dict "object" "object" "selector" (dict "matchLabels" (dict "app" "atelet")))
*/}}
{{- define "agent-platform.kyverno.celLabels" -}}
{{- $labels := printf "%s.metadata.labels" .object -}}
{{- $clauses := list (printf "%s != null" .object) (printf "has(%s)" $labels) -}}
{{- range $k, $v := .selector.matchLabels | default dict -}}
{{- $clauses = append $clauses (printf "'%s' in %s && %s['%s'] == '%s'" $k $labels $labels $k $v) -}}
{{- end -}}
{{- range .selector.matchExpressions | default list -}}
{{- if eq .operator "Exists" -}}
{{- $clauses = append $clauses (printf "'%s' in %s" .key $labels) -}}
{{- else if eq .operator "In" -}}
{{- $values := list -}}
{{- range .values }}{{ $values = append $values (printf "'%s'" .) }}{{ end -}}
{{- $clauses = append $clauses (printf "'%s' in %s && %s['%s'] in [%s]" .key $labels $labels .key (join ", " $values)) -}}
{{- else -}}
{{- fail (printf "agent-platform.kyverno.celLabels translates the operators In and Exists, not %s (key %s)" .operator .key) -}}
{{- end -}}
{{- end -}}
{{- join " && " $clauses -}}
{{- end -}}

{{/*
kagent.otel.<signal>.enabled resolved to "true" or "false" — .signal is
"traces" or "logs". `auto` (the chart default) follows the resolved
global.observability.metrics.serviceMonitor.enabled, the rule the meta chart
applies before forwarding (the OTLP gateway the exporters send to is part of
the observability platform whose monitoring.coreos.com/v1 CRDs that knob
detects); an explicit true / false wins.
Usage: include "agent-platform.kagent.otelSignal" (dict "root" $ "signal" "traces")
*/}}
{{- define "agent-platform.kagent.otelSignal" -}}
{{- $v := dig "otel" .signal "enabled" "auto" (.root.Values.kagent | default dict) -}}
{{- if or (kindIs "invalid" $v) (and (kindIs "string" $v) (eq $v "auto")) -}}
{{- include "agent-platform.shape.serviceMonitor" .root -}}
{{- else -}}
{{- include "agent-platform.shape.resolve" (dict "root" .root "key" (printf "kagent.otel.%s.enabled" .signal) "value" $v "api" "monitoring.coreos.com/v1") -}}
{{- end -}}
{{- end -}}

{{/*
One OTLP destination for a network policy, from an exporter endpoint read
the way the SDKs read it: a JSON {endpoint, namespace, port}. A port left
out is the OTLP default, 4317, or 4318 for the http/protobuf protocol and
443 for an https URL. An endpoint at an in-cluster Service address
(<service>.<namespace>.svc[.cluster.local]) yields its namespace, whose
pods the rule selects; any other host yields an empty namespace and the
rule falls back to the cluster entity on that port. Shared by kagent's
exporters (agent-platform.kagent.otlpTargets) and klaus-gateway's
(templates/klausgateway/netpol.yaml).
Usage: include "agent-platform.otlpTarget" (dict "endpoint" $e "protocol" $p) | fromJson
*/}}
{{- define "agent-platform.otlpTarget" -}}
{{- $endpoint := .endpoint | toString | trim -}}
{{- $protocol := .protocol | default "grpc" | toString | lower -}}
{{- $scheme := "" -}}
{{- $rest := $endpoint -}}
{{- if contains "://" $endpoint -}}
{{- $parts := splitList "://" $endpoint -}}
{{- $scheme = first $parts | lower -}}
{{- $rest = rest $parts | join "://" -}}
{{- end -}}
{{- $hostport := splitList "/" $rest | first -}}
{{- $host := $hostport -}}
{{- $port := "" -}}
{{- if regexMatch ":[0-9]+$" $hostport -}}
{{- $host = regexReplaceAll ":[0-9]+$" $hostport "" -}}
{{- $port = regexFind "[0-9]+$" $hostport -}}
{{- end -}}
{{- if not $port -}}
{{- if eq $scheme "https" -}}{{- $port = "443" -}}
{{- else if eq $protocol "http/protobuf" -}}{{- $port = "4318" -}}
{{- else -}}{{- $port = "4317" -}}
{{- end -}}
{{- end -}}
{{- $ns := "" -}}
{{- if regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?\\.svc(\\.cluster\\.local)?\\.?$" $host -}}
{{- $ns = index (splitList "." $host) 1 -}}
{{- end -}}
{{- dict "endpoint" $endpoint "namespace" $ns "port" $port | toJson -}}
{{- end -}}

{{/*
One cilium egress rule to an OTLP destination (agent-platform.otlpTarget):
the pods of the Service's namespace on the endpoint's port, or the cluster
entity on that port for an endpoint that is not an in-cluster Service
address. .who names the sender in the rule's comment. Rendered as a YAML
list item; include with nindent under `egress:`.
*/}}
{{- define "agent-platform.otlpEgressRule" -}}
# The OTLP gateway {{ .who }} ({{ .target.endpoint }}).
{{- if .target.namespace }}
- toEndpoints:
    - matchLabels:
        io.kubernetes.pod.namespace: {{ .target.namespace }}
{{- else }}
- toEntities:
    - cluster
{{- end }}
  toPorts:
    - ports:
        - port: {{ .target.port | quote }}
          protocol: TCP
{{- end -}}

{{/*
The metrics port of a component whose chart block carries observability.metrics
(the managers): observability.metrics.port, 9464 by default, while
observability.metrics.enabled, which the charts default to true; empty when
off. The chart serves it as the container and Service port `metrics`, apart
from the API port.
Usage: include "agent-platform.componentMetricsPort" $chart
*/}}
{{- define "agent-platform.componentMetricsPort" -}}
{{- if dig "observability" "metrics" "enabled" true . -}}
{{- dig "observability" "metrics" "port" 9464 . | int -}}
{{- end -}}
{{- end -}}

{{/*
The egress rule to the OTLP gateway of a component whose chart block carries
observability.otel (the managers, backstage): .chart is that block, .who names
the sender in the rule's comment, .flavor is cilium or kubernetes. The pods of
the endpoint's namespace on its port (agent-platform.otlpTarget), else the
cluster entity (cilium) or any address (kubernetes) on that port. Nothing when
the endpoint is empty. Rendered as a YAML list item; include with nindent under
`egress:`.
*/}}
{{- define "agent-platform.componentOtlpEgress" -}}
{{- $endpoint := dig "observability" "otel" "endpoint" "" .chart | toString | trim -}}
{{- if and $endpoint (ne $endpoint "auto") -}}
{{- $otlp := include "agent-platform.otlpTarget" (dict "endpoint" $endpoint "protocol" (dig "observability" "otel" "protocol" "grpc" .chart)) | fromJson -}}
{{- if eq .flavor "cilium" -}}
{{- include "agent-platform.otlpEgressRule" (dict "target" $otlp "who" .who) -}}
{{- else }}
# The OTLP gateway {{ .who }} ({{ $otlp.endpoint }}).
- to:
    {{- if $otlp.namespace }}
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ $otlp.namespace }}
    {{- else }}
    - ipBlock:
        cidr: 0.0.0.0/0
    {{- end }}
  ports:
    - port: {{ $otlp.port | int }}
      protocol: TCP
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The OTLP gateways kagent's exporters send to, for a network policy: a JSON
list of {endpoint, namespace, port} (agent-platform.otlpTarget), one per
distinct destination of the signals that are on (kagent.otel.traces /
.logs), read the way the kagent chart renders them: a signal's own endpoint
and protocol, else kagent.otel.exporter.otlp's. Empty when both signals are
off: no export, no rule.
Usage: include "agent-platform.kagent.otlpTargets" . | fromJsonArray
*/}}
{{- define "agent-platform.kagent.otlpTargets" -}}
{{- $targets := list -}}
{{- $seen := dict -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $otlp := dig "otel" "exporter" "otlp" dict $kagent -}}
{{- range $signal := list "traces" "logs" -}}
{{- if eq (include "agent-platform.kagent.otelSignal" (dict "root" $ "signal" $signal)) "true" -}}
{{- $own := dig "otel" $signal dict $kagent -}}
{{- $endpoint := $own.endpoint | default $otlp.endpoint | default "" | toString | trim -}}
{{- $protocol := $own.protocol | default $otlp.protocol | default "grpc" | toString | lower -}}
{{- if $endpoint -}}
{{- $t := include "agent-platform.otlpTarget" (dict "endpoint" $endpoint "protocol" $protocol) | fromJson -}}
{{- $key := printf "%s:%s" $t.namespace $t.port -}}
{{- if not (hasKey $seen $key) -}}
{{- $_ := set $seen $key true -}}
{{- $targets = append $targets $t -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $targets | toJson -}}
{{- end -}}

{{/*
The cilium egress rules to the OTLP gateways Substrate's control plane exports
to (ate-api-server, ate-controller, atelet and the atenet router), one per
distinct destination of the signals that are on. A signal exports when it is
enabled (the substrate chart's default) and resolves to an endpoint: its own
substrate.otel.<signal>.endpoint, else substrate.otel.endpoint — the chart's
substrate.otel.signalEndpoint. The chart's exporters speak gRPC only. Empty
when no signal has an endpoint.
*/}}
{{- define "agent-platform.substrate.otlpEgress" -}}
{{- $otel := dig "otel" dict (.Values.substrate | default dict) -}}
{{- $seen := dict -}}
{{- $first := true -}}
{{- range $signal := list "traces" "metrics" "logs" -}}
{{- $cfg := index $otel $signal | default dict -}}
{{- if ne (toString (dig "enabled" true $cfg)) "false" -}}
{{- $endpoint := $cfg.endpoint | default $otel.endpoint | default "" | toString | trim -}}
{{- if $endpoint -}}
{{- $t := include "agent-platform.otlpTarget" (dict "endpoint" $endpoint "protocol" "grpc") | fromJson -}}
{{- $key := printf "%s:%s" $t.namespace $t.port -}}
{{- if not (hasKey $seen $key) -}}
{{- $_ := set $seen $key true -}}
{{- if not $first }}
{{ end -}}
{{- $first = false -}}
{{- include "agent-platform.otlpEgressRule" (dict "target" $t "who" "Substrate's exporters send to") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The cilium egress rules to the OTLP gateways kagent's exporters send to
(agent-platform.kagent.otlpTargets), one per destination
(agent-platform.otlpEgressRule). Nothing when both signals are off (an empty
string, so `with` gates a caller's comment). Include with nindent under
`egress:`.
*/}}
{{- define "agent-platform.kagent.otlpEgress" -}}
{{- range $i, $t := include "agent-platform.kagent.otlpTargets" . | fromJsonArray -}}
{{- if $i }}
{{ end -}}
{{- include "agent-platform.otlpEgressRule" (dict "target" $t "who" "kagent's exporters send to") -}}
{{- end }}
{{- end -}}

{{/*
An MCPServer's spec.approval from a values block (Governing tool calls),
validated the way the CRD's CEL rules check it so
a wrong value fails the render naming the key: `rule` Allow, Ask or Block (a
Block rule hides and refuses every tool without its own entry), `tools` a
map of at most 512 tool names to Allow, Ask or Block, nothing else. Renders the
`approval:` block at two spaces of indentation, nothing for an empty or null
block.
Usage: include "agent-platform.mcpServerApproval" (dict "approval" $block "key" "<values path>")
*/}}
{{- define "agent-platform.mcpServerApproval" -}}
{{- $a := .approval | default dict -}}
{{- if $a -}}
{{- if not (kindIs "map" $a) -}}
{{- fail (printf "%s: want a map with rule and tools" .key) -}}
{{- end -}}
{{- range $k, $_ := $a -}}
{{- if not (has $k (list "rule" "tools")) -}}
{{- fail (printf "%s.%s: unknown key, want rule or tools" $.key $k) -}}
{{- end -}}
{{- end -}}
{{- if hasKey $a "rule" -}}
{{- if not (has (toString $a.rule) (list "Allow" "Ask" "Block")) -}}
{{- fail (printf "%s.rule %q: want Allow, Ask or Block" .key (toString $a.rule)) -}}
{{- end -}}
{{- end -}}
{{- $tools := $a.tools | default dict -}}
{{- if not (kindIs "map" $tools) -}}
{{- fail (printf "%s.tools: want a map of tool name to Allow, Ask or Block" .key) -}}
{{- end -}}
{{- if gt (len $tools) 512 -}}
{{- fail (printf "%s.tools: %d tools, want at most 512 (the MCPServer CRD's maxProperties)" .key (len $tools)) -}}
{{- end -}}
{{- range $tool, $v := $tools -}}
{{- if not (has (toString $v) (list "Allow" "Ask" "Block")) -}}
{{- fail (printf "%s.tools.%s %q: want Allow, Ask or Block" $.key $tool (toString $v)) -}}
{{- end -}}
{{- end }}
approval:
  {{- toYaml $a | nindent 2 }}
{{- end -}}
{{- end -}}
