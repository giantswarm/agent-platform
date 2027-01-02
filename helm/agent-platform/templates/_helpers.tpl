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
The owning team as an annotation, from the same chart annotation as the team
label. kube-state-metrics reads it off the Flux objects into the `team` label of
gotk_resource_info, so an alert on a HelmRelease or OCIRepository this chart
renders names the team. The team-stamper controller writes the team from its
apps-to-teams mapping (keyed by the chart name of the OCIRepository URL), which
does not list every component (substrate, substrate-crds); the chart stamps
them. A component whose chart the mapping gives to another team
(cloudnative-pg, gpu-operator, gateway-api-crds) sets teamAnnotation: false and
gets no annotation from the chart, so team-stamper's value stands.
*/}}
{{- define "annotations.team" -}}
application.giantswarm.io/team: {{ index .Chart.Annotations "io.giantswarm.application.team" | quote }}
{{- end -}}

{{/*
Selector labels
*/}}
{{- define "labels.selector" -}}
app.kubernetes.io/name: {{ include "name" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name | quote }}
{{- end -}}

{{/*
The layer an OCIRepository of this chart takes from the artifact: the Helm
chart, copied as-is for the HelmRelease's chartRef (the form Flux documents).
Without a selector source-controller extracts layers[0], and a signed chart
carries a second layer, its provenance, which `helm push` orders by digest: on
roughly every other signed release the provenance comes first and the
OCIRepository fails with "requires gzip-compressed body" (cloudnative-pg 0.29.1,
giantswarm/agent-platform#649). The artifact revision stays <tag>@<manifest
digest>, so the chart version helm-controller derives from it does not change.
*/}}
{{- define "agent-platform.chartLayerSelector" -}}
layerSelector:
  mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip
  operation: copy
{{- end -}}

{{/*
The Helm timeout of the connectivity release while its pre-upgrade hook backs
up the kagent database (postgres.backup.kagentUpgradeGate in the connectivity
chart): the hook waits up to timeoutSeconds, and Helm waits for hooks within
the release timeout. Empty while the hook does not render.
*/}}
{{- define "agent-platform.kagentUpgradeGateTimeout" -}}
{{- $pg := .Values.postgres | default dict -}}
{{- $b := $pg.backup | default dict -}}
{{- $kagentDb := get ($pg.databases | default dict) "kagent-v2" | default dict -}}
{{- if and $pg.enabled $b.enabled (dig "kagentUpgradeGate" "enabled" false $b) (ne (dig "enabled" true $kagentDb) false) (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- printf "%ds" (add (int (dig "kagentUpgradeGate" "timeoutSeconds" 3600 $b)) 300) -}}
{{- end -}}
{{- end -}}

{{/*
Whether a component is enabled — reads `components.<name>.enabled`, the single
on/off switch. `name` is the components.<key> name, which equals the component's
chart name and is therefore what a dependsOn entry references. A component with
no `enabled` key is force-enabled — except kagent-crds, which then follows
components.kagent. Emits "true" when on, empty string otherwise.

Used to drop a dependsOn reference to a component that is toggled off, so a
consumer does not wait forever on a HelmRelease that was never rendered. With
app-owned CRDs a CR consumer dependsOn the component that ships the CRD (e.g.
connectivity dependsOn agentgateway + kagent), but those components can be off —
kagent by default, agentgateway beside a slice — and then
render no HelmRelease, so
an unfiltered dependsOn would block the always-on consumer indefinitely. An
unknown name (not in components) is kept rather than silently dropped.
Usage: include "agent-platform.componentEnabled" (dict "root" $root "name" "agentgateway")
*/}}
{{- define "agent-platform.componentEnabled" -}}
{{- $root := .root -}}
{{- $c := index $root.Values.components .name -}}
{{- if $c -}}
{{- $on := true -}}
{{- /* An `enabled: null` is no switch: Helm keeps a null only for a key the
       chart's values do not default, the entries below that follow another. */ -}}
{{- if and (hasKey $c "enabled") (not (kindIs "invalid" $c.enabled)) }}{{- $on = $c.enabled }}
{{- else if has .name (list "kagent-crds" "substrate" "substrate-crds" "substrate-podcert" "substrate-atelet" "google-access-token-credential-provider") }}
{{- /* The kagent line ships its CRDs as their own chart and has no runtime
       without Agent Substrate; without an explicit switch these follow
       components.kagent, so a consumer turns on kagent and gets its CRDs, its
       runtime and the credential provider its Vertex AI actors need (an
       explicit false on the first three with kagent on is refused by
       agent-platform.validateKagentCrds / agent-platform.validateSubstrate). */ -}}
{{- $on = eq (include "agent-platform.componentEnabled" (dict "root" $root "name" "kagent")) "true" }}
{{- else if eq .name "agent-platform-mcps" }}
{{- /* The data plane's route to muster: on whenever muster is on
       (agent-platform.validateMusterRoute refuses an explicit false then). */ -}}
{{- $on = eq (include "agent-platform.componentEnabled" (dict "root" $root "name" "muster")) "true" }}
{{- else if eq .name "skill-manager" }}
{{- /* The skill-manager serves agent-manager's skills: on with it, unless
       its own switch says otherwise. */ -}}
{{- $on = eq (include "agent-platform.componentEnabled" (dict "root" $root "name" "agent-manager")) "true" }}
{{- else if eq .name "workspace-manager" }}
{{- /* The workspace-manager follows the one switch workspaces.enabled
       (agent-platform.validateWorkspaces refuses an explicit value that
       disagrees with it). */ -}}
{{- $on = ($root.Values.workspaces | default dict).enabled | default false }}
{{- else if eq .name "agent-platform-operator" }}
{{- /* The operator follows the one switch agentPlatformOrganizations.enabled
       (agent-platform.validateOrganizations refuses an explicit value that
       disagrees with it). */ -}}
{{- $on = ($root.Values.agentPlatformOrganizations | default dict).enabled | default false }}
{{- end }}
{{- if and $on (eq .name "default-agent") }}
{{- /* An agent: only where kagent runs it, muster serves its tools and
       agent-manager, whose tools it calls, is on. */ -}}
{{- $on = and (eq (include "agent-platform.componentEnabled" (dict "root" $root "name" "kagent")) "true") (eq (include "agent-platform.componentEnabled" (dict "root" $root "name" "muster")) "true") (eq (include "agent-platform.componentEnabled" (dict "root" $root "name" "agent-manager")) "true") }}
{{- end }}
{{- if $on }}true{{- end -}}
{{- else -}}
true
{{- end -}}
{{- end -}}

{{/*
The tenant identity of the agents' Flux HelmReleases: kagent.fluxServiceAccountName
while the kagent component is on, "" otherwise. The connectivity chart renders
the ServiceAccount and its RoleBinding from the same value (a helper of the same
name there) and exports it to the portal's app-config; this copy derives
agent-manager's flux.helmReleaseServiceAccount (componentDerivedValues), so the
three consumers cannot disagree.
Usage: include "agent-platform.kagent.fluxServiceAccountName" .
*/}}
{{- define "agent-platform.kagent.fluxServiceAccountName" -}}
{{- if (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- dig "fluxServiceAccountName" "" (.Values.kagent | default dict) -}}
{{- end -}}
{{- end -}}

{{/*
The credential providers' namespacePolicies, as JSON {"policies": [...]}: the
installation's own substrate.credentialProvider.namespacePolicies and, with
agentPlatformOrganizations.enabled, the organizations' agents (giantswarm/agent-platform#1041): each namespace
labelled agent-platform.orgNamespaces.label is read by the atespace of its own name only (an
ownNamespaceSelector entry), and ate-golden, where every template's golden
actor boots, reads them all (allowedNamespaceSelector on its entry, so that
entry's secretSelector narrows it there too). The platform public namespace
public-agents (agent-platform.platformPublicNamespace,
giantswarm/giantswarm#39639), which carries no organization label, is read by
the atespace of its own name (an entry of its own, unless the installation's
policies name that atespace) and by ate-golden (in its allowedNamespaces), by
name, as the kagent namespace. Each derived entry once; an
ate-golden entry that selects other namespaces fails. Substrate's bundled
provider and the Google access-token plugin get the same list.
Usage: (include "agent-platform.credentialProvider.namespacePolicies" $root | fromJson).policies
*/}}
{{- define "agent-platform.credentialProvider.namespacePolicies" -}}
{{- $own := dig "credentialProvider" "namespacePolicies" list (.Values.substrate | default dict) -}}
{{- if not (include "agent-platform.organizations.on" .) -}}
{{- toJson (dict "policies" $own) -}}
{{- else -}}
{{- $sel := dict "matchExpressions" (list (dict "key" (include "agent-platform.orgNamespaces.label" .) "operator" "Exists")) -}}
{{- $public := include "agent-platform.platformPublicNamespace" . -}}
{{- $policies := list -}}
{{- $golden := false -}}
{{- $ownSel := false -}}
{{- $ownPublic := false -}}
{{- range $i, $p := $own -}}
{{- if eq (toJson ($p.ownNamespaceSelector | default dict)) (toJson $sel) -}}{{- $ownSel = true -}}{{- end -}}
{{- if eq ($p.atespace | default "") $public -}}{{- $ownPublic = true -}}{{- end -}}
{{- if eq ($p.atespace | default "") "ate-golden" -}}
{{- if and $p.allowedNamespaceSelector (ne (toJson $p.allowedNamespaceSelector) (toJson $sel)) -}}
{{- fail (printf "substrate.credentialProvider.namespacePolicies[%d] (ate-golden) has an allowedNamespaceSelector (%s) other than the organizations' namespaces (%s), which %s sets on it: leave it unset" $i (toJson $p.allowedNamespaceSelector) (toJson $sel) "agentPlatformOrganizations.enabled") -}}
{{- end -}}
{{- $allowed := $p.allowedNamespaces | default list -}}
{{- if not (has $public $allowed) -}}{{- $allowed = append $allowed $public -}}{{- end -}}
{{- $p = merge (dict "allowedNamespaceSelector" $sel "allowedNamespaces" $allowed) (omit $p "allowedNamespaces") -}}
{{- $golden = true -}}
{{- end -}}
{{- $policies = append $policies $p -}}
{{- end -}}
{{- if not $golden -}}{{- $policies = append $policies (dict "atespace" "ate-golden" "allowedNamespaces" (list $public) "allowedNamespaceSelector" $sel) -}}{{- end -}}
{{- if not $ownPublic -}}{{- $policies = append $policies (dict "atespace" $public "allowedNamespaces" (list $public)) -}}{{- end -}}
{{- if not $ownSel -}}{{- $policies = append $policies (dict "ownNamespaceSelector" $sel) -}}{{- end -}}
{{- toJson (dict "policies" $policies) -}}
{{- end -}}
{{- end -}}

{{/*
=== Secret readers where bound (giantswarm/agent-platform#1269) ===

Substrate's credential provider and the Google access-token plugin each read
the Secret an actor's credential names, after checking the actor's grant in
their own process. From Substrate 1.18.0 (credentialProvider.rbac.namespaces)
and the plugin 0.3.0 (rbac.namespaces) their Secret reader ClusterRole is
bound by RoleBinding in listed namespaces only, not cluster-wide: on a
management cluster every workload cluster's admin kubeconfig is a Secret.
This chart lists the namespaces the grants name (allowedNamespaces of every
namespacePolicies entry, the platform namespace among them), and with
agentPlatformOrganizations.enabled agent-platform-operator binds both readers
in every organization namespace (its additionalRoleBindings).
*/}}

{{/* The first agent-platform-operator release that takes additionalRoleBindings (giantswarm/agent-platform-operator#98). */}}
{{- define "agent-platform.operator.additionalRoleBindingsFloor" -}}0.8.0{{- end -}}

{{/*
"true" while the operator keeps additionalRoleBindings: the organizations
are on and the floor of components.agent-platform-operator.versionRange is
agent-platform.operator.additionalRoleBindingsFloor or later; else empty.
*/}}
{{- define "agent-platform.operator.keepsBindings" -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "agent-platform-operator" "versionRange" "" .Values.components) -}}
{{- if and (include "agent-platform.organizations.on" .) $floor (semverCompare (printf ">=%s-0" (include "agent-platform.operator.additionalRoleBindingsFloor" .)) (regexReplaceAll "-0$" $floor "")) -}}true{{- end -}}
{{- end -}}

{{/*
The operator's additionalRoleBindings, as a JSON list of {clusterRoleName,
subjects: [{kind: ServiceAccount, namespace, name}]}, the shape of Capsule's
Tenant additionalRoleBindings: the ServiceAccounts of other namespaces it
binds in every organization namespace, by a RoleBinding named after the
ClusterRole that holds the subjects of all its entries. Each entry comes from
one grant below, {clusterRole, serviceAccount: {namespace, name}}, which the
connectivity chart's admission policies receive as it is. The list is short and named on purpose: every
entry has a written reason (below) and read rights on one kind only, so it
never becomes a general door into organization namespaces (the
agent-platform-organizations plan, "Management-cluster profile", item 7). The
connectivity chart's admission policies admit these pairs and no other
(agent-platform.organizations.additionalRoleBindings there):
  - Substrate's credential providers, each with its Secret reader
    (agent-platform.operator.secretReaderBindings): they read the Secret an
    actor's credential names in the actor's own organization namespace;
  - muster, with get on Secrets, while muster is on
    (agent-platform.operator.musterSecretReader): it reads the key a
    connector of the organization names, to send it to the connector;
  - agent-manager, with get on HelmReleases, while its tool approval is on
    (agent-platform.operator.approvalReader): it reads the agent's tool
    approval settings in the agent's release before it starts a Session;
  - agent-manager, connector-manager and model-manager, with credential-api:manager, each
    while it and credential-api are on (agent-platform.operator.credentialApiManagers):
    they open credential-api operations for the organization's models,
    egress policies and connectors; and credential-api's ServiceAccount
    with credential-api:writer beside them, which writes the Secret of such
    an operation by impersonating the person (Secret create and update, as a
    person only).
Empty while the operator keeps no bindings (agent-platform.operator.keepsBindings).
Usage: include "agent-platform.operator.additionalRoleBindings" . | fromJsonArray
*/}}
{{- define "agent-platform.operator.additionalRoleBindings" -}}
{{- $grants := include "agent-platform.operator.secretReaderBindings" . | fromJsonArray -}}
{{- with include "agent-platform.operator.musterSecretReader" . | fromJson -}}
{{- $grants = append $grants . -}}
{{- end -}}
{{- with include "agent-platform.operator.approvalReader" . | fromJson -}}
{{- $grants = append $grants . -}}
{{- end -}}
{{- $out := list -}}
{{- range $grants -}}
{{- $out = append $out (dict "clusterRoleName" .clusterRole "subjects" (list (dict "kind" "ServiceAccount" "namespace" .serviceAccount.namespace "name" .serviceAccount.name))) -}}
{{- end -}}
{{- with include "agent-platform.operator.credentialApiManagers" . | fromJsonArray -}}
{{- $subjects := list -}}
{{- range . -}}
{{- $subjects = append $subjects (dict "kind" "ServiceAccount" "namespace" .namespace "name" .name) -}}
{{- end -}}
{{- $out = append $out (dict "clusterRoleName" "credential-api:manager" "subjects" $subjects) -}}
{{- $writer := include "agent-platform.credentialApi.serviceAccount" $ | fromJson -}}
{{- $out = append $out (dict "clusterRoleName" "credential-api:writer" "subjects" (list (dict "kind" "ServiceAccount" "namespace" $writer.namespace "name" $writer.name))) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The credential providers' grants of the operator's additionalRoleBindings,
as a JSON list of {clusterRole, serviceAccount: {namespace, name}}: Substrate's bundled provider (release substrate, so
its names are bare) and, while its component is on, the Google access-token
plugin, each with its Secret reader. Empty while the operator keeps no
bindings. agent-platform.credentialProvider.readerNamespaces counts these
entries only.
Usage: include "agent-platform.operator.secretReaderBindings" . | fromJsonArray
*/}}
{{- define "agent-platform.operator.secretReaderBindings" -}}
{{- $out := list -}}
{{- if include "agent-platform.operator.keepsBindings" . -}}
{{- $ns := dig "substrate" "targetNamespace" "ate-system" .Values.components -}}
{{- $plugin := include "agent-platform.componentEnabled" (dict "root" . "name" "google-access-token-credential-provider") -}}
{{- $pns := dig "google-access-token-credential-provider" "targetNamespace" "ate-system" .Values.components -}}
{{- /* The connectivity chart's admission policy admits the operator's binding
of a provider's ServiceAccount of ate-system only: another namespace binds
nothing, and the readers stay cluster-wide. Substrate itself outside
ate-system fails the render first (agent-platform.validateOrganizations); its
test here is defence in depth, the plugin's is live. */ -}}
{{- if and (eq $ns "ate-system") (or (not $plugin) (eq $pns "ate-system")) -}}
{{- $out = append $out (dict "clusterRole" "k8s-credential-provider-secret-reader" "serviceAccount" (dict "namespace" $ns "name" "k8s-credential-provider")) -}}
{{- if $plugin -}}
{{- $out = append $out (dict "clusterRole" "google-access-token-credential-provider-secret-reader" "serviceAccount" (dict "namespace" $pns "name" "google-access-token-credential-provider")) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/* The first agent-platform-operator release that takes publicNamespace.everyone (giantswarm/agent-platform-operator#83). */}}
{{- define "agent-platform.operator.everyoneFloor" -}}0.7.0-rc.1{{- end -}}

{{/*
The installation's "everyone" (tenants.platform.users) as the RBAC subjects
the operator binds to agent-platform:platform-user in every public namespace
by the RoleBinding agent-platform:everyone (its publicNamespace.everyone), as
JSON {"everyone": [...]}; {} while the organizations are off or the
operator's floor predates the key (the 0.6 chart's closed schema refuses it).
Every subject is forwarded, an OIDC group too (Q68). Each keeps its kind, name
and apiGroup; a ServiceAccount keeps its namespace, or gets the kagent
namespace, where the platform tenant binds it, and a User or Group gets none
(the operator refuses one). Each RBAC identity once, the first: the set the
connectivity chart's admission compares the binding's subjects with
(agent-platform.organizations.everyone there, the same identities).
Usage: include "agent-platform.operator.everyone" . | fromJson
*/}}
{{- define "agent-platform.operator.everyone" -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "agent-platform-operator" "versionRange" "" .Values.components) -}}
{{- if and (include "agent-platform.organizations.on" .) $floor (semverCompare (printf ">=%s" (include "agent-platform.operator.everyoneFloor" .)) (regexReplaceAll "-0$" $floor "")) -}}
{{- $kagentNs := include "agent-platform.kagent.namespace" . -}}
{{- $keys := list -}}
{{- $out := list -}}
{{- range (dig "platform" "users" list (.Values.tenants | default dict) | default list) -}}
{{- $subject := dict "kind" .kind "name" .name -}}
{{- with .apiGroup }}{{ $_ := set $subject "apiGroup" . }}{{ end -}}
{{- $key := printf "%s/%s" .kind .name -}}
{{- if eq .kind "ServiceAccount" -}}
{{- $_ := set $subject "namespace" (.namespace | default $kagentNs) -}}
{{- $key = printf "User/system:serviceaccount:%s:%s" $subject.namespace .name -}}
{{- end -}}
{{- if not (has $key $keys) -}}
{{- $keys = append $keys $key -}}
{{- $out = append $out $subject -}}
{{- end -}}
{{- end -}}
{{- dict "everyone" $out | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/*
The platform public namespace (giantswarm/giantswarm#39639): public-agents, a
fixed name, while the organizations are on (agent-platform.organizations.on),
else empty. The connectivity chart makes it and names it in its policies
(agent-platform.platformPublicNamespace there, the same name); this chart
tells agent-platform-operator, kagent, agent-manager and Substrate's
credential provider.
*/}}
{{- define "agent-platform.platformPublicNamespace" -}}
{{- if include "agent-platform.organizations.on" . }}public-agents{{ end -}}
{{- end -}}

{{/* The first agent-platform-operator release that takes platformPublicNamespace (giantswarm/agent-platform-operator#84). */}}
{{- define "agent-platform.operator.platformPublicNamespaceFloor" -}}0.7.0-rc.2{{- end -}}

{{/*
The platform public namespace as agent-platform-operator keeps it (its
platformPublicNamespace), as JSON {"platformPublicNamespace": {...}}; {} while
the organizations are off or the floor of the operator's versionRange
predates the key (the 0.6 chart's closed schema refuses it):
  - name: public-agents (agent-platform.platformPublicNamespace);
  - harnesses: the Harnesses of the kagent namespace, as the kagent release
    renders them: kagent.harness.name (kagent, the kagent chart's default,
    unless set) while kagent.harness.create is not false, and each
    kagent.harnesses[].name, each once;
  - workers.replicas: platformPublicNamespace.workers.replicas.
Usage: include "agent-platform.operator.platformPublicNamespace" . | fromJson
*/}}
{{- define "agent-platform.operator.platformPublicNamespace" -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "agent-platform-operator" "versionRange" "" .Values.components) -}}
{{- $name := include "agent-platform.platformPublicNamespace" . -}}
{{- if and $name $floor (semverCompare (printf ">=%s" (include "agent-platform.operator.platformPublicNamespaceFloor" .)) (regexReplaceAll "-0$" $floor "")) -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $harnesses := list -}}
{{- if ne (toString (dig "harness" "create" true $kagent)) "false" -}}
{{- $harnesses = append $harnesses (dig "harness" "name" "" $kagent | default "kagent") -}}
{{- end -}}
{{- range (dig "harnesses" list $kagent | default list) -}}
{{- if not .name -}}
{{- fail "kagent.harnesses: every entry names its Harness (name); agent-platform-operator copies each one into the platform public namespace by its name" -}}
{{- end -}}
{{- if not (has .name $harnesses) -}}{{- $harnesses = append $harnesses .name -}}{{- end -}}
{{- end -}}
{{- $replicas := dig "workers" "replicas" 4 (.Values.platformPublicNamespace | default dict) -}}
{{- dict "platformPublicNamespace" (dict "name" $name "harnesses" $harnesses "workers" (dict "replicas" $replicas)) | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/*
"true" while the change-over to the platform public namespace is on
(platformPublicNamespace.changeOver, giantswarm/giantswarm#39703) and the
namespace exists (agent-platform.platformPublicNamespace), else empty.
agent-platform.validatePlatformChangeOver refuses the value without the
namespace.
*/}}
{{- define "agent-platform.changeOver" -}}
{{- if and (dig "changeOver" false (.Values.platformPublicNamespace | default dict)) (include "agent-platform.platformPublicNamespace" .) }}true{{ end -}}
{{- end -}}

{{/*
The platform's shared place (giantswarm/giantswarm#39703): the namespace of
the agents the platform offers to every person, its models and keys, the
default agent and every person's binding. The kagent namespace
(agent-platform.kagent.namespace) until the change-over, the platform public
namespace public-agents after it (agent-platform.changeOver). Every place of
this chart that names the shared place takes it from here; one that names the
kagent namespace for the kagent components or the curated sources keeps
agent-platform.kagent.namespace (make verify-platform-change-over lists them).
The connectivity chart has the same helper, from the same value.
Usage: include "agent-platform.platformNamespace" .
*/}}
{{- define "agent-platform.platformNamespace" -}}
{{- if include "agent-platform.changeOver" . -}}
{{- include "agent-platform.platformPublicNamespace" . -}}
{{- else -}}
{{- include "agent-platform.kagent.namespace" . -}}
{{- end -}}
{{- end -}}

{{/*
The kagent.namespace of a manager's block (agent-manager, model-manager) after
the change-over: the namespace the manager writes the platform's agents and
models into, the platform's shared place (agent-platform.platformNamespace),
public-agents. Empty before the change-over: the block's own value, the kagent
namespace by default, stays. The block's own kagent.namespace is the kagent
namespace unless the installation set it; another value than that and the
shared place fails the render. The manager's release and the connectivity
release, whose guard compares it with the shared place, both get it.
Usage: include "agent-platform.changeOver.kagentNamespace" (dict "root" $ "block" "agent-manager")
*/}}
{{- define "agent-platform.changeOver.kagentNamespace" -}}
{{- if include "agent-platform.changeOver" .root -}}
{{- $platformNs := include "agent-platform.platformNamespace" .root -}}
{{- $own := toString (dig "kagent" "namespace" "" (index .root.Values .block | default dict)) -}}
{{- if and $own (ne $own (include "agent-platform.kagent.namespace" .root)) (ne $own $platformNs) -}}
{{- fail (printf "%s.kagent.namespace (%s) is neither the kagent namespace nor %s: with platformPublicNamespace.changeOver the chart sets it to the platform's shared place %s; leave %s.kagent.namespace unset" .block $own $platformNs $platformNs .block) -}}
{{- end -}}
{{- $platformNs -}}
{{- end -}}
{{- end -}}

{{/*
Fail the render for a change-over that cannot work
(platformPublicNamespace.changeOver): without the organizations there is no
platform public namespace to move to; with an agent-platform-operator range
whose floor predates platformPublicNamespace (agent-platform.operator.platformPublicNamespaceFloor)
the operator keeps no Harness and no WorkerPool copy there, while the
change-over sets the kagent namespace's pool to 0, so no shared agent would
run.
*/}}
{{- define "agent-platform.validatePlatformChangeOver" -}}
{{- if dig "changeOver" false (.Values.platformPublicNamespace | default dict) -}}
{{- if not (include "agent-platform.platformPublicNamespace" .) -}}
{{- fail "platformPublicNamespace.changeOver needs agentPlatformOrganizations.enabled: the platform public namespace public-agents, where the change-over moves the platform's shared agents, exists only with the organizations" -}}
{{- end -}}
{{- if not (include "agent-platform.operator.platformPublicNamespace" . | fromJson).platformPublicNamespace -}}
{{- fail (printf "platformPublicNamespace.changeOver needs agent-platform-operator %s or later (components.agent-platform-operator.versionRange %q): an earlier operator keeps no Harness and no WorkerPool copy in public-agents, and the change-over sets the kagent namespace's pool to 0, so no shared agent would run" (include "agent-platform.operator.platformPublicNamespaceFloor" .) (dig "agent-platform-operator" "versionRange" "" .Values.components)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Fail the render when the default agent's entry (components.default-agent) does
not set inPlatformNamespace: true, that is false, or removed with null. The
values that name the default agent (klaus-gateway's derived a2a.defaultAgent,
agent-manager's tool approval entry of it, the portal's meta agents) do not
read the entry: they name agent-platform.platformNamespace, so a release placed
anywhere else would leave them naming an agent that is not there
(giantswarm/agent-platform#1574, #1592, #1593). Checked with the entry on or
off: the key has one value. It reads the key only where the entry exists.
*/}}
{{- define "agent-platform.validateDefaultAgentPlacement" -}}
{{- $components := .Values.components | default dict -}}
{{- if and (hasKey $components "default-agent") (not (index $components "default-agent" | default dict).inPlatformNamespace) -}}
{{- fail (printf "components.default-agent.inPlatformNamespace must be true: the default agent always lives in the platform namespace, here %s (the kagent namespace, public-agents after platformPublicNamespace.changeOver), where klaus-gateway's a2a.defaultAgent, its tool approval entry and the portal's meta agents name it (giantswarm/agent-platform#1574, #1593). Remove inPlatformNamespace and targetNamespace from the entry" (include "agent-platform.platformNamespace" .)) -}}
{{- end -}}
{{- end -}}

{{/*
The first packaging release of the agentgateway chart whose values schema
admits keys inside controller.podDisruptionBudget (giantswarm/agentgateway#139);
through 2.8.24 it refuses every key and the release fails to render. -0 so a
range widened to prereleases (gitops.prereleases) passes on the same floor; no
release candidate of 2.8.25 predates #139.
*/}}
{{- define "agent-platform.agentgateway.controllerBudgetFloor" -}}2.8.25-0{{- end -}}

{{/*
Build the controller PodDisruptionBudget the agentgateway release receives,
on the $shaped copy in components.yaml: agentgateway.controller
.podDisruptionBudget has the interface of this chart's other budgets
(`enabled`, minAvailable, maxUnavailable, unhealthyPodEvictionPolicy), and the
packaging chart renders the block it receives as the PDB's spec as written,
adding the controller's selector itself and checking nothing. So the block is
rewritten to the spec here: without `enabled`, with maxUnavailable: 1 filled in
while neither bound is set (the default is here and not in values.yaml, so a
minAvailable replaces it with no null; a null in an installation's inline
values does not survive the JSON merge patch of an existing HelmRelease,
giantswarm/agent-platform#418), and removed while `enabled` is false, so the
packaging chart renders no budget. The connectivity release, which receives
the whole tree, reads the same copy and nothing in it. Guards, as the
connectivity chart's for the data plane (gateway.parameters.podDisruptionBudget):
a block that is not a map, a key that is not one of the four (whether the
budget is on or off), a non-boolean `enabled`, both bounds, a string that is
not a percentage from 0% to 100%, a fractional or negative number, a policy
outside the API's enum (the empty string too), a budget that allows no
eviction against agentgateway.controller.replicaCount (an integer minAvailable
at or above it, a percentage minAvailable that rounds up to every replica, a
zero maxUnavailable), and, while the budget is on and the agentgateway release
renders, a components.agentgateway.versionRange whose floor is below
agent-platform.agentgateway.controllerBudgetFloor.
Usage: include "agent-platform.agentgateway.controllerBudget.apply" (dict "root" $ "values" $shaped)
*/}}
{{- define "agent-platform.agentgateway.controllerBudget.apply" -}}
{{- $p := "agentgateway.controller.podDisruptionBudget" -}}
{{- $controller := dig "controller" dict (.values.agentgateway | default dict) -}}
{{- if and (kindIs "map" $controller) (hasKey $controller "podDisruptionBudget") -}}
{{- $pdb := $controller.podDisruptionBudget -}}
{{- if not (kindIs "map" $pdb) -}}
{{- fail (printf "%s=%v is not a map; set %s.enabled: false for no budget, or minAvailable or maxUnavailable under it" $p $pdb $p) -}}
{{- end -}}
{{- $fields := list "enabled" "minAvailable" "maxUnavailable" "unhealthyPodEvictionPolicy" -}}
{{- range $field, $value := $pdb -}}
{{- if not (has $field $fields) -}}
{{- fail (printf "%s.%s is not one of %s; the meta chart builds the budget's spec from these, and the packaging chart adds the controller's selector itself" $p $field (join ", " $fields)) -}}
{{- end -}}
{{- end -}}
{{- if not (kindIs "bool" $pdb.enabled) -}}
{{- fail (printf "%s.enabled=%v is not true or false; set %s.enabled: false for no budget" $p $pdb.enabled $p) -}}
{{- end -}}
{{- $spec := dict -}}
{{- if $pdb.enabled -}}
{{- $replicas := $controller.replicaCount | default 1 -}}
{{- if or (not (or (kindIs "float64" $replicas) (kindIs "int64" $replicas) (kindIs "int" $replicas))) (ne (toString $replicas) (toString ($replicas | int))) (lt ($replicas | int) 1) -}}
{{- fail (printf "agentgateway.controller.replicaCount=%v is not a whole number of 1 or more; the controller budget is checked against it" $replicas) -}}
{{- end -}}
{{- $replicas = $replicas | int -}}
{{- $min := $pdb.minAvailable -}}
{{- $max := $pdb.maxUnavailable -}}
{{- if and (not (kindIs "invalid" $min)) (not (kindIs "invalid" $max)) -}}
{{- fail (printf "%s sets both minAvailable and maxUnavailable; a PodDisruptionBudget takes one of them. Remove maxUnavailable: with neither set the budget is maxUnavailable: 1" $p) -}}
{{- end -}}
{{- range $field, $value := dict "minAvailable" $min "maxUnavailable" $max -}}
{{- if not (kindIs "invalid" $value) -}}
{{- if kindIs "string" $value -}}
{{- if not (regexMatch "^(100|[0-9]{1,2})%$" $value) -}}
{{- fail (printf "%s.%s=%q is neither an integer nor a percentage from 0%% to 100%% (\"50%%\"); Kubernetes rejects the budget" $p $field $value) -}}
{{- end -}}
{{- else if not (or (kindIs "float64" $value) (kindIs "int64" $value) (kindIs "int" $value)) -}}
{{- fail (printf "%s.%s=%v is neither an integer nor a percentage from 0%% to 100%% (\"50%%\"); Kubernetes rejects the budget" $p $field $value) -}}
{{- else if ne (toString $value) (toString ($value | int)) -}}
{{- fail (printf "%s.%s=%v is not a whole number; Kubernetes rejects the budget" $p $field $value) -}}
{{- else if lt ($value | int) 0 -}}
{{- fail (printf "%s.%s=%v is negative; Kubernetes rejects the budget" $p $field $value) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if hasKey $pdb "unhealthyPodEvictionPolicy" -}}
{{- if not (has $pdb.unhealthyPodEvictionPolicy (list "IfHealthyBudget" "AlwaysAllow")) -}}
{{- fail (printf "%s.unhealthyPodEvictionPolicy=%q is not a PodDisruptionBudget eviction policy (IfHealthyBudget, AlwaysAllow); Kubernetes rejects the budget" $p (toString $pdb.unhealthyPodEvictionPolicy)) -}}
{{- end -}}
{{- $_ := set $spec "unhealthyPodEvictionPolicy" $pdb.unhealthyPodEvictionPolicy -}}
{{- end -}}
{{- if not (kindIs "invalid" $min) -}}
{{- if kindIs "string" $min -}}
{{- $pct := $min | trimSuffix "%" | int -}}
{{- if gt (mul $pct $replicas) (mul (sub $replicas 1) 100) -}}
{{- fail (printf "%s.minAvailable=%s of agentgateway.controller.replicaCount=%d rounds up to every replica; the budget would allow no eviction and every node drain would hang on the controller. Lower it, or remove it for maxUnavailable: 1" $p $min $replicas) -}}
{{- end -}}
{{- else if ge ($min | int) $replicas -}}
{{- fail (printf "%s.minAvailable=%v is not below agentgateway.controller.replicaCount=%d; the budget would allow no eviction and every node drain would hang on the controller. Lower it, or remove it for maxUnavailable: 1" $p $min $replicas) -}}
{{- end -}}
{{- $_ := set $spec "minAvailable" $min -}}
{{- else if not (kindIs "invalid" $max) -}}
{{- if eq (toString $max | trimSuffix "%" | int) 0 -}}
{{- fail (printf "%s.maxUnavailable=%v allows no eviction; every node drain would hang on the controller. Set 1, or %s.enabled: false for no budget" $p $max $p) -}}
{{- end -}}
{{- $_ := set $spec "maxUnavailable" $max -}}
{{- else -}}
{{- $_ := set $spec "maxUnavailable" 1 -}}
{{- end -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "agentgateway") -}}
{{- $range := dig "agentgateway" "versionRange" "" (.root.Values.components | default dict) -}}
{{- $floor := include "agent-platform.semverRangeFloor" $range | default "0.0.0" -}}
{{- $want := include "agent-platform.agentgateway.controllerBudgetFloor" .root -}}
{{- if lt ((semver $floor).Compare (semver $want)) 0 -}}
{{- fail (printf "%s.enabled is true but the floor of components.agentgateway.versionRange (%q) is below %s, the first agentgateway chart whose values schema admits the budget (giantswarm/agentgateway#139): raise the range's floor to 2.8.25, or set %s.enabled: false" $p $range (trimSuffix "-0" $want) $p) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $controller "podDisruptionBudget" $spec -}}
{{- else -}}
{{- $_ := unset $controller "podDisruptionBudget" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
agent-manager's entry of the operator's additionalRoleBindings
(giantswarm/giantswarm#39706), as JSON {clusterRole, serviceAccount:
{namespace, name}}, or {} while off. The reason: with tool approval on,
agent-manager reads the HelmRelease that renders an agent before it starts a
Session, since the release's values hold the agent's tool approval settings,
and the start fails closed without them. In an organization namespace the
person starting it may not read the release (a member with
agent-platform:user only, an A2A caller), so the operator binds
agent-manager's ServiceAccount (agent-platform.agentManager.serviceAccount)
there to agent-manager-helmrelease-reader: get on helm.toolkit.fluxcd.io
HelmReleases and nothing else. People get no new right. The connectivity
release gets the same pair (agentPlatformOrganizations.approvalReader), renders
that ClusterRole and admits the binding, before the operator's release rolls
(its dependsOn). On only while:
  - the operator keeps additionalRoleBindings (agent-platform.operator.keepsBindings);
  - agent-manager is on with tool approval (agent-platform.agentManager.toolApproval);
  - the floor of components.agent-manager.versionRange is
    agent-platform.agentManager.approvalReaderFloor or later;
  - no remote target (agent-platform.targetSecretName), as
    muster.toolApproval.releaseNamespaces. Every release of components.yaml
    lands on the target then, the operator's and agent-manager's alike, but
    the organizations are not proven on a target.
Unlike the credential providers' entries, it does not depend on Substrate's
namespace: the policies name agent-manager's namespace from this pair.
Usage: include "agent-platform.operator.approvalReader" . | fromJson
*/}}
{{- define "agent-platform.operator.approvalReader" -}}
{{- $out := dict -}}
{{- if and (include "agent-platform.operator.keepsBindings" .) (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) (include "agent-platform.agentManager.toolApproval" .) (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" (include "agent-platform.agentManager.approvalReaderFloor" .))) (not (include "agent-platform.targetSecretName" .)) -}}
{{- $out = dict "clusterRole" "agent-manager-helmrelease-reader" "serviceAccount" (include "agent-platform.agentManager.serviceAccount" . | fromJson) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The managers bound to credential-api:manager in every organization namespace,
as a JSON list of ServiceAccounts {namespace, name}, [] while none. The reason:
a manager opens a credential-api operation when a write needs a key
(agent-manager for models and egress policies, connector-manager for
connectors), and credential-api opens it only where a SubjectAccessReview
grants the manager's ServiceAccount create on operations.credential.giantswarm.io
in the target namespace. The ClusterRole credential-api:manager, which
credential-api's chart ships bound to no one, holds that rule and nothing else;
the API server serves no such resource, so the binding grants no Kubernetes
access. The operator binds the list by one RoleBinding named after the
ClusterRole in every organization namespace, never cluster-wide (the platform
namespace's binding of agent-manager is the connectivity chart's,
agent-manager/credential-api-manager.yaml there). People get no new right: the
person still writes the Secret with their own RBAC. The connectivity release
gets the same list (credentialApi.managers) and
admits the binding. Empty unless the operator keeps additionalRoleBindings
(agent-platform.operator.keepsBindings), credential-api is on and there is no
remote target (agent-platform.targetSecretName: the organizations are not
proven on a target); then agent-manager, connector-manager and model-manager
while each is on.
Usage: include "agent-platform.operator.credentialApiManagers" . | fromJsonArray
*/}}
{{/*
credential-api's ServiceAccount, as JSON {namespace, name}: bound to
credential-api:writer wherever a manager is bound to credential-api:manager.
Usage: include "agent-platform.credentialApi.serviceAccount" . | fromJson
*/}}
{{- define "agent-platform.credentialApi.serviceAccount" -}}
{{- dict "namespace" (dig "credential-api" "targetNamespace" "agent-platform-credential-api" .Values.components) "name" (dig "serviceAccount" "name" "credential-api" (index .Values "credential-api" | default dict)) | toJson -}}
{{- end -}}

{{/*
The port of credential-api's manager API on its in-cluster Service: 8081, the
listener of its own that credential-api's NetworkPolicy opens only to the
managers' namespaces, from credential-api 0.11; 8080 while
components.credential-api.versionRange admits an earlier release, which serves
the manager API beside the page.
Usage: include "agent-platform.credentialApi.managerPort" . | int
*/}}
{{- define "agent-platform.credentialApi.managerPort" -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "credential-api" "versionRange" "" .Values.components) -}}
{{- if and $floor (semverCompare ">=0.11.0-0" $floor) }}8081{{ else }}8080{{ end -}}
{{- end -}}

{{/*
The URL managers open credential-api operations at: its in-cluster Service on
the manager port (agent-platform.credentialApi.managerPort).
Usage: include "agent-platform.credentialApi.managerURL" .
*/}}
{{- define "agent-platform.credentialApi.managerURL" -}}
{{- printf "http://credential-api.%s.svc:%s" (dig "credential-api" "targetNamespace" "agent-platform-credential-api" .Values.components) (include "agent-platform.credentialApi.managerPort" .) -}}
{{- end -}}

{{/*
The namespaces credential-api's NetworkPolicy admits to the manager port
(its networkPolicy.managerNamespaces), as a sorted JSON list: where the
managers bound to credential-api:manager run. The managers the operator binds
in every organization namespace (agent-platform.operator.credentialApiManagers),
model-manager while it manages credentials
(agent-platform.modelManager.credentialManagerEnabled) and agent-manager, which
the connectivity chart binds in the platform's Agent namespace while it,
credential-api and kagent are on.
Usage: include "agent-platform.credentialApi.managerNamespaces" . | fromJsonArray
*/}}
{{- define "agent-platform.credentialApi.managerNamespaces" -}}
{{- $out := list -}}
{{- range include "agent-platform.operator.credentialApiManagers" . | fromJsonArray -}}
{{- $out = append $out .namespace -}}
{{- end -}}
{{- if include "agent-platform.modelManager.credentialManagerEnabled" . -}}
{{- $out = append $out (include "agent-platform.modelManager.credentialManager" . | fromJson).namespace -}}
{{- end -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- $out = append $out (include "agent-platform.componentNamespace" (dict "root" . "name" "agent-manager")) -}}
{{- end -}}
{{- $out | uniq | sortAlpha | toJson -}}
{{- end -}}

{{/*
How the installation's API server maps a person's ID token to a Kubernetes
user, as a structured authentication issuer's claimMappings: the username
claim is kagent.controller.auth.userIdClaim (email on Giant Swarm
installations), the username and groups prefixes and the groups claim
kagent.controller.authorization's usernamePrefix, groupsClaim and
groupsPrefix, the values kagent-extensions maps people with.
Usage: include "agent-platform.apiServerClaimMappings" . | fromJson
*/}}
{{- define "agent-platform.apiServerClaimMappings" -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $authz := dig "controller" "authorization" dict $kagent | default dict -}}
{{- dict
  "username" (dict "claim" (dig "controller" "auth" "userIdClaim" "email" $kagent) "prefix" (toString (dig "usernamePrefix" "" $authz)))
  "groups" (dict "claim" (toString (dig "groupsClaim" "groups" $authz)) "prefix" (toString (dig "groupsPrefix" "" $authz))) | toJson -}}
{{- end -}}

{{- define "agent-platform.operator.credentialApiManagers" -}}
{{- $out := list -}}
{{- if and (include "agent-platform.operator.keepsBindings" .) (include "agent-platform.componentEnabled" (dict "root" . "name" "credential-api")) (not (include "agent-platform.targetSecretName" .)) -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager") -}}
{{- $out = append $out (include "agent-platform.agentManager.serviceAccount" . | fromJson) -}}
{{- end -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "connector-manager") -}}
{{- $out = append $out (include "agent-platform.connectorManager.serviceAccount" . | fromJson) -}}
{{- end -}}
{{- if include "agent-platform.modelManager.credentialManagerEnabled" . -}}
{{- $out = append $out (include "agent-platform.modelManager.credentialManager" . | fromJson) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
muster's Secret reader entry of the operator's additionalRoleBindings, as
JSON {clusterRole, serviceAccount: {namespace, name}}, or {} while off. The
reason: muster reads the Secret a connector (an MCPServer of an organization
namespace) names in headersFrom or a clientCredentialsSecretRef with its own
ServiceAccount and sends it to the connector's endpoints; its chart grants
that read in its own namespace only (rbac.additionalSecretNamespaces), so
without this binding a connector's key is admitted and never sent. The
operator binds muster's ServiceAccount in every organization namespace,
never cluster-wide, to muster-secret-reader: get on Secrets, no list or
watch, so muster reads a Secret by its name only. Which Secrets a connector
may name stays the admission policies' (agent-platform-tenant-credential-refs:
a tenant-credential- Secret of its own namespace; muster's
mcpserver-secret-references: the MCPServer's namespace is the trust
boundary), and muster itself refuses typed Secrets (service account tokens,
Helm releases, TLS, registry credentials). The connectivity release gets the
same pair (agentPlatformOrganizations.musterSecretReader), renders the
ClusterRole and admits the binding. On only while:
  - the operator keeps additionalRoleBindings (agent-platform.operator.keepsBindings);
  - muster is on;
  - no remote target (agent-platform.targetSecretName), as the release reader
    (agent-platform.operator.approvalReader): the organizations are not
    proven on a target.
Usage: include "agent-platform.operator.musterSecretReader" . | fromJson
*/}}
{{- define "agent-platform.operator.musterSecretReader" -}}
{{- $out := dict -}}
{{- if and (include "agent-platform.operator.keepsBindings" .) (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) (not (include "agent-platform.targetSecretName" .)) -}}
{{- $out = dict "clusterRole" "muster-secret-reader" "serviceAccount" (include "agent-platform.muster.serviceAccount" . | fromJson) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
agent-manager's Kustomization reader in the Flux namespace
(giantswarm/giantswarm#39600), as JSON {serviceAccount: {namespace, name}},
or {} while off. The reason: in commit mode agent-manager takes the target of
a write in an organization namespace from the organization's own
Kustomization (agents-<name> or public-agents-<name> in
agentPlatformOrganizations.fluxNamespace) only for a release in its
inventory. An organization's members (agent-platform:editor) may not read
that Kustomization, so agent-manager reads it with its own ServiceAccount
(agent-platform.agentManager.serviceAccount) where the member's read is
refused (giantswarm/agent-manager#544), and keeps the member's answer while
it may not. The connectivity release gets the same ServiceAccount
(agentPlatformOrganizations.kustomizationReader) and binds it in the Flux
namespace to a Role with get on Kustomizations and nothing else
(organizations/kustomization-reader.yaml there). People get no new right.
On only while:
  - the organizations are on (agent-platform.organizations.on);
  - agent-manager is on;
  - agentPlatformOrganizations.fluxNamespace is set (commit mode);
  - no remote target (agent-platform.targetSecretName), as the release reader
    (agent-platform.operator.approvalReader): the organizations are not
    proven on a target.
Usage: include "agent-platform.agentManager.kustomizationReader" . | fromJson
*/}}
{{- define "agent-platform.agentManager.kustomizationReader" -}}
{{- $out := dict -}}
{{- if and (include "agent-platform.organizations.on" .) (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) (dig "fluxNamespace" "" (.Values.agentPlatformOrganizations | default dict)) (not (include "agent-platform.targetSecretName" .)) -}}
{{- $out = dict "serviceAccount" (include "agent-platform.agentManager.serviceAccount" . | fromJson) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The namespaces the credential providers' Secret readers are bound in by their
own releases, as JSON {"namespaces": [...]}, or {} to leave them bound
cluster-wide: every allowedNamespaces entry of the namespacePolicies this
chart derives (agent-platform.credentialProvider.namespacePolicies), each
once. A grant by namespace label can be bound only by whoever creates the
namespace: the organizations' label is (the operator binds both readers in
every organization namespace), so with the organizations on the operator must
bind the credential providers' readers (agent-platform.operator.secretReaderBindings:
agent-manager's entry alone binds no Secret reader); a policy that selects
other labelled namespaces leaves the readers cluster-wide.
Usage: (include "agent-platform.credentialProvider.readerNamespaces" $root | fromJson).namespaces
*/}}
{{- define "agent-platform.credentialProvider.readerNamespaces" -}}
{{- $sel := dict "matchExpressions" (list (dict "key" (include "agent-platform.orgNamespaces.label" .) "operator" "Exists")) -}}
{{- $orgs := include "agent-platform.organizations.on" . -}}
{{- $bound := true -}}
{{- $namespaces := list -}}
{{- range (include "agent-platform.credentialProvider.namespacePolicies" . | fromJson).policies -}}
{{- range list .ownNamespaceSelector .allowedNamespaceSelector -}}
{{- if and . (not (and $orgs (eq (toJson .) (toJson $sel)))) -}}{{- $bound = false -}}{{- end -}}
{{- end -}}
{{- range (.allowedNamespaces | default list) -}}
{{- /* An organization namespace is the operator's to bind: a release's
binding there of the same name would be refused by its subject lock. */ -}}
{{- if and (not (has . $namespaces)) (not (and $orgs (hasPrefix "agents-" .))) -}}{{- $namespaces = append $namespaces . -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if and $orgs (not (include "agent-platform.operator.secretReaderBindings" . | fromJsonArray)) -}}{{- $bound = false -}}{{- end -}}
{{- if and $bound $namespaces -}}
{{- dict "namespaces" $namespaces | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/*
Values this chart derives for a component from a block another component owns,
merged OVER the component's forwarded values (templates/components.yaml) so one
value drives every consumer. Emits a JSON object; {} for a component with
nothing derived. A value the component's own block sets must agree with the
derived one, otherwise the render fails naming the single key to set — a silent
overwrite would hide a values file that still spells the old key.
  muster: muster.extraCaFile.secret from global.identity.ca (secretName, key
    default ca.crt) while muster names no CA Secret of its own — the issuer's
    private CA its OAuth server verifies the provider against. And
    rbac.mcpServerEditor.subjects and rbac.workflowEditor.subjects: the
    block's own subjects with tenants.platformTeam appended (each subject
    once), while that list is not empty; mcpServerEditor's not while
    agent-platform.muster.closesOwnNamespace holds (the team writes
    connectors in public-agents then). And toolsetPresets.<name>.icon for
    the shipped presets left without one (agent-platform.muster.presetIcons).
  agent-manager: flux.helmReleaseServiceAccount from kagent.fluxServiceAccountName;
                 tenants.enabled from agentPlatformOrganizations.enabled and,
                 from agent-manager 4.2.0-rc.20 while it reads the
                 organizations' Kustomizations, tenants.fluxNamespace from
                 agentPlatformOrganizations.fluxNamespace
                 (agent-platform.agentManager.organizations);
                 muster.url from the muster Service (agent-platform.musterMcpUrl);
                 kagent.controllerTarget, the kagent controller its session
                 tools call, from the agentgateway data plane
                 (agent-platform.kagentControllerTarget). Empty while the
                 controller route is off, which turns the session tools off
                 over the chart's own default.
  klaus-gateway: with klausGateway.routing.store: valkey, the platform's own
    Valkey fills in what the routing.valkey block leaves unset — url from the
    valkey release's Service (agent-platform.valkeyAddress), existingSecret and
    passwordKey from the Secret and key the valkey release authenticates its
    default user with (agent-platform.valkeySecretName / valkeyPasswordKey), so
    the switch is one line. While the installation declares
    valkey.valkey.auth.aclUsers.klaus-gateway, the gateway logs in as that
    user (username klaus-gateway, its passwordKey,
    agent-platform.klausGateway.valkey). These are defaults, not the single-source rule
    above: an operator's own url (an out-of-band Valkey), Secret or key wins.
    And workspaces.toolsPrefix while workspaces are on: x_ and
    workspace-manager.muster.mcpServer.name and _ (x_workspace-manager_), the
    name muster gives the manager's tools, which the gateway calls as the
    person; only from the floor agent-platform.klausGateway.workspacesFloor
    (4.3.0) of components.klaus-gateway.versionRange, below it nothing. Single
    source: an own value that differs fails the render. And
    reviews.allowedCallers while the toolchain-manager posts its notices and
    asks there (agent-platform.toolchainManager.reviews): the block's own list,
    else the klaus-gateway chart's default, with the toolchain-manager's
    ServiceAccount added.
  valkey:auth.usersExistingSecret and auth.aclUsers.default.passwordKey, when
    its own block leaves them empty, from the Secret and key muster reads the
    same password with (agent-platform.valkeySecretName / valkeyPasswordKey:
    muster's storage Secret, else global.identity.existingSecret; the key
    valkey-password), so the platform Secret alone authenticates both. Defaults
    as for klaus-gateway: the valkey block's own values win.
  kagent: harnesses.snapshotLocation from kagent.harness.snapshotStore while
    the store block renders the bucket (agent-platform.kagent.snapshotLocation);
    substrateWorkerPool.workerImage from the Substrate release THIS chart pins
    (agent-platform.substrate.workerImage: the substrate block's image.registry
    and image.repository, ateworker-gvisor, the floor of components.substrate.versionRange) — never the
    worker the kagent build was published against, so the worker and the
    atelet are one Substrate release whatever kagent build the range admits
    (giantswarm/agent-platform#466). An installation's own workerImage stands
    only while its tag is that release (a mirror by another path). And
    substrateWorkerPool.template.podAffinity, the worker pods' preferred
    affinity to the atelet on their node, from the Substrate release that
    carries the field on (agent-platform.substrate.workerPoolAteletAffinity,
    giantswarm/agent-platform#756); an installation's own podAffinity stands
    instead. And config.sessions.admission.jwt, the jwt Session admission a
    Session with a workspace passes, while workspaces are on and the
    workspace-manager signs grants (agent-platform.kagent.sessionAdmission):
    jwksUrl the manager's key set through its Service, issuer its base URL,
    audience its grant.audience — defaults as for klaus-gateway, the kagent
    block's own value stands per key; an issuer and the email claim are
    guarded (agent-platform.validateSessionAdmission). And
    config.gateway.publicUrl, the public address the agent cards advertise,
    while the controller route renders (agent-platform.kagent.a2aGatewayUrl);
    an own value stands. And database.postgres's two Secret references and
    config.database's two roles, from the platform's CNPG database; and
    config.sessions.toolImageRepositories (agent-platform.kagent.sessionToolImages).
  skill-manager: sources, the platform's skill source and skillManager.sources
    (agent-platform.skills.repositories; an own list fails); agent-manager
    skillManager.url (agent-platform.skillManager.url) in place of
    skills.repositories, from agent-platform.agentManager.skillManagerFloor
    (agent-platform.agentManager.viaSkillManager); the connectivity release
    its MCP backend entry, networkPolicy.mcpBackends.skill-manager
    (agent-platform.skillManager.mcpBackend), while the component is on.
  toolchain-manager: the login, the muster registration and its pin to the
    installation's agents GitHub App, and the sources with additionalSources
    after them, klausGateway.url and .audience while klaus-gateway takes its
    notices and asks (agent-platform.toolchainManager.derived); the connectivity
    release its MCP backend entry, networkPolicy.mcpBackends.toolchain-manager
    (agent-platform.toolchainManager.mcpBackend), and agent-manager
    muster.toolchainsToolsPrefix, x_<its MCPServer name>_ (from agent-manager
    agent-platform.agentManager.toolchainsFloor; an own value must agree),
    while the component is on. Then the toolchain sources' registries and
    toolchain-manager.registryPullSecret (agent-platform.toolchains.registries)
    on the other side of a toolchain: agent-manager toolchains.repository (the
    first source's registry, an own value stands) and
    toolchains.registryConfig.secretName (an own value must agree), and
    substrate-atelet atelet.registryCredentialSecrets (after the
    installation's own entries), each from the floor of that component's line
    that takes the key; kagent's config.sessions.toolImageRepositories comes from
    agent-platform.kagent.sessionToolImages.
  connector-manager: the login (oauth.resourceServer.authorizationServers,
    oauth.resourceServer.trustedIssuers, and oauth.authorizationServer.openIDProvider where global.identity
    leaves it unset), muster's namespace and the
    namespaces muster serves, muster's public URL and callback path, the
    musterPeers and commit mode from muster's token broker
    (agent-platform.connectorManager.derived); the connectivity release its
    MCP backend entry, networkPolicy.mcpBackends.connector-manager
    (agent-platform.connectorManager.mcpBackend), while the component is on.
    No other manager list takes it: its chart has no observability, OTLP,
    serviceMonitor or scheduling keys and no oauth.dex.
  model-manager: kagent.disableWiring: true while components.kagent is off —
    on by default with no backend (giantswarm/agent-platform#329), the release
    must not wire ModelConfigs into a kagent the installation does not run;
    with kagent on the block's own value stands. Likewise muster.mcpServer.enabled:
    false while components.muster is off — the MCPServer CRD ships with muster,
    so the MCP surface follows it (the connectivity chart's muster peer policy
    reads the same toggle); the REST API stays. And oauth.enabled: false while
    muster's OAuth server is off (muster.muster.oauth.server.enabled, the
    platform's one login): a platform without a login has no issuer for a
    resource server to trust — the lab shape of examples/kind-lab-dex.yaml —
    the way the muster discovery label derives from the same toggle. The
    managers' login itself (oauth.dex.issuerURL, clientID, existingSecret,
    trustedAudiences, baseURL) is not derived here but on the shaped values
    (agent-platform.identity.apply), so the connectivity release guards and
    wires the same block.
  substrate, substrate-atelet: atelet.serviceAccount.annotations and
    ateApi.serviceAccount.annotations gain eks.amazonaws.com/role-arn,
    the IRSA role the store block renders, while it does (a differing explicit
    role fails the render); objectStorePlugin.extraEnv gains the
    S3 environment of the s3proxy façade (capz, or the façade alone) next to
    an installation's own entries (one of the derived names fails the render).
  substrate: postgres.readWriteConnectionStringSecretRef and
    ownerConnectionStringSecretRef, on the platform Cluster — the derived CNPG
    connection Secret <postgres.clusterName>-<key>-app (key uri) the
    connectivity release's hook writes into ate-system for the
    postgres.databases entry postgres.substrateDatabase names
    (agent-platform.substrate.postgresMode), and
    postgres.readWriteRole and postgres.ownerRole, both the role that Secret
    logs in as (postgres.applicationDatabase.owner): ate-api-server runs
    SET ROLE on every connection, and the chart's default `postgres` is a
    role the Cluster's application role is not a member of (a differing
    explicit role fails the render). With agentPlatformOrganizations.enabled,
    credentialProvider.namespacePolicies: the installation's own policies,
    the ate-golden entry with allowedNamespaceSelector on the label
    agent-platform.giantswarm.io/organization (an entry added when none names ate-golden; a
    different selector there fails the render), and an ownNamespaceSelector
    entry on the same label, each derived entry once; a Substrate floor below
    1.12.0 fails the render. atenetRouter.ingressAllowedSPIFFEIDs, while
    kagent is on: the kagent controller's ServiceAccount, the router's one
    mTLS client (an own list stands).
  substrate-atelet: substrateReleaseName, the substrate release's name, and
    atelet.registryCredentialSecrets with toolchain-manager.registryPullSecret
    after the installation's own entries, while the toolchain-manager is on.
    Its atelet.imageCache.pinnedImages is NOT derived here: the kagent release's
    ConfigMap kagent-images feeds it through the HelmRelease's valuesFrom
    (components.substrate-atelet.valuesFromRefs), so no copy of a digest lives here.
Usage: include "agent-platform.componentDerivedValues" (dict "root" $root "name" $key "values" $vals) | fromJson
*/}}
{{- /* What muster and agent-manager take while connector-manager runs beside
muster: their own connector writes refuse, naming the tools that write
connectors instead. JSON, empty while either component is off.
Usage: include "agent-platform.connectorManager.readOnlyWriters" $root */ -}}
{{- define "agent-platform.connectorManager.readOnlyWriters" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "connector-manager")) (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- dict "readOnly" true "message" "connector-manager writes connectors on this installation: call x_connector-manager_create_connector, x_connector-manager_update_connector or x_connector-manager_delete_connector." | toJson -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.componentDerivedValues" -}}
{{- $derived := dict -}}
{{- if eq .name "credential-api" -}}
{{- $configuration := .root.Values | toJson | fromJson -}}
{{- $values := index $configuration "credential-api" | default dict -}}
{{- $domain := dig "global" "domain" "" $configuration -}}
{{- if and (not $values.credentialOrigin) $domain }}{{ $_ := set $derived "credentialOrigin" (printf "https://credentials.%s" $domain) }}{{ end -}}
{{- $login := include "agent-platform.identity.musterLogin" $configuration | fromJson -}}
{{- $issuer := dig "global" "identity" "issuerUrl" "" $configuration | default $login.issuerURL -}}
{{- $oauth := dict -}}
{{- if not (dig "oauth" "issuer" "" $values) }}{{ $_ := set $oauth "issuer" $issuer }}{{ end -}}
{{- $_ := set $derived "oauth" $oauth -}}
{{- if dig "oauth" "kubernetesAudience" "" $values -}}
{{- fail "credential-api.oauth.kubernetesAudience is gone: credential-api's sign-in token is for credential-api alone, and it writes a person's Secret by impersonating the person (credential-api.claimMappings, derived from kagent.controller.auth.userIdClaim and kagent.controller.authorization); see docs/credential-api.md" -}}
{{- end -}}
{{- if not (hasKey $values "claimMappings") -}}
{{- $_ := set $derived "claimMappings" (include "agent-platform.apiServerClaimMappings" .root | fromJson) -}}
{{- end -}}
{{- range $removed := list "managers" "tenancy" "platformNamespace" "ownerLabels" "listingAccess" "namespaceSelector" "destinationList" "auditCapacity" "auditRetention" -}}
{{- if hasKey $values $removed -}}
{{- fail (printf "credential-api.%s is gone: credential-api takes credential values only, and Kubernetes RBAC decides where a manager may open operations (ClusterRole credential-api:manager, bound per namespace); see docs/credential-api.md" $removed) -}}
{{- end -}}
{{- end -}}
{{- if and (not (dig "valkey" "address" "" $values)) (eq (include "agent-platform.componentEnabled" (dict "root" .root "name" "valkey")) "true") -}}
{{- $_ := set $derived "valkey" (dict "address" (include "agent-platform.valkeyServiceAddress" .root)) -}}
{{- end -}}
{{- /* From 0.11 the manager API has a port of its own, which credential-api's
NetworkPolicy opens only to the managers' namespaces
(agent-platform.credentialApi.managerNamespaces). An own list stands. */ -}}
{{- if and (eq (include "agent-platform.credentialApi.managerPort" .root) "8081") (not (hasKey (dig "networkPolicy" dict $values) "managerNamespaces")) -}}
{{- $_ := set $derived "networkPolicy" (dict "managerNamespaces" (include "agent-platform.credentialApi.managerNamespaces" .root | fromJsonArray)) -}}
{{- end -}}
{{- if not (dig "gatewayAPI" "parentRefs" list $values) -}}
{{- $parents := dig "global" "gatewayApi" "parentRefs" list $configuration -}}
{{- if dig "gatewayApi" "gateway" "create" false $configuration -}}
{{- $parents = list (dict "name" .root.Values.gateway.name "namespace" .root.Release.Namespace "group" "gateway.networking.k8s.io" "kind" "Gateway" "sectionName" "https") -}}
{{- end -}}
{{- /* Neither: the installation's public Gateway, the parent every other public route defaults to. */ -}}
{{- if not $parents -}}
{{- $parents = list (dict "name" "giantswarm-default" "namespace" "envoy-gateway-system" "group" "gateway.networking.k8s.io" "kind" "Gateway" "sectionName" "https") -}}
{{- end -}}
{{- $_ := set $derived "gatewayAPI" (dict "parentRefs" $parents) -}}
{{- end -}}
{{- end -}}
{{- if eq .name "mcp-kubernetes" -}}
{{- $oauth := dig "mcpKubernetes" "oauth" dict (index .root.Values "mcp-kubernetes" | default dict) -}}
{{- if $oauth.enabled -}}
{{- $oauthDerived := dict -}}
{{- $kubernetes := index .root.Values "mcp-kubernetes" -}}
{{- $gateway := $kubernetes.gatewayAPI | default dict -}}
{{- if not (hasKey $gateway "enabled") -}}
{{- $baseURL := $oauth.baseURL | default (printf "https://%s.%s" ($kubernetes.fullnameOverride | default "mcp-kubernetes") .root.Values.global.domain) -}}
{{- $hostname := regexReplaceAll ":[0-9]+$" (urlParse $baseURL).host "" -}}
{{- $parents := .root.Values.ingress.parentRefs | default .root.Values.global.gatewayApi.parentRefs -}}
{{- if and (not .root.Values.ingress.parentRefs) .root.Values.gatewayApi.gateway.create -}}
{{- $parents = list (dict "name" .root.Values.gateway.name "namespace" .root.Release.Namespace "group" "gateway.networking.k8s.io" "kind" "Gateway" "sectionName" "https") -}}
{{- end -}}
{{- $_ := set $derived "gatewayAPI" (dict "enabled" true "httpRoute" (dict "parentRefs" $parents "hostnames" (list $hostname))) -}}
{{- end -}}
{{- if and .root.Values.gatewayApi.gateway.create (dig "gatewayAPI" "enabled" true $kubernetes) -}}
{{- $peers := dig "ciliumNetworkPolicy" "ingress" "gatewayPeers" list $kubernetes -}}
{{- $namespace := dig "agent-platform-connectivity" "targetNamespace" "" .root.Values.components | default (include "agent-platform.targetNamespace" .root) -}}
{{- $peer := dict "namespace" $namespace "matchLabels" (dict "gateway.networking.k8s.io/gateway-name" .root.Values.gateway.name) -}}
{{- if not (has $peer $peers) -}}{{- $peers = append $peers $peer -}}{{- end -}}
{{- $_ := set $derived "ciliumNetworkPolicy" (dict "ingress" (dict "gatewayPeers" $peers)) -}}
{{- end -}}
{{- $audience := $kubernetes.kubernetesAudience | default "" -}}
{{- if and $audience (eq ($oauth.provider | default "dex") "dex") (not (dig "dex" "kubernetesAuthenticatorClientID" "" $oauth)) -}}
{{- $_ := set $oauthDerived "dex" (dict "kubernetesAuthenticatorClientID" $audience) -}}
{{- end -}}
{{- $storage := $oauth.storage | default dict -}}
{{- $type := $storage.type | default "valkey" -}}
{{- if eq $type "valkey" -}}
{{- $own := $storage.valkey | default dict -}}
{{- $valkey := dict "keyPrefix" (printf "%s:mcp-kubernetes:" .root.Release.Namespace) -}}
{{- range $key, $value := dict "url" (include "agent-platform.valkeyAddress" .root) "existingSecret" (include "agent-platform.valkeySecretName" .root) "secretKeyPassword" (include "agent-platform.valkeyPasswordKey" .root) -}}
{{- if not (get $own $key) -}}{{- $_ := set $valkey $key $value -}}{{- end -}}
{{- end -}}
{{- if $own.keyPrefix -}}{{- $_ := set $valkey "keyPrefix" $own.keyPrefix -}}{{- end -}}
{{- with include "agent-platform.mcpKubernetes.valkey" .root | fromJson -}}
{{- if not $own.username -}}{{- $_ := set $valkey "username" .username -}}{{- end -}}
{{- if not $own.existingSecret -}}{{- $_ := set $valkey "existingSecret" .secret -}}{{- end -}}
{{- if not $own.secretKeyPassword -}}{{- $_ := set $valkey "secretKeyPassword" .passwordKey -}}{{- end -}}
{{- end -}}
{{- if and (not $own.url) (ne (include "agent-platform.componentEnabled" (dict "root" .root "name" "valkey")) "true") -}}
{{- fail "mcp-kubernetes OAuth needs shared storage: enable the platform Valkey or set mcp-kubernetes.mcpKubernetes.oauth.storage.valkey.url" -}}
{{- end -}}
{{- $_ := set $oauthDerived "encryptionKey" true -}}
{{- $_ := set $oauthDerived "storage" (dict "type" "valkey" "valkey" $valkey) -}}
{{- end -}}
{{- if $oauthDerived -}}{{- $_ := set $derived "mcpKubernetes" (dict "oauth" $oauthDerived) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if eq .name "google-access-token-credential-provider" -}}
{{- /* The plugin resolves keys under the same atespace-to-namespace grants as
Substrate's bundled provider: one list, Substrate's, with the entries the
Organizations derive. The Substrate release's name and namespace tell the
plugin which egress gateway may call it. */ -}}
{{- $grants := dig "credentialProvider" "namespacePolicies" list (.root.Values.substrate | default dict) -}}
{{- $own := dig "namespacePolicies" list (index .root.Values "google-access-token-credential-provider" | default dict) -}}
{{- if and $own (ne (toJson $own) (toJson $grants)) -}}
{{- fail (printf "google-access-token-credential-provider.namespacePolicies (%s) differs from substrate.credentialProvider.namespacePolicies (%s): an atespace resolves Google service account keys under the grants it resolves every other Secret under — set substrate.credentialProvider.namespacePolicies and leave google-access-token-credential-provider.namespacePolicies unset" (toJson $own) (toJson $grants)) -}}
{{- end -}}
{{- $_ := set $derived "namespacePolicies" (include "agent-platform.credentialProvider.namespacePolicies" .root | fromJson).policies -}}
{{- $_ := set $derived "substrate" (dict "releaseName" "substrate" "namespace" (dig "substrate" "targetNamespace" "ate-system" .root.Values.components)) -}}
{{- /* From 0.3.0 the plugin's Secret reader is bound where the grants
point (agent-platform.credentialProvider.readerNamespaces); an older plugin's
schema refuses the key. An installation's own rbac.namespaces stays. */ -}}
{{- $ownRbac := dig "rbac" "namespaces" list (index .root.Values "google-access-token-credential-provider" | default dict) -}}
{{- $readers := (include "agent-platform.credentialProvider.readerNamespaces" .root | fromJson).namespaces -}}
{{- if and (not $ownRbac) $readers (include "agent-platform.componentFloorAtLeast" (dict "root" .root "name" "google-access-token-credential-provider" "version" "0.3.0")) -}}
{{- $_ := set $derived "rbac" (dict "namespaces" $readers) -}}
{{- end -}}
{{- end -}}
{{- if eq .name "agent-manager" -}}
{{- $sa := include "agent-platform.kagent.fluxServiceAccountName" .root -}}
{{- $own := dig "flux" "helmReleaseServiceAccount" "" (index .root.Values "agent-manager" | default dict) -}}
{{- if and $own (ne $own $sa) -}}
{{- fail (printf "agent-manager.flux.helmReleaseServiceAccount (%s) differs from kagent.fluxServiceAccountName (%s): the agents' HelmReleases have one tenant identity — set kagent.fluxServiceAccountName and leave agent-manager.flux.helmReleaseServiceAccount unset" $own $sa) -}}
{{- end -}}
{{- $_ := set $derived "flux" (dict "helmReleaseServiceAccount" $sa) -}}
{{- /* agent-manager opens credential-api operations at credential-api's
in-cluster Service, with a projected token for credential-api's audience, while
credential-api and the manager's downstream OAuth are on and the floor supports the operation
schema from credential-api/client v0.8.0 (giantswarm/agent-manager#682 and
#683). Own values stand. */ -}}
{{- $managerFloor := include "agent-platform.semverRangeFloor" (dig "agent-manager" "versionRange" "" .root.Values.components) -}}
{{- $manager := index .root.Values "agent-manager" | default dict -}}
{{- $downstreamOAuth := and (dig "oauth" "enabled" false $manager) (dig "oauth" "downstream" "enabled" false $manager) -}}
{{- if and $downstreamOAuth (include "agent-platform.componentEnabled" (dict "root" .root "name" "credential-api")) $managerFloor (semverCompare ">=4.9.0-rc.2 <5.0.0-0 || >=5.0.0-rc.41" $managerFloor) -}}
{{- $ownCredentials := dig "credentials" dict $manager -}}
{{- $credentials := dict -}}
{{- if not $ownCredentials.apiURL -}}
{{- $_ := set $credentials "apiURL" (include "agent-platform.credentialApi.managerURL" .root) -}}
{{- end -}}
{{- if not $ownCredentials.audience -}}
{{- $_ := set $credentials "audience" (dig "audience" "credential-api" (index .root.Values "credential-api" | default dict)) -}}
{{- end -}}
{{- $_ := set $derived "credentials" $credentials -}}
{{- end -}}
{{- $url := include "agent-platform.musterMcpUrl" .root -}}
{{- $ownUrl := dig "muster" "url" "" (index .root.Values "agent-manager" | default dict) -}}
{{- if and $ownUrl (ne $ownUrl $url) -}}
{{- fail (printf "agent-manager.muster.url (%s) differs from the platform's muster MCP URL (%s): agent-manager composes every agent's RemoteMCPServer against the muster this chart installs — the URL follows muster.fullnameOverride and muster.service.port; leave agent-manager.muster.url unset" $ownUrl $url) -}}
{{- end -}}
{{- $musterValues := dict "url" $url -}}
{{- /* agent-manager calls muster's session bindings API on its own port
(agent-platform.muster.sessionBindings); an own bindingsUrl stands. */ -}}
{{- with (include "agent-platform.muster.sessionBindings" .root | fromJson).url -}}
{{- if not (dig "muster" "bindingsUrl" "" (index $.root.Values "agent-manager" | default dict)) -}}
{{- $_ := set $musterValues "bindingsUrl" . -}}
{{- end -}}
{{- end -}}
{{- /* muster trusts a bound Session's actor JWT: every Session start_session
binds carries the agent's toolset, and agent-manager reports it as bound to
each session at its start (agent-manager 2.9.0, giantswarm/agent-manager#228). */ -}}
{{- $bearer := (include "agent-platform.muster.credentialProvider" .root | fromJson).actorBearer | default dict -}}
{{- $ownBearer := dig "muster" "actorBearer" nil (index .root.Values "agent-manager" | default dict) -}}
{{- if and (not (kindIs "invalid" $ownBearer)) (ne (toString $ownBearer) (toString (and $bearer.enabled true))) -}}
{{- fail (printf "agent-manager.muster.actorBearer (%v) differs from whether muster trusts the actor JWT (%v, muster.muster.credentialProvider.actorBearer.enabled, on with Substrate): agent-manager reports an agent's toolset as bound only where muster binds it; leave agent-manager.muster.actorBearer unset" $ownBearer (and $bearer.enabled true)) -}}
{{- end -}}
{{- if $bearer.enabled -}}
{{- include "agent-platform.validateToolsetBinding" .root -}}
{{- $_ := set $musterValues "actorBearer" true -}}
{{- with include "agent-platform.agentManager.musterResourceIdentifier" .root -}}
{{- $_ := set $musterValues "resourceIdentifier" . -}}
{{- end -}}
{{- end -}}
{{- /* The toolchain-manager's tools by the name muster gives them, while the
component is on: x_<its MCPServer name>_, whose list_toolchains start_session
asks as the caller. Only while the floor of components.agent-manager.versionRange
takes the key (agent-platform.agentManager.toolchainsFloor). */ -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "toolchain-manager") -}}
{{- $amFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "agent-manager" "versionRange" "" .root.Values.components) | default "0.0.0") "" -}}
{{- if ge ((semver $amFloor).Compare (semver (include "agent-platform.agentManager.toolchainsFloor" .root))) 0 -}}
{{- $prefix := printf "x_%s_" (dig "muster" "mcpServer" "name" "toolchain-manager" (index .root.Values "toolchain-manager" | default dict)) -}}
{{- $ownPrefix := dig "muster" "toolchainsToolsPrefix" "" (index .root.Values "agent-manager" | default dict) -}}
{{- if and $ownPrefix (ne $ownPrefix $prefix) -}}
{{- fail (printf "agent-manager.muster.toolchainsToolsPrefix (%s) differs from the prefix muster gives the toolchain-manager's tools (%s, x_ and toolchain-manager.muster.mcpServer.name): start_session calls list_toolchains by that name — leave agent-manager.muster.toolchainsToolsPrefix unset" $ownPrefix $prefix) -}}
{{- end -}}
{{- $_ := set $musterValues "toolchainsToolsPrefix" $prefix -}}
{{- end -}}
{{- end -}}
{{- /* Tool approval per agent:
agent-manager binds an agent's approval settings with every Session and
refuses settings while it does not. On as agent-platform.agentManager.toolApproval
says (below the agent-manager floor its chart has no such key); an own value
stands. */ -}}
{{- if include "agent-platform.componentFloorAtLeast" (dict "root" .root "name" "agent-manager" "version" (include "agent-platform.agentManager.toolApprovalFloor" .root)) -}}
{{- $ownTa := dig "muster" "toolApproval" "enabled" nil (index .root.Values "agent-manager" | default dict) -}}
{{- if kindIs "invalid" $ownTa -}}
{{- $_ := set $musterValues "toolApproval" (dict "enabled" (eq (include "agent-platform.agentManager.toolApproval" .root) "true")) -}}
{{- end -}}
{{- /* The default agent's settings live in its release, which this chart
renders in its own Flux namespace, not in the platform namespace agent-manager
manages: agent-manager reads it by the Agent's Flux labels and gets get on
it by name (muster.toolApproval.platformReleases, with the Agent it renders:
an agent-manager that reads the release only for the listed agent, and refuses
it when the Agent's labels name another release), so every person who may
start a session with the default agent can. With a remote target the release
is on this cluster and agent-manager on the target, where it cannot read it:
agent-manager gets the release's approval values instead
(muster.toolApproval.platformAgents, agent-platform.defaultAgent.approval),
rendered here from the values the release is rendered with, so only whoever
may change the release may change them; agent-manager checks them against
the Agent's Flux labels and the agent chart's X-Muster-Tool-Approval header. */ -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "default-agent") -}}
{{- $ta := get $musterValues "toolApproval" | default dict -}}
{{- $release := dict "namespace" (dig "namespace" "" (.root.Values.gitops | default dict) | default .root.Release.Namespace) "name" (include "agent-platform.childName" (dict "root" .root "name" "default-agent")) -}}
{{- $agent := include "agent-platform.defaultAgent.approval" (dict "root" .root "release" $release) | fromJson -}}
{{- if include "agent-platform.targetSecretName" .root -}}
{{- $_ := set $ta "platformAgents" (list $agent) -}}
{{- else -}}
{{- $_ := set $ta "platformReleases" (list (dict "namespace" $release.namespace "name" $release.name "agent" (dict "namespace" $agent.namespace "name" $agent.name))) -}}
{{- end -}}
{{- $_ := set $musterValues "toolApproval" $ta -}}
{{- end -}}
{{- /* The platform's own GitOps namespace, where the default agent's release
lives, is trusted like its release list for every agent a release there
renders (muster.toolApproval.releaseNamespaces): an installation deploys its
own agents through it. An own list is kept and added to. Only while tool
approval is on. From the release
that takes the key (agent-platform.agentManager.releaseNamespacesFloor); not
with a remote target, where agent-manager cannot read releases here. */ -}}
{{- $taOn := include "agent-platform.agentManager.toolApproval" .root -}}
{{- if and $taOn (include "agent-platform.agentManager.releaseNamespacesFloor" .root) (include "agent-platform.componentFloorAtLeast" (dict "root" .root "name" "agent-manager" "version" (include "agent-platform.agentManager.releaseNamespacesFloor" .root))) (not (include "agent-platform.targetSecretName" .root)) -}}
{{- $ta := get $musterValues "toolApproval" | default dict -}}
{{- $own := dig "muster" "toolApproval" "releaseNamespaces" list (index .root.Values "agent-manager" | default dict) | default list -}}
{{- if not (kindIs "slice" $own) -}}
{{- fail (printf "agent-manager.muster.toolApproval.releaseNamespaces must be a list of namespaces, got %v" $own) -}}
{{- end -}}
{{- $gitops := dig "namespace" "" (.root.Values.gitops | default dict) | default .root.Release.Namespace -}}
{{- $_ := set $ta "releaseNamespaces" (append $own $gitops | uniq) -}}
{{- $_ := set $musterValues "toolApproval" $ta -}}
{{- end -}}
{{- end -}}
{{- $_ := set $derived "muster" $musterValues -}}
{{- /* The installation's toolchains, while the toolchain-manager is on:
toolchains.repository the first source's registry (an own value stands), and
toolchains.registryConfig.secretName toolchain-manager.registryPullSecret, the
credentials a private source's images are read with, from the agent-manager
floor that takes the key (agent-platform.agentManager.registryConfigFloor). */ -}}
{{- with (include "agent-platform.toolchains.registries" .root | fromJson) -}}
{{- $ownTc := dig "toolchains" dict (index $.root.Values "agent-manager" | default dict) | default dict -}}
{{- $tc := dict -}}
{{- if and .registries (not $ownTc.repository) -}}
{{- $_ := set $tc "repository" (first .registries) -}}
{{- end -}}
{{- if and .pullSecret (include "agent-platform.componentFloorAtLeast" (dict "root" $.root "name" "agent-manager" "version" (include "agent-platform.agentManager.registryConfigFloor" $.root))) -}}
{{- $ownSecret := dig "registryConfig" "secretName" "" $ownTc -}}
{{- if and $ownSecret (ne $ownSecret .pullSecret) -}}
{{- fail (printf "agent-manager.toolchains.registryConfig.secretName (%s) differs from toolchain-manager.registryPullSecret (%s): agent-manager reads a toolchain with the credentials Substrate's atelet pulls it with — set toolchain-manager.registryPullSecret and leave agent-manager.toolchains.registryConfig.secretName unset" $ownSecret .pullSecret) -}}
{{- end -}}
{{- $_ := set $tc "registryConfig" (dict "secretName" .pullSecret) -}}
{{- end -}}
{{- with $tc -}}{{- $_ := set $derived "toolchains" . -}}{{- end -}}
{{- end -}}
{{- $target := include "agent-platform.kagentControllerTarget" .root -}}
{{- $ownTarget := dig "kagent" "controllerTarget" "" (index .root.Values "agent-manager" | default dict) -}}
{{- if and $ownTarget (ne $ownTarget $target) -}}
{{- fail (printf "agent-manager.kagent.controllerTarget (%s) differs from the platform's kagent controller target (%q): agent-manager's session tools reach the controller through the agentgateway data plane this chart installs, on kagent.controllerRoute; the target follows gateway.name and gateway.listeners[0].port; leave agent-manager.kagent.controllerTarget unset" $ownTarget $target) -}}
{{- end -}}
{{- $amKagent := dict "controllerTarget" $target -}}
{{- /* After the change-over agent-manager's default namespace, where its
installation models, the default-model follower and every agent created
without a namespace live, is the platform's shared place
(agent-platform.changeOver.kagentNamespace). */ -}}
{{- $platformNs := include "agent-platform.platformNamespace" .root -}}
{{- with include "agent-platform.changeOver.kagentNamespace" (dict "root" .root "block" "agent-manager") -}}
{{- $_ := set $amKagent "namespace" . -}}
{{- end -}}
{{- /* The platform public namespace, while the organizations are on: a
namespace agent-manager manages beside its default namespace, after the
block's own kagent.additionalNamespaces (agent-platform.platformPublicNamespace,
giantswarm/giantswarm#39639). After the change-over it is the default
namespace, so it is not added. The connectivity chart's migrate run manages
the same. */ -}}
{{- with include "agent-platform.platformPublicNamespace" .root -}}
{{- $additional := dig "kagent" "additionalNamespaces" list (index $.root.Values "agent-manager" | default dict) | default list -}}
{{- if and (not (has . $additional)) (ne . $platformNs) -}}{{- $additional = append $additional . -}}{{- end -}}
{{- with $additional -}}{{- $_ := set $amKagent "additionalNamespaces" . -}}{{- end -}}
{{- end -}}
{{- $_ := set $derived "kagent" $amKagent -}}
{{- $orgs := include "agent-platform.agentManager.organizations" .root | fromJson -}}
{{- $_ := set $derived "tenants" $orgs.tenants -}}
{{- with include "agent-platform.connectorManager.readOnlyWriters" .root -}}
{{- $_ := set $derived "tenants" (mergeOverwrite (get $derived "tenants" | default dict) (dict "connectors" (fromJson .))) -}}
{{- end -}}
{{- /* Skills: through the skill-manager (skillManager.url) where it pins
them (agent-platform.agentManager.viaSkillManager), else the deprecated
in-process list of URLs (agent-platform.skills.repositories). */ -}}
{{- if include "agent-platform.agentManager.viaSkillManager" .root -}}
{{- with dig "skills" "repositories" list (index .root.Values "agent-manager" | default dict) -}}
{{- fail (printf "agent-manager.skills.repositories (%v) is set, but agent-manager takes its skill sources from the skill-manager (components.skill-manager): move the list to skillManager.sources" .) -}}
{{- end -}}
{{- $_ := set $derived "skillManager" (dict "url" (include "agent-platform.skillManager.url" .root)) -}}
{{- with include "agent-platform.agentManager.skillsGitHosts" .root | fromJsonArray -}}
{{- $_ := set $derived "skills" (dict "gitHosts" .) -}}
{{- end -}}
{{- else -}}
{{- if dig "skills" "gitHosts" list (index .root.Values "agent-manager" | default dict) -}}
{{- fail "agent-manager.skills.gitHosts needs the skill-manager (components.skill-manager): it confirms that a person reads a repository before an agent gets the credential of its host" -}}
{{- end -}}
{{- $_ := set $derived "skills" (dict "repositories" (include "agent-platform.skills.repositories" (dict "root" .root "consumer" "agent-manager") | fromJson).list) -}}
{{- end -}}
{{- /* The shared skills credential of the organization namespaces
(agent-platform.skills.sharedCredential). */ -}}
{{- with include "agent-platform.skills.sharedCredential" .root | fromJson -}}
{{- $skills := get $derived "skills" | default dict -}}
{{- $_ := set $skills "sharedCredential" . -}}
{{- $_ := set $derived "skills" $skills -}}
{{- end -}}
{{- /* The installation's name in the portal (agent ids are
<installation>/<namespace>/<name>), which get_info reports: from the release
that takes the key (agent-platform.agentManager.skillManagerFloor). */ -}}
{{- if include "agent-platform.componentFloorAtLeast" (dict "root" .root "name" "agent-manager" "version" (include "agent-platform.agentManager.skillManagerFloor" .root)) -}}
{{- $_ := set $derived "installation" (include "agent-platform.portalInstallationName" .root) -}}
{{- /* The default agent gets the installation's default model once, while
its modelConfig.name is empty (agent-platform.defaultAgent.derived):
agent-manager sets it, from the same release. */ -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "default-agent") -}}
{{- $_ := set $derived "defaultAgentModel" (dict "agent" "default-agent") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if eq .name "default-agent" -}}
{{- $derived = include "agent-platform.defaultAgent.derived" .root | fromJson -}}
{{- end -}}
{{- if eq .name "agent-platform-connectivity" -}}
{{- if and (dig "agentgatewayRoute" "a2aServer" "enabled" false (.root.Values.klausGateway | default dict)) (include "agent-platform.componentEnabled" (dict "root" .root "name" "klaus-gateway")) -}}
{{- $gateway := include "agent-platform.componentDerivedValues" (dict "root" .root "name" "klaus-gateway") | fromJson -}}
{{- if $gateway.a2aServer -}}
{{- $_ := set $derived "klausGateway" (pick $gateway "a2aServer" "a2a" "obo") -}}
{{- end -}}
{{- end -}}
{{- with (include "agent-platform.kagent.authentication" .root | fromJson).auth -}}
{{- $_ := set $derived "kagent" (dict "controller" (dict "auth" (dict "audiences" .audiences))) -}}
{{- end -}}
{{- /* The platform's EgressPolicies, derived ones included
(agent-platform.egressPolicies). */ -}}
{{- with (include "agent-platform.egressPolicies" .root | fromJson) -}}
{{- $_ := set $derived "egressPolicies" . -}}
{{- end -}}
{{- /* The controller's ingress peers, which the connectivity release's
NetworkPolicy admits to the API port (kagent/controller-authorization.yaml). */ -}}
{{- with (include "agent-platform.kagent.authorization" .root | fromJson).networkPolicy -}}
{{- $kagent := get $derived "kagent" | default dict -}}
{{- $controller := get $kagent "controller" | default dict -}}
{{- $_ := set $controller "networkPolicy" (dict "from" .from) -}}
{{- $_ := set $kagent "controller" $controller -}}
{{- $_ := set $derived "kagent" $kagent -}}
{{- end -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "credential-api") -}}
{{- /* And the managers the operator binds to credential-api:manager in
every organization namespace (agent-platform.operator.credentialApiManagers):
the connectivity chart's admission policies admit that binding from this list. */ -}}
{{- $managers := include "agent-platform.operator.credentialApiManagers" .root | fromJsonArray -}}
{{- if include "agent-platform.modelManager.credentialManagerEnabled" .root -}}
{{- $modelManager := include "agent-platform.modelManager.credentialManager" .root | fromJson -}}
{{- if not (has $modelManager $managers) -}}
{{- $managers = append $managers $modelManager -}}
{{- end -}}
{{- end -}}
{{- $writer := include "agent-platform.credentialApi.serviceAccount" .root | fromJson -}}
{{- $_ := set $derived "credentialApi" (dict "namespace" $writer.namespace "serviceAccount" (dict "name" $writer.name) "managers" $managers "managerPort" (include "agent-platform.credentialApi.managerPort" .root | int)) -}}
{{- end -}}
{{- /* The audience agent-manager's own release gets
(agent-platform.agentManager.musterResourceIdentifier), so the migrate run writes
it into the agents composed before it (kagent/migrate-cronjob.yaml). */ -}}
{{- with include "agent-platform.agentManager.musterResourceIdentifier" .root -}}
{{- $_ := set $derived "agent-manager" (dict "muster" (dict "resourceIdentifier" .)) -}}
{{- end -}}
{{- /* Helm coalescing removes a defaulted key overridden with null. Forward
PostgreSQL's explicit unlimited sentinel so connectivity's own 4GB default
cannot silently reinstate a cap on the second render. */ -}}
{{- if not (hasKey (.root.Values.postgres | default dict) "maxSlotWalKeepSize") -}}
{{- $_ := set $derived "postgres" (dict "maxSlotWalKeepSize" "-1") -}}
{{- end -}}
{{- /* The namespace the workspace-manager release installs into, when it is
not the connectivity release's own: the connectivity release binds the
manager's ServiceAccount there (workspace-manager/kagent-sessions-rbac.yaml). */ -}}
{{- if and (dig "enabled" false (.root.Values.workspaces | default dict)) (include "agent-platform.componentEnabled" (dict "root" .root "name" "workspace-manager")) -}}
{{- $wmNs := dig "workspace-manager" "targetNamespace" "" .root.Values.components | default (include "agent-platform.targetNamespace" .root) -}}
{{- $connNs := dig "agent-platform-connectivity" "targetNamespace" "" .root.Values.components | default (include "agent-platform.targetNamespace" .root) -}}
{{- if ne $wmNs $connNs -}}
{{- $_ := set $derived "workspaceManager" (dict "namespace" $wmNs) -}}
{{- end -}}
{{- end -}}
{{- with include "agent-platform.workspaceManager.valkey" .root | fromJson -}}
{{- $wm := get $derived "workspaceManager" | default dict -}}
{{- $_ := set $wm "valkey" (pick . "namespace" "port") -}}
{{- $_ := set $derived "workspaceManager" $wm -}}
{{- end -}}
{{- /* muster alone reaches the toolchain-manager's pods, while the component
is on: an MCP backend entry, whose ingress policy the connectivity chart
renders (networkPolicy.mcpBackends). */ -}}
{{- $mcpBackends := dict -}}
{{- with (include "agent-platform.toolchainManager.mcpBackend" .root | fromJson) -}}
{{- $_ := set $mcpBackends "toolchain-manager" . -}}
{{- end -}}
{{- /* And the skill-manager's, which agent-manager calls too
(agent-platform.skillManager.mcpBackend). */ -}}
{{- with (include "agent-platform.skillManager.mcpBackend" .root | fromJson) -}}
{{- $_ := set $mcpBackends "skill-manager" . -}}
{{- end -}}
{{- /* And the connector-manager's: muster's egress to its MCP port and its
pods' egress on Cilium, but no ingress policy beyond the kubelet's probes: the
chart's own admits its musterPeers alone
(agent-platform.connectorManager.mcpBackend). */ -}}
{{- with (include "agent-platform.connectorManager.mcpBackend" .root | fromJson) -}}
{{- $_ := set $mcpBackends "connector-manager" . -}}
{{- end -}}
{{- with $mcpBackends -}}
{{- $_ := set $derived "networkPolicy" (dict "mcpBackends" .) -}}
{{- end -}}
{{- /* The skill-manager's authorization server on its own host
(agent-platform.skillManager.route). */ -}}
{{- with (include "agent-platform.skillManager.route" .root | fromJson) -}}
{{- $_ := set $derived "skillManager" (dict "route" .) -}}
{{- end -}}
{{- with include "agent-platform.modelManager.valkey" .root | fromJson -}}
{{- $_ := set $derived "modelManager" (dict "valkey" (pick . "namespace" "port")) -}}
{{- end -}}
{{- with include "agent-platform.modelManager.connectRoute" .root | fromJson -}}
{{- $_ := set $derived "modelManager" (merge (get $derived "modelManager" | default dict) (dict "connectRoute" .)) -}}
{{- end -}}
{{- /* The toolchain-manager's connect flow on its own host, while it holds its
people's GitHub grants (agent-platform.toolchainManager.connectRoute). */ -}}
{{- with include "agent-platform.toolchainManager.connectRoute" .root | fromJson -}}
{{- $_ := set $derived "toolchainManager" (dict "connectRoute" .) -}}
{{- end -}}
{{- /* agent-manager's egress to muster's session bindings port
(agent-platform.muster.sessionBindings). */ -}}
{{- with (include "agent-platform.muster.sessionBindings" .root | fromJson).sessionBindings -}}
{{- $np := get $derived "networkPolicy" | default dict -}}
{{- $_ := set $np "musterSessionBindingsPort" (int (dig "port" 8091 .)) -}}
{{- $_ := set $np "musterSessionBindingsNamespace" (include "agent-platform.muster.namespace" $.root) -}}
{{- $_ := set $derived "networkPolicy" $np -}}
{{- end -}}
{{- /* The migrate run starts agent-manager's own release
(agent-platform.agentManager.migrationImageTag). */ -}}
{{- with include "agent-platform.agentManager.migrationImageTag" .root -}}
{{- $amd := get $derived "agentManager" | default dict -}}
{{- $_ := set $amd "migration" (dict "image" (dict "tag" .)) -}}
{{- $_ := set $derived "agentManager" $amd -}}
{{- end -}}
{{- /* The admission of the shared skills credential in the organization
namespaces (agent-platform.skills.sharedCredential). */ -}}
{{- with include "agent-platform.skills.sharedCredential" .root | fromJson -}}
{{- $amd := get $derived "agentManager" | default dict -}}
{{- $_ := set $amd "skills" (dict "sharedCredential" .) -}}
{{- $_ := set $derived "agentManager" $amd -}}
{{- end -}}
{{- /* The runs of a connector move get muster's platformNamespaces
(agent-platform.connectorMove.platformNamespaces). */ -}}
{{- with include "agent-platform.connectorMove.platformNamespaces" .root | fromJsonArray -}}
{{- $amd := get $derived "agentManager" | default dict -}}
{{- $mig := get $amd "migration" | default dict -}}
{{- $_ := set $mig "connectorMove" (dict "platformNamespaces" .) -}}
{{- $_ := set $amd "migration" $mig -}}
{{- $_ := set $derived "agentManager" $amd -}}
{{- end -}}
{{- /* The namespace the agent-manager release installs into, when it is
not the connectivity release's own, as workspaceManager.namespace: the
connectivity release names the manager's ServiceAccount from it
(agent-platform.agentManager.serviceAccountUser there). */ -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "agent-manager") -}}
{{- $amNs := include "agent-platform.componentNamespace" (dict "root" .root "name" "agent-manager") -}}
{{- if ne $amNs (include "agent-platform.componentNamespace" (dict "root" .root "name" "agent-platform-connectivity")) -}}
{{- $amd := get $derived "agentManager" | default dict -}}
{{- $_ := set $amd "namespace" $amNs -}}
{{- $_ := set $derived "agentManager" $amd -}}
{{- end -}}
{{- end -}}
{{- /* The portal's skills: from the skill-manager, through muster as the
person, where it reads them there (agent-platform.backstage.viaSkillManager);
it then needs GitHub only for the skill pull requests it opens. Else the
deprecated list it discovers itself (agent-platform.skills.repositories). */ -}}
{{- if include "agent-platform.backstage.viaSkillManager" .root -}}
{{- with dig "skillsRepositories" list (.root.Values.backstage | default dict) -}}
{{- fail (printf "backstage.skillsRepositories (%v) is set, but the portal reads its skills from the skill-manager (components.skill-manager): move the list to skillManager.sources" .) -}}
{{- end -}}
{{- $_ := set $derived "backstage" (dict "skillsRepositories" list "skillPullRequests" true) -}}
{{- else -}}
{{- $_ := set $derived "backstage" (dict "skillsRepositories" (include "agent-platform.skills.repositories" (dict "root" .root "consumer" "backstage") | fromJson).list) -}}
{{- end -}}
{{- /* agent-platform-operator's names, while the organizations are on: the
connectivity chart's policies, bindings and objects for the operator read
them from here (agent-platform.organizations.operator). Off, nothing: the
connectivity release's values stay those of a chart without the operator. */ -}}
{{- if include "agent-platform.organizations.on" .root -}}
{{- $orgs := dict "operator" (include "agent-platform.organizations.operator" .root | fromJson) -}}
{{- /* And agent-manager's entry of the operator's additionalRoleBindings,
while it is on (agent-platform.operator.approvalReader): the connectivity
chart renders its ClusterRole and its admission policies admit the operator's
binding of it, from this pair and no copy of agent-manager's names. */ -}}
{{- with include "agent-platform.operator.approvalReader" .root | fromJson -}}
{{- $_ := set $orgs "approvalReader" . -}}
{{- end -}}
{{- /* And muster's Secret reader entry of them, while it is on
(agent-platform.operator.musterSecretReader): the connectivity chart renders
its ClusterRole and its admission policies admit the operator's binding of
it from this pair. */ -}}
{{- with include "agent-platform.operator.musterSecretReader" .root | fromJson -}}
{{- $_ := set $orgs "musterSecretReader" . -}}
{{- end -}}
{{- /* And agent-manager's ServiceAccount for the Kustomization reader in
the Flux namespace, while it is on
(agent-platform.agentManager.kustomizationReader): the connectivity chart
binds it there, from this value and no copy of agent-manager's names. */ -}}
{{- with include "agent-platform.agentManager.kustomizationReader" .root | fromJson -}}
{{- $_ := set $orgs "kustomizationReader" . -}}
{{- end -}}
{{- /* And the admins of the platform public namespace, muster's connector
admins (agent-platform.organizations.platformPublicAdmins,
giantswarm/giantswarm#39879): the connectivity chart binds them to
agent-platform:admin in public-agents from this list and no copy of
muster's subjects. */ -}}
{{- with include "agent-platform.organizations.platformPublicAdmins" .root | fromJsonArray -}}
{{- $_ := set $orgs "platformPublicAdmins" . -}}
{{- end -}}
{{- $_ := set $derived "agentPlatformOrganizations" $orgs -}}
{{- /* muster's MCP URL, as every agent's RemoteMCPServer names it
(agent-platform.musterMcpUrl): the connectivity chart's
agent-platform-tenant-remotemcpserver-target compares an organization's
RemoteMCPServers with it. Its own copy of the helper cannot see
components.muster.inKagentNamespace or the platform's namespace when the
connectivity release installs elsewhere. */ -}}
{{- with include "agent-platform.musterMcpUrl" .root -}}
{{- $_ := set $derived "muster" (dict "mcpUrl" .) -}}
{{- end -}}
{{- end -}}
{{- /* The change-over (agent-platform.changeOver, giantswarm/giantswarm#39703):
the connectivity chart's own platformPublicNamespace.changeOver, so its
shared-place templates take public-agents (agent-platform.platformNamespace
there), and the managers' kagent.namespace as their releases get it
(agent-platform.changeOver.kagentNamespace), which its guards compare with the
shared place. Nothing before the change-over: the connectivity release's
values stay those of a chart without it. */ -}}
{{- if include "agent-platform.changeOver" .root -}}
{{- $_ := set $derived "platformPublicNamespace" (dict "changeOver" true) -}}
{{- range $block := list "agent-manager" "model-manager" -}}
{{- /* Only a manager that is on: the guard of one that is off does not run,
and its block keeps its default. */ -}}
{{- if include "agent-platform.componentEnabled" (dict "root" $.root "name" $block) -}}
{{- with include "agent-platform.changeOver.kagentNamespace" (dict "root" $.root "block" $block) -}}
{{- $_ := set $derived $block (merge (get $derived $block | default dict) (dict "kagent" (dict "namespace" .))) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if eq .name "backstage" -}}
{{- /* The portal backend's own workload token for muster (audience muster),
projected where its muster backend reads it, while the platform binds the
portal's ServiceAccount to muster-approval-decider
(agent-platform.backstage.musterWorkloadToken). Appended to the block's own
extraVolumes and extraVolumeMounts, which derived values would replace. The
portal chart's own projection (backstage.backstage.musterWorkloadToken) or an
own entry of that name would declare it twice: the render fails. */ -}}
{{- with (include "agent-platform.backstage.musterWorkloadToken" .root | fromJson) -}}
{{- $own := dig "backstage" dict ($.root.Values.backstage | default dict) | default dict -}}
{{- if dig "musterWorkloadToken" "enabled" false $own -}}
{{- fail "backstage.backstage.musterWorkloadToken.enabled is on, and the platform projects the portal's workload token for muster itself: turn the value off" -}}
{{- end -}}
{{- range concat (dig "extraVolumes" list $own | default list) (dig "extraVolumeMounts" list $own | default list) -}}
{{- if eq (toString (get (. | default dict) "name")) "muster-workload-token" -}}
{{- fail "backstage.backstage.extraVolumes or extraVolumeMounts name muster-workload-token, which the platform projects itself for the portal's workload token: drop the entry" -}}
{{- end -}}
{{- end -}}
{{- $volumes := append (dig "extraVolumes" list $own | default list) .volume -}}
{{- $mounts := append (dig "extraVolumeMounts" list $own | default list) .mount -}}
{{- $_ := set $derived "backstage" (dict "extraVolumes" $volumes "extraVolumeMounts" $mounts) -}}
{{- end -}}
{{- end -}}
{{- if eq .name "toolchain-manager" -}}
{{- $derived = include "agent-platform.toolchainManager.derived" .root | fromJson -}}
{{- end -}}
{{- if eq .name "connector-manager" -}}
{{- $derived = include "agent-platform.connectorManager.derived" . | fromJson -}}
{{- end -}}
{{- if eq .name "skill-manager" -}}
{{- /* The skill sources: the platform's first, then skillManager.sources
(agent-platform.skills.repositories). */ -}}
{{- with dig "sources" list (index .root.Values "skill-manager" | default dict) -}}
{{- fail (printf "skill-manager.sources (%v) is set: the chart derives the skill-manager's sources from skillManager.sources — move the list there" .) -}}
{{- end -}}
{{- $_ := set $derived "sources" (include "agent-platform.skills.repositories" (dict "root" .root "consumer" "skill-manager") | fromJson).list -}}
{{- /* Its NetworkPolicy's ingress (networkPolicy.ingress, NetworkPolicyIngressRules),
unless the block sets its own: the chart's two rules, with its callers'
namespaces (agent-platform.skillManager.callerNamespaces) admitted next to the
muster, agentgateway and agent-manager pods of its namespace on the http port,
and alloy-metrics on the metrics port. */ -}}
{{- $sm := index .root.Values "skill-manager" | default dict -}}
{{- if not (dig "networkPolicy" "ingress" list $sm) -}}
{{- $from := list -}}
{{- range $app := list "muster" "agentgateway" "agent-manager" -}}
{{- $from = append $from (dict "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" $app))) -}}
{{- end -}}
{{- range (include "agent-platform.skillManager.callerNamespaces" .root | fromJson).list -}}
{{- $from = append $from (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" .))) -}}
{{- end -}}
{{- $connectivityNamespace := include "agent-platform.componentNamespace" (dict "root" .root "name" "agent-platform-connectivity") -}}
{{- $skillManagerNamespace := include "agent-platform.componentNamespace" (dict "root" .root "name" "skill-manager") -}}
{{- if ne $connectivityNamespace $skillManagerNamespace -}}
{{- $from = append $from (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" $connectivityNamespace)) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "agentgateway"))) -}}
{{- end -}}
{{- $metrics := dict "from" (list (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" "kube-system")) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "alloy" "app.kubernetes.io/instance" "alloy-metrics")))) "ports" (list (dict "port" "metrics" "protocol" "TCP")) -}}
{{- $_ := set $derived "networkPolicy" (dict "ingress" (list (dict "from" $from "ports" (list (dict "port" "http" "protocol" "TCP"))) $metrics)) -}}
{{- end -}}
{{- /* Its tokens, clients and GitHub grants on the platform Valkey as its own
ACL user, while the installation declares that user
(agent-platform.skillManager.valkey): the address, the user, the key prefix
the user is limited to and the password from the Valkey's users Secret. A
storage type the block sets itself is kept. Its NetworkPolicy then also lets
it reach the Valkey, after the chart's own egress unless the block sets
networkPolicy.egress. */ -}}
{{- with include "agent-platform.skillManager.valkey" .root | fromJson -}}
{{- if not (dig "oauth" "authorizationServer" "storage" "type" "" $sm) -}}
{{- $valkey := include "agent-platform.valkeyACLUserStorage" . | fromJson -}}
{{- $_ := set $derived "oauth" (dict "authorizationServer" (dict "storage" (dict "type" "valkey" "valkey" $valkey))) -}}
{{- end -}}
{{- if not (dig "networkPolicy" "egress" list $sm) -}}
{{- $toValkey := dict "to" (list (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" .namespace)) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "valkey")))) "ports" (list (dict "port" (int .port) "protocol" "TCP")) -}}
{{- $internet := dict "to" (list (dict "ipBlock" (dict "cidr" "0.0.0.0/0"))) "ports" (list (dict "port" 443 "protocol" "TCP")) -}}
{{- $np := get $derived "networkPolicy" | default dict -}}
{{- $_ := set $np "egress" (list $internet $toValkey) -}}
{{- $_ := set $derived "networkPolicy" $np -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if eq .name "agent-platform-operator" -}}
{{- $derived = include "agent-platform.operator.derived" .root | fromJson -}}
{{- end -}}
{{- if eq .name "cluster-manager" -}}
{{- /* model-manager's namespace: where the model-manager component lands — the
platform's own namespace (gitops.targetNamespace, else the release namespace).
create_node_pool writes the kserve backend ConfigMap of model-manager's
runtime-registration contract there. */ -}}
{{- $ns := include "agent-platform.targetNamespace" .root -}}
{{- $own := dig "modelManager" "namespace" "" (index .root.Values "cluster-manager" | default dict) -}}
{{- if and $own (ne $own $ns) -}}
{{- fail (printf "cluster-manager.modelManager.namespace (%s) differs from the platform's namespace (%s), where the model-manager component lands: cluster-manager registers a serving cluster's kserve backend through model-manager's ConfigMap there — leave cluster-manager.modelManager.namespace unset" $own $ns) -}}
{{- end -}}
{{- $_ := set $derived "modelManager" (dict "namespace" $ns) -}}
{{- end -}}
{{- if eq .name "workspace-manager" -}}
{{- /* The workspaces' namespace: the platform's shared place
(agent-platform.platformNamespace; the kagent namespace until the change-over,
public-agents after it), where the platform's agents run their Sessions and
their Harness mounts the workspace volume, so each workspace object, its
volume and its sync and cleanup Jobs live there too. */ -}}
{{- $platformNs := include "agent-platform.platformNamespace" .root -}}
{{- $own := dig "workspaces" "namespace" "" (index .root.Values "workspace-manager" | default dict) -}}
{{- if and $own (ne $own $platformNs) -}}
{{- fail (printf "workspace-manager.workspaces.namespace (%s) differs from the platform's namespace (%s), where the platform's agents run their Sessions and mount their workspace: leave workspace-manager.workspaces.namespace unset" $own $platformNs) -}}
{{- end -}}
{{- $_ := set $derived "workspaces" (dict "namespace" $platformNs) -}}
{{- /* After the change-over the namespace whose Agents may start a Session
with a grant (grant.agentNamespace, the chart's default kagent before it) is
the shared place too: kagent's Session admission refuses a grant for an Agent
elsewhere. An own value that differs fails the render. */ -}}
{{- $grant := dict -}}
{{- if include "agent-platform.changeOver" .root -}}
{{- $ownAgentNs := toString (dig "grant" "agentNamespace" "" (index .root.Values "workspace-manager" | default dict)) -}}
{{- if and $ownAgentNs (ne $ownAgentNs $platformNs) -}}
{{- fail (printf "workspace-manager.grant.agentNamespace (%s) differs from the platform's shared place (%s): with platformPublicNamespace.changeOver the platform's agents start their Sessions there; leave workspace-manager.grant.agentNamespace unset" $ownAgentNs $platformNs) -}}
{{- end -}}
{{- $_ := set $grant "agentNamespace" $platformNs -}}
{{- end -}}
{{- /* The kagent controller's namespace: the kagent components stay in the
kagent namespace. */ -}}
{{- $ns := include "agent-platform.kagent.namespace" .root -}}
{{- /* The kagent controller the manager lists every Session's last turn from
for the session directories' cleanup, and the namespace its NetworkPolicy
opens the egress to: a default, so an installation that reaches kagent
elsewhere sets workspace-manager.kagent.address (and namespace, port) itself.
Only while the floor of components.workspace-manager.versionRange takes the
keys (agent-platform.workspaceManager.kagentFloor): an earlier release's closed
schema refuses a kagent block. */ -}}
{{- $ownKagent := dig "kagent" dict (index .root.Values "workspace-manager" | default dict) -}}
{{- $wmFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "workspace-manager" "versionRange" "" .root.Values.components) | default "0.0.0") "" -}}
{{- $takesKagent := ge ((semver $wmFloor).Compare (semver (include "agent-platform.workspaceManager.kagentFloor" .root))) 0 -}}
{{- with include "agent-platform.kagent.controllerAddress" .root -}}
{{- if and $takesKagent (not $ownKagent.address) -}}
{{- if and $ownKagent.namespace (ne (toString $ownKagent.namespace) $ns) -}}
{{- fail (printf "workspace-manager.kagent.namespace (%s) differs from the kagent namespace (%s) of the controller address this chart derives (%s): leave workspace-manager.kagent.namespace unset, or set workspace-manager.kagent.address too" (toString $ownKagent.namespace) $ns .) -}}
{{- end -}}
{{- $_ := set $derived "kagent" (dict "address" . "namespace" $ns) -}}
{{- end -}}
{{- end -}}
{{- /* The workspace StorageClass, one value for every consumer:
workspaces.storage.storageClassName, the class every workspace's
PersistentVolumeClaim names. */ -}}
{{- with dig "storage" "storageClassName" "" (.root.Values.workspaces | default dict) -}}
{{- $ownClass := dig "storage" "storageClassName" "" (index $.root.Values "workspace-manager" | default dict) -}}
{{- if and $ownClass (ne $ownClass .) -}}
{{- fail (printf "workspace-manager.storage.storageClassName (%s) differs from workspaces.storage.storageClassName (%s), the class every workspace volume is claimed from: leave workspace-manager.storage.storageClassName unset" $ownClass .) -}}
{{- end -}}
{{- $_ := set $derived "storage" (dict "storageClassName" .) -}}
{{- end -}}
{{- /* A Session's directory lives until kagent deletes the Session, so
kagent.config.sessions.idleTtl is the one limit on it. */ -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "kagent") -}}
{{- if dig "controller" "sessionIdleTTL" "" (.root.Values.kagent | default dict) -}}
{{- fail "kagent.controller.sessionIdleTTL is gone from the kagent chart: set kagent.config.sessions.idleTtl, in seconds (1209600s for 336h)" -}}
{{- end -}}
{{- $ttl := toString (dig "config" "sessions" "idleTtl" "" (.root.Values.kagent | default dict)) -}}
{{- if and $ttl (not (regexMatch "^[0-9]+(\\.[0-9]+)?s$" $ttl)) -}}
{{- fail (printf "kagent.config.sessions.idleTtl (%s) is not a duration in seconds such as 1209600s" $ttl) -}}
{{- end -}}
{{- end -}}
{{- if hasKey (dig "sessions" dict (index .root.Values "workspace-manager" | default dict)) "cleanupAfter" -}}
{{- fail "workspace-manager.sessions.cleanupAfter is gone from the workspace-manager chart: a Session's directory lives until kagent deletes the Session (kagent.config.sessions.idleTtl); set workspace-manager.sessions.unknownTtl for a directory whose Session kagent does not know" -}}
{{- end -}}
{{- /* The Organizations whose members manage workspaces, from
workspaces.organizations: the manager checks a caller's groups against them. */ -}}
{{- with (include "agent-platform.workspaces.organizations" .root | fromJson) -}}
{{- $_ := set $derived "organizations" . -}}
{{- end -}}
{{- /* The public base URL the connectivity release routes the browser's
provider sign-in on, so the manager's callback URLs are the routed ones. */ -}}
{{- with (include "agent-platform.workspaceManager.baseURL" .root) -}}
{{- $_ := set $derived "oauth" (dict "baseURL" .) -}}
{{- end -}}
{{- with include "agent-platform.workspaceManager.valkey" .root | fromJson -}}
{{- $oauth := get $derived "oauth" | default dict -}}
{{- $valkey := include "agent-platform.valkeyACLUserStorage" . | fromJson -}}
{{- $_ := set $oauth "authorizationServer" (dict "issuer" (include "agent-platform.workspaceManager.baseURL" $.root) "storage" (dict "type" "valkey" "valkey" $valkey)) -}}
{{- $_ := set $derived "oauth" $oauth -}}
{{- end -}}
{{- /* The grant signing key: the block's own Secret reference, else the one
the connectivity release creates with providers and oauth.enabled
(workspaceManager.grantKey) — none without them, which the manager refuses. */ -}}
{{- with (include "agent-platform.workspaceManager.grantSigningKey" .root | fromJson) -}}
{{- if .name -}}
{{- $_ := set $grant "signingKey" (dict "name" .name "key" .key) -}}
{{- end -}}
{{- end -}}
{{- with $grant -}}{{- $_ := set $derived "grant" . -}}{{- end -}}
{{- /* muster's pin of the registration to one provider instance's App, only
while the block names its own (auth.provider) and no provider Apps
(agent-platform.workspaceManager.musterPin). */ -}}
{{- with (include "agent-platform.workspaceManager.musterPin" .root | fromJson) -}}
{{- if and .provider .secretName -}}
{{- $server := dict "clientCredentialsSecretRef" (dict "name" .secretName) -}}
{{- if .issuer -}}{{- $_ := set $server "issuer" .issuer -}}{{- end -}}
{{- $_ := set $derived "muster" (dict "mcpServer" (dict "auth" (dict "provider" .provider "authorizationServer" $server))) -}}
{{- end -}}
{{- end -}}
{{- /* Without an own pin (auth.provider) or own provider Apps, every
instance with sign-in: the registration receives the grants of each
instance's App (agent-platform.workspaceManager.providerApps). */ -}}
{{- with (include "agent-platform.workspaceManager.providerApps" .root | fromJson) -}}
{{- if .derived -}}
{{- $_ := set $derived "muster" (dict "mcpServer" (dict "auth" (dict "providerApps" .names))) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if eq .name "klaus-gateway" -}}
{{- $kg := .root.Values.klausGateway | default dict -}}
{{- /* Slack's agent picker preselects the default agent, the portal's starting
point too, while it is on (components.default-agent): <platform namespace>/default-agent,
where the default agent's release installs it (agent-platform.platformNamespace).
An own klausGateway.a2a.defaultAgent wins. */ -}}
{{- $platformNs := include "agent-platform.platformNamespace" .root -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" .root "name" "default-agent")) (not (dig "a2a" "defaultAgent" "" $kg)) -}}
{{- $_ := set $derived "a2a" (dict "defaultAgent" (printf "%s/default-agent" $platformNs)) -}}
{{- end -}}
{{- /* After the change-over (agent-platform.changeOver) the platform tenant,
where a bare agent name and a bare defaultAgent resolve, is the platform's
shared place: a2a.namespace, the chart's default kagent before it. An own
value that differs fails the render. */ -}}
{{- if include "agent-platform.changeOver" .root -}}
{{- $ownNs := toString (dig "a2a" "namespace" "" $kg) -}}
{{- if and $ownNs (ne $ownNs $platformNs) -}}
{{- fail (printf "klausGateway.a2a.namespace (%s) differs from the platform's shared place (%s): with platformPublicNamespace.changeOver the chart sets it, so Slack's bare agent names resolve where the platform's agents are; leave klausGateway.a2a.namespace unset" $ownNs $platformNs) -}}
{{- end -}}
{{- $_ := set $derived "a2a" (mergeOverwrite (get $derived "a2a" | default dict) (dict "namespace" $platformNs)) -}}
{{- end -}}
{{- if and (eq (dig "routing" "store" "" $kg) "valkey") (include "agent-platform.componentEnabled" (dict "root" .root "name" "valkey")) -}}
{{- $own := dig "routing" "valkey" dict $kg -}}
{{- $valkey := dict -}}
{{- $login := dict "url" (include "agent-platform.valkeyAddress" .root) "existingSecret" (include "agent-platform.valkeySecretName" .root) "passwordKey" (include "agent-platform.valkeyPasswordKey" .root) -}}
{{- with include "agent-platform.klausGateway.valkey" .root | fromJson -}}
{{- $login = dict "url" .address "username" .username "existingSecret" .secret "passwordKey" .passwordKey -}}
{{- end -}}
{{- range $k, $v := $login -}}
{{- if and $v (not (dig $k "" $own)) -}}{{- $_ := set $valkey $k $v -}}{{- end -}}
{{- end -}}
{{- if $valkey -}}{{- $_ := set $derived "routing" (dict "valkey" $valkey) -}}{{- end -}}
{{- end -}}
{{- /* Two replicas where the Slack pods share their state: the Valkey routing
store and the Secret link store, with no link-store claim mounted for the
import from bolt (klaus-gateway 4.23.0, giantswarm/klaus-gateway#651). The
chart then rolls them with RollingUpdate, so a rollout or a node drain keeps
a gateway up. On any other store the klaus-gateway chart refuses more than
one Slack replica, so the default stays its own 1. An own
klausGateway.replicaCount wins. */ -}}
{{- if and (dig "slack" "enabled" false $kg) (eq (dig "routing" "store" "" $kg) "valkey") (dig "obo" "enabled" false $kg) (eq (dig "obo" "store" "" $kg) "secret") (not (dig "obo" "persistence" "enabled" false $kg)) (not (hasKey $kg "replicaCount")) -}}
{{- $_ := set $derived "replicaCount" 2 -}}
{{- end -}}
{{- /* The workspace-manager's tools by the name muster gives them, while
workspaces are on: x_<the manager's MCPServer name>_, which the gateway calls
as the person. Only while the floor of components.klaus-gateway.versionRange
takes the key (agent-platform.klausGateway.workspacesFloor): an earlier
release's closed schema refuses a workspaces block. */ -}}
{{- if (.root.Values.workspaces | default dict).enabled -}}
{{- $kgFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "klaus-gateway" "versionRange" "" .root.Values.components) | default "0.0.0") "" -}}
{{- if ge ((semver $kgFloor).Compare (semver (include "agent-platform.klausGateway.workspacesFloor" .root))) 0 -}}
{{- $prefix := printf "x_%s_" (dig "muster" "mcpServer" "name" "workspace-manager" (index .root.Values "workspace-manager" | default dict)) -}}
{{- $own := dig "workspaces" "toolsPrefix" "" $kg -}}
{{- if and $own (ne $own $prefix) -}}
{{- fail (printf "klausGateway.workspaces.toolsPrefix (%s) differs from the prefix muster gives the workspace-manager's tools (%s, x_ and workspace-manager.muster.mcpServer.name): the gateway calls them by that name — leave klausGateway.workspaces.toolsPrefix unset" $own $prefix) -}}
{{- end -}}
{{- $_ := set $derived "workspaces" (dict "toolsPrefix" $prefix) -}}
{{- end -}}
{{- end -}}
{{- /* The toolchain-manager posts its outdated notices through the
team-review endpoint as its own ServiceAccount
(agent-platform.toolchainManager.reviews): the callers the block lists, else
the klaus-gateway chart's default (Helm replaces a list, so the derived one
carries it), and the manager. */ -}}
{{- with (include "agent-platform.toolchainManager.reviews" .root | fromJson) -}}
{{- $callers := dig "reviews" "allowedCallers" (list "system:serviceaccount:giantswarm-platform-manager:giantswarm-platform-manager") $kg -}}
{{- if not (has .caller $callers) -}}{{- $callers = append $callers .caller -}}{{- end -}}
{{- $_ := set $derived "reviews" (dict "allowedCallers" $callers) -}}
{{- end -}}
{{- /* The egress refusal notices, while they are on
(agent-platform.klausGateway.refusalsOn): where the Substrate egress and the
kagent controller are, and the audience of the token the controller's session
reader admits, and the block's own keys (agentURLTemplate, window, …). An own
value that differs fails the render. components.klaus-gateway.omitKeys drops
the block otherwise: a klaus-gateway before 4.11.0 refuses it. */ -}}
{{- if include "agent-platform.klausGateway.refusalsOn" .root -}}
{{- $want := dict
  "egressService" (printf "%s/atenet-egress" (dig "substrate" "targetNamespace" "ate-system" .root.Values.components))
  "kagentTarget" (include "agent-platform.kagent.controllerAddress" .root | trimPrefix "grpc://")
  "kagentAudience" (include "agent-platform.kagent.tokenAudience" .root) -}}
{{- $own := dig "refusals" dict $kg -}}
{{- range $k, $v := $want -}}
{{- if and (dig $k "" $own) (ne (toString (dig $k "" $own)) $v) -}}
{{- fail (printf "klausGateway.refusals.%s (%s) differs from what the platform runs (%s): the gateway reads the egress and asks the kagent controller where the chart installs them — leave klausGateway.refusals.%s unset" $k (toString (dig $k "" $own)) $v $k) -}}
{{- end -}}
{{- end -}}
{{- $refusals := omit $own "enabled" -}}
{{- range $k, $v := $want -}}{{- $_ := set $refusals $k $v -}}{{- end -}}
{{- $_ := set $refusals "enabled" true -}}
{{- $_ := set $derived "refusals" $refusals -}}
{{- end -}}
{{- with (include "agent-platform.klausGateway.a2aServerValues" .root) -}}
{{- $_ := set $derived "a2aServer" (. | fromJson) -}}
{{- $_ := set $derived "a2a" (mergeOverwrite (get $derived "a2a" | default dict) (dict "enabled" true)) -}}
{{- $nativeMuster := include "agent-platform.musterMcpUrl" $.root | trimSuffix "/mcp" -}}
{{- $ownMuster := dig "obo" "musterUrl" "" $kg -}}
{{- if not ($ownMuster | default $nativeMuster) -}}
{{- fail "klausGateway.agentgatewayRoute.a2aServer.enabled needs components.muster.enabled or an explicit klausGateway.obo.musterUrl: every session starts through muster" -}}
{{- end -}}
{{- if not $ownMuster -}}
{{- $_ := set $derived "obo" (dict "musterUrl" $nativeMuster) -}}
{{- end -}}
{{- if and (include "agent-platform.klausGateway.platformMuster" $.root) (not (dig "a2a" "agentManagerToolsPrefix" "" $kg)) -}}
{{- $manager := index $.root.Values "agent-manager" | default dict -}}
{{- if not (and (include "agent-platform.componentEnabled" (dict "root" $.root "name" "agent-manager")) (dig "mcp" "enabled" true $manager) (dig "muster" "mcpServer" "enabled" false $manager)) -}}
{{- fail "klausGateway.agentgatewayRoute.a2aServer.enabled needs components.agent-manager.enabled with agent-manager.mcp.enabled and agent-manager.muster.mcpServer.enabled: enable its session-start tools, or set klausGateway.a2a.agentManagerToolsPrefix for an operator-owned MCP registration" -}}
{{- end -}}
{{- $name := required "agent-manager.muster.mcpServer.name must be nonempty for the A2A session-start tools" (dig "muster" "mcpServer" "name" "agent-manager" $manager) -}}
{{- $_ := set $derived "a2a" (mergeOverwrite (get $derived "a2a" | default dict) (dict "agentManagerToolsPrefix" (printf "x_%s_" $name))) -}}
{{- end -}}
{{- end -}}
{{- if and (or (dig "a2a" "enabled" false $kg) (dig "a2a" "enabled" false $derived)) (not (dig "a2a" "url" "" $kg)) -}}
{{- $target := required "klausGateway.a2a requires kagent.controllerRoute.enabled with kagent and agentgateway enabled, or an explicit klausGateway.a2a.url" (include "agent-platform.kagentControllerTarget" .root) -}}
{{- $_ := set $derived "a2a" (mergeOverwrite (get $derived "a2a" | default dict) (dict "url" $target)) -}}
{{- end -}}
{{- end -}}
{{- if eq .name "valkey" -}}
{{- $auth := dig "valkey" "auth" dict (.root.Values.valkey | default dict) -}}
{{- $out := dict -}}
{{- $secret := include "agent-platform.valkeySecretName" .root -}}
{{- if and $secret (not (dig "usersExistingSecret" "" $auth)) -}}{{- $_ := set $out "usersExistingSecret" $secret -}}{{- end -}}
{{- if and $secret (not (dig "aclUsers" "default" "passwordKey" "" $auth)) -}}
{{- $_ := set $out "aclUsers" (dict "default" (dict "passwordKey" (include "agent-platform.valkeyPasswordKey" .root))) -}}
{{- end -}}
{{- /* The permissions of the clients' users (agent-platform.valkeyACLUsers,
agent-platform.credentialApi.valkeyACLUser): the chart owns them, the
installation declares the user and where its password is. A user without its
password stops the Valkey, so nothing is declared here. */ -}}
{{- $permissions := dict -}}
{{- range (include "agent-platform.valkeyACLUsers" .root | fromJson).list -}}
{{- with . -}}{{- $_ := set $permissions .username .permissions -}}{{- end -}}
{{- end -}}
{{- with include "agent-platform.credentialApi.valkeyACLUser" .root | fromJson -}}
{{- $_ := set $permissions .username .permissions -}}
{{- end -}}
{{- /* A declared user no client logs in as (its component off, or below the
version that has a named user) is denied everything: the Valkey chart refuses a
user without permissions. */ -}}
{{- range $username, $user := dig "aclUsers" dict $auth -}}
{{- if not (or (eq $username "default") (hasKey $permissions $username) (dig "permissions" "" ($user | default dict))) -}}
{{- $_ := set $permissions $username "resetchannels -@all" -}}
{{- end -}}
{{- end -}}
{{- range $username, $p := $permissions -}}
{{- $users := get $out "aclUsers" | default dict -}}
{{- $_ := set $users $username (dict "permissions" $p) -}}
{{- $_ := set $out "aclUsers" $users -}}
{{- end -}}
{{- $valkeyDerived := dict -}}
{{- if $out -}}{{- $_ := set $valkeyDerived "auth" $out -}}{{- end -}}
{{- $conversion := include "agent-platform.valkey.appendOnlyConversion" .root | fromJson -}}
{{- if $conversion.container -}}
{{- $own := dig "valkey" "extraInitContainers" list (.root.Values.valkey | default dict) -}}
{{- $containers := list -}}
{{- range $own -}}{{- if ne .name "append-only-conversion" -}}{{- $containers = append $containers . -}}{{- end -}}{{- end -}}
{{- $_ := set $valkeyDerived "extraInitContainers" (append $containers $conversion.container) -}}
{{- end -}}
{{- if $valkeyDerived -}}{{- $_ := set $derived "valkey" $valkeyDerived -}}{{- end -}}
{{- $kubernetes := index .root.Values "mcp-kubernetes" | default dict -}}
{{- $oauth := dig "mcpKubernetes" "oauth" dict $kubernetes -}}
{{- if and (eq (include "agent-platform.componentEnabled" (dict "root" .root "name" "mcp-kubernetes")) "true") $oauth.enabled (eq (dig "storage" "type" "valkey" $oauth) "valkey") -}}
{{- $clients := dig "ciliumNetworkPolicy" "ingress" "clients" list (.root.Values.valkey | default dict) -}}
{{- $reader := dict "namespace" "" "matchLabels" (dict "app.kubernetes.io/name" "mcp-kubernetes") -}}
{{- if not (has $reader $clients) -}}{{- $clients = append $clients $reader -}}{{- end -}}
{{- $_ := set $derived "ciliumNetworkPolicy" (dict "ingress" (dict "clients" $clients)) -}}
{{- end -}}
{{- range (include "agent-platform.valkeyACLUsers" .root | fromJson).list -}}
{{- with . -}}
{{- $clients := dig "ingress" "clients" (dig "ciliumNetworkPolicy" "ingress" "clients" list ($.root.Values.valkey | default dict)) (get $derived "ciliumNetworkPolicy" | default dict) -}}
{{- $client := dict "namespace" (ternary "" .clientNamespace (eq .clientNamespace .namespace)) "matchLabels" (dict "app.kubernetes.io/name" .name) -}}
{{- if not (has $client $clients) -}}{{- $clients = append $clients $client -}}{{- end -}}
{{- $_ := set $derived "ciliumNetworkPolicy" (dict "ingress" (dict "clients" $clients)) -}}
{{- end -}}
{{- end -}}
{{- if include "agent-platform.componentEnabled" (dict "root" .root "name" "credential-api") -}}
{{- $clients := dig "ciliumNetworkPolicy" "ingress" "clients" (dig "ciliumNetworkPolicy" "ingress" "clients" list (.root.Values.valkey | default dict)) $derived | deepCopy -}}
{{- $client := dict "namespace" (dig "credential-api" "targetNamespace" "agent-platform-credential-api" .root.Values.components) "matchLabels" (dict "app.kubernetes.io/name" "credential-api") -}}
{{- if not (has $client $clients) }}{{ $clients = append $clients $client }}{{ end -}}
{{- $_ := set $derived "ciliumNetworkPolicy" (dict "ingress" (dict "clients" $clients)) -}}
{{- end -}}
{{- end -}}
{{- if and (eq .name "kagent") (include "agent-platform.substrateStore.mode" .root) -}}
{{- $_ := set $derived "harnesses" (dict "snapshotLocation" (include "agent-platform.kagent.snapshotLocation" .root)) -}}
{{- end -}}
{{- if and (eq .name "kagent") .root.Values.postgres.enabled (ne (dig "databases" "kagent-v2" "enabled" true .root.Values.postgres) false) -}}
{{- /* The controller reads its read/write and owner logins' connection
strings from Secrets and runs SET ROLE with each login's role. The CNPG
Cluster has one application user, which owns the tables: both logins are the
Secret the connectivity release derives for postgres.databases.kagent-v2 in
the kagent namespace, key uri, and both roles are that user,
postgres.applicationDatabase.owner. An own value stands. */ -}}
{{- $kagent := .root.Values.kagent | default dict -}}
{{- $pg := dig "database" "postgres" dict $kagent | default dict -}}
{{- $ref := dict "name" (printf "%s-kagent-v2-app" .root.Values.postgres.clusterName) "key" "uri" -}}
{{- $refs := dict -}}
{{- range $k := list "readWriteConnectionStringSecretRef" "ownerConnectionStringSecretRef" -}}
{{- if not (dig "name" "" (get $pg $k | default dict)) -}}{{- $_ := set $refs $k $ref -}}{{- end -}}
{{- end -}}
{{- with $refs -}}{{- $_ := set $derived "database" (dict "postgres" .) -}}{{- end -}}
{{- $role := .root.Values.postgres.applicationDatabase.owner | default "kagent" -}}
{{- $db := dict -}}
{{- range $k := list "readWrite" "owner" -}}
{{- if not (dig "role" "" (dig "config" "database" $k dict $kagent | default dict)) -}}{{- $_ := set $db $k (dict "role" $role) -}}{{- end -}}
{{- end -}}
{{- with $db -}}{{- $_ := set $derived "config" (dict "database" .) -}}{{- end -}}
{{- end -}}
{{- if eq .name "kagent-crds" -}}
{{- /* The CR backup Secrets go to the kagent namespace: in the release
namespace muster's Secret admission policy refuses a writer that may not get
Secrets. An own value stands. */ -}}
{{- if not (dig "conversion" "backupNamespace" "" (index .root.Values "kagent-crds" | default dict)) -}}
{{- $_ := set $derived "conversion" (dict "backupNamespace" (include "agent-platform.kagent.namespace" .root)) -}}
{{- end -}}
{{- end -}}
{{- if eq .name "kagent" -}}
{{- /* The worker image follows the chart's Substrate pin, not the kagent build's
stamp (giantswarm/agent-platform#466): a worker of another Substrate release
than the atelet boots no golden actor and nothing names the skew. The derived
value lands over the forwarded block's copy; an own value stands only while its
tag is the pinned release. */ -}}
{{- $pin := include "agent-platform.substrate.pinnedVersion" .root -}}
{{- $image := include "agent-platform.substrate.workerImage" .root -}}
{{- $own := dig "substrateWorkerPool" "workerImage" "" (.root.Values.kagent | default dict) -}}
{{- if $own -}}
{{- $ownTag := regexFind ":[^:/@]+(@sha256:[0-9a-f]+)?$" $own | trimPrefix ":" | splitList "@" | first -}}
{{- if ne $ownTag $pin -}}
{{- fail (printf "kagent.substrateWorkerPool.workerImage (%s) does not carry the Substrate release this chart pins (%s, the floor of components.substrate.versionRange): the worker and the atelet are one Substrate release — leave it unset (the chart derives %s; a mirror sets substrate.image.registry) or name an ateworker-gvisor image tagged %s" $own $pin $image $pin) -}}
{{- end -}}
{{- else -}}
{{- $_ := set $derived "substrateWorkerPool" (dict "workerImage" $image) -}}
{{- end -}}
{{- /* Workers only where atelet runs (giantswarm/agent-platform#756); an
installation's own podAffinity stands instead. */ -}}
{{- $affinity := include "agent-platform.substrate.workerPoolAteletAffinity" .root | fromJson -}}
{{- if and $affinity (not (dig "substrateWorkerPool" "template" "podAffinity" nil (.root.Values.kagent | default dict))) -}}
{{- $pool := get $derived "substrateWorkerPool" | default dict -}}
{{- $_ := set $pool "template" (dict "podAffinity" $affinity) -}}
{{- $_ := set $derived "substrateWorkerPool" $pool -}}
{{- end -}}
{{- /* Workers above the default priority 0, so a pod making room on a full
node (atelet) evicts the ordinary workloads first (giantswarm/agent-platform#999):
the PriorityClass the connectivity chart ships (kagent.substrateWorkerPool
.priorityClass); an installation's own template.priorityClassName stands
instead. */ -}}
{{- $pc := dig "substrateWorkerPool" "priorityClass" dict (.root.Values.kagent | default dict) -}}
{{- if and $pc.enabled $pc.name (not (dig "substrateWorkerPool" "template" "priorityClassName" "" (.root.Values.kagent | default dict))) -}}
{{- $pool := get $derived "substrateWorkerPool" | default dict -}}
{{- $template := get $pool "template" | default dict -}}
{{- $_ := set $template "priorityClassName" $pc.name -}}
{{- $_ := set $pool "template" $template -}}
{{- $_ := set $derived "substrateWorkerPool" $pool -}}
{{- end -}}
{{- /* The jwt Session admission a Session with a workspace passes: the
workspace-manager's key set, issuer and audience, while workspaces are on and
the manager signs grants (agent-platform.kagent.sessionAdmission); the block's
own value stands per key. Guarded first: an issuer, the email claim, an own
block set in part. */ -}}
{{- include "agent-platform.validateSessionAdmission" .root -}}
{{- $sessions := dict -}}
{{- with (include "agent-platform.kagent.sessionAdmission" .root | fromJson) -}}
{{- $_ := set $sessions "admission" (dict "jwt" .) -}}
{{- end -}}
{{- /* The repositories a Session's tool images may come from: the toolchain
sources' registries (agent-platform.kagent.sessionToolImages). */ -}}
{{- range $old, $new := dict "sessionToolImageRepositories" "toolImageRepositories" "sessionToolImageEgressOrigins" "toolImageEgressOrigins" -}}
{{- if dig "controller" $old "" ($.root.Values.kagent | default dict) -}}
{{- fail (printf "kagent.controller.%s is gone from the kagent chart: set kagent.config.sessions.%s" $old $new) -}}
{{- end -}}
{{- end -}}
{{- with (include "agent-platform.kagent.sessionToolImages" .root | fromJson).repositories -}}
{{- $_ := set $sessions "toolImageRepositories" . -}}
{{- end -}}
{{- $config := get $derived "config" | default dict -}}
{{- with $sessions -}}{{- $_ := set $config "sessions" . -}}{{- end -}}
{{- /* The address the agent cards advertise (agent-platform.kagent.a2aGatewayUrl). */ -}}
{{- with (include "agent-platform.kagent.a2aGatewayUrl" .root) -}}
{{- $_ := set $config "gateway" (dict "publicUrl" .) -}}
{{- end -}}
{{- with $config -}}{{- $_ := set $derived "config" . -}}{{- end -}}
{{- end -}}
{{- if eq .name "muster" -}}
{{- with include "agent-platform.connectorManager.readOnlyWriters" .root -}}
{{- $_ := set $derived "muster" (mergeOverwrite (get $derived "muster" | default dict) (dict "coreTools" (dict "mcpserver" (fromJson .)))) -}}
{{- end -}}
{{- /* muster logs in to the platform Valkey as its own user while the
installation declares it (agent-platform.muster.valkey), with the password the
Valkey reads for that user; an own username stands. */ -}}
{{- with include "agent-platform.muster.valkey" .root | fromJson -}}
{{- if not (dig "muster" "oauth" "server" "storage" "valkey" "username" "" ($.root.Values.muster | default dict)) -}}
{{- $_ := set $derived "muster" (mergeOverwrite (get $derived "muster" | default dict) (dict "oauth" (dict "server" (dict "storage" (dict "valkey" (dict "username" .username "existingSecret" .secret "secretKeyPassword" .passwordKey)))))) -}}
{{- end -}}
{{- end -}}
{{- if and (not (dig "muster" "writesAsCaller" "kubernetesAudience" "" (.root.Values.muster | default dict))) (dig "identity" "kubernetes" "audiences" list (.root.Values.global | default dict)) -}}
{{- $_ := set $derived "muster" (mergeOverwrite (get $derived "muster" | default dict) (dict "writesAsCaller" (dict "kubernetesAudience" (include "agent-platform.muster.kubernetesAudience" .root)))) -}}
{{- end -}}
{{- /* The resource muster's OAuth server names in its protected resource
metadata and binds tokens to: its MCP endpoint, oauth.server.baseUrl + /mcp,
unless the installation names its own. Left empty, mcp-oauth falls back to the
issuer, which is not the URL clients call, and RFC 9728 §3.3 has clients
discard that metadata. */ -}}
{{- $server := dig "muster" "oauth" "server" dict (.root.Values.muster | default dict) -}}
{{- if and $server.baseUrl (not $server.resourceIdentifier) -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $derived "muster" (mergeOverwrite $muster (dict "oauth" (dict "server" (dict "resourceIdentifier" (printf "%s/mcp" (trimSuffix "/" $server.baseUrl)))))) -}}
{{- end -}}
{{- /* The identity provider's private CA (global.identity.ca) is what muster's
OAuth server trusts for its issuer: muster.extraCaFile.secret, unless the
installation names its own. Without it a lab Dex fails muster's OIDC discovery
and muster never turns Ready (giantswarm/agent-platform#309). */ -}}
{{- $ca := dig "identity" "ca" dict (.root.Values.global | default dict) -}}
{{- if and $ca.secretName (not (dig "muster" "extraCaFile" "secret" "name" "" (.root.Values.muster | default dict))) -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $muster "extraCaFile" (dict "secret" (dict "name" $ca.secretName "key" ($ca.key | default "ca.crt"))) -}}
{{- $_ := set $derived "muster" $muster -}}
{{- end -}}
{{- /* muster serves the organizations' MCPServers by the namespace label,
and from its list floor public-agents' too (agent-platform.muster.organizations). */ -}}
{{- with (include "agent-platform.muster.organizations" .root | fromJson) -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $derived "muster" (mergeOverwrite $muster .) -}}
{{- end -}}
{{- /* muster's credential provider (agent-platform.muster.credentialProvider):
the workspace instances it releases, or the actor bearer alone. With
workspaces on and no releasable instance agent-platform.validateWorkspaceAuth
has failed the render. */ -}}
{{- $provider := include "agent-platform.muster.credentialProvider" .root | fromJson -}}
{{- if or $provider.releasable (dig "actorBearer" "enabled" false $provider) -}}
{{- with (include "agent-platform.muster.sessionBindings" .root | fromJson).sessionBindings -}}
{{- $_ := set $provider "sessionBindings" . -}}
{{- end -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $muster "credentialProvider" $provider -}}
{{- $_ := set $derived "muster" $muster -}}
{{- end -}}
{{- /* The workspace provider instances' Apps muster keeps, own ones first
(agent-platform.workspaceManager.providerApps). */ -}}
{{- $apps := (include "agent-platform.workspaceManager.providerApps" .root | fromJson).apps | default list -}}
{{- /* A person's own ChatGPT login: the App chatgpt after them, unless the
installation keeps its own (agent-platform.chatgpt.personalLogin). */ -}}
{{- with (include "agent-platform.chatgpt.personalLogin" .root | fromJson).app -}}
{{- $app := . -}}
{{- $all := $apps | default (dig "muster" "providerApps" list ($.root.Values.muster | default dict)) -}}
{{- $named := false -}}
{{- range $all -}}{{- if eq (toString .name) $app.name -}}{{- $named = true -}}{{- end -}}{{- end -}}
{{- $apps = ternary $all (append $all $app) $named -}}
{{- end -}}
{{- with $apps -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $muster "providerApps" . -}}
{{- $_ := set $derived "muster" $muster -}}
{{- end -}}
{{- /* The customer's platform team writes the servers and workflows of
muster's namespace beside the configured editor groups
(giantswarm/agent-platform#706): tenants.platformTeam is appended to both
editor bindings' subjects, so an installation names its team without
repeating the admin groups. While muster's namespace is closed to the team
(agent-platform.muster.closesOwnNamespace: the change-over on, and muster
serving public-agents; giantswarm/giantswarm#39882), mcpServerEditor keeps
muster's own subjects, the admin groups: muster calls the servers of its own
namespace without its outbound guard, and the team writes connectors in
public-agents. workflowEditor still gets the team. */ -}}
{{- with (.root.Values.tenants | default dict).platformTeam -}}
{{- $rbac := dict -}}
{{- $roles := list "mcpServerEditor" "workflowEditor" -}}
{{- if include "agent-platform.muster.closesOwnNamespace" $.root -}}{{- $roles = list "workflowEditor" -}}{{- end -}}
{{- range $role := $roles -}}
{{- $_ := set $rbac $role (dict "subjects" (include "agent-platform.muster.editorSubjects" (dict "root" $.root "role" $role) | fromJsonArray)) -}}
{{- end -}}
{{- $_ := set $derived "rbac" $rbac -}}
{{- end -}}
{{- with (include "agent-platform.muster.presetIcons" .root | fromJson) -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $derived "muster" (mergeOverwrite $muster (dict "toolsetPresets" .)) -}}
{{- end -}}
{{- /* muster's governance configuration from the platform's governance mode
(agent-platform.muster.governance), from the muster floor that reads it. */ -}}
{{- with (include "agent-platform.muster.governance" .root | fromJson) -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $muster "governance" . -}}
{{- $_ := set $derived "muster" $muster -}}
{{- end -}}
{{- /* muster's approval configuration and the pages it may return the
browser to after an approval, from the same muster floor. */ -}}
{{- with (include "agent-platform.muster.approval" .root | fromJson) -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $muster "approval" . -}}
{{- $_ := set $derived "muster" $muster -}}
{{- end -}}
{{- /* agent-manager's ServiceAccount, the one sender of approval settings,
bound to muster-approval-binder by the muster chart in muster's namespace. */ -}}
{{- with (include "agent-platform.muster.approvalBinderSubjects" .root | fromJsonArray) -}}
{{- $rbac := get $derived "rbac" | default dict -}}
{{- $_ := set $rbac "approvalBinder" (dict "subjects" .) -}}
{{- $_ := set $derived "rbac" $rbac -}}
{{- end -}}
{{- /* The portal's ServiceAccount, the one workload muster takes a person's
approval decision and handoff request from (beside the person's token),
bound to muster-approval-decider by the muster chart in muster's namespace. */ -}}
{{- with (include "agent-platform.muster.approvalDeciderSubjects" .root | fromJsonArray) -}}
{{- $rbac := get $derived "rbac" | default dict -}}
{{- $_ := set $rbac "approvalDecider" (dict "subjects" .) -}}
{{- $_ := set $derived "rbac" $rbac -}}
{{- end -}}
{{- with (include "agent-platform.muster.redirectAllowlist" .root | fromJsonArray) -}}
{{- $muster := get $derived "muster" | default dict -}}
{{- $_ := set $derived "muster" (mergeOverwrite $muster (dict "oauth" (dict "mcpClient" (dict "postLoginRedirectAllowlist" .)))) -}}
{{- end -}}
{{- end -}}
{{- if eq .name "model-manager" -}}
{{- with include "agent-platform.modelManager.credentials" .root | fromJson -}}
{{- $_ := set $derived "credentials" (pick . "apiURL" "audience") -}}
{{- end -}}
{{- with include "agent-platform.modelManager.organizations" .root | fromJson -}}
{{- $_ := set $derived "organizations" .organizations -}}
{{- end -}}
{{- end -}}
{{- if and (eq .name "model-manager") (not (include "agent-platform.componentEnabled" (dict "root" .root "name" "kagent"))) -}}
{{- $_ := set $derived "kagent" (dict "disableWiring" true) -}}
{{- end -}}
{{- /* After the change-over model-manager wires the ModelConfigs of served
models into the platform's shared place (agent-platform.changeOver.kagentNamespace),
where the installation's models are. */ -}}
{{- if and (eq .name "model-manager") (include "agent-platform.componentEnabled" (dict "root" .root "name" "kagent")) -}}
{{- with include "agent-platform.changeOver.kagentNamespace" (dict "root" .root "block" "model-manager") -}}
{{- $_ := set $derived "kagent" (dict "namespace" .) -}}
{{- end -}}
{{- end -}}
{{- if and (eq .name "model-manager") (not (include "agent-platform.componentEnabled" (dict "root" .root "name" "muster"))) -}}
{{- $_ := set $derived "muster" (dict "mcpServer" (dict "enabled" false)) -}}
{{- end -}}
{{- if and (eq .name "model-manager") (not (dig "github" "oauthClient" "existingSecret" "" (index .root.Values "model-manager" | default dict))) (not (dig "muster" "oauth" "server" "enabled" true (.root.Values.muster | default dict))) -}}
{{- $_ := set $derived "oauth" (dict "enabled" false) -}}
{{- end -}}
{{- if eq .name "model-manager" -}}
{{- $model := index .root.Values "model-manager" | default dict -}}
{{- $oauth := get $derived "oauth" | default dict -}}
{{- $storage := dig "oauth" "storage" dict $model -}}
{{- with include "agent-platform.modelManager.valkey" .root | fromJson -}}
{{- $valkey := include "agent-platform.valkeyACLUserStorage" . | fromJson -}}
{{- $storage = dict "type" "valkey" "valkey" $valkey -}}
{{- if include "agent-platform.modelManager.usesTopLevelStorage" $.root -}}
{{- $_ := set $oauth "storage" $storage -}}
{{- else -}}
{{- $_ := set $oauth "authorizationServer" (dict "storage" $storage) -}}
{{- end -}}
{{- $_ := set $derived "oauth" $oauth -}}
{{- end -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "model-manager" "versionRange" "" .root.Values.components) -}}
{{- if and $floor (ge ((semver $floor).Compare (semver "2.2.0-rc.26")) 0) (gt (int (dig "replicaCount" 1 $model)) 1) (dig "enabled" (dig "oauth" "enabled" true $model) $oauth) (eq (dig "type" "" $storage) "valkey") (dig "valkey" "username" "" $storage) (dig "valkey" "keyPrefix" "" $storage) (not (hasKey (dig "jobs" dict $model) "shared")) -}}
{{- $_ := set $derived "jobs" (dict "shared" true) -}}
{{- end -}}
{{- end -}}
{{- /* The substrate and substrate-atelet releases read the one substrate
block (components.substrate-atelet), so the store's identity, its S3
environment and atelet's registry credentials reach both: atelet's keys take
effect in the atelet release, ate-api-server's in the substrate release. */ -}}
{{- $substrateRelease := has .name (list "substrate" "substrate-atelet") -}}
{{- if and $substrateRelease (eq (include "agent-platform.substrateStore.crossplane" .root) "aws") -}}
{{- $arn := include "agent-platform.substrateStore.awsRoleArn" .root -}}
{{- range $key := list "atelet" "ateApi" -}}
{{- $own := dig $key "serviceAccount" "annotations" "eks.amazonaws.com/role-arn" "" ($.root.Values.substrate | default dict) -}}
{{- if and $own (ne $own $arn) -}}
{{- fail (printf "substrate.%s.serviceAccount.annotations[eks.amazonaws.com/role-arn] (%s) differs from the IRSA role kagent.harness.snapshotStore renders (%s): the store block names the role (crossplane.aws.roleName, else the bucket name) — leave the annotation unset" $key $own $arn) -}}
{{- end -}}
{{- $_ := set $derived $key (dict "serviceAccount" (dict "annotations" (dict "eks.amazonaws.com/role-arn" $arn))) -}}
{{- end -}}
{{- end -}}
{{- if and $substrateRelease (include "agent-platform.substrateStore.s3proxy" .root) -}}
{{- /* The object store plugin moves the snapshots for atelet and
ate-api-server and reads the S3 environment; atelet's and ate-api-server's
own environment no longer reaches it. */ -}}
{{- $env := include "agent-platform.substrateStore.s3proxyEnv" .root | fromJsonArray -}}
{{- $names := list -}}{{- range $env -}}{{- $names = append $names .name -}}{{- end -}}
{{- $own := dig "objectStorePlugin" "extraEnv" list ($.root.Values.substrate | default dict) -}}
{{- range $own -}}
{{- if has .name $names -}}
{{- fail (printf "substrate.objectStorePlugin.extraEnv names %s, which kagent.harness.snapshotStore derives for the s3proxy façade (AWS_ENDPOINT_URL, AWS_REGION, AWS_S3_USE_PATH_STYLE and the key pair from the Secret substrate-s3proxy) — leave the S3 variables to the store block" .name) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $derived "objectStorePlugin" (dict "extraEnv" (concat $own $env)) -}}
{{- end -}}
{{- if and (eq .name "substrate") (eq (include "agent-platform.substrate.postgresMode" .root) "cnpg") -}}
{{- /* Both logins read the Secret the connectivity release derives for the
Substrate database, key uri, and both roles are its user: the CNPG Cluster has
one application user, which owns the tables. An own Secret reference stands. */ -}}
{{- $ref := dict "name" (include "agent-platform.substrate.databaseSecretName" .root) "key" "uri" -}}
{{- $out := dict -}}
{{- range $k := list "readWriteConnectionStringSecretRef" "ownerConnectionStringSecretRef" -}}
{{- if not (dig "name" "" (dig "postgres" $k dict ($.root.Values.substrate | default dict) | default dict)) -}}
{{- $_ := set $out $k $ref -}}
{{- end -}}
{{- end -}}
{{- $role := .root.Values.postgres.applicationDatabase.owner | default "kagent" -}}
{{- range $key := list "readWriteRole" "ownerRole" -}}
{{- $ownRole := dig "postgres" $key "" ($.root.Values.substrate | default dict) -}}
{{- if and $ownRole (ne $ownRole $role) -}}
{{- fail (printf "substrate.postgres.%s (%s) differs from the role the derived connection string logs in as, postgres.applicationDatabase.owner (%s): ate-api-server runs SET ROLE on every connection and the Cluster's application role is not a member of another — leave it unset" $key $ownRole $role) -}}
{{- end -}}
{{- $_ := set $out $key $role -}}
{{- end -}}
{{- $_ := set $derived "postgres" $out -}}
{{- end -}}
{{- if eq .name "substrate" -}}
{{- if dig "ateController" "gvisorWorker" "followRelease" nil (.root.Values.substrate | default dict) | kindIs "invalid" | not -}}
{{- fail "substrate.ateController.gvisorWorker.followRelease is gone from the Substrate chart: the WorkerPool's spec.workerImage, which this chart derives from the floor of components.substrate.versionRange, is what the workers run — remove the key" -}}
{{- end -}}
{{- /* The atenet router admits only the mTLS clients it names: the kagent
controller's ServiceAccount, by its pod identity's SPIFFE ID. An own list
stands. */ -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" .root "name" "kagent")) (not (dig "atenetRouter" "ingressAllowedSPIFFEIDs" list (.root.Values.substrate | default dict))) -}}
{{- $kagent := .root.Values.kagent | default dict -}}
{{- $sa := dig "controller" "serviceAccount" "name" "" $kagent | default (printf "%s-controller" ($kagent.fullnameOverride | default "kagent")) -}}
{{- $_ := set $derived "atenetRouter" (dict "ingressAllowedSPIFFEIDs" (list (printf "spiffe://cluster.local/ns/%s/sa/%s" (include "agent-platform.kagent.namespace" .root) $sa))) -}}
{{- end -}}
{{- /* Substrate 2.x authorizes every ate-api call: the kagent controller,
which creates the atespaces, is a bootstrap owner by its pod identity, as
`kagent install` makes it (kagent helm/README.md, "Alpha3 enables API
authorization"). The chart's default, the shared ate-client, is left out. An
own list stands. */ -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" .root "name" "kagent")) (not (dig "ateApi" "authorization" "bootstrapOwners" list (.root.Values.substrate | default dict))) -}}
{{- $kagent := .root.Values.kagent | default dict -}}
{{- $sa := dig "controller" "serviceAccount" "name" "" $kagent | default (printf "%s-controller" ($kagent.fullnameOverride | default "kagent")) -}}
{{- $_ := set $derived "ateApi" (mergeOverwrite (get $derived "ateApi" | default dict) (dict "authorization" (dict "bootstrapOwners" (list (printf "spiffe://cluster.local/ns/%s/sa/%s" (include "agent-platform.kagent.namespace" .root) $sa))))) -}}
{{- end -}}
{{- end -}}
{{- if and $substrateRelease (include "agent-platform.componentEnabled" (dict "root" .root "name" "muster")) -}}
{{- /* The egress gateway resolves ate-secret://muster.giantswarm.io/ URIs
through muster's FetchSecret, in the namespace muster lands in. cacheTtl 0s
asks muster on every request: a cached credential outlives the person's
reconnect. An own entry's cacheTtl stands. */ -}}
{{- $cacheTtl := "0s" -}}
{{- $address := printf "%s.%s.svc:50051" (include "agent-platform.musterFullname" .root) (include "agent-platform.muster.namespace" .root) -}}
{{- $providers := list -}}
{{- range (dig "atenetEgress" "extraCredentialProviders" list (.root.Values.substrate | default dict)) -}}
{{- if eq (toString .name) "muster.giantswarm.io" -}}
{{- if ne (toString .address) $address -}}
{{- fail (printf "substrate.atenetEgress.extraCredentialProviders names muster.giantswarm.io at %s, but muster's FetchSecret is %s (agent-platform.muster.namespace): leave the entry out, the chart adds it" .address $address) -}}
{{- end -}}
{{- $cacheTtl = .cacheTtl | default $cacheTtl -}}
{{- else -}}
{{- $providers = append $providers . -}}
{{- end -}}
{{- end -}}
{{- $egress := get $derived "atenetEgress" | default dict -}}
{{- $_ := set $egress "extraCredentialProviders" (prepend $providers (dict "name" "muster.giantswarm.io" "address" $address "cacheTtl" $cacheTtl)) -}}
{{- $_ := set $derived "atenetEgress" $egress -}}
{{- end -}}
{{- if eq .name "substrate-atelet" -}}
{{- /* atelet's objects keep the names the substrate release grants by. */ -}}
{{- $_ := set $derived "substrateReleaseName" (include "agent-platform.childName" (dict "root" .root "name" "substrate")) -}}
{{- /* The substrate chart wires its bundled RustFS into ate-api-server's
object store plugin itself; the substrate-atelet chart reads no rustfs block,
so atelet's plugin gets the same environment here. */ -}}
{{- $substrate := .root.Values.substrate | default dict -}}
{{- if dig "rustfs" "enabled" false $substrate -}}
{{- $rustfs := $substrate.rustfs -}}
{{- $env := list
      (dict "name" "AWS_REGION" "value" "us-east-1")
      (dict "name" "AWS_ENDPOINT_URL" "value" (printf "http://rustfs.%s.svc:9000" (dig "substrate" "targetNamespace" "ate-system" (.root.Values.components | default dict))))
      (dict "name" "AWS_S3_USE_PATH_STYLE" "value" "true")
      (dict "name" "AWS_ACCESS_KEY_ID" "value" (toString (required "substrate.rustfs.accessKey is required with substrate.rustfs.enabled" $rustfs.accessKey)))
      (dict "name" "AWS_SECRET_ACCESS_KEY" "value" (toString (required "substrate.rustfs.secretKey is required with substrate.rustfs.enabled" $rustfs.secretKey))) -}}
{{- $plugin := get $derived "objectStorePlugin" | default dict -}}
{{- $_ := set $plugin "extraEnv" (concat (get $plugin "extraEnv" | default (dig "objectStorePlugin" "extraEnv" list $substrate)) $env) -}}
{{- $_ := set $derived "objectStorePlugin" $plugin -}}
{{- end -}}
{{- /* atelet pulls a Session's tool images with
toolchain-manager.registryPullSecret, after the installation's own entries,
while the toolchain-manager is on. */ -}}
{{- $pullSecret := (include "agent-platform.toolchains.registries" .root | fromJson).pullSecret -}}
{{- if $pullSecret -}}
{{- $atelet := get $derived "atelet" | default dict -}}
{{- $own := dig "atelet" "registryCredentialSecrets" list (.root.Values.substrate | default dict) -}}
{{- $_ := set $atelet "registryCredentialSecrets" (uniq (concat $own (list (dict "name" $pullSecret)))) -}}
{{- $_ := set $derived "atelet" $atelet -}}
{{- end -}}
{{- end -}}
{{- if and (eq .name "substrate") (include "agent-platform.organizations.on" .root) -}}
{{- /* A Substrate floor below 1.12.0 fails: its provider refuses the
selectors agent-platform.credentialProvider.namespacePolicies derives. */ -}}
{{- $pin := include "agent-platform.substrate.pinnedVersion" .root -}}
{{- if semverCompare "<1.12.0-0" $pin -}}
{{- fail (printf "%s needs Substrate 1.12.0 or later, whose credential provider reads namespace policies by label: components.substrate.versionRange selects %s, whose provider refuses the policy file at start" "agentPlatformOrganizations.enabled" $pin) -}}
{{- end -}}
{{- $_ := set $derived "credentialProvider" (dict "namespacePolicies" (include "agent-platform.credentialProvider.namespacePolicies" .root | fromJson).policies) -}}
{{- end -}}
{{- if eq .name "substrate" -}}
{{- /* From 1.18.0 the credential provider's Secret reader is bound where the
grants point (agent-platform.credentialProvider.readerNamespaces); an older
chart ignores the key and keeps it cluster-wide. An installation's own
credentialProvider.rbac.namespaces stays. */ -}}
{{- $ownRbac := dig "credentialProvider" "rbac" "namespaces" list (.root.Values.substrate | default dict) -}}
{{- $readers := (include "agent-platform.credentialProvider.readerNamespaces" .root | fromJson).namespaces -}}
{{- if and (not $ownRbac) $readers (include "agent-platform.componentFloorAtLeast" (dict "root" .root "name" "substrate" "version" "1.18.0")) -}}
{{- $cp := get $derived "credentialProvider" | default dict -}}
{{- $_ := set $cp "rbac" (dict "namespaces" $readers) -}}
{{- $_ := set $derived "credentialProvider" $cp -}}
{{- end -}}
{{- end -}}
{{- if and (eq .name "kserve-llmisvc-resources") (include "agent-platform.componentEnabled" (dict "root" .root "name" "modelServing")) -}}
{{- /* The models Gateway (modelServing.modelsGateway, rendered by the
connectivity release in the platform's namespace) is the Gateway every
LLMInferenceService route attaches to: the llm-d controller reads it from the
shared inferenceservice-config ConfigMap its own release renders. */ -}}
{{- $mg := dig "modelsGateway" dict (.root.Values.modelServing | default dict) -}}
{{- if $mg.enabled -}}
{{- $gw := printf "%s/%s" (include "agent-platform.targetNamespace" .root) ($mg.name | default "models") -}}
{{- $own := dig "kserve" "controller" "gateway" "ingressGateway" "kserveGateway" "" (index .root.Values "kserve-llmisvc-resources" | default dict) -}}
{{- if and $own (ne $own $gw) -}}
{{- fail (printf "kserve-llmisvc-resources.kserve.controller.gateway.ingressGateway.kserveGateway (%s) differs from the models Gateway the connectivity release renders (%s): every LLMInferenceService route attaches to modelServing.modelsGateway — set modelServing.modelsGateway.name, or modelsGateway.enabled: false to bring a Gateway of your own, and leave the kserve-llmisvc-resources copy unset" $own $gw) -}}
{{- end -}}
{{- $_ := set $derived "kserve" (dict "controller" (dict "gateway" (dict "ingressGateway" (dict "kserveGateway" $gw)))) -}}
{{- end -}}
{{- end -}}
{{- $derived | toJson -}}
{{- end -}}

{{/*
The kagent controller's authorizer keys and NetworkPolicy the kagent release
receives in the kubernetes authorization mode
(kagent.controller.authorization.mode; giantswarm/agent-platform#706), as a
partial controller block:
- authorization.includeNamespaces: the platform tenant, the platform's shared
  place (agent-platform.platformNamespace: the kagent namespace, public-agents
  after the change-over), while the block's own list is empty, else that list;
  and the platform public namespace public-agents after it while the
  organizations are on (agent-platform.platformPublicNamespace,
  giantswarm/giantswarm#39639), once;
- authorization.namespaceSelector: the label of the organizations' namespaces
  (agent-platform.orgNamespaces.label); an own value that differs fails;
- authorization.serviceAccountTokenAudience, with workspaces on: the audience
  of the projected token workspace-manager calls the controller with
  (workspace-manager.kagent.tokenAudience, else kagent, that chart's default);
  an own value that differs fails the render, since the controller's
  TokenReview would refuse every call of the manager;
- networkPolicy: enabled, `from` the controller API's callers beside kagent's
  UI (the kagent chart admits it itself): the agentgateway data plane
  (gateway.name, in the connectivity release's namespace), Substrate's egress
  gateway (atenet-egress, in Substrate's namespace) with Substrate on, and
  workspace-manager (its pods, in its release's namespace) with workspaces on;
  then the block's own peers, each once. An own `enabled: false` fails the
  render: whoever reaches the API port picks whose RBAC applies. So does a
  workspace-manager range whose floor is below
  agent-platform.workspaceManager.tokenFloor (no ServiceAccount token).
Emits {} in the noop mode, and with kagent off.
Usage: include "agent-platform.kagent.authorization" . | fromJson
*/}}
{{- define "agent-platform.kagent.authorization" -}}
{{- $out := dict -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $authz := dig "controller" "authorization" dict $kagent -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (eq (toString (dig "mode" "" $authz)) "kubernetes") -}}
{{- $a := dict -}}
{{- $ownInclude := dig "includeNamespaces" list $authz | default list -}}
{{- $include := $ownInclude | default (list (include "agent-platform.platformNamespace" .)) -}}
{{- with include "agent-platform.platformPublicNamespace" . -}}
{{- if not (has . $include) -}}{{- $include = append $include . -}}{{- end -}}
{{- end -}}
{{- if ne (toJson $include) (toJson $ownInclude) -}}
{{- $_ := set $a "includeNamespaces" $include -}}
{{- end -}}
{{- $label := include "agent-platform.orgNamespaces.label" . -}}
{{- $ownSel := toString (dig "namespaceSelector" "" $authz) -}}
{{- if and $ownSel (ne $ownSel $label) -}}
{{- fail (printf "kagent.controller.authorization.namespaceSelector (%s) differs from the label of the organizations' namespaces (%s): a person's agent list ranges over the namespaces the platform's policies admit — leave it unset" $ownSel $label) -}}
{{- end -}}
{{- $_ := set $a "namespaceSelector" $label -}}
{{- $wmOn := and (dig "enabled" false (.Values.workspaces | default dict)) (include "agent-platform.componentEnabled" (dict "root" . "name" "workspace-manager")) -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- if $wmOn -}}
{{- $audience := dig "kagent" "tokenAudience" "" $wm | default "kagent" -}}
{{- $own := toString (dig "serviceAccountTokenAudience" "" $authz) -}}
{{- if and $own (ne $own $audience) -}}
{{- fail (printf "kagent.controller.authorization.serviceAccountTokenAudience (%s) differs from the audience of workspace-manager's token (%s, workspace-manager.kagent.tokenAudience): the controller's TokenReview would refuse every call of the manager — leave kagent.controller.authorization.serviceAccountTokenAudience unset, it follows workspace-manager.kagent.tokenAudience" $own $audience) -}}
{{- end -}}
{{- $_ := set $a "serviceAccountTokenAudience" $audience -}}
{{- $wmFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "workspace-manager" "versionRange" "" .Values.components) | default "0.0.0") "" -}}
{{- if lt ((semver $wmFloor).Compare (semver (include "agent-platform.workspaceManager.tokenFloor" .))) 0 -}}
{{- fail (printf "components.workspace-manager.versionRange (floor %s) admits a workspace-manager before %s, which calls the kagent controller without a ServiceAccount token, so the kubernetes authorization mode refuses its Session listing and no session directory is cleaned up — raise the floor, or set kagent.controller.authorization.mode: noop" $wmFloor (include "agent-platform.workspaceManager.tokenFloor" .)) -}}
{{- end -}}
{{- end -}}
{{- $refusals := include "agent-platform.klausGateway.refusalsOn" . -}}
{{- if $refusals -}}
{{- $reader := printf "%s/%s" (include "agent-platform.klausGateway.namespace" .) (include "agent-platform.klausGateway.name" .) -}}
{{- $ownReader := toString (dig "sessionReaderServiceAccount" "" $authz) -}}
{{- if and $ownReader (ne $ownReader $reader) -}}
{{- fail (printf "kagent.controller.authorization.sessionReaderServiceAccount (%s) differs from klaus-gateway's ServiceAccount (%s), which reads the Session of every egress refusal — leave it unset, or set klausGateway.refusals.enabled: false" $ownReader $reader) -}}
{{- end -}}
{{- $_ := set $a "sessionReaderServiceAccount" $reader -}}
{{- $_ := set $a "serviceAccountTokenAudience" (include "agent-platform.kagent.tokenAudience" .) -}}
{{- end -}}
{{- if $a -}}{{- $_ := set $out "authorization" $a -}}{{- end -}}
{{- $np := dig "controller" "networkPolicy" dict $kagent -}}
{{- if eq (toString (dig "enabled" "" $np)) "false" -}}
{{- fail "kagent.controller.networkPolicy.enabled is false with kagent.controller.authorization.mode kubernetes: the controller trusts the user a caller names, so every pod that reaches its API port could pick whose RBAC applies — leave it unset (the chart turns it on and admits the platform's callers), add a caller to kagent.controller.networkPolicy.from, or set kagent.controller.authorization.mode: noop" -}}
{{- end -}}
{{- $connNs := dig "agent-platform-connectivity" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $peers := list (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" $connNs)) "podSelector" (dict "matchLabels" (dict "gateway.networking.k8s.io/gateway-name" .Values.gateway.name))) -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "substrate") -}}
{{- $peers = append $peers (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" (dig "substrate" "targetNamespace" "ate-system" .Values.components))) "podSelector" (dict "matchLabels" (dict "app" "atenet-egress"))) -}}
{{- end -}}
{{- if $wmOn -}}
{{- $wmNs := dig "workspace-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $peers = append $peers (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" $wmNs)) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" ($wm.nameOverride | default "workspace-manager")))) -}}
{{- end -}}
{{- if $refusals -}}
{{- $peers = append $peers (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" (include "agent-platform.klausGateway.namespace" .))) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" (include "agent-platform.klausGateway.name" .)))) -}}
{{- end -}}
{{- if include "agent-platform.organizations.on" . -}}
{{- $operator := include "agent-platform.organizations.operatorServiceAccount" . | fromJson -}}
{{- $peers = append $peers (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" $operator.namespace)) "podSelector" (dict "matchLabels" (include "agent-platform.organizations.operator" . | fromJson).podLabels)) -}}
{{- end -}}
{{- range (dig "from" list $np) -}}
{{- if not (has . $peers) -}}{{- $peers = append $peers . -}}{{- end -}}
{{- end -}}
{{- $_ := set $out "networkPolicy" (dict "enabled" true "from" $peers) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The kagent controller's verification of people's tokens, which the kagent
release receives in the trusted-proxy authentication mode
(kagent.controller.auth.mode), as a partial controller block:
- auth.issuer: the issuer the controller route's AgentgatewayPolicy
  kagent-controller-jwt verifies, kagent.controllerRoute.jwtAuthentication
  .issuer, else global.identity.issuerUrl;
- auth.jwksURL: the key set that policy fetches, from
  kagent.controllerRoute.jwtAuthentication.jwks: https://<host>[:<port>]<path>
  with TLS (jwks.tls.enabled, or port 443), else http://<host>:<port><path>;
- auth.jwksAllowHTTP: true beside a derived plain-http jwksURL (the in-cluster
  Dex serves no TLS).
- auth.audiences: an explicit controller list, else the route's list, else
  the same issuer's platform login client.
The controller then checks the signature, iss, exp and audience of a person's token
against the issuer's keys before it reads a claim. Each key the block sets
stands, and the derived jwksAllowHTTP accompanies only the derived jwksURL.
Emits {} without an issuer or a JWKS host, in another mode and with kagent off.
A derived https jwksURL verified against a private CA (jwks.tls.caSecretName,
or global.identity.ca.secretName under jwks.tls.enabled) fails the render: the
controller trusts the system roots only, so it names the URL to set instead.
Usage: include "agent-platform.kagent.authentication" . | fromJson
*/}}
{{- define "agent-platform.kagent.authentication" -}}
{{- $out := dict -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $own := dig "controller" "auth" dict $kagent | default dict -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (eq (toString (dig "mode" "" $own)) "trusted-proxy") -}}
{{- $jwt := dig "controllerRoute" "jwtAuthentication" dict $kagent | default dict -}}
{{- $issuer := toString ($own.issuer | default ($jwt.issuer | default (dig "identity" "issuerUrl" "" (.Values.global | default dict)))) -}}
{{- $jwks := $jwt.jwks | default dict -}}
{{- $host := $jwks.host | default "" | toString | lower | trimSuffix "." -}}
{{- $url := "" -}}
{{- $tls := false -}}
{{- if $host -}}
{{- $port := $jwks.port | default 443 | int -}}
{{- $tls = or (dig "tls" "enabled" false $jwks) (eq $port 443) -}}
{{- $path := printf "/%s" ($jwks.path | default "/keys" | toString | trimPrefix "/") -}}
{{- if $tls -}}
{{- $url = printf "https://%s%s%s" $host (ternary "" (printf ":%d" $port) (eq $port 443)) $path -}}
{{- else -}}
{{- $url = printf "http://%s:%d%s" $host $port $path -}}
{{- end -}}
{{- end -}}
{{- if and $issuer ($own.jwksURL | default $url) -}}
{{- $a := dict -}}
{{- $audiences := $own.audiences | default $jwt.audiences | default list -}}
{{- if and (kindIs "slice" $own.audiences) (not $own.audiences) -}}
{{- fail "kagent.controller.auth.audiences must name at least one trusted person's token audience" -}}
{{- end -}}
{{- if not $audiences -}}
{{- $identity := .Values.global.identity | default dict -}}
{{- $login := include "agent-platform.identity.musterLogin" .Values | fromJson -}}
{{- if and $identity.clientId (eq $issuer (toString ($identity.issuerUrl | default ""))) -}}
{{- $audiences = append $audiences $identity.clientId -}}
{{- else if and $login.clientID (eq $issuer (toString ($login.issuerURL | default ""))) -}}
{{- $audiences = append $audiences $login.clientID -}}
{{- end -}}
{{- end -}}
{{- $audiences = compact $audiences | uniq -}}
{{- if not $audiences -}}
{{- fail "kagent.controller.auth.audiences is required: set the trusted client IDs explicitly, or configure global.identity.clientId for the same issuer" -}}
{{- end -}}
{{- $entry := dig "agentgatewayRoute" "a2aServer" dict (.Values.klausGateway | default dict) -}}
{{- if and $entry.enabled (include "agent-platform.componentEnabled" (dict "root" . "name" "klaus-gateway")) -}}
{{- include "agent-platform.klausGateway.validateA2AAudiences" $entry.exchange.audiences -}}
{{- end -}}
{{- $ownTarget := dig "a2a" "url" "" (.Values.klausGateway | default dict) -}}
{{- $nativeTarget := include "agent-platform.kagentControllerTarget" . -}}
{{- if and $entry.enabled (or (not $ownTarget) (eq $ownTarget $nativeTarget)) (include "agent-platform.componentEnabled" (dict "root" . "name" "klaus-gateway")) -}}
{{- $accepted := false -}}
{{- range $audience := $entry.exchange.audiences -}}
{{- if has $audience $audiences -}}{{- $accepted = true -}}{{- end -}}
{{- end -}}
{{- if not $accepted -}}
{{- fail "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences must include an audience trusted by kagent.controller.auth.audiences: configure the exchanged token for the controller's trusted clients" -}}
{{- end -}}
{{- if and (dig "controllerRoute" "enabled" false $kagent) $jwt.enabled $jwt.audiences -}}
{{- $accepted = false -}}
{{- range $audience := $entry.exchange.audiences -}}
{{- if has $audience $jwt.audiences -}}{{- $accepted = true -}}{{- end -}}
{{- end -}}
{{- if not $accepted -}}
{{- fail "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences must include an audience trusted by kagent.controllerRoute.jwtAuthentication.audiences: the token must pass both the route and controller checks" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $_ := set $a "audiences" $audiences -}}
{{- if not $own.issuer -}}{{- $_ := set $a "issuer" $issuer -}}{{- end -}}
{{- if not $own.jwksURL -}}
{{- $ca := dig "tls" "caSecretName" "" $jwks -}}
{{- if and (not $ca) (dig "tls" "enabled" false $jwks) -}}
{{- $ca = dig "identity" "ca" "secretName" "" (.Values.global | default dict) -}}
{{- end -}}
{{- if and $tls $ca -}}
{{- fail (printf "the kagent controller verifies people's tokens against %s, whose certificate the CA in Secret %s signs, but the controller trusts the system roots only: set kagent.controller.auth.jwksURL to a key set the controller can fetch (the issuer's in-cluster Service on plain http, with kagent.controller.auth.jwksAllowHTTP: true)" $url $ca) -}}
{{- end -}}
{{- $_ := set $a "jwksURL" $url -}}
{{- if and (not $tls) (not (hasKey $own "jwksAllowHTTP")) -}}{{- $_ := set $a "jwksAllowHTTP" true -}}{{- end -}}
{{- end -}}
{{- with $a -}}{{- $_ := set $out "auth" . -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The workspace-manager's public base URL, without a trailing slash:
workspace-manager.oauth.baseURL, else
https://<workspace-manager.fullnameOverride>.<global.domain> (the component
chart's own derivation). The connectivity release routes the browser's
provider sign-in on its host (workspaceManager.route), the component release
receives it as oauth.baseURL, NOTES prints it. Empty when neither is set.
*/}}
{{- define "agent-platform.workspaceManager.baseURL" -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $url := dig "oauth" "baseURL" "" $wm -}}
{{- if or (dig "github" "oauth" "client" "providerName" "" $wm) (dig "githubOAuth" "provider" "" $wm) -}}
{{- $url = dig "oauth" "authorizationServer" "issuer" "" $wm | default $url -}}
{{- end -}}
{{- if and (not $url) .Values.global.domain -}}
{{- $url = printf "https://%s.%s" ($wm.fullnameOverride | default "workspace-manager") .Values.global.domain -}}
{{- end -}}
{{- $url | trimSuffix "/" -}}
{{- end -}}

{{/*
The key the workspace-manager signs its workspace grants with, as the
component release receives it (workspace-manager.grant.signingKey, a Secret
reference {name, key}): the block's own when it names one; else, with
provider instances, oauth.enabled and workspaceManager.grantKey.create, the
Secret the connectivity release creates (workspaceManager.grantKey.secretName
and .key); else empty — the manager refuses a key without providers and
OAuth. The connectivity chart derives the same reference for the Secret it
creates (templates/workspace-manager/_helpers.tpl, grantSigningKey), so both
name one Secret. Emits JSON: {name, key}, or {}.
*/}}
{{- define "agent-platform.workspaceManager.grantSigningKey" -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $own := dig "grant" "signingKey" dict $wm | default dict -}}
{{- $gk := dig "grantKey" dict (.Values.workspaceManager | default dict) -}}
{{- $out := dict -}}
{{- if and (kindIs "map" $own) (or $own.name $own.key) -}}
{{- $out = dict "name" (toString ($own.name | default "")) "key" (toString ($own.key | default "")) -}}
{{- else if and $wm.providers (dig "oauth" "enabled" false $wm) (dig "create" true $gk) -}}
{{- $out = dict "name" (toString (dig "secretName" "" $gk)) "key" (toString (dig "key" "" $gk)) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
muster's pin of the workspace-manager's registration, deprecated, with
provider instances and oauth.enabled while no provider Apps are named
(agent-platform.workspaceManager.providerApps), which happens only with an
own muster.mcpServer.auth.provider (nothing otherwise): the provider instance whose App the
person grants once in muster (muster.mcpServer.auth.provider) and the Secret
with that App's OAuth client under client-id and client-secret, which muster
reads (muster.mcpServer.auth.authorizationServer.clientCredentialsSecretRef.name),
and the issuer muster files each person's grant of that App under
(muster.mcpServer.auth.authorizationServer.issuer). The block's own value
stands; else the provider is the only instance of kind github, the Secret that
of the instance's values.oauth.clientSecret when its key is client-secret,
muster's default key, and the issuer <values.url, default https://github.com>/apps/<values.app.id>
of a github instance: an identity only, unique per App on its host, since the
workspace-manager chart pins the endpoints and checks GitHub's own `iss`
(expectedIssuer), so muster discovers nothing under it. Any is empty when
neither applies; agent-platform.validateWorkspaceAuth then fails naming the
key. Emits JSON {provider, secretName, issuer}, or {}.
Usage: include "agent-platform.workspaceManager.musterPin" . | fromJson
*/}}
{{- define "agent-platform.workspaceManager.musterPin" -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $out := dict -}}
{{- if and $wm.providers (dig "oauth" "enabled" false $wm) (not (include "agent-platform.workspaceManager.providerApps" . | fromJson).names) -}}
{{- $auth := dig "muster" "mcpServer" "auth" dict $wm | default dict -}}
{{- $provider := toString ($auth.provider | default "") -}}
{{- if not $provider -}}
{{- $github := list -}}
{{- range $wm.providers -}}{{- if eq (toString .kind) "github" -}}{{- $github = append $github (toString .name) -}}{{- end -}}{{- end -}}
{{- if eq (len $github) 1 -}}{{- $provider = first $github -}}{{- end -}}
{{- end -}}
{{- $secret := toString (dig "authorizationServer" "clientCredentialsSecretRef" "name" "" $auth) -}}
{{- if and $provider (not $secret) -}}
{{- range $wm.providers -}}
{{- if eq (toString .name) $provider -}}
{{- $oauth := (.values | default dict).oauth | default dict -}}
{{- $client := ternary $oauth.clientSecret dict (kindIs "map" $oauth) | default dict -}}
{{- if and (kindIs "map" $client) (eq (toString ($client.key | default "")) "client-secret") -}}
{{- $secret = toString ($client.name | default "") -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $issuer := toString (dig "authorizationServer" "issuer" "" $auth) -}}
{{- if and $provider (not $issuer) -}}
{{- range $wm.providers -}}
{{- $v := .values | default dict -}}
{{- $id := toString (dig "app" "id" "" $v) -}}
{{- if and (eq (toString .name) $provider) (eq (toString .kind) "github") $id -}}
{{- $issuer = printf "%s/apps/%s" (trimSuffix "/" (toString ($v.url | default "https://github.com"))) $id -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out = dict "provider" $provider "secretName" $secret "issuer" $issuer -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
What the toolchain-manager release receives beyond its block, while
components.toolchain-manager is on, in helm-mcp-lib's layout; each key the
block sets stands:
- oauth.resourceServer.trustedIssuers: one entry for the platform's login
  (agent-platform.identity.dexTrustedIssuer), the ID tokens muster forwards as
  every call's bearer: the issuer global.identity.issuerUrl, else muster's
  login (muster.muster.oauth.server.dex.issuerUrl, with the dex provider on),
  its audiences the login's client (global.identity.clientId, else the
  login's clientId) followed by the cross-client audiences muster requests at
  login (the block's muster.mcpServer.auth.requiredAudiences, else
  global.identity.kubernetes.audiences), the issuer's CA global.identity.ca.
  No issuer or no client fails the render: without a trusted issuer the chart
  serves its tools to anyone who reaches the Service. An own trustedIssuers
  list replaces the derived one;
- with github.oauth.client.id, the manager holding its people's GitHub
  grants itself (agent-platform.toolchainManager.ownGrants):
  oauth.authorizationServer.enabled, .issuer
  (agent-platform.managerIssuer) and .openIDProvider, the platform's Dex
  (the login's issuer, the CA of global.identity.ca) with the manager's own
  client toolchain-manager and its secret in toolchain-manager-dex-client
  (key dex-client-secret), the connect flow's sign-in; oauth.storage on the
  platform Valkey as its own ACL user (agent-platform.toolchainManager.valkey);
- muster.mcpServer.enabled: whether the muster component is on (the
  MCPServer CRD ships with it), forced false while it is off;
- github.grantApp: while workspaces are on, the workspace-manager's provider
  App of kind github (agent-platform.workspaceManager.providerApps), so muster
  attaches the person's grant of the installation's agents GitHub App in
  X-Muster-Grant-<instance> and one grant serves both registrations;
- sources: the block's sources followed by additionalSources, while
  additionalSources names any; a repository named twice fails the render;
- klausGateway.url, klaus-gateway's Service, and klausGateway.audience, its
  reviews.audience, while the gateway takes the manager's notices and asks
  (agent-platform.toolchainManager.reviews), else nothing (the manager then
  posts nothing).
muster.mcpServer.auth.requiredAudiences itself comes from
agent-platform.identity.defaults. The keys of the toolchain-manager line
before 0.8.0 (auth.*, muster.mcpServer.requiredAudiences), which its chart
refuses from 0.8.0, fail the render naming the key that replaces them.
Emits JSON, {} while the component is off.
Usage: include "agent-platform.toolchainManager.derived" . | fromJson
*/}}
{{- define "agent-platform.toolchainManager.derived" -}}
{{- $out := dict -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "toolchain-manager") -}}
{{- $tm := index .Values "toolchain-manager" | default dict -}}
{{- $range := toString (dig "toolchain-manager" "versionRange" "" .Values.components) -}}
{{- with include "agent-platform.semverRangeFloor" $range -}}
{{- if lt ((semver .).Compare (semver (include "agent-platform.toolchainManager.layoutFloor" $))) 0 -}}
{{- fail (printf "components.toolchain-manager.versionRange %q admits toolchain-manager %s, whose values schema refuses the helm-mcp-lib layout this chart renders (github.oauth, observability.metrics.serviceMonitor): raise its floor to %s or later" $range . (include "agent-platform.toolchainManager.layoutFloor" $)) -}}
{{- end -}}
{{- end -}}
{{- if hasKey $tm "auth" -}}
{{- fail "toolchain-manager.auth is the layout of toolchain-manager before 0.8.0, which 0.8.0 refuses: remove it. The chart derives oauth.resourceServer.trustedIssuers from the platform's login; name another issuer or audience in an own toolchain-manager.oauth.resourceServer.trustedIssuers list" -}}
{{- end -}}
{{- if hasKey (dig "muster" "mcpServer" dict $tm | default dict) "requiredAudiences" -}}
{{- fail "toolchain-manager.muster.mcpServer.requiredAudiences is refused from toolchain-manager 0.8.0: move it to toolchain-manager.muster.mcpServer.auth.requiredAudiences (default global.identity.kubernetes.audiences)" -}}
{{- end -}}
{{- $identity := dig "identity" dict (.Values.global | default dict) -}}
{{- $ownMcp := dig "muster" "mcpServer" dict $tm | default dict -}}
{{- if or $ownMcp.authorizationServer (dig "auth" "authorizationServer" dict $ownMcp) -}}
{{- fail "toolchain-manager no longer accepts a GitHub App pinned in muster.mcpServer.auth.authorizationServer: remove the pin and set toolchain-manager.github.oauth.client, or use a Muster GitHub provider App during migration" -}}
{{- end -}}
{{- $login := include "agent-platform.identity.musterLogin" .Values | fromJson -}}
{{- $issuer := toString ($identity.issuerUrl | default ($login.issuerURL | default "")) -}}
{{- if not (dig "oauth" "resourceServer" "trustedIssuers" list $tm) -}}
{{- if not $issuer -}}
{{- fail "components.toolchain-manager needs the platform's login: set global.identity.issuerUrl (or muster.muster.oauth.server.dex.issuerUrl), or toolchain-manager.oauth.resourceServer.trustedIssuers; without a trusted issuer the chart serves its tools to anyone who reaches the Service" -}}
{{- end -}}
{{- $client := toString ($identity.clientId | default ($login.clientID | default "")) -}}
{{- if not $client -}}
{{- fail "components.toolchain-manager needs the platform's OAuth client: set global.identity.clientId (or muster.muster.oauth.server.dex.clientId), or toolchain-manager.oauth.resourceServer.trustedIssuers" -}}
{{- end -}}
{{- $required := dig "kubernetes" "audiences" list $identity -}}
{{- if hasKey (dig "auth" dict $ownMcp | default dict) "requiredAudiences" -}}{{- $required = $ownMcp.auth.requiredAudiences | default list -}}{{- end -}}
{{- $entry := include "agent-platform.identity.dexTrustedIssuer" (dict "issuer" $issuer "audiences" (prepend $required $client | uniq) "identity" $identity) | fromJson -}}
{{- $_ := set $out "oauth" (dict "resourceServer" (dict "trustedIssuers" (list $entry))) -}}
{{- end -}}
{{- if include "agent-platform.toolchainManager.ownGrants" . -}}
{{- $oauth := get $out "oauth" | default dict -}}
{{- $ownAS := dig "oauth" "authorizationServer" dict $tm | default dict -}}
{{- $as := dict -}}
{{- if not (hasKey $ownAS "enabled") -}}{{- $_ := set $as "enabled" true -}}{{- end -}}
{{- if not $ownAS.issuer -}}
{{- with include "agent-platform.managerIssuer" (dict "root" . "name" "toolchain-manager") -}}{{- $_ := set $as "issuer" . -}}{{- end -}}
{{- end -}}
{{- if and (eq (toString ($identity.type | default "dex")) "dex") (not (dig "openIDProvider" "client" "id" "" $ownAS)) -}}
{{- $provider := dict "client" (dict "id" "toolchain-manager" "secretKeyRef" (dict "name" "toolchain-manager-dex-client" "key" "dex-client-secret")) -}}
{{- if and $issuer (not (dig "openIDProvider" "issuer" "" $ownAS)) -}}{{- $_ := set $provider "issuer" $issuer -}}{{- end -}}
{{- with dig "ca" "secretName" "" $identity -}}
{{- $_ := set $provider "certificateAuthority" (dict "secretKeyRef" (dict "name" . "key" (dig "ca" "key" "ca.crt" $identity))) -}}
{{- end -}}
{{- $_ := set $as "openIDProvider" $provider -}}
{{- end -}}
{{- with $as -}}{{- $_ := set $oauth "authorizationServer" . -}}{{- end -}}
{{- with include "agent-platform.toolchainManager.valkey" . | fromJson -}}
{{- if not (dig "oauth" "storage" "type" "" $tm) -}}
{{- $_ := set $oauth "storage" (dict "type" "valkey" "valkey" (include "agent-platform.valkeyACLUserStorage" . | fromJson)) -}}
{{- end -}}
{{- end -}}
{{- with $oauth -}}{{- $_ := set $out "oauth" . -}}{{- end -}}
{{- end -}}
{{- $mcp := dict -}}
{{- $musterOn := include "agent-platform.componentEnabled" (dict "root" . "name" "muster") -}}
{{- if not $musterOn -}}
{{- $_ := set $mcp "enabled" false -}}
{{- else if not (hasKey $ownMcp "enabled") -}}
{{- $_ := set $mcp "enabled" true -}}
{{- end -}}
{{- if and $musterOn (dig "enabled" false (.Values.workspaces | default dict)) (not (dig "github" "grantApp" "" $tm)) -}}
{{- $names := (include "agent-platform.workspaceManager.providerApps" . | fromJson).names | default list -}}
{{- range (index .Values "workspace-manager" | default dict).providers -}}
{{- if and (eq (toString .kind) "github") (has (toString .name) $names) (not (hasKey $out "github")) -}}
{{- $_ := set $out "github" (dict "grantApp" (toString .name)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- with $mcp -}}{{- $_ := set $out "muster" (dict "mcpServer" .) -}}{{- end -}}
{{- with (include "agent-platform.toolchainManager.reviews" . | fromJson) -}}
{{- $ownKg := dig "klausGateway" dict $tm | default dict -}}
{{- $kgValues := dict -}}
{{- if not $ownKg.url -}}{{- $_ := set $kgValues "url" .url -}}{{- end -}}
{{- if not $ownKg.audience -}}{{- $_ := set $kgValues "audience" .audience -}}{{- end -}}
{{- with $kgValues -}}{{- $_ := set $out "klausGateway" . -}}{{- end -}}
{{- end -}}
{{- with $tm.additionalSources -}}
{{- $sources := concat ($tm.sources | default list) . -}}
{{- $seen := dict -}}
{{- range $sources -}}
{{- $repo := toString (.repository | default "") -}}
{{- if hasKey $seen $repo -}}
{{- fail (printf "toolchain-manager: the source %s is named twice (sources and additionalSources); name each repository once" $repo) -}}
{{- end -}}
{{- $_ := set $seen $repo true -}}
{{- end -}}
{{- $_ := set $out "sources" $sources -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The registries the installation's toolchains are pulled from, while
components.toolchain-manager is on: every source's registry, sources then
additionalSources, each once (registries, the first the sources' own), and
toolchain-manager.registryPullSecret (pullSecret), the one
kubernetes.io/dockerconfigjson Secret with read credentials for the private
ones. They wire the other side of a toolchain: agent-manager reads a
toolchain's image with them and Substrate's atelet pulls it
(agent-platform.componentDerivedValues). Emits JSON, {} while the component is
off.
Usage: include "agent-platform.toolchains.registries" $root | fromJson
*/}}
{{- define "agent-platform.toolchains.registries" -}}
{{- $out := dict -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "toolchain-manager") -}}
{{- $tm := index .Values "toolchain-manager" | default dict -}}
{{- $registries := list -}}
{{- range concat ($tm.sources | default list) ($tm.additionalSources | default list) -}}
{{- with toString (.registry | default "") -}}{{- $registries = append $registries . -}}{{- end -}}
{{- end -}}
{{- with uniq $registries -}}{{- $_ := set $out "registries" . -}}{{- end -}}
{{- with toString ($tm.registryPullSecret | default "") -}}{{- $_ := set $out "pullSecret" . -}}{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
Whether the floor of components.agent-manager.versionRange admits installation
model credentials from one uiURL without tenancy and
tenants.commit.platformModelsPath (giantswarm/agent-manager#409, first in
3.1.0-rc.11): "true", else empty. Unlike componentFloorAtLeast it compares the
prerelease too, since earlier 3.1.0 release candidates refuse these values.
Usage: include "agent-platform.agentManager.installationModelsFloor" $root
*/}}
{{- define "agent-platform.agentManager.installationModelsFloor" -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "agent-manager" "versionRange" "" .Values.components) -}}
{{- if and $floor (ge ((semver $floor).Compare (semver "3.1.0-rc.11")) 0) -}}true{{- end -}}
{{- end -}}

{{/*
Whether the floor of components.<name>.versionRange is at least version:
"true", else empty (a range without a floor too, and an empty version: a floor
whose release does not exist yet admits nothing, so what it gates stays off).
A version X.Y.Z admits its release candidates; a version that names a release
candidate refuses the ones before it. A branch build (X.Y.Z-r<hash>t<time>h<sha>,
or a range narrowed by the component's semverFilter) has no order among release
candidates, so it is held to X.Y.Z alone.
Usage: include "agent-platform.componentFloorAtLeast" (dict "root" $root "name" "<component>" "version" "X.Y.Z")
*/}}
{{- define "agent-platform.componentFloorAtLeast" -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig .name "versionRange" "" .root.Values.components) -}}
{{- if or (not (contains "-" (.version | default ""))) (dig .name "semverFilter" "" .root.Values.components) (regexMatch "-r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" $floor) -}}{{- $floor = regexReplaceAll "-.*$" $floor "" -}}{{- end -}}
{{- if and $floor .version (ge ((semver $floor).Compare (semver .version)) 0) -}}true{{- end -}}
{{- end -}}

{{/*
The metrics port a manager's chart block serves (observability.metrics.port,
9464 by default, while observability.metrics.enabled, which the managers'
charts default to true), so its MCP backend entry admits the metrics
collectors there; empty when off.
Usage: include "agent-platform.managerMetricsPort" $block
*/}}
{{- define "agent-platform.managerMetricsPort" -}}
{{- if dig "observability" "metrics" "enabled" true . -}}
{{- dig "observability" "metrics" "port" 9464 . | int -}}
{{- end -}}
{{- end -}}

{{/*
The toolchain-manager's MCP backend entry for the connectivity release
(networkPolicy.mcpBackends.toolchain-manager), while the component is on: its
pods in the namespace its release lands in, on the port the manager listens
on, so the connectivity chart's ingress policy admits muster and the
namespace's own pods only. Emits JSON, {} while the component is off.
Usage: include "agent-platform.toolchainManager.mcpBackend" . | fromJson
*/}}
{{- define "agent-platform.toolchainManager.mcpBackend" -}}
{{- $out := dict -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "toolchain-manager") -}}
{{- $ns := dig "toolchain-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $out = dict "namespace" $ns "ports" (list 8080) "podSelector" (dict "app.kubernetes.io/name" "toolchain-manager") -}}
{{- with include "agent-platform.managerMetricsPort" (index .Values "toolchain-manager" | default dict) -}}
{{- $_ := set $out "ports" (append $out.ports (int .)) -}}
{{- $_ := set $out "metrics" true -}}
{{- end -}}
{{- /* The data plane serves its connect route
(agent-platform.toolchainManager.connectRoute); from another namespace than
the manager's it is no pod of the namespace the entry admits. */ -}}
{{- $connNs := include "agent-platform.componentNamespace" (dict "root" . "name" "agent-platform-connectivity") -}}
{{- if and (include "agent-platform.toolchainManager.ownGrants" .) (ne $connNs $ns) -}}
{{- $_ := set $out "additionalPeers" (list (dict "namespace" $connNs "matchLabels" (dict "app.kubernetes.io/name" "agentgateway"))) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The issuer the connector-manager validates ID tokens of, while its OAuth is on
(oauth.enabled, the chart's default): its own
oauth.authorizationServer.openIDProvider.issuer, else the forwarded global
identity (the component's issuer overrides the platform's). Without a platform
issuer, the Dex provider gets muster's login directly, ahead of global values.
Empty with its OAuth off or no issuer named.
Usage: include "agent-platform.connectorManager.issuer" .
*/}}
{{- define "agent-platform.connectorManager.issuer" -}}
{{- $cm := index .Values "connector-manager" | default dict -}}
{{- if dig "oauth" "enabled" true $cm -}}
{{- $login := include "agent-platform.identity.musterLogin" .Values | fromJson -}}
{{- $identity := dig "identity" dict (.Values.global | default dict) -}}
{{- $provider := dig "oauth" "authorizationServer" "openIDProvider" dict $cm | default dict -}}
{{- $issuer := dig "global" "identity" "issuerUrl" "" $cm | default $identity.issuerUrl -}}
{{- if and (not $identity.issuerUrl) $login.issuerURL (eq ($provider.type | default ($identity.type | default "dex")) "dex") -}}
{{- $issuer = $login.issuerURL -}}
{{- end -}}
{{- $provider.issuer | default $issuer | default ($login.issuerURL | default "") -}}
{{- end -}}
{{- end -}}

{{/*
The namespace selector connector-manager writes connectors by, beside muster's
own namespace, as JSON {"selector": <selector>}, {} when it has none (it then
writes in muster's namespace only). connector-manager takes one LabelSelector:
  - with the organizations on, the organization selector
    (agent-platform.muster.organizationSelector), which muster serves as its
    single mcpServerNamespaceSelector below the muster floor
    agent-platform.muster.namespaceSelectorsFloor and as the first entry of
    its derived mcpServerNamespaceSelectors from it. public-agents, the
    list's second entry (giantswarm/giantswarm#39882), is no organization
    namespace: connector-manager reaches it as its namespaces.public after
    the change-over (agent-platform.connectorManager.derived);
  - else an own muster.muster.mcpServerNamespaceSelector, which reaches muster
    unchanged. An own muster.muster.mcpServerNamespaceSelectors list gives
    none: connector-manager then writes in fewer namespaces than muster serves.
Only while the muster component is on: agent-platform.muster.organizations
runs muster's guards.
Usage: include "agent-platform.connectorManager.namespaceSelector" . | fromJson
*/}}
{{- define "agent-platform.connectorManager.namespaceSelector" -}}
{{- $out := dict -}}
{{- if include "agent-platform.muster.organizations" . | fromJson -}}
{{- $out = dict "selector" (include "agent-platform.muster.organizationSelector" . | fromJson) -}}
{{- else -}}
{{- $own := dig "muster" "mcpServerNamespaceSelector" nil (.Values.muster | default dict) -}}
{{- if not (kindIs "invalid" $own) -}}{{- $out = dict "selector" $own -}}{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
What the connector-manager release receives beyond its block, while
components.connector-manager is on; each key the block sets stands, the
namespaces excepted. The oauth keys are helm-mcp-lib's layout, which
connector-manager reads from 0.2.0; an own oauth.idp, the 0.1.x layout that
0.2.x's schema refuses, fails the render. With oauth on (oauth.enabled, the
chart's default):
- the issuer (agent-platform.connectorManager.issuer) must be named: none
  fails the render, as toolchain-manager's does;
- oauth.resourceServer.authorizationServers: [that issuer, without a
  trailing slash, as ID tokens name it], unless the block lists its own:
  helm-mcp-lib requires it while oauth.authorizationServer.enabled is false,
  connector-manager's default;
- oauth.resourceServer.trustedIssuers: the Dex issuer, keys endpoint, token
  headers, audiences and CA needed to accept the person's ID token. An
  installation's own list stands, including an empty one;
- oauth.authorizationServer.openIDProvider.issuer and .client.id from muster's
  login (agent-platform.identity.musterLogin), each only where the block and
  global.identity leave it unset and for the dex provider (the block's
  openIDProvider.type, else global.identity.type, else dex), as
  agent-platform.identity.applyLayout fills model-manager's. connector-manager
  is a resource server only: no client Secret, no authorization server
  issuer. The chart reads global.identity itself;
  muster.mcpServer.auth.requiredAudiences comes from
  agent-platform.identity.defaults. Nothing derives oauth.encryptionKey:
  connector-manager's chart generates its own key from 0.2.0-rc.10
  (giantswarm/connector-manager#74); an own oauth.encryptionKey.secretKeyRef
  stands, and an earlier release candidate needs one with credential-api on;
- credentials.apiURL (agent-platform.credentialApi.managerURL),
  credentials.audience (credential-api.audience) and
  networkPolicy.credentialAPI, the egress to credential-api's pods on the
  manager port (agent-platform.credentialApi.managerPort), while the operator
  binds connector-manager to credential-api:manager
  (agent-platform.operator.credentialApiManagers). With an own
  credentials.apiURL nothing of these is derived;
- muster.mcpServer.enabled: false while muster is off (the MCPServer CRD
  ships with it), and nothing below;
- namespaces.default, muster's namespace (muster.muster.namespace, else its
  release's), where the MCPServer goes and a place of the platform's Public
  connectors (a call without organization, from connector-manager 0.3.0);
  namespaces.selector, the namespace selector of muster's it writes
  connectors by (agent-platform.connectorManager.namespaceSelector): with the
  organizations the organization selector, never public-agents, absent
  while there is none; namespaces.public, the platform public namespace
  public-agents (agent-platform.platformPublicNamespace) while the
  change-over is on (agent-platform.changeOver) and muster serves it
  (agent-platform.muster.servesPlatformPublic), absent otherwise: new
  Public connectors then go there, except one that forwards the person's
  identity, and without it they stay in muster's namespace;
  namespaces.flux, agentPlatformOrganizations.fluxNamespace, the namespace
  whose Flux Kustomizations (agent-platform-operator's agents-<name> and
  public-agents-<name>) connector-manager follows into an organization
  namespace by spec.targetNamespace to commit an organization's connector
  (commit mode, giantswarm/connector-manager#86), while the organizations
  are on (agent-platform.organizations.on), fluxNamespace is set, there is
  no remote target (agent-platform.targetSecretName, as for agent-manager's
  Kustomization reader, agent-platform.agentManager.kustomizationReader)
  and the floor of components.connector-manager.versionRange, as Flux reads
  it and with its prerelease (agent-platform.connectorManager.takesFluxNamespace),
  is agent-platform.connectorManager.fluxNamespaceFloor or later; absent
  otherwise, and an organization namespace then has no commit target. An
  own namespaces.flux is checked with muster off too, and an own empty one
  is dropped (components.connector-manager.omitEmptyKeys).
  connector-manager's own release renders the Role (list on Kustomizations)
  and RoleBinding in that namespace, as the same tenant identity the
  connectivity release renders agent-manager's reader there with. An own
  value that differs fails the render (an own empty namespaces.default,
  namespaces.public or namespaces.flux is unset): the manager would write
  connectors muster does not serve, the change-over's connectors in the
  wrong place, or follow Kustomizations the organizations do not have;
- muster.url and muster.oauthCallbackPath, muster's
  oauth.mcpClient.publicUrl and callbackPath, while mcpClient is on: the
  redirect URI a connector's OAuth client registers;
- networkPolicy.musterPeers: muster's pods (app.kubernetes.io/name: muster)
  in muster's release namespace (agent-platform.muster.namespace);
- github.tokenExchange, commit mode, while muster's token broker
  (muster.muster.oauth.server.tokenExchangeBroker) has a broker client
  connector-manager, in the shape giantswarm-platform-manager renders for
  model-manager and skill-manager: tokenEndpoint
  <muster.muster.oauth.server.baseUrl>/oauth/token, audience the client's one
  clientAudiences entry, clientID connector-manager (muster registers the
  client under its brokerClients key, whatever client-id its Secret holds)
  and existingSecret its clientCredentialsSecretRef.name (the chart reads key
  client-secret). The Secret is in the reference's namespace, else muster's
  (muster.muster.namespace, else its release's), so another namespace for
  the manager fails the render, as do more than one audience and another
  secret key. With OAuth off, or without the client, commit mode stays off.
Emits JSON, {} while the component is off.
Usage: include "agent-platform.connectorManager.derived" (dict "root" . "values" $vals) | fromJson
*/}}
{{- define "agent-platform.connectorManager.derived" -}}
{{- $out := dict -}}
{{- $cm := .values -}}
{{- with .root -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "connector-manager") -}}
{{- $identity := dig "identity" dict (.Values.global | default dict) -}}
{{- $login := include "agent-platform.identity.musterLogin" .Values | fromJson -}}
{{- $oauthOn := dig "oauth" "enabled" true $cm -}}
{{- $ownOauth := dig "oauth" dict $cm | default dict -}}
{{- if hasKey $ownOauth "idp" -}}
{{- fail "connector-manager.oauth.idp is the layout of connector-manager 0.1.x, which 0.2.x refuses: remove it, and name the issuer in connector-manager.oauth.authorizationServer.openIDProvider.issuer and its client in .client.id (both default to global.identity, else muster's login), its CA in .certificateAuthority.secretKeyRef (default global.identity.ca), and the issuers the protected-resource metadata advertises in connector-manager.oauth.resourceServer.authorizationServers (default: that issuer)" -}}
{{- end -}}
{{- if $oauthOn -}}
{{- $issuer := include "agent-platform.connectorManager.issuer" . -}}
{{- if not $issuer -}}
{{- fail "components.connector-manager needs the platform's login: set global.identity.issuerUrl (or muster.muster.oauth.server.dex.issuerUrl), or connector-manager.oauth.authorizationServer.openIDProvider.issuer; with oauth.enabled the chart validates every token against that issuer" -}}
{{- end -}}
{{- $issuer = trimSuffix "/" $issuer -}}
{{- $resourceServer := dict -}}
{{- $ownResourceServer := dig "resourceServer" dict $ownOauth | default dict -}}
{{- if not $ownResourceServer.authorizationServers -}}
{{- $_ := set $resourceServer "authorizationServers" (list $issuer) -}}
{{- end -}}
{{- $ownProvider := dig "authorizationServer" "openIDProvider" dict $ownOauth | default dict -}}
{{- $isDex := eq (toString ($ownProvider.type | default ($identity.type | default "dex"))) "dex" -}}
{{- $provider := dict -}}
{{- if and $login $isDex -}}
{{- if and $login.issuerURL (not $ownProvider.issuer) (not $identity.issuerUrl) -}}
{{- $_ := set $provider "issuer" $login.issuerURL -}}
{{- end -}}
{{- if and $login.clientID (not (get ($ownProvider.client | default dict) "id")) (not $identity.clientId) -}}
{{- $_ := set $provider "client" (dict "id" $login.clientID) -}}
{{- end -}}
{{- end -}}
{{- $effectiveIdentity := dig "global" "identity" dict $cm -}}
{{- $effectiveType := $ownProvider.type | default ($effectiveIdentity.type | default "dex") -}}
{{- $mayOverrideTrust := false -}}
{{- $trustInputs := list "oauth.enabled" "oauth.authorizationServer.enabled"
      "oauth.authorizationServer.openIDProvider.type" "oauth.authorizationServer.openIDProvider.issuer"
      "oauth.authorizationServer.openIDProvider.client.id" "oauth.authorizationServer.openIDProvider.certificateAuthority.secretKeyRef"
      "oauth.resourceServer.trustedIssuers" "oauth.resourceServer.requireResourceAccessTokens"
      "global.identity.type" "global.identity.issuerUrl" "global.identity.clientId"
      "global.identity.ca.secretName" "global.identity.ca.key" "global.identity.kubernetes.audiences"
      "muster.mcpServer.auth.requiredAudiences" -}}
{{- range (dig "valuesFromRefs" list (index .Values.components "connector-manager")) -}}
{{- /* Flux resolves references later. Nonliteral data can assign additional
     keys through Helm's parser. Escaped dots are part of a key, so treat
     them like slashes here. Strip indexes before comparing each path with
     the trust inputs and their ancestors. */ -}}
{{- $path := replace "\\." "/" (.targetPath | default "") -}}
{{- $segment := "[A-Za-z0-9_/-]+([[][0-9]{1,5}[]])*" -}}
{{- if not (and (eq .literal true) (regexMatch (printf "^%s([.]%s)*$" $segment $segment) $path)) -}}
{{- $mayOverrideTrust = true -}}
{{- end -}}
{{- $path = regexReplaceAll "[[][0-9]{1,5}[]]" $path "" -}}
{{- range $input := $trustInputs -}}
{{- if or (hasPrefix (printf "%s." $input) (printf "%s." $path)) (hasPrefix (printf "%s." $path) (printf "%s." $input)) -}}
{{- $mayOverrideTrust = true -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and (not $mayOverrideTrust) (eq $effectiveType "dex") (not (hasKey $ownResourceServer "trustedIssuers")) (not $ownResourceServer.requireResourceAccessTokens) -}}
{{- /* helm-mcp-lib 0.10 requires explicit trust. Preserve the Dex ID tokens
     that its earlier OpenID Provider fallback accepts. */ -}}
{{- $effectiveProvider := mergeOverwrite (deepCopy $ownProvider) $provider -}}
{{- $trustedIssuer := $effectiveProvider.issuer | default ($effectiveIdentity.issuerUrl | default "") | trimSuffix "/" -}}
{{- $clientID := dig "client" "id" "" $effectiveProvider | default ($effectiveIdentity.clientId | default "") -}}
{{- $kubeAudiences := dig "kubernetes" "audiences" list $effectiveIdentity -}}
{{- $audienceCandidates := concat (list $clientID) $kubeAudiences -}}
{{- $audiences := $audienceCandidates | compact | uniq -}}
{{- if not $audiences -}}
{{- fail "connector-manager's derived Dex trust needs a client ID or Kubernetes audiences: set global.identity.clientId or global.identity.kubernetes.audiences" -}}
{{- end -}}
{{- /* connector-manager checks this only for an implicit issuer. Keep the
     registration's requested audiences within the trust derived here. */ -}}
{{- range (dig "muster" "mcpServer" "auth" "requiredAudiences" list $cm | default $kubeAudiences) -}}
{{- if not (has . $audienceCandidates) -}}
{{- fail (printf "connector-manager.muster.mcpServer.auth.requiredAudiences names %s, which the derived Dex issuer does not accept (it accepts %s): set connector-manager.oauth.resourceServer.trustedIssuers with every required audience" . (toJson $audiences)) -}}
{{- end -}}
{{- end -}}
{{- if $trustedIssuer -}}
{{- if not $ownResourceServer.authorizationServers -}}
{{- $_ := set $resourceServer "authorizationServers" (list $trustedIssuer) -}}
{{- end -}}
{{- /* The old library trims a trailing slash for the keys URI after
     connector-manager has normalized the token issuer. */ -}}
{{- $entry := dict "issuer" $trustedIssuer "jwksURI" (printf "%s/keys" (trimSuffix "/" $trustedIssuer)) "openIDProvider" true "audiences" $audiences
      "acceptedTypHeaders" (list "" "JWT") "allowPrivateIPJWKSHosts" (list (urlParse $trustedIssuer).hostname) -}}
{{- $ca := dig "certificateAuthority" "secretKeyRef" dict $ownProvider | default dict -}}
{{- if $ca.name -}}
{{- $key := required "connector-manager.oauth.authorizationServer.openIDProvider.certificateAuthority.secretKeyRef.key is required with its name" (dig "key" "ca.crt" $ca) -}}
{{- $_ := set $entry "certificateAuthority" (dict "secretKeyRef" (dict "name" $ca.name "key" $key)) -}}
{{- else if dig "ca" "secretName" "" $effectiveIdentity -}}
{{- $_ := set $entry "certificateAuthority" (dict "secretKeyRef" (dict "name" $effectiveIdentity.ca.secretName "key" ($effectiveIdentity.ca.key | default "ca.crt"))) -}}
{{- end -}}
{{- $_ := set $resourceServer "trustedIssuers" (list $entry) -}}
{{- end -}}
{{- end -}}
{{- $oauth := dict -}}
{{- with $resourceServer -}}{{- $_ := set $oauth "resourceServer" . -}}{{- end -}}
{{- with $provider -}}{{- $_ := set $oauth "authorizationServer" (dict "openIDProvider" .) -}}{{- end -}}
{{- with $oauth -}}{{- $_ := set $out "oauth" . -}}{{- end -}}
{{- end -}}
{{- /* An own URL may name another port or Service, so the egress is derived
with the URL only. */ -}}
{{- $networkPolicy := dict -}}
{{- if and (not (dig "credentials" "apiURL" "" $cm)) (has (include "agent-platform.connectorManager.serviceAccount" . | fromJson) (include "agent-platform.operator.credentialApiManagers" . | fromJsonArray)) -}}
{{- $_ := set $out "credentials" (dict "apiURL" (include "agent-platform.credentialApi.managerURL" .) "audience" (dig "audience" "credential-api" (index .Values "credential-api" | default dict))) -}}
{{- $credentialPeer := dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" (include "agent-platform.credentialApi.serviceAccount" . | fromJson).namespace)) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "credential-api")) -}}
{{- $_ := set $networkPolicy "credentialAPI" (dict "peers" (list $credentialPeer) "port" (include "agent-platform.credentialApi.managerPort" . | int)) -}}
{{- end -}}
{{- /* namespaces.flux, checked with muster off too: an own value then reaches
the release unchanged, and nothing is derived without muster. */ -}}
{{- $musterOn := include "agent-platform.componentEnabled" (dict "root" . "name" "muster") -}}
{{- $flux := "" -}}
{{- $fluxNs := dig "fluxNamespace" "" (.Values.agentPlatformOrganizations | default dict) | default "" | toString -}}
{{- if and $musterOn (include "agent-platform.organizations.on" .) $fluxNs (not (include "agent-platform.targetSecretName" .)) (include "agent-platform.connectorManager.takesFluxNamespace" .) -}}
{{- $flux = $fluxNs -}}
{{- end -}}
{{- $ownFlux := "" -}}
{{- $ownFluxRaw := dig "namespaces" "flux" nil $cm -}}
{{- if not (kindIs "invalid" $ownFluxRaw) -}}{{- $ownFlux = toString $ownFluxRaw -}}{{- end -}}
{{- if and $ownFlux (ne $ownFlux $flux) -}}
{{- fail (printf "connector-manager.namespaces.flux (%s) differs from the Flux namespace the chart derives (%q: agentPlatformOrganizations.fluxNamespace while muster and the organizations are on, without a remote target and with a connector-manager range whose floor is %s or later, its prerelease included, else none): leave connector-manager.namespaces.flux unset" $ownFlux $flux (include "agent-platform.connectorManager.fluxNamespaceFloor" .)) -}}
{{- end -}}
{{- if not $musterOn -}}
{{- $_ := set $out "muster" (dict "mcpServer" (dict "enabled" false)) -}}
{{- else -}}
{{- $m := dig "muster" dict (.Values.muster | default dict) | default dict -}}
{{- $musterNs := include "agent-platform.muster.namespace" . -}}
{{- $served := toString ($m.namespace | default $musterNs) -}}
{{- $ownNs := dig "namespaces" dict $cm | default dict -}}
{{- if and $ownNs.default (ne (toString $ownNs.default) $served) -}}
{{- fail (printf "connector-manager.namespaces.default (%s) differs from muster's namespace (%s), where its MCPServer and muster's connectors are: leave connector-manager.namespaces.default unset" $ownNs.default $served) -}}
{{- end -}}
{{- $namespaces := dict "default" $served -}}
{{- $selector := include "agent-platform.connectorManager.namespaceSelector" . | fromJson -}}
{{- $ownSelector := dig "selector" nil $ownNs -}}
{{- if and (not (kindIs "invalid" $ownSelector)) (ne (toJson $ownSelector) (toJson (get $selector "selector"))) -}}
{{- fail (printf "connector-manager.namespaces.selector (%s) differs from the mcpServerNamespaceSelector the chart takes from muster's for it (%s; with the organizations the organization selector, also when muster serves public-agents beside it): connector-manager writes organizations' connectors in exactly those namespaces; leave connector-manager.namespaces.selector unset" (toJson $ownSelector) (toJson (get $selector "selector"))) -}}
{{- end -}}
{{- if hasKey $selector "selector" -}}{{- $_ := set $namespaces "selector" $selector.selector -}}{{- end -}}
{{- $public := "" -}}
{{- if and (include "agent-platform.changeOver" .) (include "agent-platform.muster.servesPlatformPublic" .) -}}
{{- $public = include "agent-platform.platformPublicNamespace" . -}}
{{- $_ := set $namespaces "public" $public -}}
{{- end -}}
{{- $ownPublic := "" -}}
{{- if not (kindIs "invalid" $ownNs.public) -}}{{- $ownPublic = toString $ownNs.public -}}{{- end -}}
{{- if and $ownPublic (ne $ownPublic $public) -}}
{{- fail (printf "connector-manager.namespaces.public (%s) differs from the place the chart derives for new Public connectors (%q: public-agents while platformPublicNamespace.changeOver is on and muster serves public-agents, else none, and they stay in muster's namespace): leave connector-manager.namespaces.public unset" $ownPublic $public) -}}
{{- end -}}
{{- with $flux -}}{{- $_ := set $namespaces "flux" . -}}{{- end -}}
{{- $_ := set $out "namespaces" $namespaces -}}
{{- $client := dig "oauth" "mcpClient" dict $m | default dict -}}
{{- $ownMuster := dig "muster" dict $cm | default dict -}}
{{- $muster := dict -}}
{{- if and $client.enabled $client.publicUrl -}}
{{- if not $ownMuster.url -}}{{- $_ := set $muster "url" (toString $client.publicUrl) -}}{{- end -}}
{{- if not $ownMuster.oauthCallbackPath -}}{{- $_ := set $muster "oauthCallbackPath" (toString ($client.callbackPath | default "/oauth/proxy/callback")) -}}{{- end -}}
{{- end -}}
{{- with $muster -}}{{- $_ := set $out "muster" . -}}{{- end -}}
{{- if not (hasKey (dig "networkPolicy" dict $cm | default dict) "musterPeers") -}}
{{- $peer := dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" $musterNs)) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "muster")) -}}
{{- $_ := set $networkPolicy "musterPeers" (list $peer) -}}
{{- end -}}
{{- $broker := dig "oauth" "server" "tokenExchangeBroker" dict $m | default dict -}}
{{- $brokerClient := index ($broker.brokerClients | default dict) "connector-manager" -}}
{{- if and $oauthOn (kindIs "map" $brokerClient) -}}
{{- $key := "muster.muster.oauth.server.tokenExchangeBroker" -}}
{{- $ownX := dig "github" "tokenExchange" dict $cm | default dict -}}
{{- $x := dict -}}
{{- if not $ownX.tokenEndpoint -}}
{{- $base := dig "oauth" "server" "baseUrl" "" $m | toString | trimSuffix "/" -}}
{{- if not $base -}}
{{- fail (printf "%s.brokerClients names connector-manager, but muster.muster.oauth.server.baseUrl is empty: commit mode exchanges at <baseUrl>/oauth/token; set it, or connector-manager.github.tokenExchange.tokenEndpoint" $key) -}}
{{- end -}}
{{- $_ := set $x "tokenEndpoint" (printf "%s/oauth/token" $base) -}}
{{- end -}}
{{- if not $ownX.audience -}}
{{- $audiences := index ($broker.clientAudiences | default dict) "connector-manager" | default list -}}
{{- if ne (len $audiences) 1 -}}
{{- fail (printf "%s.clientAudiences.connector-manager names %d targets (%v), and commit mode exchanges for one provider App: name it in connector-manager.github.tokenExchange.audience" $key (len $audiences) $audiences) -}}
{{- end -}}
{{- $_ := set $x "audience" (toString (first $audiences)) -}}
{{- end -}}
{{- if not $ownX.clientID -}}{{- $_ := set $x "clientID" "connector-manager" -}}{{- end -}}
{{- if not $ownX.existingSecret -}}
{{- $ref := $brokerClient.clientCredentialsSecretRef | default dict -}}
{{- if not $ref.name -}}
{{- fail (printf "%s.brokerClients.connector-manager names no clientCredentialsSecretRef.name: set it, or connector-manager.github.tokenExchange.existingSecret" $key) -}}
{{- end -}}
{{- if and $ref.clientSecretKey (ne (toString $ref.clientSecretKey) "client-secret") -}}
{{- fail (printf "%s.brokerClients.connector-manager.clientCredentialsSecretRef.clientSecretKey is %s, and connector-manager reads client-secret: set connector-manager.github.tokenExchange.existingSecret to a Secret with that key" $key $ref.clientSecretKey) -}}
{{- end -}}
{{- $secretNs := toString ($ref.namespace | default $served) -}}
{{- $cmNs := include "agent-platform.componentNamespace" (dict "root" . "name" "connector-manager") -}}
{{- if ne $cmNs $secretNs -}}
{{- fail (printf "%s.brokerClients.connector-manager names the Secret %s in %s, but connector-manager runs in %s and reads its Secret there: set connector-manager.github.tokenExchange.existingSecret to a copy there" $key $ref.name $secretNs $cmNs) -}}
{{- end -}}
{{- $_ := set $x "existingSecret" (toString $ref.name) -}}
{{- end -}}
{{- with $x -}}{{- $_ := set $out "github" (dict "tokenExchange" .) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- with $networkPolicy -}}{{- $_ := set $out "networkPolicy" . -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The connector-manager's MCP backend entry for the connectivity release
(networkPolicy.mcpBackends.connector-manager), while the component is on: its
pods (app.kubernetes.io/name: connector-manager) in its release's namespace on
its MCP port (service.mcpPort, 8081), which opens muster's egress there.
ingressPolicy false: the chart's own NetworkPolicy admits its musterPeers
alone on the MCP port, and the connectivity chart's ingress policy would admit
every pod of the namespace on every port, the REST port (service.port)
included; the connectivity chart then admits the kubelet's probes alone
(Cilium), so musterPeers stays the only gate. With the chart's NetworkPolicy
off (networkPolicy.enabled false) the entry names muster's pods in muster's
namespace (agent-platform.muster.namespace) in additionalPeers: on Cilium the
connectivity chart's policy then fences the pods to muster on the MCP port and
the probes, on the Kubernetes flavour nothing does. While the
chart's own NetworkPolicy selects the pods (networkPolicy.enabled, its
default) the entry opens their egress on Cilium too, where that policy's
ipBlock rules match no in-cluster endpoint: the Kubernetes API
(kubernetesAPI), and with OAuth on the login (identityProvider, the issuer
agent-platform.connectorManager.issuer: its hosts by name and the in-cluster
peers of networkPolicy.identityProvider.inClusterPeers, the Gateway muster's
route attaches to by default, which also serves muster's token broker). No
metrics: the chart serves none. Emits JSON, {} while the component is off.
Usage: include "agent-platform.connectorManager.mcpBackend" . | fromJson
*/}}
{{- define "agent-platform.connectorManager.mcpBackend" -}}
{{- $out := dict -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "connector-manager") -}}
{{- $cm := index .Values "connector-manager" | default dict -}}
{{- $ns := include "agent-platform.componentNamespace" (dict "root" . "name" "connector-manager") -}}
{{- $out = dict "namespace" $ns "ports" (list (int (dig "service" "mcpPort" 8081 $cm))) "podSelector" (dict "app.kubernetes.io/name" "connector-manager") "ingressPolicy" false -}}
{{- if dig "networkPolicy" "enabled" true $cm -}}
{{- $_ := set $out "kubernetesAPI" true -}}
{{- with include "agent-platform.connectorManager.issuer" . -}}
{{- $_ := set $out "identityProvider" (dict "provider" "dex" "issuerUrl" .) -}}
{{- end -}}
{{- else -}}
{{- $_ := set $out "additionalPeers" (list (dict "namespace" (include "agent-platform.muster.namespace" .) "matchLabels" (dict "app.kubernetes.io/name" "muster"))) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
Where the toolchain-manager posts its outdated notices: klaus-gateway's
team-review endpoint, while the
component and klaus-gateway are on, klausGateway.reviews.enabled is true and
the floor of components.toolchain-manager.versionRange is at or above
agent-platform.toolchainManager.reviewsFloor. url is the gateway's Service
(klausGateway.fullnameOverride, its namespace, klausGateway.server.port,
default 8080), audience its reviews.audience (default klaus-gateway) and
caller the manager's ServiceAccount as the gateway's TokenReview names it
(system:serviceaccount:<its namespace>:toolchain-manager). Emits JSON, {}
otherwise.
Usage: include "agent-platform.toolchainManager.reviews" . | fromJson
*/}}
{{- define "agent-platform.toolchainManager.reviews" -}}
{{- $out := dict -}}
{{- $kg := .Values.klausGateway | default dict -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "toolchain-manager")) (include "agent-platform.componentEnabled" (dict "root" . "name" "klaus-gateway")) (eq (toString (dig "reviews" "enabled" false $kg)) "true") -}}
{{- $tmFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "toolchain-manager" "versionRange" "" .Values.components) | default "0.0.0") "" -}}
{{- if ge ((semver $tmFloor).Compare (semver (include "agent-platform.toolchainManager.reviewsFloor" .))) 0 -}}
{{- $url := printf "http://%s.%s.svc.cluster.local:%v" (include "agent-platform.klausGateway.name" .) (include "agent-platform.klausGateway.namespace" .) (dig "server" "port" 8080 $kg) -}}
{{- $tmNs := dig "toolchain-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $out = dict "url" $url "audience" (toString (dig "reviews" "audience" "klaus-gateway" $kg)) "caller" (printf "system:serviceaccount:%s:toolchain-manager" $tmNs) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
muster's provider Apps of the workspace provider instances, GitHub and GitLab
side by side, while workspaces are on with provider instances and
oauth.enabled: the person grants each instance's App once in muster, muster
attaches the token of every App they granted to the workspace-manager's calls
(X-Muster-Grant-<instance>) and releases it to a Session's git and API egress
under the instance's name. names are the instances the registration receives
the grants of: workspace-manager.muster.mcpServer.auth.providerApps, else,
without an own pin (auth.provider), every instance with person sign-in (a
values.oauth.clientSecret with key client-secret, muster's default key) —
derived true. Named Apps, own or derived, replace the pin
(agent-platform.workspaceManager.musterPin): the bearer stays the person's
Dex ID token, and no provider token reaches the manager as one. apps is the
list muster keeps (muster.muster.providerApps): every own App, then one per
named instance the own list lacks — kind github: issuer <url>/apps/<app.id>
(the pin's form; the only github instance keeps the pin's own
auth.authorizationServer.issuer and clientCredentialsSecretRef.name, so its
grants stay filed where they are), GitHub's endpoints on <url> (default
https://github.com) and, on github.com, the iss GitHub names in its answer
(https://github.com/login/oauth); kind gitlab: issuer <url> (default
https://gitlab.com), GitLab's endpoints on it (/oauth/authorize, /oauth/token,
revocationEndpoint /oauth/revoke),
values.oauth.scopes (default api read_user read_repository write_repository,
the API and git as the person) and gitUser oauth2; each with the instance's
client Secret in the workspace-manager's namespace. unresolved names the
instances neither own nor derived (agent-platform.validateWorkspaceAuth fails
on them). Emits JSON {names, apps, derived, unresolved}, or {}.
Usage: include "agent-platform.workspaceManager.providerApps" . | fromJson
*/}}
{{- define "agent-platform.workspaceManager.providerApps" -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $out := dict -}}
{{- if and (.Values.workspaces | default dict).enabled $wm.providers (dig "oauth" "enabled" false $wm) -}}
{{- $auth := dig "muster" "mcpServer" "auth" dict $wm | default dict -}}
{{- /* The instance a pin would take (the only one of kind github) keeps the
pin's own issuer and client Secret, so its grants stay filed where they are. */ -}}
{{- $github := list -}}
{{- range $wm.providers -}}{{- if eq (toString .kind) "github" -}}{{- $github = append $github (toString .name) -}}{{- end -}}{{- end -}}
{{- $pinned := ternary (first $github) "" (eq (len $github) 1) -}}
{{- $ownIssuer := toString (dig "authorizationServer" "issuer" "" $auth) -}}
{{- $ownSecret := toString (dig "authorizationServer" "clientCredentialsSecretRef" "name" "" $auth) -}}
{{- $clients := dict -}}
{{- range $wm.providers -}}
{{- $oauth := (.values | default dict).oauth -}}
{{- $client := dict -}}
{{- if kindIs "map" $oauth -}}{{- $client = $oauth.clientSecret | default dict -}}{{- end -}}
{{- if and $pinned $ownSecret (eq (toString .name) $pinned) -}}
{{- $_ := set $clients $pinned $ownSecret -}}
{{- else if and (kindIs "map" $client) $client.name (eq (toString ($client.key | default "")) "client-secret") -}}
{{- $_ := set $clients (toString .name) (toString $client.name) -}}
{{- end -}}
{{- end -}}
{{- $names := list -}}
{{- range ($auth.providerApps | default list) -}}{{- $names = append $names (toString .) -}}{{- end -}}
{{- $derived := false -}}
{{- if and (not $names) (not $auth.provider) $clients -}}
{{- range $wm.providers -}}{{- if hasKey $clients (toString .name) -}}{{- $names = append $names (toString .name) -}}{{- end -}}{{- end -}}
{{- $derived = true -}}
{{- end -}}
{{- if $names -}}
{{- $ns := dig "workspace-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $apps := list -}}
{{- $own := list -}}
{{- range (dig "muster" "providerApps" list (.Values.muster | default dict)) -}}
{{- $apps = append $apps . -}}{{- $own = append $own (toString .name) -}}
{{- end -}}
{{- $unresolved := list -}}
{{- range $name := $names -}}
{{- if not (has $name $own) -}}
{{- $app := dict -}}
{{- range $wm.providers -}}
{{- if and (eq (toString .name) $name) (hasKey $clients $name) -}}
{{- $v := .values | default dict -}}
{{- $ref := dict "name" (get $clients $name) "namespace" $ns -}}
{{- $scopes := toString (dig "oauth" "scopes" "" $v) -}}
{{- if eq (toString .kind) "github" -}}
{{- $url := trimSuffix "/" (toString ($v.url | default "https://github.com")) -}}
{{- $issuer := "" -}}
{{- if eq $name $pinned -}}{{- $issuer = $ownIssuer -}}{{- end -}}
{{- with toString (dig "app" "id" "" $v) -}}{{- $issuer = $issuer | default (printf "%s/apps/%s" $url .) -}}{{- end -}}
{{- with $issuer -}}
{{- $app = dict "name" $name "issuer" . "authorizationEndpoint" (printf "%s/login/oauth/authorize" $url) "tokenEndpoint" (printf "%s/login/oauth/access_token" $url) "clientCredentialsSecretRef" $ref -}}
{{- if eq $url "https://github.com" -}}{{- $_ := set $app "expectedIssuer" "https://github.com/login/oauth" -}}{{- end -}}
{{- if $scopes -}}{{- $_ := set $app "scopes" $scopes -}}{{- end -}}
{{- end -}}
{{- else if eq (toString .kind) "gitlab" -}}
{{- $url := trimSuffix "/" (toString ($v.url | default "https://gitlab.com")) -}}
{{- $app = dict "name" $name "issuer" $url "authorizationEndpoint" (printf "%s/oauth/authorize" $url) "tokenEndpoint" (printf "%s/oauth/token" $url) "revocationEndpoint" (printf "%s/oauth/revoke" $url) "clientCredentialsSecretRef" $ref "scopes" ($scopes | default "api read_user read_repository write_repository") "gitUser" "oauth2" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $app -}}{{- $apps = append $apps $app -}}{{- else -}}{{- $unresolved = append $unresolved $name -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- $out = dict "names" $names "apps" $apps "derived" $derived "unresolved" $unresolved -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
muster's credential provider while Substrate and muster's OAuth server are on:
muster answers agent-manager's session bindings and, with workspaces on, the
egress gateway's credential fetches for a workspace Session's provider hosts
(ate-secret://muster.giantswarm.io/<provider instance>/<git|api>). Without
workspaces it releases nothing and serves the actor bearer alone, so every
Session agent-manager starts calls muster with its Actor's JWT, never with the
person's forwarded token; without the actor bearer there is nothing to serve
and it emits {}. muster serves FetchSecret on Substrate's
pod certificates, which only a cluster running Substrate issues, and answers
the gateway's pod identity alone
(spiffe://cluster.local/ns/<substrate targetNamespace>/sa/atenet-egress).
releasable, the provider instances whose grants muster releases, is the
instance muster's registration of the workspace-manager is pinned to under its
App's issuer, own or derived (agent-platform.workspaceManager.musterPin), and
every provider App muster keeps under its issuer, with gitUsers the git user
of each App that names one (agent-platform.workspaceManager.providerApps):
the same instance names the Session's credential URIs and agent-manager's
binding carry. actorBearer: muster serves a Session's own MCP calls as the person the
Session's actor is bound to, verifying the actor JWT Substrate's egress gateway
injects against the issuer ate-api-server signs it as and ate-idp-server serves
(the Substrate line from 1.13.0; substrate.ateApi.actorJWTIssuer, else the idp
Service of the release `substrate`, https://idp.<substrate namespace>.svc), for
muster's own audience (its oauth.server.baseUrl, the muster chart's default);
only a binding that lists the reserved provider `muster` is served.
muster.credentialProvider's own keys stand. muster refuses a credential
provider that releases nothing, so with workspaces on an empty releasable
fails the render (agent-platform.validateWorkspaceAuth). Emits JSON, {} with
Substrate, muster or muster's OAuth server off, and without workspaces when
the actor bearer is off.
Usage: include "agent-platform.muster.credentialProvider" . | fromJson
*/}}
{{- define "agent-platform.muster.credentialProvider" -}}
{{- $provider := dict -}}
{{- $muster := dig "muster" dict (.Values.muster | default dict) | default dict -}}
{{- $workspaces := (.Values.workspaces | default dict).enabled | default false -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "substrate")) (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) (or $workspaces (dig "oauth" "server" "enabled" false $muster)) -}}
{{- $substrateNs := dig "substrate" "targetNamespace" "ate-system" (.Values.components | default dict) -}}
{{- $own := dig "muster" "credentialProvider" dict (.Values.muster | default dict) | default dict -}}
{{- $issuer := dig "ateApi" "actorJWTIssuer" "" (.Values.substrate | default dict) | default (printf "https://idp.%s.svc" $substrateNs) -}}
{{- $provider = dict "enabled" true "gatewayIdentity" (printf "spiffe://cluster.local/ns/%s/sa/atenet-egress" $substrateNs) "actorBearer" (dict "enabled" true "issuer" $issuer) -}}
{{- if $workspaces -}}
{{- $releasable := dict -}}
{{- $gitUsers := dict -}}
{{- $pin := include "agent-platform.workspaceManager.musterPin" . | fromJson -}}
{{- if and $pin.provider $pin.issuer -}}
{{- $_ := set $releasable $pin.provider $pin.issuer -}}
{{- end -}}
{{- range $app := (include "agent-platform.workspaceManager.providerApps" . | fromJson).apps -}}
{{- $_ := set $releasable (toString $app.name) (trimSuffix "/" (toString $app.issuer)) -}}
{{- with $app.gitUser -}}{{- $_ := set $gitUsers (toString $app.name) (toString .) -}}{{- end -}}
{{- end -}}
{{- if $releasable -}}{{- $_ := set $provider "releasable" $releasable -}}{{- end -}}
{{- if $gitUsers -}}{{- $_ := set $provider "gitUsers" $gitUsers -}}{{- end -}}
{{- end -}}
{{- $provider = mergeOverwrite $provider $own -}}
{{- /* mergeOverwrite never lets a false win: an own actorBearer.enabled: false turns it off. */ -}}
{{- $ownBearer := $own.actorBearer | default dict -}}
{{- if and (kindIs "map" $ownBearer) (hasKey $ownBearer "enabled") -}}
{{- $_ := set $provider.actorBearer "enabled" $ownBearer.enabled -}}
{{- end -}}
{{- if not (or $workspaces $provider.releasable $provider.actorBearer.enabled) -}}
{{- $provider = dict -}}
{{- end -}}
{{- end -}}
{{- $provider | toJson -}}
{{- end -}}


{{/*
A person's own ChatGPT login (giantswarm/giantswarm#38687): codex turns of a
keyless OpenAI ModelConfig whose baseUrl is the ChatGPT Codex backend,
https://chatgpt.com/backend-api/codex, run on the ChatGPT subscription the
Session's person connected in muster. Wherever the platform carries the login,
this chart derives:
- muster's provider App `chatgpt` (muster.providerApps, flow
  chatgptDeviceCode: OpenAI's device-code sign-in, the Codex CLI's public
  client), which keeps each person's login as their grant, refreshes it as its
  only refresher and releases its access token to the egress gateway for a
  Session bound to that person;
- the EgressPolicy `chatgpt` in the kagent namespace (agent-platform.egressPolicies,
  rendered by the connectivity release's kagent/egresspolicies.yaml): https://chatgpt.com
  with the Authorization header served by muster's credential provider
  (credentialProvider muster's authority, path chatgpt/api) under
  /backend-api/codex/ only, which an Agent on the model names in its
  egressPolicyRefs.
An own muster App named chatgpt stands in place of the derived one.
The platform carries the login when all of these hold, and the chart derives
nothing otherwise:
- kagent and muster are on;
- muster's credential provider is on (agent-platform.muster.credentialProvider),
  which the egress gateway resolves the login through;
- muster keeps tokens encrypted (muster.muster.oauth.server.encryptionKey): a
  person's ChatGPT login is never stored unencrypted;
- muster's OAuth client role is on (muster.muster.oauth.mcpClient.enabled),
  which the muster chart needs for any provider App;
- components.muster.versionRange admits no release before
  agent-platform.muster.chatgptAppFloor (the device-code App).
Emits JSON {app, egress: {authority, origin, pathPrefix, path}}, or {}.
Usage: include "agent-platform.chatgpt.personalLogin" . | fromJson
*/}}
{{- define "agent-platform.chatgpt.personalLogin" -}}
{{- $on := and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- if $on -}}
{{- $on = (include "agent-platform.muster.credentialProvider" . | fromJson).enabled -}}
{{- end -}}
{{- $muster := dig "muster" dict (.Values.muster | default dict) | default dict -}}
{{- $on = and $on (dig "oauth" "server" "encryptionKey" false $muster) (dig "oauth" "mcpClient" "enabled" false $muster) -}}
{{- if $on -}}
{{- $have := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "muster" "versionRange" "" $.Values.components) | default "0.0.0") "" -}}
{{- if lt ((semver $have).Compare (semver (include "agent-platform.muster.chatgptAppFloor" $))) 0 -}}{{- $on = false -}}{{- end -}}
{{- end -}}
{{- if $on -}}
{{- $authority := dig "muster" "credentialProvider" "authority" "muster.giantswarm.io" (.Values.muster | default dict) -}}
{{- $egress := dict "authority" $authority "origin" "https://chatgpt.com" "pathPrefix" "/backend-api/codex/" "path" "chatgpt/api" -}}
{{- dict "app" (dict "name" "chatgpt" "flow" "chatgptDeviceCode") "egress" $egress | toJson -}}
{{- else -}}
{}
{{- end -}}
{{- end -}}

{{/*
Fails the render unless a map of kagent objects keyed by object name (models,
egressPolicies) has a valid object name for every key and an object of literal
values for every value.
Usage: include "agent-platform.validateObjectMap" (dict "key" "models" "kind" "ModelConfig" "map" .Values.models)
*/}}
{{- define "agent-platform.validateObjectMap" -}}
{{- range $name, $spec := .map -}}
{{- if or (gt (len $name) 253) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" $name)) -}}
{{- fail (printf "%s key %q must be a valid %s name" $.key $name $.kind) -}}
{{- end -}}
{{- if not (kindIs "map" $spec) -}}
{{- fail (printf "%s.%s must be an object" $.key $name) -}}
{{- end -}}
{{- if contains "{{" (toJson $spec) -}}
{{- fail (printf "%s.%s must contain literal values" $.key $name) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
One EgressPolicy per workspace provider instance whose grants muster's
credential provider releases (agent-platform.muster.credentialProvider
releasable: the pinned instance and every provider App), named after the
instance, while kagent is on. Its destinations are the hosts
workspace-manager's Hosts() lists for the instance's kind, each origin
<scheme>://<host> of the instance's url and apiURL with workspace-manager's
defaults, and the Authorization header served by muster's credential provider
(credentialProvider muster's authority) as the person:
- the git host: Basic, path <instance>/git (muster answers the base64 of
  <git user>:<token>);
- an API host of its own: Bearer, path <instance>/api;
- an API under the git host's path: an override of the git host's
  destination under the API's directory (/api/ of /api/v4), Bearer,
  <instance>/api.
Kind github: url default https://github.com; apiURL default
https://api.github.com on github.com, else <url>/api/v3. github.com adds
https://uploads.github.com (Bearer). A GitHub Enterprise Server whose API lies
under the git host takes the git host's Basic credential for both, so its
policy has one destination. Kind gitlab: url default https://gitlab.com, apiURL
default <url>/api/v4; GitLab takes its token on the API as Bearer only.
tests/fixtures/workspace-manager-hosts.yaml pins this to workspace-manager's
internal/provider/github/github.go and internal/provider/gitlab/gitlab.go.
An instance of another kind, or one that is no provider instance, has none.
Emits JSON {<instance>: <spec>}.
Usage: include "agent-platform.workspaceManager.egressPolicies" . | fromJson
*/}}
{{- define "agent-platform.workspaceManager.egressPolicies" -}}
{{- $out := dict -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "kagent") -}}
{{- $releasable := (include "agent-platform.muster.credentialProvider" . | fromJson).releasable | default dict -}}
{{- $authority := dig "muster" "credentialProvider" "authority" "muster.giantswarm.io" (.Values.muster | default dict) -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- range $instance := ($wm.providers | default list) -}}
{{- $name := toString $instance.name -}}
{{- $kind := toString $instance.kind -}}
{{- if and (hasKey $releasable $name) (has $kind (list "github" "gitlab")) -}}
{{- $v := $instance.values | default dict -}}
{{- $auth := dict -}}
{{- range $use, $scheme := dict "git" "Basic " "api" "Bearer " -}}
{{- $_ := set $auth $use (dict "header" "Authorization" "prefix" $scheme "credentialProvider" (dict "name" $authority "path" (printf "%s/%s" $name $use))) -}}
{{- end -}}
{{- $webURL := trimSuffix "/" (toString ($v.url | default (printf "https://%s.com" $kind))) -}}
{{- $web := urlParse $webURL -}}
{{- $apiURL := trimSuffix "/" (toString ($v.apiURL | default "")) -}}
{{- if not $apiURL -}}
{{- if eq $kind "gitlab" -}}{{- $apiURL = printf "%s/api/v4" $webURL -}}
{{- else if eq $web.host "github.com" -}}{{- $apiURL = "https://api.github.com" -}}
{{- else -}}{{- $apiURL = printf "%s/api/v3" $webURL -}}{{- end -}}
{{- end -}}
{{- $api := urlParse $apiURL -}}
{{- $git := dict "origin" (lower (printf "%s://%s" $web.scheme $web.host)) "authentication" $auth.git -}}
{{- $destinations := list $git -}}
{{- if ne $api.host $web.host -}}
{{- $destinations = append $destinations (dict "origin" (lower (printf "%s://%s" $api.scheme $api.host)) "authentication" $auth.api) -}}
{{- else if eq $kind "gitlab" -}}
{{- $prefix := printf "%s/" (trimSuffix "/" (dir (clean (printf "/%s" $api.path)))) -}}
{{- $_ := set $git "overrides" (list (dict "match" (dict "path" (dict "prefix" $prefix)) "authentication" $auth.api)) -}}
{{- end -}}
{{- if and (eq $kind "github") (eq $web.scheme "https") (eq $web.host "github.com") (eq $api.scheme "https") (eq $api.host "api.github.com") -}}
{{- $destinations = append $destinations (dict "origin" "https://uploads.github.com" "authentication" $auth.api) -}}
{{- end -}}
{{- $_ := set $out $name (dict "destinations" $destinations) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The platform's EgressPolicies, keyed by name, each value kagent's EgressPolicy
spec: the derived ones under the installation's egressPolicies, where an entry
replaces the derived one of its name and false removes it. Derived: chatgpt,
https://chatgpt.com with the Authorization header served by muster's credential
provider under the Codex backend's path (agent-platform.chatgpt.personalLogin),
and one per workspace provider instance with sign-in, named after it, the
forge's hosts as the person (agent-platform.workspaceManager.egressPolicies);
an instance named chatgpt beside the ChatGPT login fails the render.
Emits JSON {<name>: <spec>}.
Usage: include "agent-platform.egressPolicies" . | fromJson
*/}}
{{- define "agent-platform.egressPolicies" -}}
{{- $policies := dict -}}
{{- with (include "agent-platform.chatgpt.personalLogin" . | fromJson).egress -}}
{{- $codex := dict "match" (dict "path" (dict "prefix" .pathPrefix)) "authentication" (dict "header" "Authorization" "prefix" "Bearer " "credentialProvider" (dict "name" .authority "path" .path)) -}}
{{- $_ := set $policies "chatgpt" (dict "destinations" (list (dict "origin" .origin "overrides" (list $codex)))) -}}
{{- end -}}
{{- range $name, $spec := (include "agent-platform.workspaceManager.egressPolicies" . | fromJson) -}}
{{- if hasKey $policies $name -}}
{{- fail (printf "workspace-manager.providers instance %s has the name of the derived EgressPolicy %s: rename the instance" $name $name) -}}
{{- end -}}
{{- $_ := set $policies $name $spec -}}
{{- end -}}
{{- $own := dict -}}
{{- range $name, $spec := (.Values.egressPolicies | default dict) -}}
{{- if kindIs "bool" $spec -}}
{{- if $spec -}}
{{- fail (printf "egressPolicies.%s is true, which is no EgressPolicy spec: set its spec, or false to remove the derived policy" $name) -}}
{{- end -}}
{{- $_ := unset $policies $name -}}
{{- else -}}
{{- $_ := set $own $name $spec -}}
{{- end -}}
{{- end -}}
{{- include "agent-platform.validateObjectMap" (dict "key" "egressPolicies" "kind" "EgressPolicy" "map" $own) -}}
{{- range $name, $spec := $own -}}
{{- $_ := set $policies $name $spec -}}
{{- end -}}
{{- toJson $policies -}}
{{- end -}}

{{/*
The first muster release with the ChatGPT provider App that files the
person's grant (giantswarm/muster#1639, giantswarm/muster#1653). One line, no
comment inside the define.
*/}}
{{- define "agent-platform.muster.chatgptAppFloor" -}}5.52.5{{- end -}}
{{/*
The guards of the workspace-manager's provider authorization, while workspaces
are on, here where a failure is seen instead of inside the component release:
- with provider instances and oauth.enabled: the floor of
  components.workspace-manager.versionRange at
  agent-platform.workspaceManager.musterGrantFloor; muster's pin
  (agent-platform.workspaceManager.musterPin) names a provider instance of
  workspace-manager.providers and a Secret with the App's OAuth client, and
  muster.mcpServer.auth.authorizationServer.issuer is set or derived — without the pin no
  person has a provider token and every workspace is refused;
- with provider Apps (agent-platform.workspaceManager.providerApps): each
  named instance is one of workspace-manager.providers and has an App, own or
  derived; the floors of components.workspace-manager.versionRange and
  components.muster.versionRange at
  agent-platform.workspaceManager.providerAppsFloor and
  agent-platform.muster.providerAppsFloor; muster's OAuth client role on
  (muster.muster.oauth.mcpClient.enabled), which the muster chart needs for
  them. Derived Apps replace the pin, whose guards then do not apply;
- with Substrate on: muster's credential provider
  (agent-platform.muster.credentialProvider) releases an instance, pinned or
  own — muster refuses it with an empty releasable;
- workspace-manager.grant.signingKey, when set, only with providers and
  oauth.enabled (the manager refuses to start with a key without them), and
  the reference the manager gets names a Secret and a data key.
Emits nothing; fails naming the key and the fix.
*/}}
{{- define "agent-platform.validateWorkspaceAuth" -}}
{{- if (.Values.workspaces | default dict).enabled -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- if and $wm.providers (dig "oauth" "enabled" false $wm) -}}
{{- $range := dig "workspace-manager" "versionRange" "" .Values.components -}}
{{- $wmFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" $range | default "0.0.0") "" -}}
{{- $floor := include "agent-platform.workspaceManager.musterGrantFloor" . -}}
{{- if lt ((semver $wmFloor).Compare (semver $floor)) 0 -}}
{{- fail (printf "components.workspace-manager.versionRange (%s) admits releases before %s, whose manager keeps each person's provider sign-in in a store of its own that this chart no longer feeds: the person's provider token is muster's grant of the provider instance's App from %s on — raise the floor to %s" $range $floor $floor $floor) -}}
{{- end -}}
{{- $pin := include "agent-platform.workspaceManager.musterPin" . | fromJson -}}
{{- $names := list -}}
{{- range $wm.providers -}}{{- $names = append $names (toString .name) -}}{{- end -}}
{{- $apps := include "agent-platform.workspaceManager.providerApps" . | fromJson -}}
{{- if $apps.names -}}
{{- range $apps.names -}}
{{- if not (has . $names) -}}
{{- fail (printf "workspace-manager.muster.mcpServer.auth.providerApps names %q, no provider instance of workspace-manager.providers (%s)" . (join ", " $names)) -}}
{{- end -}}
{{- end -}}
{{- range $apps.unresolved -}}
{{- fail (printf "muster keeps no App of provider instance %s: muster.muster.providerApps has no entry named %s, and the instance has no values.oauth.clientSecret with key client-secret (the Secret with the App's OAuth client under client-id and client-secret, which muster reads) or, of kind github, no values.app.id (its App's issuer) to derive one from — set them, or add the App to muster.muster.providerApps" . .) -}}
{{- end -}}
{{- $appsFloor := include "agent-platform.workspaceManager.providerAppsFloor" . -}}
{{- if lt ((semver $wmFloor).Compare (semver $appsFloor)) 0 -}}
{{- fail (printf "components.workspace-manager.versionRange (%s) admits releases before %s, which take no person's token per provider instance from muster's provider Apps (%s): raise the floor to %s" $range $appsFloor (join ", " $apps.names) $appsFloor) -}}
{{- end -}}
{{- $musterRange := dig "muster" "versionRange" "" .Values.components -}}
{{- $musterFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" $musterRange | default "0.0.0") "" -}}
{{- $musterAppsFloor := include "agent-platform.muster.providerAppsFloor" . -}}
{{- if lt ((semver $musterFloor).Compare (semver $musterAppsFloor)) 0 -}}
{{- fail (printf "components.muster.versionRange (%s) admits releases before %s, which keep no provider Apps (muster.providerApps) for the workspace provider instances (%s): raise the floor to %s" $musterRange $musterAppsFloor (join ", " $apps.names) $musterAppsFloor) -}}
{{- end -}}
{{- if not (dig "muster" "oauth" "mcpClient" "enabled" false (.Values.muster | default dict)) -}}
{{- fail (printf "muster keeps the provider Apps of the workspace provider instances (%s), whose sign-in is muster's OAuth client role, but muster.muster.oauth.mcpClient.enabled is off: the muster chart refuses its provider Apps without it — set it (with muster.muster.oauth.mcpClient.publicUrl, muster's public URL)" (join ", " $apps.names)) -}}
{{- end -}}
{{- end -}}
{{- if not $apps.names -}}
{{- if not $pin.provider -}}
{{- fail (printf "workspace-manager.muster.mcpServer.auth.provider is empty and the provider instances (%s) have not exactly one of kind github to pin by default: name the instance whose App the person grants in muster" (join ", " $names)) -}}
{{- end -}}
{{- if not (has $pin.provider $names) -}}
{{- fail (printf "workspace-manager.muster.mcpServer.auth.provider %q names no provider instance of workspace-manager.providers (%s)" $pin.provider (join ", " $names)) -}}
{{- end -}}
{{- if not $pin.secretName -}}
{{- fail (printf "provider instance %s has no values.oauth.clientSecret with key client-secret: muster signs the person in to the instance's App with that OAuth client (a Secret with client-id and client-secret) and keeps the App as a provider App — set it (with an own workspace-manager.muster.mcpServer.auth.provider, the deprecated pin, workspace-manager.muster.mcpServer.auth.authorizationServer.clientCredentialsSecretRef.name instead)" $pin.provider) -}}
{{- end -}}
{{- if not $pin.issuer -}}
{{- fail (printf "workspace-manager.muster.mcpServer.auth.authorizationServer.issuer is empty and provider instance %s is no github instance with values.app.id to take it from: muster files each person's grant of the instance's App under that issuer, the App's own identity; set it" $pin.provider) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $provider := include "agent-platform.muster.credentialProvider" . | fromJson -}}
{{- if and $provider (not $provider.releasable) -}}
{{- fail "workspaces.enabled with Substrate on, but muster releases no provider instance's grant: without workspace-manager.providers and workspace-manager.oauth.enabled muster's registration of the workspace-manager is pinned to no instance, so muster.muster.credentialProvider.releasable is empty, muster refuses its credential provider, and agent-manager's session bindings (/session-bindings) answer 404 — add the provider instances with oauth.enabled (muster then releases the pinned instance's grants), or name the instances in muster.muster.credentialProvider.releasable (<instance>: <its App's issuer>)" -}}
{{- end -}}
{{- $grant := dig "grant" "signingKey" dict $wm | default dict -}}
{{- if and (kindIs "map" $grant) (or $grant.name $grant.key) (not (and $wm.providers (dig "oauth" "enabled" false $wm))) -}}
{{- fail (printf "workspace-manager.grant.signingKey names %s/%s but the manager refuses a grant signing key without provider instances and oauth.enabled (--grant-signing-key needs providers and --enable-oauth): add workspace-manager.providers, or leave the key empty" (toString ($grant.name | default "")) (toString ($grant.key | default ""))) -}}
{{- end -}}
{{- with (include "agent-platform.workspaceManager.grantSigningKey" . | fromJson) -}}
{{- if .name -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" .name) -}}
{{- fail (printf "workspace-manager.grant.signingKey.name %q is not a Secret name (a DNS subdomain)" .name) -}}
{{- end -}}
{{- if not (regexMatch "^[-._a-zA-Z0-9]+$" .key) -}}
{{- fail (printf "workspace-manager.grant.signingKey.key %q is not a Secret data key (letters, digits, -, _ and .): the entry of Secret %s holding the PEM private key" .key .name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The floors of the toolset bound to a Session (giantswarm/giantswarm#38688):
agent-manager from 2.9.0 sends the agent's toolset with the Session binding
and its chart takes muster.actorBearer; muster from 5.49.0 stores it, and an
earlier muster refuses such a binding, so a Session would not start. One line
each, no comment inside the define.
*/}}
{{- define "agent-platform.agentManager.toolsetBindingFloor" -}}2.9.0{{- end -}}

{{/*
The floors of tool approval per agent: the first agent-manager
whose chart takes muster.toolApproval, and the first muster that takes an
agent's approval settings with a Session binding: agent-manager 4.1.0-rc.1
and muster 5.67.0-rc.61 (giantswarm/giantswarm#38902). An empty floor admits
no release, so what it gates stays off and the agent chart line cannot move to
3.x. A guess would switch the wiring on against released versions without the
feature (muster 5.66.x and 5.67.0-rc.1 have no agent approval). One line each,
no comment inside the define.
*/}}
{{- define "agent-platform.agentManager.toolApprovalFloor" -}}4.1.0-rc.1{{- end -}}
{{- /* The first agent-manager taking muster.toolApproval.releaseNamespaces
(trusted release namespaces); an earlier chart's schema refuses the key. */ -}}
{{- define "agent-platform.agentManager.releaseNamespacesFloor" -}}4.1.0-rc.7{{- end -}}
{{- /* The first agent-manager that reads the RemoteMCPServer of an agent
whose release names a valuesFrom with the first reader that may
(giantswarm/agent-manager#526): an earlier one reads it with the reader that
read the release, in an organization namespace its ServiceAccount
(agent-platform.operator.approvalReader), which may not read it there, drops
the error and starts the Session without the valuesFrom check. */ -}}
{{- define "agent-platform.agentManager.approvalReaderFloor" -}}4.1.6{{- end -}}
{{- define "agent-platform.muster.agentApprovalFloor" -}}5.67.0-rc.61{{- end -}}
{{- /* The first muster serving the session bindings API on its own port
(muster.credentialProvider.sessionBindings). */ -}}
{{- define "agent-platform.muster.sessionBindingsPortFloor" -}}5.67.0-rc.61{{- end -}}
{{- /* The first muster reading approval.trustedClients (handoffClients
renamed; the trusted client also decides approvals inline, POST
/approvals/{id}/decision) and reviewing the trusted client's own workload
token (verb decide, muster-approval-decider; giantswarm/muster#1912).
Below it the chart lists no trusted client under either
name: a muster that issues handoff tickets without the workload review and
the sign-in confirmation must not be trusted with them. */ -}}
{{- define "agent-platform.muster.trustedClientsFloor" -}}5.67.0-rc.61{{- end -}}

{{/*
Whether agent-manager's tool approval is on, as its release gets it
(muster.toolApproval.enabled, agent-platform.componentDerivedValues): "true",
else empty. Off below agent-platform.agentManager.toolApprovalFloor, whose
chart has no such key. An own agent-manager.muster.toolApproval.enabled
stands: true is on, false (or any other value) off. Without one, on while
muster takes an agent's approval settings: muster on, from
agent-platform.muster.agentApprovalFloor. Every consumer of the value reads it
here: the derived value itself, the trusted release namespaces and the
organizations' release reader (agent-platform.operator.approvalReader).
Usage: include "agent-platform.agentManager.toolApproval" $root
*/}}
{{- define "agent-platform.agentManager.toolApproval" -}}
{{- if include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" (include "agent-platform.agentManager.toolApprovalFloor" .)) -}}
{{- $own := dig "muster" "toolApproval" "enabled" nil (index .Values "agent-manager" | default dict) -}}
{{- if kindIs "invalid" $own -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.agentApprovalFloor" .))) -}}true{{- end -}}
{{- else if eq (toString $own) "true" -}}true
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The session bindings API muster serves agent-manager alone:
from agent-platform.muster.sessionBindingsPortFloor, while muster runs its
credential provider, on its own port and no longer on the aggregator port,
its network policy admitting agent-manager's pods only. Emits JSON:
{sessionBindings, url} -- muster's credentialProvider.sessionBindings and
agent-manager's muster.bindingsUrl -- or {} below the floor or without the
provider. An own muster.muster.credentialProvider.sessionBindings key stands.
Usage: include "agent-platform.muster.sessionBindings" . | fromJson
*/}}
{{- define "agent-platform.muster.sessionBindings" -}}
{{- $out := dict -}}
{{- $provider := include "agent-platform.muster.credentialProvider" . | fromJson -}}
{{- if and $provider.enabled (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.sessionBindingsPortFloor" .))) -}}
{{- $own := dig "muster" "credentialProvider" "sessionBindings" dict (.Values.muster | default dict) | default dict -}}
{{- $amNs := dig "agent-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $amName := dig "nameOverride" "agent-manager" (index .Values "agent-manager" | default dict) -}}
{{- $sb := dict "onMainPort" false "allowedFrom" (list (dict "namespace" $amNs "podLabels" (dict "app.kubernetes.io/name" $amName))) -}}
{{- range $k, $v := $own -}}{{- $_ := set $sb $k $v -}}{{- end -}}
{{- $port := dig "port" 8091 $sb -}}
{{- $out = dict "sessionBindings" $sb "url" (printf "http://%s.%s.svc.cluster.local:%v/session-bindings" (include "agent-platform.musterFullname" .) (include "agent-platform.muster.namespace" .) $port) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}
{{- define "agent-platform.muster.toolsetBindingFloor" -}}5.49.0{{- end -}}

{{/*
The first agent-manager whose migrate has the Generic chart 2.x -> 3.x hop
: agent chart 3.0 removes
muster.requireApproval, and that migrate rewrites it to default: Ask (the 3.x
name of toolApproval) before it moves a namespace's chart source. The same release as
agent-platform.agentManager.toolApprovalFloor; unset, it keeps every 3.x
line refused. One line, no comment inside the define.
*/}}
{{- define "agent-platform.agentManager.agentChartV3Floor" -}}4.1.0-rc.1{{- end -}}

{{/*
The first agent-manager whose migrate has the Generic chart 2.x or 3.x -> 4.x
hop and writes that chart's tools and toolApproval (giantswarm/agent-manager#764): it calls kagent.api.v1 and composes
every agent for chart 4.x, the Agent of kagent 2. Unset, the 4.x line, the only one
this chart renders, is refused. One line, no comment inside the define.
*/}}
{{- define "agent-platform.agentManager.agentChartV4Floor" -}}5.0.0-rc.94{{- end -}}

{{/*
The tag of agent-manager's image the connectivity chart's migrate run starts
(agentManager.migration.image.tag): an own tag stands, else the floor of
components.agent-manager.versionRange, the agent-manager release this chart
pins (the one golden-update renders, tests/floors.py). The run is then
agent-manager's own release and moves with the range: a pin of its own went
stale (3.5.11 beside agent-manager >=4.1.0-rc.1, whose migrate has no hop to
agent chart 3.x; giantswarm/giantswarm#38902). Empty when neither is set.
*/}}
{{- define "agent-platform.agentManager.migrationImageTag" -}}
{{- $own := dig "migration" "image" "tag" "" (.Values.agentManager | default dict) | toString -}}
{{- $own | default (include "agent-platform.semverRangeFloor" (dig "agent-manager" "versionRange" "" .Values.components)) -}}
{{- end -}}

{{/*
The migrate run (kagent, agent-manager and agentManager.migration.enabled
on) starts an agent-manager release: a tag
(agent-platform.agentManager.migrationImageTag) must exist, and while
agent-manager.agentChart.semver or agentManager.migration.preflightSemver
selects agent chart 3.x it is a release version at or above
agent-platform.agentManager.agentChartV3Floor, and 4.x at or above
agent-platform.agentManager.agentChartV4Floor (as
agent-platform.componentFloorAtLeast reads release candidates and branch builds): an older migrate has no
hop to that line and would read its range as a path it does not know.
Emits nothing; fails naming the key and the fix.
*/}}
{{- define "agent-platform.validateMigrationImage" -}}
{{- $m := dig "migration" dict (.Values.agentManager | default dict) -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) (ne (toString (dig "enabled" true $m)) "false") -}}
{{- $tag := include "agent-platform.agentManager.migrationImageTag" . -}}
{{- if not $tag -}}
{{- fail (printf "agentManager.migration.image.tag is empty and components.agent-manager.versionRange %q has no floor: the migrate run starts agent-manager's own release; give the range a floor (\">=4.1.0-rc.7 <5.0.0-0\") or set the tag" (dig "agent-manager" "versionRange" "" .Values.components)) -}}
{{- end -}}
{{- $line := dig "agentChart" "semver" "2.x" (index .Values "agent-manager" | default dict) | toString -}}
{{- $pre := dig "preflightSemver" "" $m | toString -}}
{{- $majors := include "agent-platform.agentChart.majors" $line | fromJsonArray -}}
{{- if $pre -}}{{- $majors = concat $majors (include "agent-platform.agentChart.majors" $pre | fromJsonArray) -}}{{- end -}}
{{- $v3 := or (has "3" $majors) (has "4" $majors) -}}
{{- $floor := include "agent-platform.agentManager.agentChartV3Floor" . -}}
{{- if has "4" $majors -}}{{- $floor = include "agent-platform.agentManager.agentChartV4Floor" . | default $floor -}}{{- end -}}
{{- if and $v3 $floor -}}
{{- if not (regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$" $tag) -}}
{{- fail (printf "agentManager.migration.image.tag %q is not a release version, and agent chart 3.x or later (agent-manager.agentChart.semver %q, agentManager.migration.preflightSemver %q) needs a migrate run at %s or later: leave the tag empty (the floor of components.agent-manager.versionRange) or name a release" $tag $line $pre $floor) -}}
{{- end -}}
{{- $have := $tag -}}
{{- $channel := and (not (dig "image" "tag" "" $m)) (dig "agent-manager" "semverFilter" "" .Values.components) -}}
{{- if or (not (contains "-" $floor)) $channel (regexMatch "-r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" $tag) -}}{{- $have = regexReplaceAll "-.*$" $tag "" -}}{{- end -}}
{{- if lt ((semver $have).Compare (semver $floor)) 0 -}}
{{- fail (printf "agentManager.migration.image.tag %q is below the floor %s of the selected agent chart line (agent-platform.agentManager.agentChartV3Floor for 3.x, agentChartV4Floor for 4.x; agent-manager.agentChart.semver %q, agentManager.migration.preflightSemver %q): that release's migrate has no hop to that line; leave the tag empty (the floor of components.agent-manager.versionRange) or name %s or later" $tag $floor $line $pre $floor) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The runs by hand of a connector move (agentManager.migration.connectorMove,
giantswarm/giantswarm#39880) write their report as
agent-manager-moved-connectors-report, the connectivity chart's
agent-platform.kagent.migration.connectorMoveReport, so that they never set or
remove the ready mark agent-platform-operator reads on the cut-over's report
before it moves an organization's chart source. While movedConnectors is set,
an operator configured to read that same name
(agent-platform-operator.agentChart.migrationReport) fails the render. Only
the meta chart sees both values: a connectivity release rendered alone, or an
operator configured outside this chart, is not checked. Emits nothing.
*/}}
{{- define "agent-platform.validateConnectorMoveReport" -}}
{{- $move := dig "migration" "connectorMove" dict (.Values.agentManager | default dict) -}}
{{- if and (kindIs "map" $move) (dig "movedConnectors" list $move) -}}
{{- $report := dig "agentChart" "migrationReport" "" (index .Values "agent-platform-operator" | default dict) | toString -}}
{{- if eq $report "agent-manager-moved-connectors-report" -}}
{{- fail "agent-platform-operator.agentChart.migrationReport is agent-manager-moved-connectors-report, the report of the runs of agentManager.migration.connectorMove: the operator would read their ready mark as the cut-over's and move an organization's chart source on it; leave agent-platform-operator.agentChart.migrationReport unset (agent-manager-migrate-report)" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The platform namespaces the runs of a connector move pass to agent-manager's
migrate as --platform-namespaces (giantswarm/agent-platform#1696), as a JSON
list: while agentManager.migration.connectorMove.movedConnectors is set and
the muster component is on, the platformNamespaces of muster's release, by the
same derivation (agent-platform.muster.organizations), so the two lists cannot
differ; else empty, and the connectivity release's values stay as they were.
muster exposes the servers of those namespaces without the namespace segment,
so a move into one of them renames no tool: migrate then keeps the tool:
selectors. An own agentManager.migration.connectorMove.platformNamespaces
fails the render: only muster's list is right. With the list not empty and
the migration on, a migrate release without --platform-namespaces
(agent-platform.agentManager.migrationImageTag below 4.10.0-rc.1 on 4.x,
5.0.0-rc.37 on 5.x) fails the render too.
Usage: include "agent-platform.connectorMove.platformNamespaces" . | fromJsonArray
*/}}
{{- define "agent-platform.connectorMove.platformNamespaces" -}}
{{- $move := dig "migration" "connectorMove" dict (.Values.agentManager | default dict) -}}
{{- $out := list -}}
{{- if kindIs "map" $move -}}
{{- $own := dig "platformNamespaces" nil $move -}}
{{- if not (kindIs "invalid" $own) -}}
{{- fail (printf "agentManager.migration.connectorMove.platformNamespaces (%s) is set: the chart forwards muster's own platformNamespaces to the runs of the connector move, so the two lists never differ; leave agentManager.migration.connectorMove.platformNamespaces unset" (toJson $own)) -}}
{{- end -}}
{{- if and (dig "movedConnectors" list $move) (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- $out = (include "agent-platform.muster.organizations" . | fromJson).platformNamespaces | default list -}}
{{- end -}}
{{- end -}}
{{- /* The runs then pass --platform-namespaces: refuse here, at the meta
render, a migrate release without it, by the rules of the connectivity
chart's agent-platform.kagent.migration.connectorMoveImage (a tag that reads
as no release, and a branch build, pass), rather than leave the connectivity
release to fail later in the cluster. */ -}}
{{- if and $out (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) (ne (toString (dig "migration" "enabled" true (.Values.agentManager | default dict))) "false") -}}
{{- $tag := include "agent-platform.agentManager.migrationImageTag" . -}}
{{- $release := regexFind "^v?[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?$" $tag -}}
{{- if and $release (not (regexMatch "^r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" (toString (semver $release).Prerelease))) (not (semverCompare ">=4.10.0-rc.1 <5.0.0-0 || >=5.0.0-rc.37" $release)) -}}
{{- fail (printf "agentManager.migration.connectorMove.movedConnectors is set and muster's release gets platformNamespaces (%s), which the move runs pass as --platform-namespaces, but their agent-manager (agentManager.migration.image.tag, or the floor of components.agent-manager.versionRange: %q) has no --platform-namespaces: it needs 4.10.0-rc.1 or later on 4.x, 5.0.0-rc.37 or later on 5.x; raise the range's floor or set the tag in a change of its own first" (join ", " $out) $tag) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The release floors depend on one another: the governance floor
(agent-platform.muster.governanceFloor) gates the binder, the approval block
and the redirect allowlist that muster's approval enforcement needs, and the
floors of tool approval per agent, of the session bindings port and of the
agent chart 3.x line each make agent-manager bind settings muster refuses
without them. A floor set while the governance floor is unset (a release that
sets them in two steps) renders agent-manager against a muster wired for none
of it: no Session starts. Fails naming the floor that is set and the one that
is missing. Governance itself (governance.mode governed, governance.roleFloors)
needs muster as a component of this release: with muster off (an external one)
nothing here would enforce it, so it fails too. Emits nothing.
*/}}
{{- define "agent-platform.validateReleaseFloors" -}}
{{- if not (include "agent-platform.muster.governanceFloor" .) -}}
{{- range $name := list "agentManager.toolApprovalFloor" "muster.agentApprovalFloor" "muster.sessionBindingsPortFloor" "agentManager.agentChartV3Floor" "muster.trustedClientsFloor" -}}
{{- if include (printf "agent-platform.%s" $name) $ -}}
{{- fail (printf "agent-platform.%s is set while agent-platform.muster.governanceFloor is unset: the muster approval binder, approval block and redirect allowlist render only from the governance floor, so agent-manager would bind settings that muster refuses from it and no Session would start; set agent-platform.muster.governanceFloor in the same release" $name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- if ne (include "agent-platform.governance" .) "trusted" -}}
{{- fail (printf "governance.mode %s needs muster as a component of this release (components.muster.enabled): with muster off nothing here enforces governance, so the platform would claim a governed state it does not have; enable components.muster, or keep governance.mode trusted" (include "agent-platform.governance" .)) -}}
{{- end -}}
{{- if dig "roleFloors" nil (.Values.governance | default dict) -}}
{{- fail "governance.roleFloors is set while muster is off (components.muster.enabled): the role floors are rendered into muster's governance configuration, so they would be dropped and the servers of those roles would not ask; enable components.muster, or remove governance.roleFloors" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The release majors a range admits, as a JSON list of strings, decided as
agent-manager's migrate decides its target major (TargetMajor) and the
agent-platform-operator the major of a chart source move: every version the
range names, with its next patch and next minor (so an exact pin, a narrow
bound, ~2.250 and each alternative of a `||` range count: `3.0.1 || 2.6.0`
admits 2 and 3); and majors 0-99, each probed with its first and a very late
version, majors 0-9 also with every minor 0-199 (first and late patch), so
x-ranges, carets, tildes and bounds all count. A probe counts only when the
range admits it. A range that admits only pre-releases admits no major.
Release versions only, as Flux's semver admits them without a pre-release
comparator.
Supported grammar, the same in agent-manager's migrate and the
agent-platform-operator: a Masterminds semver range as Flux reads it
(x-ranges, carets, tildes, comparisons, hyphen ranges, `||` alternatives)
over release majors 0-99. A range that admits a version of major 100 or more
is unsupported (agent-platform.agentChart.beyondProbes) and refused by
agent-platform.validateAgentChartLine: the probes stop at 99. These are
finite probes, not a general semver intersection.
Usage: include "agent-platform.agentChart.majors" "<range>" | fromJsonArray
*/}}
{{- define "agent-platform.agentChart.majors" -}}
{{- $range := toString . -}}
{{- $named := list -}}
{{- range $lit := regexFindAll "[0-9]+(\\.[0-9]+)?(\\.[0-9]+)?" $range -1 -}}
{{- $p := splitList "." $lit -}}
{{- $maj := atoi (index $p 0) -}}
{{- $min := 0 -}}{{- if gt (len $p) 1 -}}{{- $min = atoi (index $p 1) -}}{{- end -}}
{{- $pat := 0 -}}{{- if gt (len $p) 2 -}}{{- $pat = atoi (index $p 2) -}}{{- end -}}
{{- range $v := list (printf "%d.%d.%d" $maj $min $pat) (printf "%d.%d.%d" $maj $min (add1 $pat)) (printf "%d.%d.0" $maj (add1 $min)) -}}
{{- if semverCompare $range $v -}}{{- $named = append $named (toString $maj) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- $out := list -}}
{{- range $m := until 100 -}}
{{- $hit := or (has (toString $m) $named) (semverCompare $range (printf "%d.0.0" $m)) (semverCompare $range (printf "%d.999999.999999" $m)) -}}
{{- if and (not $hit) (lt $m 10) -}}
{{- range $n := until 200 -}}
{{- if and (not $hit) (or (semverCompare $range (printf "%d.%d.0" $m $n)) (semverCompare $range (printf "%d.%d.999999" $m $n))) -}}{{- $hit = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if $hit -}}{{- $out = append $out (toString $m) -}}{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
"true" when a range admits a version of a major past the probes of
agent-platform.agentChart.majors (99): a version of major 100 or more it names
(with its next patch and minor), or any version of major 100 (first and late
version of minors 0-199, and a late minor); empty otherwise. Read as
agent-manager's migrate and the agent-platform-operator read it (beyondProbes).
Usage: include "agent-platform.agentChart.beyondProbes" "<range>"
*/}}
{{- define "agent-platform.agentChart.beyondProbes" -}}
{{- $range := toString . -}}
{{- $hit := false -}}
{{- range $lit := regexFindAll "[0-9]+(\\.[0-9]+)?(\\.[0-9]+)?" $range -1 -}}
{{- $p := splitList "." $lit -}}
{{- $maj := atoi (index $p 0) -}}
{{- if gt $maj 99 -}}
{{- $min := 0 -}}{{- if gt (len $p) 1 -}}{{- $min = atoi (index $p 1) -}}{{- end -}}
{{- $pat := 0 -}}{{- if gt (len $p) 2 -}}{{- $pat = atoi (index $p 2) -}}{{- end -}}
{{- range $v := list (printf "%d.%d.%d" $maj $min $pat) (printf "%d.%d.%d" $maj $min (add1 $pat)) (printf "%d.%d.0" $maj (add1 $min)) -}}
{{- if semverCompare $range $v -}}{{- $hit = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if or (semverCompare $range "100.0.0") (semverCompare $range "100.999999.999999") -}}{{- $hit = true -}}{{- end -}}
{{- range $n := until 200 -}}
{{- if and (not $hit) (or (semverCompare $range (printf "100.%d.0" $n)) (semverCompare $range (printf "100.%d.999999" $n))) -}}{{- $hit = true -}}{{- end -}}
{{- end -}}
{{- if $hit -}}true{{- end -}}
{{- end -}}

{{/*
The first pre-release of the next major a range admits (e.g. 3.0.0-rc.1 under
">=2.6.0 <=3.0.0-rc.1"), or empty: Flux would serve that chart under a range
read as the lower major. Takes a dict: range, major (the one major found).
*/}}
{{- define "agent-platform.agentChart.nextMajorPreRelease" -}}
{{- $next := add1 (atoi .major) -}}
{{- $found := "" -}}
{{- range $pre := list "0" "alpha.0" "rc.1" "rc.999" -}}
{{- $v := printf "%d.0.0-%s" $next $pre -}}
{{- if and (not $found) (semverCompare $.range $v) -}}{{- $found = $v -}}{{- end -}}
{{- end -}}
{{- /* Helm 3.17 bundles a semver library that never matches a pre-release against a range whose lower bound names none, so the probes above see nothing there; read the upper bounds as written too: `<=` or `<` naming a pre-release of the next major other than `<N.0.0-0` admits N.0.0-0. */ -}}
{{- if not $found -}}
{{- range $b := regexFindAll (printf "<=?\\s*v?%d\\.0\\.0-[0-9A-Za-z.-]+" (int $next)) $.range -1 -}}
{{- if or (hasPrefix "<=" $b) (not (regexMatch "-0$" $b)) -}}{{- $found = printf "%d.0.0-0" (int $next) -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- $found -}}
{{- end -}}

{{/*
The agent chart line (agent-manager.agentChart.semver) is 4.x, the line that
renders the Agent of kagent 2, from an agent-manager at
agent-platform.agentManager.agentChartV4Floor. muster.requireApproval is
gone there, agent-manager's migrate rewrites it to `toolApproval: Ask`
(agent-platform.agentManager.agentChartV3Floor), and while muster is a
component it enforces that from
agent-platform.muster.agentApprovalFloor with agent-manager binding it
(agent-manager.muster.toolApproval, derived on from those floors). Without
muster an agent has no muster binding, so nothing asks there; kagent's own
requireApproval on a direct server binding (extraTools) still pauses. The same
range reaches the agent-platform-operator, which moves every organization's
chart source at once, and the migrate run; the default agent's range
(components.default-agent.versionRange) moves with it. A range spanning
majors, or admitting no release version, is refused, decided as migrate
decides it (agent-platform.agentChart.majors); while a floor is unset the line
is refused. Checked whether or not agent-manager is on: the range reaches the
operator either way. Emits nothing; fails naming the key and the fix.
*/}}
{{- define "agent-platform.validateAgentChartLine" -}}
{{- $am := index .Values "agent-manager" | default dict -}}
{{- $range := dig "agentChart" "semver" "2.x" $am | toString -}}
{{- if not (and (regexMatch "^[\\s0-9A-Za-z.<>=!~^*|,+-]+$" $range) (regexMatch "[0-9]" $range) (not (regexMatch "(^|[\\s|,<>=~^])[A-Za-uwyzA-WYZ]" $range))) -}}
{{- fail (printf "agent-manager.agentChart.semver %q is not a semver range: name the line as a range of one major (\">=4.0.0 <5.0.0\")" $range) -}}
{{- end -}}
{{- $majors := include "agent-platform.agentChart.majors" $range | fromJsonArray -}}
{{- if and (le (len $majors) 1) (include "agent-platform.agentChart.beyondProbes" $range) -}}
{{- fail (printf "agent-manager.agentChart.semver %q admits an agent chart major of 100 or more, which this chart, agent-manager's migrate and the agent-platform-operator do not read: name the line as a range of one major below 100 (\">=4.0.0 <5.0.0\")" $range) -}}
{{- end -}}
{{- if not $majors -}}
{{- fail (printf "agent-manager.agentChart.semver %q admits no release version of the agent chart: name the line as a range of one major (\">=4.0.0 <5.0.0\"), never a pre-release alone" $range) -}}
{{- end -}}
{{- if gt (len $majors) 1 -}}
{{- $shown := join ", " $majors -}}
{{- if gt (len $majors) 5 -}}{{- $shown = printf "%s, …" (join ", " (slice $majors 0 5)) -}}{{- end -}}
{{- fail (printf "agent-manager.agentChart.semver %q admits agent chart majors %s: agent-manager's migrate moves an installation's agents to exactly one major; bound the range below the next major (\">=4.0.0 <5.0.0\")" $range $shown) -}}
{{- end -}}
{{- $major := first $majors -}}
{{- with include "agent-platform.agentChart.nextMajorPreRelease" (dict "range" $range "major" $major) -}}
{{- fail (printf "agent-manager.agentChart.semver %q admits %s, a pre-release of the next agent chart major: Flux would serve it under a range read as %s.x; bound it below %d.0.0-0" $range . $major (add1 (atoi $major))) -}}
{{- end -}}
{{- if ne $major "4" -}}
{{- fail (printf "agent-manager.agentChart.semver %q selects agent chart %s.x: this chart runs kagent 2, whose Agent only the 4.x line renders (spec.template.inline); name a 4.x range (\">=4.0.0 <5.0.0\")" $range $major) -}}
{{- end -}}
{{- $k2Floor := include "agent-platform.agentManager.agentChartV4Floor" . -}}
{{- if not $k2Floor -}}
{{- fail (printf "agent-manager.agentChart.semver %q moves the agents to agent chart 4.x, the Agent of kagent 2: the agent-manager that composes it (agent-platform.agentManager.agentChartV4Floor, giantswarm/agent-manager#764) is not released yet" $range) -}}
{{- end -}}
{{- if not (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" $k2Floor)) -}}
{{- fail (printf "agent-manager.agentChart.semver %q moves the agents to agent chart 4.x, but components.agent-manager.versionRange %q admits a release below %s: an earlier agent-manager does not write the tools and toolApproval of chart 4.x; move components.agent-manager.versionRange to %s or later" $range (dig "agent-manager" "versionRange" "" .Values.components) $k2Floor $k2Floor) -}}
{{- end -}}
{{- if and (has $major (list "3" "4")) (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- $amFloor := include "agent-platform.agentManager.agentChartV3Floor" . -}}
{{- $musterFloor := include "agent-platform.muster.agentApprovalFloor" . -}}
{{- if not (and $amFloor $musterFloor) -}}
{{- fail (printf "agent-manager.agentChart.semver %q moves the agents to agent chart 3.x or later, which removes muster.requireApproval: this chart does not know yet which releases make that safe — the agent-manager whose migrate rewrites requireApproval to toolApproval: Ask (agent-platform.agentManager.agentChartV3Floor) and the muster that enforces toolApproval: Ask (agent-platform.muster.agentApprovalFloor) are unset; a platform release sets them" $range) -}}
{{- end -}}
{{- if not (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" $amFloor)) -}}
{{- fail (printf "agent-manager.agentChart.semver %q moves the agents to agent chart 3.x or later, but components.agent-manager.versionRange %q admits a release below %s: agent chart 3.0 removes muster.requireApproval, and only agent-manager %s's migrate rewrites it to toolApproval: Ask before it moves a namespace's chart source; move components.agent-manager.versionRange to %s or later in the same change" $range (dig "agent-manager" "versionRange" "" .Values.components) $amFloor $amFloor $amFloor) -}}
{{- end -}}
{{- if not (and (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" $musterFloor))) -}}
{{- fail (printf "agent-manager.agentChart.semver %q moves the agents to agent chart 3.x or later, but components.muster.versionRange %q admits a release below %s: agent chart 3.0 removes muster.requireApproval, whose replacement on 4.x is toolApproval: Ask, which only muster %s enforces; move components.muster.versionRange to %s or later in the same change" $range (dig "muster" "versionRange" "" .Values.components) $musterFloor $musterFloor $musterFloor) -}}
{{- end -}}
{{- $ownTa := dig "muster" "toolApproval" "enabled" nil $am -}}
{{- if and (not (kindIs "invalid" $ownTa)) (not $ownTa) -}}
{{- fail (printf "agent-manager.agentChart.semver %q moves the agents to agent chart 3.x or later, but agent-manager.muster.toolApproval.enabled is false: an agent migrated from muster.requireApproval to toolApproval: Ask would start no Session (agent-manager refuses settings it does not bind); leave the key unset" $range) -}}
{{- end -}}
{{- end -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "default-agent") -}}
{{- $da := dig "default-agent" "versionRange" "" .Values.components | toString -}}
{{- if $da -}}
{{- $daMajors := include "agent-platform.agentChart.majors" $da | fromJsonArray -}}
{{- if ne (toJson $daMajors) (toJson $majors) -}}
{{- fail (printf "components.default-agent.versionRange %q and agent-manager.agentChart.semver %q select different agent chart majors (%s and %s): the default agent is a release of the same chart and moves with the line (\">=4.0.0 <5.0.0\" for both)" $da $range (join ", " $daMajors) $major) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
While muster trusts the actor JWT, agent-manager is told so
(muster.actorBearer) and binds every Session with the agent's toolset: the
floors of components.agent-manager.versionRange and components.muster.versionRange
must admit only releases that do. Emits nothing; fails naming the key and the fix.
*/}}
{{- define "agent-platform.validateToolsetBinding" -}}
{{- range $name := list "agent-manager" "muster" -}}
{{- $floor := include (printf "agent-platform.%s.toolsetBindingFloor" (ternary "agentManager" "muster" (eq $name "agent-manager"))) $ -}}
{{- $range := dig $name "versionRange" "" $.Values.components -}}
{{- $have := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" $range | default "0.0.0") "" -}}
{{- if lt ((semver $have).Compare (semver $floor)) 0 -}}
{{- fail (printf "components.%s.versionRange %q admits a release below %s: while muster trusts the actor JWT (muster.muster.credentialProvider.actorBearer, on with Substrate), agent-manager 2.9.0 binds every Session with the agent's toolset and muster 5.49.0 stores it — an older agent-manager chart refuses muster.actorBearer, an older muster refuses the binding and the Session does not start; move the floor to %s or later" $name $range $floor $floor) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The workspace-manager's key set as kagent's controller reads it in-cluster:
http://<workspace-manager.fullnameOverride>.<the manager's namespace>.svc:<workspace-manager.service.port>/.well-known/jwks.json
— the Service the connectivity chart's policies target (its name and port as
the component chart renders them; kagent-controller-to-workspace-manager
admits the controller there), in the namespace the component's release
installs into (components.workspace-manager.targetNamespace, else the
platform's); plain http, since the controller and the manager share the
cluster and the key set is public by design. Empty while the component is off.
Usage: include "agent-platform.workspaceManager.jwksURL" .
*/}}
{{- define "agent-platform.workspaceManager.jwksURL" -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "workspace-manager") -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $ns := dig "workspace-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- printf "http://%s.%s.svc:%v/.well-known/jwks.json" ($wm.fullnameOverride | default "workspace-manager") $ns (dig "service" "port" 8080 $wm) -}}
{{- end -}}
{{- end -}}

{{/*
kagent's jwt Session admission as the kagent release receives it
(kagent.controller.session.admission.jwt: jwksURL, issuer, audience), while
kagent and the workspace-manager are on and the manager signs grants (the
reference agent-platform.workspaceManager.grantSigningKey resolves, so the
manager serves authorize_workspace and its key set): the key set through the
manager's Service (agent-platform.workspaceManager.jwksURL), the issuer the
manager writes into every grant's iss (its base URL,
agent-platform.workspaceManager.baseURL) and the audience it writes into aud
(workspace-manager.grant.audience; kagent, the chart's default). A value the
kagent block sets for one of the three stands, the rest is derived: the kagent
chart needs all three together. With the derived key set (derived, or an own
jwksURL that names the same URL), allowHTTP is true:
the kagent chart from 1.11.5 refuses a plain http jwksURL without it, and this
one is the manager's own Service, which serves no TLS and which the controller
reaches in-cluster (kagent-controller-to-workspace-manager); an own allowHTTP
stands.
Another own jwksURL carries no derived allowHTTP, so an external key set stays
https unless the kagent block opts in itself. Emits JSON {jwksURL, issuer,
audience[, allowHTTP]}, or {}
while nothing is derived (the switch off, no grant key, kagent off): the kagent
block's own admission, if any, then reaches the release as written.
Usage: include "agent-platform.kagent.sessionAdmission" . | fromJson
*/}}
{{- define "agent-platform.kagent.sessionAdmission" -}}
{{- $out := dict -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (include "agent-platform.componentEnabled" (dict "root" . "name" "workspace-manager")) -}}
{{- $key := include "agent-platform.workspaceManager.grantSigningKey" . | fromJson -}}
{{- if $key.name -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $own := dig "config" "sessions" "admission" "jwt" dict (.Values.kagent | default dict) | default dict -}}
{{- $derived := dict "jwksUrl" (include "agent-platform.workspaceManager.jwksURL" .) "issuer" (include "agent-platform.workspaceManager.baseURL" .) "audience" (toString (dig "grant" "audience" "kagent" $wm)) -}}
{{- range $k, $v := $derived -}}
{{- $_ := set $out $k (toString (dig $k "" $own) | default $v) -}}
{{- end -}}
{{- if eq $out.jwksUrl $derived.jwksUrl -}}
{{- $_ := set $out "allowHttp" (dig "allowHttp" true $own) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The guards of kagent's jwt Session admission, run while the kagent component
renders (agent-platform.componentDerivedValues):
- with the admission derived, the grants have an issuer: workspace-manager
  .oauth.baseURL or global.domain (the manager refuses to start without one);
- with the admission derived, kagent.controller.auth.userIdClaim is email, the
  claim the workspace-manager names the person by in every grant's sub, which
  the controller compares with the caller that claim derives: another claim
  admits nobody;
- without it, an own kagent.config.sessions.admission.jwt names all three
  of jwksURL, issuer and audience or none: the kagent chart refuses a part.
Emits nothing; fails naming the key and the fix.
*/}}
{{- define "agent-platform.validateSessionAdmission" -}}
{{- $adm := include "agent-platform.kagent.sessionAdmission" . | fromJson -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- if $adm -}}
{{- if not $adm.issuer -}}
{{- fail "kagent's Session admission has no issuer: the workspace-manager names its base URL as every grant's iss and refuses to start without one — set global.domain (the base URL is then https://<workspace-manager.fullnameOverride>.<global.domain>) or workspace-manager.oauth.baseURL" -}}
{{- end -}}
{{- $claim := toString (dig "controller" "auth" "userIdClaim" "" $kagent) -}}
{{- if ne $claim "email" -}}
{{- fail (printf "kagent.controller.auth.userIdClaim is %q but the workspace-manager's grant names the person by email (its sub), which kagent's Session admission compares with the caller that claim derives, so a Session with a workspace would admit nobody: with workspaces.enabled and a grant signing key keep the chart's email" $claim) -}}
{{- end -}}
{{- else -}}
{{- $own := dig "config" "sessions" "admission" "jwt" dict $kagent | default dict -}}
{{- $set := list -}}
{{- range $k := list "jwksUrl" "issuer" "audience" -}}{{- if toString (dig $k "" $own) -}}{{- $set = append $set $k -}}{{- end -}}{{- end -}}
{{- if and $set (ne (len $set) 3) -}}
{{- fail (printf "kagent.config.sessions.admission.jwt sets %s but the kagent controller needs jwksUrl, issuer and audience together; this chart derives the three from the workspace-manager with workspaces.enabled and a grant signing key, and fills what the block leaves unset only then — set all three, or none" (join ", " $set)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Drop the keys named by dotted `paths` from `vals` when their value is empty (an
empty string, list or map), at any depth; a parent left empty goes with it. For a component chart that stamps a
default at publish and would take an empty override as THE value (the kagent
chart's substrateWorkerPool.workerImage, harness.image), or for a HelmRelease
whose spec.values must not shadow what its valuesFrom supplies (Flux lets
spec.values win: the substrate release's atelet.imageCache.pinnedImages).
Emits JSON. Usage: include "agent-platform.omitEmpty" (dict "vals" $vals "paths" $c.omitEmptyKeys) | fromJson
*/}}
{{- define "agent-platform.omitEmpty" -}}
{{- $vals := .vals -}}
{{- range .paths -}}
{{- $vals = include "agent-platform.omitEmptyPath" (dict "vals" $vals "segs" (splitList "." .)) | fromJson -}}
{{- end -}}
{{- $vals | toJson -}}
{{- end -}}

{{/*
Drop the key at a dotted path from `vals` (components.yaml omitKeys): a
top-level key, or a nested one — `harness.snapshotStore` — whose parent then
stays only while it still holds other keys. Emits the JSON of the result.
Usage: include "agent-platform.omitPath" (dict "vals" $vals "path" "a.b")
*/}}
{{- define "agent-platform.omitPath" -}}
{{- $segs := splitList "." .path -}}
{{- $vals := .vals -}}
{{- if eq (len $segs) 1 -}}
{{- $vals = omit $vals (first $segs) -}}
{{- else if kindIs "map" (index $vals (first $segs)) -}}
{{- $child := include "agent-platform.omitPath" (dict "vals" (index $vals (first $segs)) "path" (join "." (rest $segs))) | fromJson -}}
{{- if empty $child }}{{- $vals = omit $vals (first $segs) }}{{- else }}{{- $_ := set $vals (first $segs) $child }}{{- end -}}
{{- end -}}
{{- $vals | toJson -}}
{{- end -}}

{{- define "agent-platform.omitEmptyPath" -}}
{{- $vals := .vals -}}
{{- $key := first .segs -}}
{{- if hasKey $vals $key -}}
{{- if eq (len .segs) 1 -}}
{{- if empty (index $vals $key) }}{{- $vals = omit $vals $key }}{{- end -}}
{{- else if kindIs "map" (index $vals $key) -}}
{{- $child := include "agent-platform.omitEmptyPath" (dict "vals" (index $vals $key) "segs" (rest .segs)) | fromJson -}}
{{- if empty $child }}{{- $vals = omit $vals $key }}{{- else }}{{- $_ := set $vals $key $child }}{{- end -}}
{{- end -}}
{{- end -}}
{{- $vals | toJson -}}
{{- end -}}

{{/*
Where Agent Substrate's control-plane database lives: "cnpg" (the platform's
CNPG Cluster, postgres.enabled, through the postgres.databases entry
postgres.substrateDatabase names and its derived Secret), "external"
(substrate.postgres.readWriteConnectionStringSecretRef names a Secret), or ""
when neither holds, which validateSubstrate refuses: the Substrate chart deploys
no PostgreSQL. The keys of the earlier chart's bundled and DSN shapes fail the
render. The connectivity chart carries the same helper.
Usage: include "agent-platform.substrate.postgresMode" .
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
The derived CNPG connection Secret of the Substrate database entry, as the
connectivity release names it: <postgres.clusterName>-<postgres.substrateDatabase>-app.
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
Agent Substrate's snapshot store, kagent.harness.snapshotStore: the connectivity
chart renders the S3 bucket and the IRSA role, or the Azure account behind the
s3proxy façade (its templates/substrate/
crossplane-aws.yaml, the same helpers there); this chart derives what the two
consumers read from it — kagent.harness.snapshotLocation for the kagent release,
the role annotation of the substrate release's atelet and ate-api-server
ServiceAccounts (componentDerivedValues).
*/}}

{{/* The provider while the Crossplane block renders the store (kagent on, crossplane on): aws or capz; else "". */}}
{{- define "agent-platform.substrateStore.crossplane" -}}
{{- $xp := dig "harness" "snapshotStore" "crossplane" dict (.Values.kagent | default dict) -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) $xp.enabled -}}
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
{{- $namespace := dig "agent-platform-connectivity" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- printf "http://%s.%s.svc:80" (include "agent-platform.substrateStore.s3proxyName" .) $namespace -}}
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

{{/* The store's role name: aws.roleName or the bucket name. */}}
{{- define "agent-platform.substrateStore.awsRoleName" -}}
{{- $aws := (include "agent-platform.substrateStore.block" . | fromJson).crossplane.aws -}}
{{- $aws.roleName | default $aws.bucketName -}}
{{- end -}}

{{/* The role's ARN: arn:aws (arn:aws-cn in the China partition), the account, the store's role name. */}}
{{- define "agent-platform.substrateStore.awsRoleArn" -}}
{{- include "agent-platform.substrateStore.awsRoleArnOf" (dict "root" . "role" (include "agent-platform.substrateStore.awsRoleName" .)) -}}
{{- end -}}

{{/*
The ARN of a role in the store's account: arn:aws (arn:aws-cn in the China
partition), the account, the role name given.
Usage: include "agent-platform.substrateStore.awsRoleArnOf" (dict "root" $ "role" $name)
*/}}
{{- define "agent-platform.substrateStore.awsRoleArnOf" -}}
{{- $xp := (include "agent-platform.substrateStore.block" .root | fromJson).crossplane -}}
{{- if not (regexMatch "^[0-9]{12}$" (toString $xp.aws.accountId)) -}}
{{- fail (printf "kagent.harness.snapshotStore.crossplane.aws.accountId (%v) must be the 12-digit AWS account id, quoted as a string" $xp.aws.accountId) -}}
{{- end -}}
{{- $partition := "arn:aws" -}}{{- if hasPrefix "cn-" $xp.region }}{{- $partition = "arn:aws-cn" }}{{- end -}}
{{- printf "%s:iam::%s:role/%s" $partition $xp.aws.accountId .role -}}
{{- end -}}

{{/*
The platform Harness's snapshot location: kagent.harness.snapshotLocation when
set, else the one kagent.harness.snapshotStore renders (the bucket on aws, the
container behind the façade on capz or with s3proxy alone); "" with neither
(validateSubstrate refuses that with kagent on). An explicit value that
disagrees with the store's fails the render (agent-platform.substrateStore.validate).
*/}}
{{- define "agent-platform.kagent.snapshotLocation" -}}
{{- if include "agent-platform.substrateStore.mode" . -}}
{{- include "agent-platform.substrateStore.location" . -}}
{{- else -}}
{{- dig "harness" "snapshotLocation" "" (.Values.kagent | default dict) -}}
{{- end -}}
{{- end -}}

{{/*
Agent Substrate is kagent API v2's runtime: refuse the shapes that install a
kagent with nothing to run agents on, or a Substrate with nothing to start
against, at render time — and, where the render is live, a cluster that cannot
run it.
  * kagent on with substrate or substrate-crds switched off (both follow kagent
    unless switched explicitly).
  * kagent on without a snapshot location — neither kagent.harness.snapshotLocation
    nor kagent.harness.snapshotStore.crossplane: the platform Harness's
    snapshotPolicy.location is the installation's snapshot store — an S3 bucket
    on CAPA with IRSA (the store block provisions it), an S3-compatible store
    with its endpoint in substrate.objectStorePlugin.extraEnv, a lab's
    in-cluster store — and has no default.
  * Substrate on with no control-plane database: neither an external
    database's Secret (substrate.postgres.readWriteConnectionStringSecretRef)
    nor the platform's CNPG Cluster with the postgres.databases entry
    postgres.substrateDatabase names.
  * Substrate on the platform's CNPG Cluster with postgres.substrateDatabase
    naming no postgres.databases entry.
  * Substrate on under a LIVE render (the Helm CLI, --dry-run=server,
    helm-controller: .Capabilities.APIVersions then lists kinds, which Helm's
    offline set never does — so `helm template` and CI, which see no cluster,
    are never refused) of a cluster that does not serve
    certificates.k8s.io/v1beta1 PodCertificateRequest: Substrate's atelet,
    ate-api-server and atenet get their identities through it. That is
    Kubernetes 1.35 with the PodCertificateRequest, ClusterTrustBundle and
    ClusterTrustBundleProjection feature gates on kube-apiserver and
    kube-controller-manager; the same three gates on every kubelet cannot be
    seen from the apiserver, the message says so.
*/}}
{{- define "agent-platform.validateSubstrate" -}}
{{- include "agent-platform.substrateStore.validate" . -}}
{{- $kagent := eq (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) "true" -}}
{{- $substrate := eq (include "agent-platform.componentEnabled" (dict "root" . "name" "substrate")) "true" -}}
{{- $crds := eq (include "agent-platform.componentEnabled" (dict "root" . "name" "substrate-crds")) "true" -}}
{{- if and $kagent (not (and $substrate $crds)) -}}
{{- fail "components.kagent.enabled is true but components.substrate.enabled or components.substrate-crds.enabled is not: kagent API v2 runs every agent as an Agent Substrate actor and has no runtime without it; turn both on (they follow components.kagent when left unset)" -}}
{{- end -}}
{{- if and $substrate (not $crds) -}}
{{- fail "components.substrate.enabled is true but components.substrate-crds.enabled is not: the substrate chart's WorkerPool, SandboxConfig and CSIDriverConfig objects need the ate.dev CRDs the substrate-crds chart renders; turn both on" -}}
{{- end -}}
{{- if and $kagent (not (include "agent-platform.kagent.snapshotLocation" .)) -}}
{{- fail "kagent.harness.snapshotLocation is required when components.kagent is on: the Substrate snapshot location the platform Harness writes the actors' snapshots to (snapshotPolicy.location), an object-store URL such as s3://<bucket>/<prefix> — the installation's S3 bucket (IRSA on CAPA; kagent.harness.snapshotStore.crossplane provisions it and derives the location), an S3-compatible store with its endpoint and credentials in substrate.objectStorePlugin.extraEnv, or a lab's in-cluster store (substrate.rustfs.enabled: true, s3://ate-snapshots/<prefix>)" -}}
{{- end -}}
{{- if $substrate -}}
{{- include "agent-platform.substrate.validateRange" . -}}
{{- end -}}
{{- if and $substrate (not (include "agent-platform.substrate.postgresMode" .)) -}}
{{- fail "components.substrate is on but Agent Substrate's control plane has no database, and the Substrate chart deploys none: turn postgres.enabled on (the platform's CNPG Cluster; the postgres.databases entry postgres.substrateDatabase names renders the Database and the connectivity release derives the connection Secret), or name an external database in substrate.postgres.readWriteConnectionStringSecretRef and ownerConnectionStringSecretRef (Secrets in ate-system holding the connection strings)" -}}
{{- end -}}
{{- if and $substrate (eq (include "agent-platform.substrate.postgresMode" .) "cnpg") -}}
{{- include "agent-platform.substrate.validateDatabaseKey" . -}}
{{- end -}}
{{- if and $substrate (.Capabilities.APIVersions.Has "v1/Namespace") -}}
{{- if not (.Capabilities.APIVersions.Has "certificates.k8s.io/v1beta1/PodCertificateRequest") -}}
{{- fail (printf "Agent Substrate (components.substrate) needs a cluster that serves certificates.k8s.io/v1beta1 PodCertificateRequest, and this one (Kubernetes %s) does not: Substrate's atelet, ate-api-server and atenet take their identities from it. That is Kubernetes 1.35 with the feature gates PodCertificateRequest, ClusterTrustBundle and ClusterTrustBundleProjection on kube-apiserver and kube-controller-manager — and on every kubelet, which the apiserver cannot show; turn all three on for all three components (on a Giant Swarm cluster the cluster chart's internal.advancedConfiguration.{controlPlane.apiServer,controlPlane.controllerManager,kubelet}.featureGates until giantswarm/cluster#1005 is the default) and let the nodes roll before turning kagent on" .Capabilities.KubeVersion.Version) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The floor of a Flux semver range as the roster carries it (components.<name>
.versionRange): the version of its `>=` (or `>`, `^`, `~`, `=`) term, or the
range itself when it is one exact version (a BOM pin, `1.0.0`). Empty for
a range without a floor (`0.x`, `*`, a `<` term alone) — the caller decides what
that means. Terms are separated by spaces or commas (Masterminds/semver, which
source-controller uses).
Usage: include "agent-platform.semverRangeFloor" "<range>"
*/}}
{{- define "agent-platform.semverRangeFloor" -}}
{{- $lowest := "" -}}
{{- $open := false -}}
{{- range $alt := splitList "||" (toString .) -}}
{{- $floor := "" -}}
{{- range splitList " " ($alt | replace "," " " | trim) -}}
{{- $term := trim . -}}
{{- if and (not $floor) $term (not (hasPrefix "<" $term)) -}}
{{- $v := $term | trimPrefix ">=" | trimPrefix ">" | trimPrefix "^" | trimPrefix "~" | trimPrefix "=" | trimPrefix "v" -}}
{{- if regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$" $v -}}
{{- $floor = $v -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $floor -}}
{{- $open = true -}}
{{- else if or (not $lowest) (lt ((semver $floor).Compare (semver $lowest)) 0) -}}
{{- $lowest = $floor -}}
{{- end -}}
{{- end -}}
{{- if not $open -}}{{- $lowest -}}{{- end -}}
{{- end -}}

{{/*
The Substrate release this chart pins: the floor of components.substrate
.versionRange (an exact pin is its own floor). The gVisor worker image every
kagent WorkerPool runs is derived from it (agent-platform.substrate.workerImage),
so a range without a floor fails the render here, naming the shape the range
takes (giantswarm/agent-platform#466).
Usage: include "agent-platform.substrate.pinnedVersion" $root
*/}}
{{- define "agent-platform.substrate.pinnedVersion" -}}
{{- $range := dig "substrate" "versionRange" "" .Values.components -}}
{{- $floor := include "agent-platform.semverRangeFloor" $range -}}
{{- if not $floor -}}
{{- fail (printf "components.substrate.versionRange %q has no floor: the Substrate worker image the kagent WorkerPool runs (ateworker-gvisor) is derived from the range's floor, so the range is one exact version or `>=X.Y.Z <X.(Y+1).0` (giantswarm/agent-platform#466)" $range) -}}
{{- end -}}
{{- $floor -}}
{{- end -}}

{{/*
The gVisor worker image of the Substrate release this chart pins:
<substrate.image.registry>/<substrate.image.repository>/ateworker-gvisor:<agent-platform.substrate.pinnedVersion>
— the registry and repository the substrate block names for the control
plane's images (a mirror sets them there, once, for both), the tag the
atelet's. Every release of the line publishes atelet and ateworker-gvisor under
the same tag.
Usage: include "agent-platform.substrate.workerImage" $root
*/}}
{{- define "agent-platform.substrate.workerImage" -}}
{{- $image := dig "image" (dict) (.Values.substrate | default dict) -}}
{{- $registry := dig "registry" "gsoci.azurecr.io" $image -}}
{{- $repository := dig "repository" "giantswarm/substrate" $image -}}
{{- printf "%s/%s/ateworker-gvisor:%s" (trimSuffix "/" $registry) (trimAll "/" $repository) (include "agent-platform.substrate.pinnedVersion" .) -}}
{{- end -}}

{{/*
Fail the render when components.substrate.versionRange could resolve to a
Substrate release of another runtime contract than the one it pins
(giantswarm/agent-platform#466). The worker image follows the range's FLOOR and
the atelet follows what Flux RESOLVES, so the two are one runtime only while the
range confines one contract — and the line changes one only in a minor: a patch
release is carried patches or a rebuild on the same upstream pin (the worker and
atelet bundle layout stays), a re-pin onto another upstream release is at least
a minor. So the range is an exact version (a BOM pin, `1.0.0`) or a floor with
the ceiling of its own minor, `>=X.Y.Z <X.(Y+1).0` — and no `-0` anywhere: Flux's
Masterminds semver skips every prerelease while no bound of a range carries one
and evaluates them all once one does, so `<1.1.0-0` would admit the line's dev
builds. A later patch of the pinned minor reaches the control plane and, through
ate-controller's followRelease, the workers with it (giantswarm/agent-platform#822);
a `1.1.0` never reaches either. `0.x`, `~1.0.0`, `^1.0.0`, `<1.1.0`, a `-0` bound, a
`<=` ceiling, a patch ceiling and the former `>=X.Y.Z-gs.N <X.Y.(Z+1)-0` are
refused. Called by
agent-platform.validateSubstrate while components.substrate is on.
*/}}
{{- define "agent-platform.substrate.validateRange" -}}
{{- $range := dig "substrate" "versionRange" "" .Values.components | replace "," " " | trim -}}
{{- $terms := list -}}
{{- range splitList " " $range -}}{{- if . -}}{{- $terms = append $terms . -}}{{- end -}}{{- end -}}
{{- $version := "^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$" -}}
{{- $ok := false -}}
{{- if and (eq (len $terms) 1) (regexMatch $version (first $terms)) -}}
{{- $ok = true -}}
{{- else if and (eq (len $terms) 2) (hasPrefix ">=" (first $terms)) (hasPrefix "<" (last $terms)) (not (hasPrefix "<=" (last $terms))) -}}
{{- $floor := trimPrefix ">=" (first $terms) -}}
{{- if regexMatch $version $floor -}}
{{- $parts := splitList "." (first (splitList "-" $floor)) -}}
{{- $ok = eq (trimPrefix "<" (last $terms)) (printf "%s.%d.0" (index $parts 0) (add1 (atoi (index $parts 1)))) -}}
{{- end -}}
{{- end -}}
{{- if not $ok -}}
{{- fail (printf "components.substrate.versionRange %q does not confine one Substrate release and its patches: the kagent WorkerPool's worker image (ateworker-gvisor) follows the range's floor, the atelet follows the release Flux resolves, and only a minor of the line changes the runtime contract the two share — so the range is one exact version (1.0.0) or a floor with the ceiling of its own minor and no -0 bound (>=1.0.0 <1.1.0 — a -0 anywhere makes Flux evaluate the line's dev builds against the range); a worker and an atelet of different contracts boot no golden actor (giantswarm/agent-platform#466)" $range) -}}
{{- end -}}
{{- end -}}

{{/*
The first release of the Substrate line (giantswarm/substrate, the chart
components.substrate pins) whose WorkerPool CRD carries spec.template
.topologySpreadConstraints and spec.template.podAntiAffinity — the carried patch
tracked as giantswarm/giantswarm#37797 (#37742 row 46), in every release of the
line's stable semver. agent-platform.validateWorkerPool refuses the two keys
while components.substrate.versionRange's floor is below it — every earlier
release prunes them silently — and forwards them verbatim from it on
(giantswarm/agent-platform#472). One line, no comment inside the define:
tests/verify-workerpool.py reads the value from this file.
*/}}
{{- define "agent-platform.substrate.workerPoolSpreadFloor" -}}1.0.0{{- end -}}

{{/*
The first release of the Substrate line whose WorkerPool CRD carries
spec.template.podAffinity (giantswarm/substrate#98). From it on the chart
derives the worker pods' preferred affinity to the atelet on their node
(agent-platform.substrate.workerPoolAteletAffinity) and forwards an
installation's own podAffinity; below it agent-platform.validateWorkerPool
refuses the key, which every earlier release prunes silently
(giantswarm/agent-platform#756). One line, no comment inside the define:
tests/verify-workerpool.py reads the value from this file.
*/}}
{{- define "agent-platform.substrate.workerPoolAffinityFloor" -}}1.3.0{{- end -}}

{{/*
The worker pods' preferred affinity to the atelet pod on their node, as JSON
({} while the pinned Substrate release predates
agent-platform.substrate.workerPoolAffinityFloor; a release candidate of that
release carries the field too). A worker runs sandboxes only
through its node's atelet: when the atelet DaemonSet rolls on a node without
spare CPU, a worker scheduled in the gap takes the CPU the old atelet pod
freed, and under a non-preempting atelet class the new atelet pod stays
Pending and the substrate release's upgrade times out
(giantswarm/agent-platform#756). The term, weight 100, steers a worker to a node
where an atelet pod is bound whenever one has room; a running worker is never
evicted by it. It is preferred, not required: Karpenter cannot see a
DaemonSet's pods on a node it has not launched, so a required term is
unsatisfiable on new capacity and a worker that fits no existing node would
stay Pending for good (giantswarm/agent-platform#798). Karpenter relaxes a
preferred term and launches the node. atelet's pods carry app: atelet in
components.substrate.targetNamespace.
Usage: include "agent-platform.substrate.workerPoolAteletAffinity" $root | fromJson
*/}}
{{- define "agent-platform.substrate.workerPoolAteletAffinity" -}}
{{- $pin := regexReplaceAll "-.*$" (include "agent-platform.substrate.pinnedVersion" .) "" -}}
{{- if lt ((semver $pin).Compare (semver (include "agent-platform.substrate.workerPoolAffinityFloor" .))) 0 -}}
{{- dict | toJson -}}
{{- else -}}
{{- $term := dict "topologyKey" "kubernetes.io/hostname" "namespaces" (list (dig "substrate" "targetNamespace" "ate-system" .Values.components)) "labelSelector" (dict "matchLabels" (dict "app" "atelet")) -}}
{{- dict "preferredDuringSchedulingIgnoredDuringExecution" (list (dict "weight" 100 "podAffinityTerm" $term)) | toJson -}}
{{- end -}}
{{- end -}}

{{/*
The first release of the Substrate line whose chart bounds the egress
gateway's ephemeral storage itself: atenetEgress.resources,
atenetEgress.extProc.resources and atenetEgress.drainSignal.sizeLimit
(giantswarm/substrate#255). From it on the substrate: block's keys reach the
chart; below it agent-platform.substrate.egressStoragePatch applies the same
bound as a postRenderer (giantswarm/agent-platform#880). One line, no comment
inside the define: tests/verify-substrate-egress-ephemeral-storage.py reads
the value from this file.
*/}}
{{- define "agent-platform.substrate.egressStorageFloor" -}}1.8.0{{- end -}}

{{/*
The Flux postRenderer that bounds the atenet-egress Deployment's ephemeral
storage while the pinned Substrate release predates
agent-platform.substrate.egressStorageFloor, as JSON ({} from the floor on,
and with every knob of substrate.atenetEgress null): one kustomize
strategic-merge patch on the Deployment the substrate release renders — its
containers agentgateway and ext-proc merged by name with
substrate.atenetEgress.resources and .extProc.resources, its volume
drain-signal with substrate.atenetEgress.drainSignal.sizeLimit. Those names
are upstream's canonical ate-system render, unchanged across the line's
releases, and components.substrate.versionRange confines one minor
(agent-platform.substrate.validateRange), so a Substrate patch within it keeps
them; a re-pin past the floor retires the patch and the chart renders the
bound from the forwarded keys. Kyverno's require-emptydir-requests-and-limits
skips a volume that carries a sizeLimit and otherwise requires
ephemeral-storage requests and limits on every container mounting it; the
patch sets both, as the hook Jobs do.
Usage: include "agent-platform.substrate.egressStoragePatch" $root | fromJson
*/}}
{{- define "agent-platform.substrate.egressStoragePatch" -}}
{{- $pin := regexReplaceAll "-.*$" (include "agent-platform.substrate.pinnedVersion" .) "" -}}
{{- $egress := dig "atenetEgress" dict (.Values.substrate | default dict) | default dict -}}
{{- $gateway := dig "resources" dict $egress | default dict -}}
{{- $extProc := dig "resources" dict (dig "extProc" dict $egress | default dict) | default dict -}}
{{- $sizeLimit := dig "sizeLimit" "" (dig "drainSignal" dict $egress | default dict) | default "" -}}
{{- $spec := dict -}}
{{- $containers := list -}}
{{- with $gateway }}{{ $containers = append $containers (dict "name" "agentgateway" "resources" .) }}{{ end -}}
{{- with $extProc }}{{ $containers = append $containers (dict "name" "ext-proc" "resources" .) }}{{ end -}}
{{- with $containers }}{{ $_ := set $spec "containers" . }}{{ end -}}
{{- with $sizeLimit }}{{ $_ := set $spec "volumes" (list (dict "name" "drain-signal" "emptyDir" (dict "sizeLimit" .))) }}{{ end -}}
{{- if or (not $spec) (ge ((semver $pin).Compare (semver (include "agent-platform.substrate.egressStorageFloor" .))) 0) -}}
{{- dict | toJson -}}
{{- else -}}
{{- $patch := dict "apiVersion" "apps/v1" "kind" "Deployment" "metadata" (dict "name" "atenet-egress") "spec" (dict "template" (dict "spec" $spec)) -}}
{{- dict "kustomize" (dict "patches" (list (dict "target" (dict "kind" "Deployment" "name" "atenet-egress") "patch" (toYaml $patch)))) | toJson -}}
{{- end -}}
{{- end -}}

{{/*
The first release of the kagent line whose controller-extensions image runs the
line's own migrations and accepts a person's token of any client of the issuer
(giantswarm/kagent-upstream#872, giantswarm/kagent-upstream#884). An earlier image
migrates the database without the line's tables or refuses every person's token
until an audience is listed, so with the controller on controller-extensions the
render fails under that floor (agent-platform.kagent.extensions). One line, no comment
inside the define.
*/}}
{{- define "agent-platform.kagent.extensionsFloor" -}}1.26.2{{- end -}}

{{/*
The repositories the kagent controller admits a Session's tool images from,
while the toolchain-manager component is on: the registry of every toolchain source the installation offers
(toolchain-manager.sources and additionalSources), as {repositories: [...]}, or
{} otherwise; the kagent release takes it as
config.sessions.toolImageRepositories. An own
kagent.config.sessions.toolImageRepositories stands. The egress origins the
toolchains need are the installation's own
(kagent.config.sessions.toolImageEgressOrigins): without them a toolchain that
names an origin is refused at the Session's start.
Usage: include "agent-platform.kagent.sessionToolImages" $root | fromJson
*/}}
{{- define "agent-platform.kagent.sessionToolImages" -}}
{{- $out := dict -}}
{{- $own := dig "config" "sessions" "toolImageRepositories" list (.Values.kagent | default dict) -}}
{{- if and (not $own) (include "agent-platform.componentEnabled" (dict "root" . "name" "toolchain-manager")) (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- $tm := index .Values "toolchain-manager" | default dict -}}
{{- $repositories := list -}}
{{- range concat ($tm.sources | default list) ($tm.additionalSources | default list) -}}
{{- with .registry -}}{{- $repositories = append $repositories (toString .) -}}{{- end -}}
{{- end -}}
{{- with ($repositories | uniq) -}}
{{- $_ := set $out "repositories" . -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The settings of the kagent-extensions binary, while the kagent release's
controller runs it (kagent.controller.image.repository
giantswarm/kagent/controller-extensions, which the kagent line publishes with
each release), as its extensions.yaml map (protobuf JSON names, lowerCamelCase,
giantswarm/kagent-extensions README), or {} otherwise.
agent-platform.shape.apply writes the map to kagent.controller.extensionsConfig
and mounts it into the controller; the connectivity release renders it as the
ConfigMap <kagent fullname>-controller-extensions
(kagent/controller-extensions.yaml).

The binary identifies callers from their bearer token alone and authorizes them
with SubjectAccessReviews. Its settings are the controller's own, as the
release receives them (an own value, else the derived one):
- oidcIssuers: the people's issuer, controller.auth.issuer and jwksURL
  (agent-platform.kagent.authentication), with its trusted client audiences, as
  the controller route's JWT policy accepts;
- oidcUsernameClaim: controller.auth.userIdClaim (sub when empty), and
  controller.authorization's groupsClaim, usernamePrefix and groupsPrefix;
- namespaceSelector and includeNamespaces: the namespaces a collection read
  ranges over;
- allowedServiceAccounts: workspace-manager's ServiceAccount while workspaces are on,
  agent-platform-operator's while organizations are on, with the audience of
  their token (serviceAccountAudience, serviceAccountTokenAudience); sessionReader:
  klaus-gateway's ServiceAccount while refusal notices are on;
- chartRelease: the floor of components.kagent.versionRange.
The connectivity release grants the controller its TokenReviews and
SubjectAccessReviews and renders its NetworkPolicy
(kagent/controller-authorization.yaml).

Fails the render, naming the key: another authorization mode than kubernetes,
another authentication mode than trusted-proxy, no issuer or key set, a
components.kagent.versionRange below agent-platform.kagent.extensionsFloor.
Usage: include "agent-platform.kagent.extensions" $root | fromJson
*/}}
{{- define "agent-platform.kagent.extensions" -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $repository := "giantswarm/kagent/controller-extensions" -}}
{{- if not (and (eq (toString (dig "controller" "image" "repository" "" $kagent)) $repository) (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent"))) -}}
{{- dict | toJson -}}
{{- else -}}
{{- $floor := include "agent-platform.kagent.extensionsFloor" . -}}
{{- $range := dig "kagent" "versionRange" "" .Values.components -}}
{{- $have := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" $range | default "0.0.0") "" -}}
{{- if lt ((semver $have).Compare (semver $floor)) 0 -}}
{{- fail (printf "kagent.controller.image.repository %s needs components.kagent.versionRange at %s or later (it is %q): an earlier controller-extensions image migrates the database without the kagent line's own migrations: or run the line's own controller, kagent.controller.image.repository giantswarm/kagent/controller" $repository $floor $range) -}}
{{- end -}}
{{- /* The derived keys win, as on the kagent release (components.yaml merges
derived values over the block's own): includeNamespaces is the one that may
differ from an own value (public-agents added to an own list). */ -}}
{{- $authz := mergeOverwrite (deepCopy (dig "controller" "authorization" dict $kagent | default dict)) ((include "agent-platform.kagent.authorization" . | fromJson).authorization | default dict) -}}
{{- $auth := merge (deepCopy (dig "controller" "auth" dict $kagent | default dict)) ((include "agent-platform.kagent.authentication" . | fromJson).auth | default dict) -}}
{{- if ne (toString (dig "mode" "" $authz)) "kubernetes" -}}
{{- fail (printf "kagent.controller.image.repository %s needs kagent.controller.authorization.mode kubernetes (it is %q): the binary authorizes every call with a SubjectAccessReview: or run the line's own controller, kagent.controller.image.repository giantswarm/kagent/controller" $repository (toString (dig "mode" "" $authz))) -}}
{{- end -}}
{{- if ne (toString (dig "mode" "" $auth)) "trusted-proxy" -}}
{{- fail (printf "kagent.controller.image.repository %s needs kagent.controller.auth.mode trusted-proxy (it is %q): the chart takes the binary's issuer and key set from that mode's controller.auth.issuer and jwksURL: or run the line's own controller, kagent.controller.image.repository giantswarm/kagent/controller" $repository (toString (dig "mode" "" $auth))) -}}
{{- end -}}
{{- if not (and $auth.issuer $auth.jwksURL) -}}
{{- fail (printf "kagent.controller.image.repository %s needs the people's issuer and key set: set global.identity.issuerUrl and kagent.controllerRoute.jwtAuthentication.jwks, or kagent.controller.auth.issuer and jwksURL: or run the line's own controller, kagent.controller.image.repository giantswarm/kagent/controller" $repository) -}}
{{- end -}}
{{- $callers := list -}}
{{- if and (dig "enabled" false (.Values.workspaces | default dict)) (include "agent-platform.componentEnabled" (dict "root" . "name" "workspace-manager")) -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $sa := dig "serviceAccount" dict $wm | default dict -}}
{{- $saName := dig "name" "" $sa | default (ternary ($wm.fullnameOverride | default "workspace-manager") "default" (ne (toString (dig "create" true $sa)) "false")) -}}
{{- $wmNs := dig "workspace-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $callers = append $callers (printf "%s/%s" $wmNs $saName) -}}
{{- end -}}
{{- /* agent-platform-operator, while agentPlatformOrganizations.enabled is on:
it lists and deletes a deleted organization's Sessions and lists its Substrate
actors as its own ServiceAccount (connectivity
organization-erasure/kagent-sessions-rbac.yaml),
and from 0.4.0 lists whether a live organization with a ModelConfig and no
Agent has a session (its worker replica rule, agent-platform-operator#50). */ -}}
{{- if include "agent-platform.organizations.on" . -}}
{{- $op := include "agent-platform.organizations.operatorServiceAccount" . | fromJson -}}
{{- $callers = append $callers (printf "%s/%s" $op.namespace $op.name) -}}
{{- end -}}
{{- /* jwks_url is the field's proto name: its JSON name differs between the
binary's releases, and each accepts the proto name. */ -}}
{{- $issuer := dict "issuer" $auth.issuer "jwks_url" $auth.jwksURL -}}
{{- with $auth.audiences }}{{- $_ := set $issuer "audiences" . -}}{{- end -}}
{{- dict
  "oidcIssuers" (list $issuer)
  "oidcUsernameClaim" (toString ($auth.userIdClaim | default "sub"))
  "oidcGroupsClaim" (toString (dig "groupsClaim" "" $authz))
  "oidcUsernamePrefix" (toString (dig "usernamePrefix" "" $authz))
  "oidcGroupsPrefix" (toString (dig "groupsPrefix" "" $authz))
  "authorizationMode" "kubernetes"
  "namespaceSelector" (toString (dig "namespaceSelector" "" $authz))
  "includeNamespaces" (dig "includeNamespaces" list $authz)
  "serviceAccountAudience" (include "agent-platform.kagent.tokenAudience" .)
  "allowedServiceAccounts" $callers
  "sessionReader" (toString (dig "sessionReaderServiceAccount" "" $authz))
  "chartRelease" (include "agent-platform.semverRangeFloor" $range) | toJson -}}
{{- end -}}
{{- end -}}

{{/*
The kagent release's harnesses map, from this chart's kagent.harness (the
platform Harness) and kagent.harnesses (further Harnesses):
- enabled: whether any Harness renders (harness.create, or a kagent.harnesses
  entry the kagent chart renders);
- snapshotLocation: the derived store location (agent-platform.kagent
  .snapshotLocation, in "derived"), else harness.snapshotLocation;
- kagent: the platform Harness, named kagent (every Agent's harnessRef), on
  with harness.create, with harness.compaction, harness.env and harness.image
  when set;
- claude, codex: the first kagent.harnesses entry of that runtime, under the
  entry's name, off without one; every other entry goes to additional;
- every claude Harness carries CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
  unless its env names it.
A runtime: byo entry (omp) is left out: the kagent chart renders no BYO
Harness, the connectivity release does (kagent/byo-harnesses.yaml). Any other
runtime fails the render.
Usage: include "agent-platform.kagent.harnesses" (dict "kagent" $kagentBlock "derived" $derivedHarnesses) | fromJson
*/}}
{{- define "agent-platform.kagent.harnesses" -}}
{{- $h := dig "harness" dict .kagent | default dict -}}
{{- $create := ne (toString (dig "create" true $h)) "false" -}}
{{- $out := dict -}}
{{- with (dig "snapshotLocation" "" .derived | default (dig "snapshotLocation" "" $h)) -}}
{{- $_ := set $out "snapshotLocation" . -}}
{{- end -}}
{{- $platform := dict "enabled" $create "name" "kagent" -}}
{{- range $k := list "compaction" "env" "image" -}}
{{- with index $h $k -}}{{- $_ := set $platform $k (deepCopy .) -}}{{- end -}}
{{- end -}}
{{- $_ := set $out "kagent" $platform -}}
{{- $_ := set $out "claude" (dict "enabled" false) -}}
{{- $_ := set $out "codex" (dict "enabled" false) -}}
{{- $additional := list -}}
{{- $builtin := dict -}}
{{- range $entry := (dig "harnesses" list .kagent | default list) -}}
{{- $runtime := toString ($entry.runtime | default "claude") -}}
{{- if not (has $runtime (list "kagent" "claude" "codex" "byo")) -}}
{{- fail (printf "kagent.harnesses entry %q has runtime %s: a Harness runs the kagent, claude, codex or byo runtime" (toString $entry.name) $runtime) -}}
{{- end -}}
{{- if ne $runtime "byo" -}}
{{- $e := deepCopy $entry -}}
{{- if eq $runtime "claude" -}}
{{- $env := $e.env | default list -}}
{{- $named := false -}}
{{- range $env -}}{{- if eq .name "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" -}}{{- $named = true -}}{{- end -}}{{- end -}}
{{- if not $named -}}{{- $_ := set $e "env" (append $env (dict "name" "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" "value" "1")) -}}{{- end -}}
{{- end -}}
{{- if and (has $runtime (list "claude" "codex")) (not (hasKey $builtin $runtime)) -}}
{{- $_ := set $builtin $runtime true -}}
{{- $_ := set $out $runtime (merge (omit $e "runtime") (dict "enabled" true)) -}}
{{- else -}}
{{- $_ := set $e "runtime" $runtime -}}
{{- $additional = append $additional $e -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $_ := set $out "additional" $additional -}}
{{- $_ := set $out "enabled" (or $create (gt (len $builtin) 0) (gt (len $additional) 0)) -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The kagent release's telemetry settings, from this chart's kagent.otel once
the shape has resolved it: config.telemetry (the controller's export) and
config.runtimeDefaults.telemetry (the agents'), each signal that is on with
its endpoint (a signal's own, else exporter.otlp.endpoint, with http:// when
it names no scheme), protocol and timeout (exporter.otlp.timeout, in
milliseconds, as seconds). A signal that is off is left out. {} with neither
on.
Usage: include "agent-platform.kagent.telemetry" $kagentBlock | fromJson
*/}}
{{- define "agent-platform.kagent.telemetry" -}}
{{- $otel := dig "otel" dict . | default dict -}}
{{- $otlp := dig "exporter" "otlp" dict $otel | default dict -}}
{{- $telemetry := dict -}}
{{- range $signal := list "traces" "logs" -}}
{{- if eq (toString (dig $signal "enabled" false $otel)) "true" -}}
{{- $endpoint := dig $signal "endpoint" "" $otel | default (dig "endpoint" "" $otlp) | toString | trim -}}
{{- if and $endpoint (ne $endpoint "auto") -}}
{{- if not (regexMatch "^https?://" $endpoint) -}}{{- $endpoint = printf "http://%s" $endpoint -}}{{- end -}}
{{- $s := dict "endpoint" $endpoint -}}
{{- with (dig "protocol" "" $otlp | toString) -}}{{- if ne . "auto" -}}{{- $_ := set $s "protocol" . -}}{{- end -}}{{- end -}}
{{- with (dig "timeout" "" $otlp | toString) -}}
{{- if regexMatch "^[0-9]+$" . -}}{{- $_ := set $s "timeout" (printf "%ss" (divf (float64 .) 1000.0 | toString)) -}}{{- end -}}
{{- end -}}
{{- $_ := set $telemetry $signal $s -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $telemetry -}}
{{- dict "telemetry" $telemetry "runtimeDefaults" (dict "telemetry" (deepCopy $telemetry)) | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/*
Fail the render when kagent.substrateWorkerPool.template would not reach the
cluster as written (giantswarm/agent-platform#457, #472). The kagent chart
forwards the template verbatim into WorkerPool.spec.template (toYaml), and the
WorkerPool CRD is a structural schema without preserve-unknown-fields, so what
the schema does not know is PRUNED at admission — the values look applied and
do nothing — and what it knows but cannot type fails only when helm-controller
applies the kagent release, on every installation that carries it. Named here,
at the render, instead:
  - a nodeSelector value that is not a string — the CPU generation pin written
    `karpenter.k8s.aws/instance-generation: 6` instead of "6" (nodeSelector is
    map[string]string);
  - `topologySpreadConstraints` and `podAntiAffinity`, which the Substrate line
    carries only from the release agent-platform.substrate.workerPoolSpreadFloor
    names (1.0.0), and `podAffinity`, only from
    agent-platform.substrate.workerPoolAffinityFloor (1.3.0): refused while
    components.substrate.versionRange's floor is below the key's release,
    forwarded verbatim from it on;
  - any other key WorkerPool.spec.template does not have (labels, annotations,
    nodeSelector, tolerations, priorityClassName, nodeAffinity, resources are
    the fields of the pinned line; a typo such as `nodeSelectors` would be
    pruned in silence);
  - a resources.limits.memory that holds no actor: a gVisor worker's capacity
    is its memory limit less the 64Mi it keeps, and Substrate books an actor's
    whole limit (kagent.config.runtimeDefaults.memory, or a Harness's
    resources.memory), so a smaller worker places no actor at all.
*/}}
{{- define "agent-platform.validateWorkerPool" -}}
{{- $template := dig "substrateWorkerPool" "template" (dict) .Values.kagent -}}
{{- $known := list "labels" "annotations" "nodeSelector" "tolerations" "priorityClassName" "nodeAffinity" "resources" -}}
{{- $spread := include "agent-platform.substrate.workerPoolSpreadFloor" . -}}
{{- $gated := dict "topologySpreadConstraints" $spread "podAntiAffinity" $spread "podAffinity" (include "agent-platform.substrate.workerPoolAffinityFloor" .) -}}
{{- $range := dig "substrate" "versionRange" "" .Values.components -}}
{{- $floor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" $range) "" -}}
{{- range $key, $value := $template -}}
{{- if hasKey $gated $key -}}
{{- $spreadFloor := get $gated $key -}}
{{- if not $spreadFloor -}}
{{- fail (printf "kagent.substrateWorkerPool.template.%s is set, but no release of the Substrate line (components.substrate.versionRange %q, giantswarm/substrate) carries WorkerPool.spec.template.%s yet: the apiserver prunes the value silently (the CRD is a structural schema), so the render refuses it until the release that carries the field is out (giantswarm/agent-platform#472, giantswarm/giantswarm#37797); remove the key" $key $range $key) -}}
{{- else if not $floor -}}
{{- fail (printf "kagent.substrateWorkerPool.template.%s needs the Substrate line at %s or later (the release whose WorkerPool CRD carries spec.template.%s), and components.substrate.versionRange %q has no floor to check that against: pin a range with a >= floor (README \"Agent Substrate\") or remove the key" $key $spreadFloor $key $range) -}}
{{- else if lt ((semver $floor).Compare (semver $spreadFloor)) 0 -}}
{{- fail (printf "kagent.substrateWorkerPool.template.%s needs the Substrate line at %s or later (the release whose WorkerPool CRD carries spec.template.%s), and components.substrate.versionRange %q has the floor %s: below it the apiserver prunes the value silently. Move components.substrate.versionRange and components.substrate-crds.versionRange to that release (with the kagent pin, README \"Agent Substrate\") or remove the key" $key $spreadFloor $key $range $floor) -}}
{{- end -}}
{{- else if not (has $key $known) -}}
{{- fail (printf "kagent.substrateWorkerPool.template.%s is not a WorkerPool.spec.template field of the Substrate line (labels, annotations, nodeSelector, tolerations, priorityClassName, nodeAffinity, resources): the apiserver would prune it silently; remove or rename the key" $key) -}}
{{- end -}}
{{- end -}}
{{- range $key, $value := dig "nodeSelector" (dict) $template -}}
{{- if not (kindIs "string" $value) -}}
{{- fail (printf "kagent.substrateWorkerPool.template.nodeSelector.%s is %v (%s), not a string: a nodeSelector value is a string (WorkerPool.spec.template.nodeSelector is map[string]string), so quote it — the CPU generation pin is karpenter.k8s.aws/instance-generation: \"6\"" $key $value (kindOf $value)) -}}
{{- end -}}
{{- end -}}
{{- with dig "resources" "limits" "memory" "" $template -}}
{{- $limit := . -}}
{{- $worker := include "agent-platform.memoryBytes" (dict "value" . "key" "kagent.substrateWorkerPool.template.resources.limits.memory") | int64 -}}
{{- $actors := list (list "kagent.config.runtimeDefaults.memory" (dig "config" "runtimeDefaults" "memory" "1Gi" $.Values.kagent)) -}}
{{- with dig "harness" "resources" "memory" "" $.Values.kagent -}}
{{- $actors = append $actors (list "kagent.harness.resources.memory" .) -}}
{{- end -}}
{{- range $i, $h := (dig "harnesses" (list) $.Values.kagent) -}}
{{- with dig "resources" "memory" "" $h -}}
{{- $actors = append $actors (list (printf "kagent.harnesses[%d].resources.memory" $i) .) -}}
{{- end -}}
{{- end -}}
{{- range $actors -}}
{{- $actor := include "agent-platform.memoryBytes" (dict "value" (index . 1) "key" (index . 0)) | int64 -}}
{{- if lt $worker (add $actor 67108864) -}}
{{- fail (printf "kagent.substrateWorkerPool.template.resources.limits.memory %v holds no actor of %s %v: a worker's capacity is its memory limit less the 64Mi it keeps, and Substrate books an actor's whole limit, so no session would be placed (giantswarm/giantswarm#39980). Raise the worker's limit to at least %dMi, or lower the actor's" $limit (index . 0) (index . 1) (add (div (add $actor 1048575) 1048576) 64)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
A Kubernetes memory quantity (dict "value" "key") in bytes: a plain or decimal
number with no suffix, a binary (Ki, Mi, Gi, Ti) or a decimal (k, M, G, T)
suffix. Anything else fails the render naming the key.
*/}}
{{- define "agent-platform.memoryBytes" -}}
{{- $q := toString .value -}}
{{- if not (regexMatch "^[0-9]+(\\.[0-9]+)?(Ki|Mi|Gi|Ti|k|M|G|T)?$" $q) -}}
{{- fail (printf "%s %q is not a memory quantity this chart reads (a number with an optional Ki, Mi, Gi, Ti, k, M, G or T suffix)" .key $q) -}}
{{- end -}}
{{- $units := dict "" 1 "Ki" 1024 "Mi" 1048576 "Gi" 1073741824 "Ti" 1099511627776 "k" 1000 "M" 1000000 "G" 1000000000 "T" 1000000000000 -}}
{{- $suffix := regexFind "[A-Za-z]+$" $q -}}
{{- $number := trimSuffix $suffix $q -}}
{{- mulf (float64 $number) (get $units $suffix) | floor | int64 -}}
{{- end -}}

{{/*
Fail the render when a component's on/off toggle is still set the old way, inside
the component's own values block. Those blocks are additionalProperties: true, so
a leftover `enabled` key validates and is then ignored — the component silently
falls back to the `components.<name>.enabled` default, which is off for five of
the six. This turns that into a loud failure naming the new key.
Neither this chart nor the connectivity chart has a Helm dependency, so no chart
default is ever coalesced into these blocks: a legacy key can only be the
operator's and is reported whatever its value, whether the component is on or
off. (An umbrella that feeds these blocks to real Helm dependencies sees
klaus-gateway's own `enabled: true` default coalesced in while that dependency is
on and has to special-case it; nothing here does.) The removed `mcps:` block
needs no entry: the root schema rejects it already.
*/}}
{{- define "agent-platform.validateRemovedComponents" -}}
{{- /* The classic KServe controller (InferenceService, ClusterServingRuntime)
went with the classic serving path: every served model is an
LLMInferenceService on the llm-d control plane (components.kserve-llmisvc-crd,
kserve-llmisvc-resources, kserve-runtime-configs). A roster entry or a values
block for the removed components is refused, not ignored — an entry without a
chart would otherwise pass as a feature switch and silently install nothing
where the operator asked for a controller. */ -}}
{{- $found := list -}}
{{- range $name := list "kserve-crd" "kserve-resources" -}}
{{- if hasKey ($.Values.components | default dict) $name -}}
{{- $found = append $found (printf "components.%s" $name) -}}
{{- end -}}
{{- if hasKey $.Values $name -}}
{{- $found = append $found (printf "%s (the chart's values block)" $name) -}}
{{- end -}}
{{- end -}}
{{- with $found -}}
{{- fail (printf "the classic KServe controller was removed with the classic InferenceService serving path and its keys are refused: %s. The llm-d control plane is components.kserve-llmisvc-crd + components.kserve-llmisvc-resources (which renders the shared inferenceservice-config, Issuer and ClusterStorageContainer itself) + components.kserve-runtime-configs; drop the keys (see UPGRADE.md)" (join ", " .)) -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.validateRemovedBackstageKeys" -}}
{{- /* The backstage block takes any key (its schema skips properties), and a key
outside components.backstage.omitKeys reaches the backstage chart, whose schema
rejects it only when its HelmRelease installs; refused here instead. */ -}}
{{- if hasKey ($.Values.backstage | default dict) "catalogs" -}}
{{- fail "backstage.catalogs is removed (giantswarm/backstage-catalogs#705): the portal creates agents through agent-manager's MCP tools and registers no agent-deployment scaffolder template. Remove backstage.catalogs from the values." -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.validateRemovedModelKeys" -}}
{{- /* The kagent block takes any key (its schema skips properties), so a
removed key would pass the schema and be forwarded or ignored in silence;
refused here instead. */ -}}
{{- $found := list -}}
{{- range list "providers" "defaultModelConfig" "modelConfigs" -}}
{{- if hasKey ($.Values.kagent | default dict) . -}}
{{- $found = append $found (printf "kagent.%s" .) -}}
{{- end -}}
{{- end -}}
{{- with $found -}}
{{- fail (printf "%s: removed, the chart declares no model. Declare each model as a ModelConfig object (api.kagent.dev/v1alpha3) in GitOps next to the agents, and annotate the namespace's default agent-platform.giantswarm.io/is-default-model-config: \"true\"; remove the keys from the values (see UPGRADE.md)" (join ", " .)) -}}
{{- end -}}
{{- end -}}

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
The kagent line ships its CRDs as the kagent-crds chart (a roster entry the
kagent release dependsOn, the kserve-llmisvc-crd shape). kagent on with kagent-crds off
would install a controller without its CRDs and fail every kagent CR the
connectivity release renders at apply time ("no matches for kind"); refuse it
at render time instead.
*/}}
{{/*
In the one ingress topology the public /mcp reaches the agentgateway data
plane, whose only route to muster is the hostless HTTPRoute the
agent-platform-mcps release renders (viaMuster). muster on with that release
off would install a /mcp that reaches nothing; refuse it at render time.
*/}}
{{- define "agent-platform.validateMusterRoute" -}}
{{- if and (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) "true")
           (ne (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-platform-mcps")) "true") -}}
{{- fail "components.agent-platform-mcps.enabled must be true while muster is on: its HTTPRoute is the agentgateway data plane's only route to muster, so /mcp would reach nothing" -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.validateKagentCrds" -}}
{{- if and (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) "true")
           (ne (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent-crds")) "true") -}}
{{- fail "components.kagent.enabled is true but components.kagent-crds.enabled is not: the kagent line ships its CRDs as the kagent-crds chart, which the kagent release and the connectivity release's kagent CRs depend on; turn both on" -}}
{{- end -}}
{{- end -}}

{{/*
The platform runs neither kagent's built-in tool server (kagent-tools, an
image on ghcr.io) nor kmcp: muster-registered MCP servers cover them. An
installation that turns one on is told at render time. So is one that turns on kagent.uiRoute or kagent.oauth2-proxy while the
kagent UI is off (kagent.ui.enabled).
*/}}
{{- define "agent-platform.validateKagentSubcharts" -}}
{{- range $sub := list "kagent-tools" "kmcp" -}}
{{- if dig $sub "enabled" false ($.Values.kagent | default dict) -}}
{{- fail (printf "kagent.%s.enabled is true, but the platform does not run %s; muster-registered MCP servers cover it — turn it off" $sub $sub) -}}
{{- end -}}
{{- end -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- if not (eq (toString (dig "ui" "enabled" true $kagent)) "true") -}}
{{- range $key := list "uiRoute" "oauth2-proxy" -}}
{{- if dig $key "enabled" false $kagent -}}
{{- fail (printf "kagent.%s.enabled is true while kagent.ui.enabled is false: there is no kagent UI to route to or sign in to — turn it off" $key) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Workspaces are one switch, workspaces.enabled: the workspace-manager component
follows it, and so does every later workspace piece. An explicit
components.workspace-manager.enabled that disagrees with the switch fails the
render, either way round. The switch on with the kagent component off fails
the render too: the workspaces' namespace is kagent's (every Session runs and
mounts its workspace there), so the workspace-manager release would apply its
sync ServiceAccount and Roles into a namespace that does not exist. With the
switch on, every credential of the
workspace-manager block is a Secret reference ({name, key}), never a value:
the provider instances' (any key of a provider's values named privateKey,
clientSecret, secret, token, password or apiKey, at any depth) and the grant
signing key.
*/}}
{{- define "agent-platform.validateWorkspaces" -}}
{{- $on := (.Values.workspaces | default dict).enabled | default false -}}
{{- $c := index .Values.components "workspace-manager" | default dict -}}
{{- if and (hasKey $c "enabled") (ne (toString $c.enabled) (toString $on)) -}}
{{- fail (printf "components.workspace-manager.enabled is %v but workspaces.enabled is %v: workspaces are one switch — set workspaces.enabled and leave components.workspace-manager.enabled unset" $c.enabled $on) -}}
{{- end -}}
{{- if $on -}}
{{- if ne (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) "true" -}}
{{- fail "workspaces.enabled is true but components.kagent.enabled is not: workspaces need the agents — they live in the kagent namespace, where every Session runs and mounts its workspace, and the workspace-manager's sync ServiceAccount, Roles and volumes go there; turn components.kagent.enabled on, or workspaces off" -}}
{{- end -}}
{{- include "agent-platform.workspaces.storage.validate" . -}}
{{- include "agent-platform.workspaces.substrate.validate" . -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- $names := dict -}}
{{- range $i, $p := ($wm.providers | default list) -}}
{{- if not (kindIs "map" $p) -}}
{{- fail (printf "workspace-manager.providers[%d] is not a map: a provider instance is {name, kind, values}" $i) -}}
{{- end -}}
{{- $name := toString ($p.name | default "") -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" $name) -}}
{{- fail (printf "workspace-manager.providers[%d].name %q is not a DNS label: it is the name workspaces and sign-ins refer to" $i $name) -}}
{{- end -}}
{{- if hasKey $names $name -}}
{{- fail (printf "workspace-manager.providers[%d].name %q is a duplicate: every provider instance has a name of its own" $i $name) -}}
{{- end -}}
{{- $_ := set $names $name true -}}
{{- if not $p.kind -}}
{{- fail (printf "workspace-manager.providers[%d] (%s) names no kind" $i $name) -}}
{{- end -}}
{{- if eq (toString $p.kind) "gitlab" -}}
{{- $range := dig "workspace-manager" "versionRange" "" $.Values.components -}}
{{- $wmFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" $range | default "0.0.0") "" -}}
{{- $gitlabFloor := include "agent-platform.workspaceManager.gitlabFloor" $ -}}
{{- if lt ((semver $wmFloor).Compare (semver $gitlabFloor)) 0 -}}
{{- fail (printf "workspace-manager.providers[%d] (%s) is of kind gitlab, which workspace-manager has from %s on, but components.workspace-manager.versionRange (%s) admits earlier releases, whose manager refuses the kind at start: raise its floor to %s" $i $name $gitlabFloor $range $gitlabFloor) -}}
{{- end -}}
{{- end -}}
{{- include "agent-platform.workspaces.secretRefs" (dict "node" ($p.values | default dict) "at" (printf "workspace-manager.providers[%d].values" $i)) -}}
{{- end -}}
{{- with dig "grant" "signingKey" dict $wm -}}
{{- include "agent-platform.workspaces.secretRef" (dict "ref" . "at" "workspace-manager.grant.signingKey") -}}
{{- end -}}
{{- include "agent-platform.workspaces.organizations.validate" . -}}
{{- end -}}
{{- end -}}

{{/*
The guards of workspaces.organizations, the Organizations whose members manage
workspaces, run while workspaces are on: each entry a map with a DNS-label name
(the Organization's) that no other entry has, and at least one member group,
each a non-empty string. The list is the one source the workspace-manager's
organizations map is derived from: an own workspace-manager.organizations fails.
The manager writes every workspace object as its own ServiceAccount, through
the component chart's Role and RoleBinding in the kagent namespace, so
workspace-manager.rbac.create false fails too. Emits nothing; fails naming the
path.
*/}}
{{- define "agent-platform.workspaces.organizations.validate" -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- if $wm.organizations -}}
{{- fail "workspace-manager.organizations is set: the Organizations and their members are workspaces.organizations [{name, memberGroups, memberEmails, memberDomains}], which the meta chart forwards as the workspace-manager's organizations map; move them there and leave workspace-manager.organizations unset" -}}
{{- end -}}
{{- if eq (toString (dig "rbac" "create" true $wm)) "false" -}}
{{- fail "workspace-manager.rbac.create is false: the workspace-manager writes every Workspace, its volume and its sync Jobs in the kagent namespace as its own ServiceAccount, which only the component chart's Role and RoleBinding there allow, and members are bound to nothing; leave workspace-manager.rbac.create unset" -}}
{{- end -}}
{{- $names := dict -}}
{{- range $i, $o := ((.Values.workspaces | default dict).organizations | default list) -}}
{{- if not (kindIs "map" $o) -}}
{{- fail (printf "workspaces.organizations[%d] is not a map: an Organization is {name, memberGroups, memberEmails, memberDomains}" $i) -}}
{{- end -}}
{{- $name := toString ($o.name | default "") -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" $name) -}}
{{- fail (printf "workspaces.organizations[%d].name %q is not a DNS label: it is the Organization's name, which every workspace records" $i $name) -}}
{{- end -}}
{{- if hasKey $names $name -}}
{{- fail (printf "workspaces.organizations[%d].name %q is a duplicate: an Organization is listed once, with every group of its members" $i $name) -}}
{{- end -}}
{{- $_ := set $names $name true -}}
{{- $groups := $o.memberGroups | default list -}}
{{- $emails := $o.memberEmails | default list -}}
{{- $domains := $o.memberDomains | default list -}}
{{- if not (or $groups $emails $domains) -}}
{{- fail (printf "workspaces.organizations[%d] (%s) has no members: an Organization without memberGroups, memberEmails or memberDomains has no members, so nobody could manage its workspaces; name the groups of the forwarded identity, or the verified emails or email domains, that make a caller a member, or remove the entry" $i $name) -}}
{{- end -}}
{{- range $j, $g := $groups -}}
{{- if not (toString ($g | default "")) -}}
{{- fail (printf "workspaces.organizations[%d] (%s).memberGroups[%d] is empty: a member group is a group name of the forwarded identity" $i $name $j) -}}
{{- end -}}
{{- end -}}
{{- range $j, $e := $emails -}}
{{- if not (regexMatch "^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$" (toString ($e | default ""))) -}}
{{- fail (printf "workspaces.organizations[%d] (%s).memberEmails[%d] %q is not an email address: a member email is the verified email of the forwarded identity, e.g. jane@example.com" $i $name $j (toString ($e | default ""))) -}}
{{- end -}}
{{- end -}}
{{- range $j, $d := $domains -}}
{{- if not (regexMatch "^[^@\\s]+\\.[^@\\s]+$" (toString ($d | default ""))) -}}
{{- fail (printf "workspaces.organizations[%d] (%s).memberDomains[%d] %q is not an email domain: a member domain is what follows the @ of a verified email, without the @, e.g. example.com" $i $name $j (toString ($d | default ""))) -}}
{{- end -}}
{{- end -}}
{{- if or $emails $domains -}}
{{- $range := dig "workspace-manager" "versionRange" "" $.Values.components -}}
{{- $wmFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" $range | default "0.0.0") "" -}}
{{- $emailFloor := include "agent-platform.workspaceManager.memberEmailsFloor" $ -}}
{{- if lt ((semver $wmFloor).Compare (semver $emailFloor)) 0 -}}
{{- fail (printf "workspaces.organizations[%d] (%s) names memberEmails or memberDomains, which workspace-manager has from %s on, but components.workspace-manager.versionRange (%s) admits earlier releases, whose closed values schema refuses them: raise its floor to %s, or name memberGroups only" $i $name $emailFloor $range $emailFloor) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The workspace-manager's organizations map, {<name>: {memberGroups,
memberEmails, memberDomains}}, from workspaces.organizations, as JSON, each
member field only when the entry names it; empty ({}) without Organizations.
For a validated list only.
*/}}
{{- define "agent-platform.workspaces.organizations" -}}
{{- $out := dict -}}
{{- range $o := ((.Values.workspaces | default dict).organizations | default list) -}}
{{- $members := dict -}}
{{- range $key := list "memberGroups" "memberEmails" "memberDomains" -}}
{{- $vals := list -}}
{{- range (get $o $key | default list) -}}{{- $vals = append $vals (toString .) -}}{{- end -}}
{{- with $vals -}}{{- $_ := set $members $key . -}}{{- end -}}
{{- end -}}
{{- $_ := set $out (toString $o.name) $members -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
Walk a provider's values: every key that names a credential holds a Secret
reference. Emits nothing; fails naming the path.
*/}}
{{- define "agent-platform.workspaces.secretRefs" -}}
{{- $at := .at -}}
{{- range $k, $v := .node -}}
{{- if has (lower $k) (list "privatekey" "clientsecret" "secret" "token" "password" "apikey") -}}
{{- include "agent-platform.workspaces.secretRef" (dict "ref" $v "at" (printf "%s.%s" $at $k)) -}}
{{- else if kindIs "map" $v -}}
{{- include "agent-platform.workspaces.secretRefs" (dict "node" $v "at" (printf "%s.%s" $at $k)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.workspaces.secretRef" -}}
{{- $r := .ref -}}
{{- if not (and (kindIs "map" $r) $r.name $r.key (eq (len (keys $r)) 2)) -}}
{{- fail (printf "%s is a credential: it takes a Secret reference {name, key} of a Secret in the platform's namespace, never the value (the value would land in clear text in the workspace-manager HelmRelease and in Helm release storage)" .at) -}}
{{- end -}}
{{- end -}}

{{/*
The template-time guards of the workspace storage (workspaces.storage,
giantswarm/agent-platform#900), run while workspaces are on, by this chart and
by the connectivity chart alike (its templates/workspaces/_helpers.tpl carries
the same definition): the class is named; a rendered class names a preset and
the preset's required input; the azureFiles preset keeps protocol nfs, since
an SMB share does not serve git. Emits nothing; fails naming the key.
*/}}
{{- define "agent-platform.workspaces.storage.validate" -}}
{{- $storage := dig "storage" dict (.Values.workspaces | default dict) -}}
{{- if not ($storage.storageClassName | default "") -}}
{{- fail "workspaces.enabled is true but workspaces.storage.storageClassName is empty: a workspace is one read-write-many volume (bare mirrors and a directory per Session, used by git), claimed from a StorageClass that keeps POSIX semantics — Amazon EFS, Azure Files over NFS 4.1, an NFS server — which a cluster rarely has by default; leave the default, workspaces-rwx, the name every installation gives the class it provides, name a class of another name it provides, or name a new one and set workspaces.storage.storageClass.create with a preset to render it" -}}
{{- end -}}
{{- $sc := $storage.storageClass | default dict -}}
{{- if $sc.create -}}
{{- $preset := toString ($sc.preset | default "") -}}
{{- if not (has $preset (list "efs" "azureFiles" "nfs")) -}}
{{- fail (printf "workspaces.storage.storageClass.create is true but workspaces.storage.storageClass.preset is %q: the presets are efs (Amazon EFS, an access point per volume), azureFiles (Azure Files over NFS 4.1) and nfs (an NFS server through the NFS CSI driver)" $preset) -}}
{{- end -}}
{{- if and (eq $preset "efs") (not (dig "efs" "fileSystemId" "" $sc)) -}}
{{- fail "workspaces.storage.storageClass.preset is efs but workspaces.storage.storageClass.efs.fileSystemId is empty: every volume is an access point on that file system (fs-…), which the installation provides" -}}
{{- end -}}
{{- if and (eq $preset "nfs") (not (dig "nfs" "server" "" $sc)) -}}
{{- fail "workspaces.storage.storageClass.preset is nfs but workspaces.storage.storageClass.nfs.server is empty: every volume is a directory of that server's export (nfs.share)" -}}
{{- end -}}
{{- $protocol := toString (dig "parameters" "protocol" "nfs" $sc) -}}
{{- if and (eq $preset "azureFiles") (ne $protocol "nfs") -}}
{{- fail (printf "workspaces.storage.storageClass.parameters.protocol is %q on the azureFiles preset: an Azure Files share over SMB fixes every file's mode at mount and has no symbolic links, so git does not work on it; the workspaces need protocol nfs, the preset's own" $protocol) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The template-time guards of Substrate's workspace driver
(workspaces.substrate.csiDriver, giantswarm/agent-platform#888), run while
workspaces are on, by this chart and by the connectivity chart alike (its templates/workspaces/_helpers.tpl
carries the same definition): a driver without a name sets nothing; one with a
name has a controller endpoint with a port (the network policy admits it); TLS
takes Substrate's pod identity, the CSIDriverConfig's only client certificate;
a class rendered from a preset is provisioned by that driver. Emits
nothing; fails naming the key.
*/}}
{{- define "agent-platform.workspaces.substrate.validate" -}}
{{- $csi := dig "substrate" "csiDriver" dict (.Values.workspaces | default dict) -}}
{{- $name := toString ($csi.name | default "") -}}
{{- $endpoint := toString ($csi.controllerEndpoint | default "") -}}
{{- if not $name -}}
{{- if or $endpoint ($csi.nodeSocketOverride | default "") ($csi.tls | default dict).serverName -}}
{{- fail "workspaces.substrate.csiDriver.name is empty but other csiDriver keys are set: the CSIDriverConfig is named after the driver and renders only with a name; name the workspace StorageClass's provisioner, or unset the driver's keys" -}}
{{- end -}}
{{- else -}}
{{- if not (regexMatch "^(tcp|dns)://.+:[0-9]+$" $endpoint) -}}
{{- fail (printf "workspaces.substrate.csiDriver.controllerEndpoint is %q: Substrate's ate-api-server calls the driver's controller service at tcp://<host>:<port> or dns://<host>:<port>, and the network policy admits that port" $endpoint) -}}
{{- end -}}
{{- $tls := $csi.tls | default dict -}}
{{- if and $tls.enabled (not $tls.usePodIdentity) -}}
{{- fail "workspaces.substrate.csiDriver.tls.enabled is true but tls.usePodIdentity is not: Substrate presents its own pod identity to the controller endpoint, the only client certificate a CSIDriverConfig takes" -}}
{{- end -}}
{{- end -}}
{{- include "agent-platform.workspaces.csiCompanion.validate" . -}}
{{- $resolved := toString ((include "agent-platform.workspaces.csiDriver.resolved" . | fromJson).name | default "") -}}
{{- if $resolved -}}
{{- $sc := dig "storage" "storageClass" dict (.Values.workspaces | default dict) -}}
{{- $provisioner := get (dict "efs" "efs.csi.aws.com" "azureFiles" "file.csi.azure.com" "nfs" "nfs.csi.k8s.io") (toString ($sc.preset | default "")) -}}
{{- if and $sc.create (ne $provisioner $resolved) -}}
{{- fail (printf "workspaces.substrate.csiDriver.name (%s) differs from the provisioner of the workspace StorageClass rendered from preset %s (%s): Substrate mounts a workspace's volume through the driver that provisioned it" $resolved $sc.preset $provisioner) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The CSI companion's guards and the registration derived from it
(giantswarm/agent-platform#889), the connectivity chart's definitions
(templates/workspaces/_helpers.tpl there), carried here so the meta chart
refuses the same values the connectivity release would: a companion names a
preset of the driver it stands in for; a csiDriver named beside it is that
driver; the proxy admits one SPIFFE identity; the node socket is under the
kubelet's plugins directory. The resolved registration is the installation's
own csiDriver while its name is set, else the companion's driver.
*/}}
{{- define "agent-platform.workspaces.csiCompanion.enabled" -}}
{{- if and (dig "enabled" false (.Values.workspaces | default dict)) (dig "substrate" "csiCompanion" "enabled" false (.Values.workspaces | default dict)) }}true{{ end -}}
{{- end -}}

{{- define "agent-platform.workspaces.csiCompanion.presets" -}}
{{- dict
  "efs" (dict "provisioner" "efs.csi.aws.com")
  "azureFiles" (dict "provisioner" "file.csi.azure.com")
  | toJson -}}
{{- end -}}

{{- define "agent-platform.workspaces.csiCompanion.validate" -}}
{{- if include "agent-platform.workspaces.csiCompanion.enabled" . -}}
{{- $c := dig "substrate" "csiCompanion" dict (.Values.workspaces | default dict) -}}
{{- $preset := toString ($c.preset | default "") -}}
{{- $presets := include "agent-platform.workspaces.csiCompanion.presets" . | fromJson -}}
{{- if not (hasKey $presets $preset) -}}
{{- fail (printf "workspaces.substrate.csiCompanion.enabled is true but workspaces.substrate.csiCompanion.preset is %q: the companion runs the cluster's file driver for Substrate — efs (Amazon EFS, efs.csi.aws.com) or azureFiles (Azure Files over NFS, file.csi.azure.com); name the driver the workspace StorageClass is provisioned with" $preset) -}}
{{- end -}}
{{- $provisioner := (get $presets $preset).provisioner -}}
{{- $own := toString (dig "substrate" "csiDriver" "name" "" (.Values.workspaces | default dict)) -}}
{{- if and $own (ne $own $provisioner) -}}
{{- fail (printf "workspaces.substrate.csiDriver.name (%s) is not the driver of the CSI companion's preset %s (%s): Substrate registers one driver for the workspace volumes; set the companion's preset to that driver, or leave csiDriver.name empty and the registration is derived from the companion" $own $preset $provisioner) -}}
{{- end -}}
{{- $identity := toString (dig "proxy" "clientIdentity" "spiffe://cluster.local/ns/ate-system/sa/ate-api-server" $c) -}}
{{- if not (hasPrefix "spiffe://" $identity) -}}
{{- fail (printf "workspaces.substrate.csiCompanion.proxy.clientIdentity is %q: the proxy admits the client certificate that carries this SPIFFE ID, ate-api-server's (spiffe://<trust domain>/ns/<namespace>/sa/ate-api-server)" $identity) -}}
{{- end -}}
{{- $socketDir := toString (dig "node" "socketDir" "/var/lib/kubelet/plugins/agent-platform-csi-companion" $c) -}}
{{- if not (hasPrefix "/var/lib/kubelet/plugins/" $socketDir) -}}
{{- fail (printf "workspaces.substrate.csiCompanion.node.socketDir is %q: atelet reaches a node plugin's socket under /var/lib/kubelet/plugins, the directory it mounts" $socketDir) -}}
{{- end -}}
{{- $legacy := and .Values.kyvernoPolicyExceptions.legacy.enabled (eq (include "agent-platform.shape.kyvernoPolicies" .) "true") -}}
{{- $cel := eq (include "agent-platform.shape.kyvernoCelPolicyExceptions" .) "true" -}}
{{- if and .Values.kyvernoPolicyExceptions.enabled (or $legacy $cel) (include "agent-platform.targetSecretName" .) -}}
{{- fail "workspaces.substrate.csiCompanion is on with gitops.target and Kyverno PolicyExceptions: the companion's PolicyExceptions must exist before its workloads, and this chart renders them on its own cluster, not the target; provide them on the target cluster and set kyvernoPolicyExceptions.enabled false, or run the companion without a target" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.workspaces.csiDriver.resolved" -}}
{{- $own := dig "substrate" "csiDriver" dict (.Values.workspaces | default dict) -}}
{{- if and (not ($own.name | default "")) (include "agent-platform.workspaces.csiCompanion.enabled" .) -}}
{{- $preset := toString (dig "substrate" "csiCompanion" "preset" "" (.Values.workspaces | default dict)) -}}
{{- dict "name" ((get (include "agent-platform.workspaces.csiCompanion.presets" . | fromJson) $preset | default dict).provisioner | default "") | toJson -}}
{{- else -}}
{{- $own | toJson -}}
{{- end -}}
{{- end -}}

{{/*
The api.kagent.dev line (kagent 1.3 and later) refuses a database that holds the
1.x schema: its controller exits at start-up, the kagent upgrade times out with
the line's resources half applied, and Helm's rollback cannot undo that in
either direction (giantswarm/agent-platform#857). So the render refuses the
crossing before any component moves while all three hold:
- components.kagent.versionRange admits a release of 1.3 or later (probed at
  1.3.0 and at the start and end of every minor its literals name from 1.3 on,
  so a floor, an exact pin, ~ and ^ are all read);
- the running controller (the Deployment <kagent.fullnameOverride>-controller
  in the kagent namespace) carries a 1.x helm.sh/chart label;
- the controller's database is the one it runs on: the same Secret volume
  mounted at the directory of kagent.database.postgres.urlFile (read from the
  values and from the running Deployment alike; none on either side counts as
  the same) and the same kagent.database.postgres.url (read from the values
  and from the kagent HelmRelease's current spec.values; the URL is compared,
  never printed).
The documented crossings are a fresh postgres.databases entry whose derived
Secret replaces the old one, or, with the bundled Postgres, a
kagent.database.postgres.url naming another database of the instance
(UPGRADE.md).
A first install and an installation already on the line render as before.
Skipped with gitops.target set (the lookups see the installation, not the
target); `lookup` is empty under `helm template`, where the guard is silent.
*/}}
{{- /*
agent-platform.validateKagentDatabase: the kagent chart deploys no PostgreSQL.
kagent on needs the platform's CloudNativePG database (postgres.enabled with
postgres.databases.kagent-v2) or an own connection
(kagent.database.postgres.readWriteConnectionStringSecretRef); anything else
fails the render here instead of leaving the controller without a database.
A urlFile fails unless both logins are named: kagent 2 ignores it, and the
derived Secret can be another database than the one it points at.
*/ -}}
{{- define "agent-platform.validateKagentDatabase" -}}
{{- if eq (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) "true" -}}
{{- $pg := dig "database" "postgres" dict (.Values.kagent | default dict) | default dict -}}
{{- if dig "urlFile" "" $pg -}}
{{- range $k := list "readWriteConnectionStringSecretRef" "ownerConnectionStringSecretRef" -}}
{{- if not (dig "name" "" (get $pg $k | default dict)) -}}
{{- fail (printf "kagent.database.postgres.urlFile is set, which kagent 2 does not read, and kagent.database.postgres.%s is not: kagent would start on the chart's default database, which can be another one than urlFile names. Name the Secret with the database's connection string ({name, key}) in readWriteConnectionStringSecretRef and ownerConnectionStringSecretRef; on the platform's CloudNativePG Cluster it is <postgres.clusterName>-<postgres.databases key>-app, key uri" $k) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $platform := and .Values.postgres.enabled (ne (dig "databases" "kagent-v2" "enabled" true .Values.postgres) false) -}}
{{- if and (not $platform) (not (dig "name" "" (get $pg "readWriteConnectionStringSecretRef" | default dict))) -}}
{{- fail "components.kagent is on without a database: the kagent chart deploys no PostgreSQL. Run kagent on the platform's CloudNativePG database, the supported shape (postgres.enabled: true with postgres.databases.kagent-v2, and the CloudNativePG operator on the cluster or components.cloudnative-pg.enabled: true), or name an own database in kagent.database.postgres.readWriteConnectionStringSecretRef and ownerConnectionStringSecretRef with kagent.config.database.readWrite.role and owner.role" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
"true" while muster's pods mount Substrate certificates the cluster may not issue
yet: muster serves FetchSecret (its values' credentialProvider.enabled) and the
substrate release is not Ready on the cluster the HelmReleases live on. The
signers' ClusterTrustBundles come from the connectivity release's hook and the
certificates from the substrate release, both behind muster (connectivity
dependsOn muster, substrate dependsOn connectivity), so a fresh install and an
in-place switch of workspaces and Substrate on would wait on muster for ever
(giantswarm/agent-platform#1107). Without a cluster to read (an offline render,
a target cluster) it counts as not Ready.
Usage: include "agent-platform.muster.awaitsSubstrate" (dict "root" $root "values" $vals)
*/}}
{{- define "agent-platform.muster.awaitsSubstrate" -}}
{{- if dig "muster" "credentialProvider" "enabled" false .values -}}
{{- $ready := false -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" .root "name" "substrate")) (not (include "agent-platform.targetSecretName" .root)) -}}
{{- $release := lookup "helm.toolkit.fluxcd.io/v2" "HelmRelease" (.root.Values.gitops.namespace | default .root.Release.Namespace) (include "agent-platform.childName" (dict "root" .root "name" "substrate")) -}}
{{- range (dig "status" "conditions" list ($release | default dict)) -}}
{{- if and (eq .type "Ready") (eq .status "True") -}}{{- $ready = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $ready -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.validateKagentLineCrossing" -}}
{{- if and (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) "true") (not (include "agent-platform.targetSecretName" .)) -}}
{{- $range := index .Values.components "kagent" "versionRange" | default "" -}}
{{- $probes := list "1.3.0" -}}
{{- range (regexFindAll "[0-9]+\\.[0-9]+" $range -1) -}}
{{- if semverCompare ">=1.3.0-0" (printf "%s.0" .) -}}
{{- $probes = append (append $probes (printf "%s.0" .)) (printf "%s.99999" .) -}}
{{- end -}}
{{- end -}}
{{- $crosses := false -}}
{{- range $probes }}{{ if semverCompare $range . }}{{ $crosses = true }}{{ end }}{{ end -}}
{{- if $crosses -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $urlFile := dig "database" "postgres" "urlFile" "" $kagent -}}
{{- $ns := include "agent-platform.kagent.namespace" . -}}
{{- $name := printf "%s-controller" ($kagent.fullnameOverride | default "kagent") -}}
{{- with (lookup "apps/v1" "Deployment" $ns $name) -}}
{{- $running := regexFind "^[0-9]+\\.[0-9]+\\.[0-9]+" (trimPrefix "kagent-" (dig "metadata" "labels" "helm.sh/chart" "" .)) -}}
{{- if and $running (semverCompare "<1.3.0-0" $running) -}}
{{- $pod := .spec.template.spec -}}
{{- $mounts := list -}}
{{- range $pod.containers }}{{ $mounts = concat $mounts (.volumeMounts | default list) }}{{ end -}}
{{- $old := include "agent-platform.kagent.databaseSecret" (dict "urlFile" $urlFile "volumes" ($pod.volumes | default list) "mounts" $mounts) -}}
{{- $new := include "agent-platform.kagent.databaseSecret" (dict "urlFile" $urlFile "volumes" (dig "controller" "volumes" list $kagent) "mounts" (dig "controller" "volumeMounts" list $kagent)) -}}
{{- $release := lookup "helm.toolkit.fluxcd.io/v2" "HelmRelease" ($.Values.gitops.namespace | default $.Release.Namespace) (include "agent-platform.childName" (dict "root" $ "name" "kagent")) -}}
{{- $oldUrl := dig "spec" "values" "database" "postgres" "url" "" ($release | default dict) -}}
{{- $newUrl := dig "database" "postgres" "url" "" $kagent -}}
{{- if and (eq $old $new) (eq $oldUrl $newUrl) -}}
{{- fail (printf "components.kagent selects the api.kagent.dev line (%s) while %s/%s runs kagent %s on its 1.x database (Secret %s, kagent.database.postgres.url unchanged): the line's controller refuses the 1.x schema and the upgrade would half-apply. Cross with a fresh database: add a postgres.databases entry for it (e.g. kagent-v3, name kagent_v3, component kagent) and mount its derived Secret <postgres.clusterName>-<key>-app in kagent.controller.volumes in place of %s, or with the bundled Postgres point kagent.database.postgres.url at another database of the instance; then upgrade (UPGRADE.md). Or pin agent-platform below 4.121.0" $range $ns $name $running ($old | default "none") ($old | default "the current one")) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The Secret behind the kagent controller's database URL file: the secretName of
the Secret volume whose mount path is the directory of urlFile. Empty without a
urlFile or without such a volume.
Usage: include "agent-platform.kagent.databaseSecret" (dict "urlFile" <path> "volumes" <list> "mounts" <list>)
*/}}
{{- define "agent-platform.kagent.databaseSecret" -}}
{{- if .urlFile -}}
{{- $dir := dir .urlFile -}}
{{- $volume := "" -}}
{{- range .mounts }}{{ if eq (trimSuffix "/" .mountPath) $dir }}{{ $volume = .name }}{{ end }}{{ end -}}
{{- range .volumes }}{{ if and $volume (eq .name $volume) .secret }}{{ .secret.secretName }}{{ end }}{{ end -}}
{{- end -}}
{{- end -}}

{{/*
Key paths (dot-joined, "block.path") of credentials set INLINE in the values,
joined by ", ". Empty when none is set. Only the paths are emitted, never the
values, so the string is safe to print in a fail message.

A component's credentials belong in a pre-created Secret the component chart
references (kagent oauth2-proxy config.existingSecret, muster
oauth.server.existingSecret / storage.valkey.existingSecret, valkey
auth.usersExistingSecret, klaus-gateway slack.secretName / obo.existingSecret, model-manager, agent-manager and vm-manager
oauth.existingSecret). Set inline, they are forwarded verbatim into that
component's HelmRelease spec.values and into Helm's release storage, readable
by anyone allowed to get HelmReleases there.
*/}}
{{- define "agent-platform.inlineSecretPaths" -}}
{{- $v := .Values -}}
{{- $found := list -}}
{{- /* Fixed paths: the top-level block, then the path inside it. */ -}}
{{- $paths := list
      (list "kagent" (list "oauth2-proxy" "config" "clientSecret"))
      (list "kagent" (list "oauth2-proxy" "config" "cookieSecret"))
      (list "muster" (list "muster" "oauth" "server" "dex" "clientSecret"))
      (list "muster" (list "muster" "oauth" "server" "google" "clientSecret"))
      (list "muster" (list "muster" "oauth" "server" "registrationToken"))
      (list "muster" (list "muster" "oauth" "server" "encryptionKeyValue"))
      (list "muster" (list "muster" "oauth" "server" "storage" "valkey" "password"))
      (list "klausGateway" (list "slack" "botToken"))
      (list "klausGateway" (list "slack" "signingSecret"))
      (list "klausGateway" (list "slack" "appToken"))
      (list "klausGateway" (list "obo" "stateKey"))
      (list "klausGateway" (list "obo" "storeKey"))
      (list "model-manager" (list "oauth" "dex" "clientSecret"))
      (list "agent-manager" (list "oauth" "dex" "clientSecret"))
      (list "vm-manager" (list "oauth" "dex" "clientSecret"))
      (list "cluster-manager" (list "oauth" "dex" "clientSecret"))
      (list "workspace-manager" (list "oauth" "dex" "clientSecret")) -}}
{{- range $paths -}}
{{- $cur := index $v (first .) | default dict -}}
{{- $ok := kindIs "map" $cur -}}
{{- range (last .) -}}
{{- if and $ok (kindIs "map" $cur) (hasKey $cur .) -}}
{{- $cur = index $cur . -}}
{{- else -}}
{{- $ok = false -}}
{{- end -}}
{{- end -}}
{{- if and $ok $cur -}}
{{- $found = append $found (printf "%s.%s" (first .) (join "." (last .))) -}}
{{- end -}}
{{- end -}}
{{- /* Every valkey ACL user: valkey.auth.aclUsers.<user>.password. */ -}}
{{- range $user, $spec := (dig "valkey" "auth" "aclUsers" dict (index $v "valkey" | default dict)) -}}
{{- if and (kindIs "map" $spec) (hasKey $spec "password") (index $spec "password") -}}
{{- $found = append $found (printf "valkey.valkey.auth.aclUsers.%s.password" $user) -}}
{{- end -}}
{{- end -}}
{{- join ", " $found -}}
{{- end -}}

{{/*
gitops.forbidInlineSecrets: fail the render when a credential is set inline.
The message names the key paths only.
*/}}
{{- define "agent-platform.validateInlineSecrets" -}}
{{- if .Values.gitops.forbidInlineSecrets -}}
{{- with (include "agent-platform.inlineSecretPaths" .) -}}
{{- fail (printf "gitops.forbidInlineSecrets is true but these values carry credentials inline, which would land in clear text in the component HelmReleases and in Helm release storage: %s. Move each into a pre-created Secret and reference it (kagent.oauth2-proxy.config.existingSecret, muster.muster.oauth.server.existingSecret and .storage.valkey.existingSecret, valkey.valkey.auth.usersExistingSecret, klausGateway.slack.secretName with an empty botToken, klausGateway.obo.existingSecret, model-manager/agent-manager/vm-manager/cluster-manager/workspace-manager oauth.existingSecret), or set gitops.forbidInlineSecrets: false" .) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
gitops.forbidPinnedLoginConnector: fail the render when muster's Dex login is
pinned to one connector. Without a connectorId mcp-oauth sends no connector_id
and Dex shows its connector chooser; a pin hides every other connector of a Dex
that serves several identity providers and hands people from the others a token
without the groups their allowlists are written for. The message names the key.
*/}}
{{- define "agent-platform.validatePinnedLoginConnector" -}}
{{- if .Values.gitops.forbidPinnedLoginConnector -}}
{{- $pin := dig "muster" "oauth" "server" "dex" "connectorId" "" (.Values.muster | default dict) -}}
{{- if $pin -}}
{{- fail "gitops.forbidPinnedLoginConnector is true but muster.muster.oauth.server.dex.connectorId is set: muster would append connector_id to every Dex authorization request and the Dex connector chooser would never appear, so people from the installation's other identity providers could not sign in or would receive a token without the groups their allowlists use. Remove the key (the muster chart omits it when empty and Dex then offers every connector), or set gitops.forbidPinnedLoginConnector: false" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The first circle of includes reached from the preset `name`, as
"a -> b -> a"; empty without one. Takes a dict: presets
(muster.muster.toolsetPresets), name, path (the presets on the way to name).
*/}}
{{- define "agent-platform.toolsetPresetCycle" -}}
{{- $path := append .path .name -}}
{{- if has .name .path -}}
{{- join " -> " $path -}}
{{- else -}}
{{- $cycle := "" -}}
{{- range $rule := dig "include" list (get .presets .name | default dict) | default list -}}
{{- $included := dig "preset" "" $rule -}}
{{- if and $included (not $cycle) -}}
{{- $cycle = include "agent-platform.toolsetPresetCycle" (dict "presets" $.presets "name" $included "path" $path) -}}
{{- end -}}
{{- end -}}
{{- $cycle -}}
{{- end -}}
{{- end -}}

{{/*
muster.muster.toolsetPresets: a preset named like one of muster's built-ins
(read-only, none, full), or one that includes a preset nobody defines (an
installation that sets agent-platform to null while default includes it), or
presets that include each other in a circle, make the muster pod refuse to start, out of sight in Flux. Without the preset
default muster refuses every tool call of an agent that sets no tools, which
agent chart 4.x renders as preset:default. Fail the render here instead, naming
the preset.
*/}}
{{- define "agent-platform.validateToolsetPresets" -}}
{{- $presets := dig "muster" "toolsetPresets" dict (.Values.muster | default dict) | default dict -}}
{{- $musterOn := include "agent-platform.componentEnabled" (dict "root" . "name" "muster") -}}
{{- if and $musterOn (not (hasKey $presets "default")) -}}
{{- fail "muster.muster.toolsetPresets has no preset default: an agent that sets no tools uses it, and muster refuses every tool call of an agent whose preset does not exist; keep it and change default.include instead" -}}
{{- end -}}
{{- $clash := list -}}
{{- range $name, $preset := $presets -}}
{{- if has $name (list "read-only" "none" "full") -}}
{{- $clash = append $clash $name -}}
{{- end -}}
{{- range $rule := dig "include" list ($preset | default dict) | default list -}}
{{- $included := dig "preset" "" $rule -}}
{{- if and $musterOn $included (not (has $included (list "read-only" "none" "full"))) (not (hasKey $presets $included)) -}}
{{- fail (printf "muster.muster.toolsetPresets.%s includes the preset %q, which does not exist (the muster pod would refuse to start, naming it); define it or change %s.include" $name $included $name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if $musterOn -}}
{{- range $name := keys $presets | sortAlpha -}}
{{- with include "agent-platform.toolsetPresetCycle" (dict "presets" $presets "name" $name "path" list) -}}
{{- fail (printf "muster.muster.toolsetPresets includes presets in a circle: %s (the muster pod would refuse to start, naming it); remove one of these includes" .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- with $clash -}}
{{- fail (printf "muster.muster.toolsetPresets redefines %s, which is built into muster and cannot be redefined by configuration (the muster pod would refuse to start, naming it); rename the preset" (join ", " .)) -}}
{{- end -}}
{{- end -}}

{{/*
Name of the AgentgatewayParameters CR — defaults to release name.
*/}}
{{- define "agent-platform.parametersName" -}}
{{- default .Release.Name .Values.gateway.parameters.name -}}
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
{{/*
The platform's Valkey as a client in the release namespace reaches it:
<valkey.valkey.fullnameOverride>:<service port>, the bare Service name muster's
own storage.valkey.url uses. Usage: include "agent-platform.valkeyAddress" .
*/}}
{{- define "agent-platform.valkeyAddress" -}}
{{- $v := .Values.valkey | default dict -}}
{{- printf "%s:%v" (dig "valkey" "fullnameOverride" "valkey" $v) (dig "valkey" "service" "port" 6379 $v) -}}
{{- end -}}

{{/*
The platform's Valkey as a client in another namespace reaches it:
<valkey.valkey.fullnameOverride>.<the valkey release's namespace>.svc:<service port>.
Usage: include "agent-platform.valkeyServiceAddress" .
*/}}
{{- define "agent-platform.valkeyServiceAddress" -}}
{{- $v := .Values.valkey | default dict -}}
{{- printf "%s.%s.svc:%v" (dig "valkey" "fullnameOverride" "valkey" $v) (include "agent-platform.componentNamespace" (dict "root" . "name" "valkey")) (dig "valkey" "service" "port" 6379 $v) -}}
{{- end -}}

{{/*
The Secret the valkey release authenticates its default user from
(valkey.valkey.auth.usersExistingSecret), else the one muster reads the same
password from, else the platform Secret (global.identity.existingSecret).
Empty when none is named. Usage: include "agent-platform.valkeySecretName" .
*/}}
{{- define "agent-platform.valkeySecretName" -}}
{{- $v := .Values.valkey | default dict -}}
{{- $m := .Values.muster | default dict -}}
{{- coalesce (dig "valkey" "auth" "usersExistingSecret" "" $v) (dig "muster" "oauth" "server" "storage" "valkey" "existingSecret" "" $m) (dig "muster" "oauth" "server" "existingSecret" "" $m) (dig "identity" "existingSecret" "" (.Values.global | default dict)) | default "" -}}
{{- end -}}

{{/*
The key of the default user's password in that Secret
(valkey.valkey.auth.aclUsers.default.passwordKey, else muster's
storage.valkey.secretKeyPassword, else valkey-password).
Usage: include "agent-platform.valkeyPasswordKey" .
*/}}
{{- define "agent-platform.valkeyPasswordKey" -}}
{{- $v := .Values.valkey | default dict -}}
{{- $m := .Values.muster | default dict -}}
{{- coalesce (dig "valkey" "auth" "aclUsers" "default" "passwordKey" "" $v) (dig "muster" "oauth" "server" "storage" "valkey" "secretKeyPassword" "" $m) "valkey-password" -}}
{{- end -}}

{{- define "agent-platform.musterFullname" -}}
{{- required "muster.fullnameOverride must be set — the umbrella owns muster's public route and its backendRef targets this exact Service name" .Values.muster.fullnameOverride -}}
{{- end -}}

{{/*
Port muster listens on; defaults to 8090. nil-safe: the muster service tree is
the muster release's own, so .Values.muster.service is normally unset here.
*/}}
{{- define "agent-platform.musterServicePort" -}}
{{- dig "service" "port" 8090 (.Values.muster | default dict) -}}
{{- end -}}

{{/* The audience muster requires for caller visibility and Kubernetes writes. */}}
{{- define "agent-platform.muster.kubernetesAudience" -}}
{{- $own := dig "muster" "writesAsCaller" "kubernetesAudience" "" (.Values.muster | default dict) -}}
{{- $audiences := dig "identity" "kubernetes" "audiences" list (.Values.global | default dict) -}}
{{- if $own -}}
{{- $own -}}
{{- else if $audiences -}}
{{- first $audiences -}}
{{- else -}}
dex-k8s-authenticator
{{- end -}}
{{- end -}}

{{/*
The namespace muster lands in: the kagent component's namespace with
components.muster.inKagentNamespace, else components.muster.targetNamespace,
else the platform's (agent-platform.targetNamespace) — on a target cluster that
is never the release's own org namespace on the installation.
Usage: include "agent-platform.muster.namespace" .
*/}}
{{- define "agent-platform.muster.namespace" -}}
{{- $c := dig "muster" dict (.Values.components | default dict) | default dict -}}
{{- if $c.inKagentNamespace -}}
{{- include "agent-platform.kagent.namespace" . -}}
{{- else -}}
{{- $c.targetNamespace | default (include "agent-platform.targetNamespace" .) -}}
{{- end -}}
{{- end -}}

{{/*
The subjects of one of muster's editor bindings (role: mcpServerEditor or
workflowEditor), as a JSON list: muster's own muster.rbac.<role>.subjects,
the installation's admin groups, with tenants.platformTeam appended, each
subject once (giantswarm/agent-platform#706). muster binds them verbatim in
its own namespace (agent-platform.muster.ownNamespace), so a ServiceAccount
that names no namespace is that namespace's. The muster release gets them derived while
tenants.platformTeam is set, mcpServerEditor's only until muster's namespace
is closed to the team (agent-platform.muster.closesOwnNamespace: from then on
mcpserver-editor binds muster's own subjects alone). mcpServerEditor's, the
team appended, are also the admins of the platform public namespace in either
case (agentPlatformOrganizations.platformPublicAdmins on the connectivity
release, giantswarm/giantswarm#39879): the team writes connectors there.
Usage: include "agent-platform.muster.editorSubjects" (dict "root" . "role" "mcpServerEditor") | fromJsonArray
*/}}
{{- define "agent-platform.muster.editorSubjects" -}}
{{- $subjects := dig "rbac" .role "subjects" list (.root.Values.muster | default dict) -}}
{{- range ((.root.Values.tenants | default dict).platformTeam | default list) -}}
{{- if not (has . $subjects) -}}{{- $subjects = append $subjects . -}}{{- end -}}
{{- end -}}
{{- $subjects | toJson -}}
{{- end -}}

{{/*
The admins of the platform public namespace public-agents
(giantswarm/giantswarm#39879), as a JSON list of RBAC subjects: the subjects
of muster's mcpserver-editor binding (agent-platform.muster.editorSubjects),
a ServiceAccount that names no namespace given muster's own namespace
(agent-platform.muster.ownNamespace), as RBAC reads it in muster's binding,
each subject once. The connectivity release
gets them as agentPlatformOrganizations.platformPublicAdmins while the
organizations are on, and binds them to agent-platform:admin in
public-agents: the connector admins are the shared agents' admins.
Usage: include "agent-platform.organizations.platformPublicAdmins" . | fromJsonArray
*/}}
{{- define "agent-platform.organizations.platformPublicAdmins" -}}
{{- $musterNs := include "agent-platform.muster.ownNamespace" . -}}
{{- $admins := list -}}
{{- range (include "agent-platform.muster.editorSubjects" (dict "root" . "role" "mcpServerEditor") | fromJsonArray) -}}
{{- $s := deepCopy . -}}
{{- if and (eq (toString $s.kind) "ServiceAccount") (not $s.namespace) -}}{{- $_ := set $s "namespace" $musterNs -}}{{- end -}}
{{- if not (has $s $admins) -}}{{- $admins = append $admins $s -}}{{- end -}}
{{- end -}}
{{- $admins | toJson -}}
{{- end -}}

{{/*
The in-cluster MCP URL of the platform's muster, the endpoint every agent's own
RemoteMCPServer targets: http://<muster Service>.<muster namespace>.svc.cluster.local:<port>/mcp
while the muster component is on, "" otherwise. One name in both charts; with
agentPlatformOrganizations.enabled the connectivity release gets this value as
muster.mcpUrl, which its copy returns. This one derives agent-manager's chart value muster.url (componentDerivedValues, next to
flux.helmReleaseServiceAccount), the default agent's muster.url, kagent's actor
JWT provider for muster; agent-manager
hands it to the Generic agent chart 1.x as muster.url on every agent it
composes and reports it in get_info. The portal sends none (create_agent takes
no muster argument), so the connectivity chart's app-config carries no muster
URL. The agent chart's own default is the same URL on a default install.
Usage: include "agent-platform.musterMcpUrl" .
*/}}
{{- define "agent-platform.musterMcpUrl" -}}
{{- if (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) -}}
{{- printf "http://%s.%s.svc.cluster.local:%v/mcp" (include "agent-platform.musterFullname" .) (include "agent-platform.muster.namespace" .) (include "agent-platform.musterServicePort" .) -}}
{{- end -}}
{{- end -}}

{{/*
"true" when klausGateway.obo.musterUrl names this release's muster: unset, its
in-cluster URL, or the origin of its public muster.muster.oauth.server.baseUrl
(scheme, host and port; https's :443 and http's :80 are the same origin
without them). Any other URL is an operator-owned muster with its own
contract. Usage: include "agent-platform.klausGateway.platformMuster" .
*/}}
{{- define "agent-platform.klausGateway.platformMuster" -}}
{{- $own := dig "obo" "musterUrl" "" (.Values.klausGateway | default dict) -}}
{{- $native := include "agent-platform.musterMcpUrl" . | trimSuffix "/mcp" -}}
{{- $public := dig "muster" "oauth" "server" "baseUrl" "" (.Values.muster | default dict) -}}
{{- if or (not $own) (eq $own $native) -}}
true
{{- else if and $native $public (eq (include "agent-platform.urlOrigin" $own) (include "agent-platform.urlOrigin" $public)) -}}
true
{{- end -}}
{{- end -}}

{{/*
A URL's origin, lowercased scheme://host[:port], without the scheme's default
port. Usage: include "agent-platform.urlOrigin" "https://Host:443/path"
*/}}
{{- define "agent-platform.urlOrigin" -}}
{{- $u := urlParse . -}}
{{- $scheme := lower $u.scheme -}}
{{- $host := lower $u.host -}}
{{- if eq $scheme "https" -}}{{- $host = trimSuffix ":443" $host -}}{{- else if eq $scheme "http" -}}{{- $host = trimSuffix ":80" $host -}}{{- end -}}
{{- printf "%s://%s" $scheme $host -}}
{{- end -}}

{{/*
The in-cluster gRPC target of the kagent controller through the agentgateway
data plane, the one agent-manager's session tools call as the caller:
grpc://<gateway.name>.<target namespace>.svc.cluster.local:<gateway.listeners[0].port>
while the kagent and agentgateway components are on and kagent.controllerRoute
is enabled (the GRPCRoute that carries SessionService and lf.a2a.v1.A2AService),
"" otherwise. The data plane lands with the connectivity release.
Usage: include "agent-platform.kagentControllerTarget" .
*/}}
{{- define "agent-platform.kagentControllerTarget" -}}
{{- $kagentOn := include "agent-platform.componentEnabled" (dict "root" . "name" "kagent") -}}
{{- $gatewayOn := include "agent-platform.componentEnabled" (dict "root" . "name" "agentgateway") -}}
{{- if and $kagentOn $gatewayOn (dig "controllerRoute" "enabled" false (.Values.kagent | default dict)) -}}
{{- $component := index .Values.components "agent-platform-connectivity" | default dict -}}
{{- $namespace := $component.targetNamespace | default (include "agent-platform.targetNamespace" .) -}}
{{- if $component.inKagentNamespace -}}
{{- $namespace = include "agent-platform.kagent.namespace" . -}}
{{- end -}}
{{- printf "grpc://%s.%s.svc.cluster.local:%v" .Values.gateway.name $namespace (index .Values.gateway.listeners 0).port -}}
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
=== Cluster shape ===

The knobs that describe what the cluster can admit — Kyverno policies, the
network-policy flavor, ServiceMonitors/PodMonitors, dicebear's Envoy route
filter, the agent-sandbox pod-security policy, the model-serving cache
policies, the policies.kyverno.io/v1 PolicyExceptions — accept `auto` (the default):
the object renders when its API group is served. `.Capabilities.APIVersions` is
the live discovery under helm-controller, the Helm CLI and `--dry-run=server`;
under `helm template` it is Helm's built-in set unless `--api-versions` names
more, so an offline render resolves every `auto` to the vanilla shape. An
explicit `true|false` (or `cilium|kubernetes`) always wins over detection.

The meta chart resolves each knob ONCE (agent-platform.shape.apply) before it
inlines a component's values, and derives the component-level copies from that
same answer, so a render can never hand one component the cilium flavor and
another the kubernetes one. The connectivity chart carries the same helpers
for renders without the meta chart; the meta chart forwards resolved values,
so the two cannot disagree on one cluster.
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
dicebear.route.enabled resolved: "true" when the avatar HTTPRoute and its Envoy
Gateway HTTPRouteFilters render (auto: gateway.envoyproxy.io/v1alpha1 served).
*/}}
{{- define "agent-platform.shape.dicebearRoute" -}}
{{- include "agent-platform.shape.resolve" (dict "root" . "key" "dicebear.route.enabled" "value" (dig "route" "enabled" "auto" (.Values.dicebear | default dict)) "api" "gateway.envoyproxy.io/v1alpha1") -}}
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
cache policies render (a Kyverno mutate policy, so `auto` follows the RESOLVED
kyvernoPolicies.enabled like the agent-sandbox pod-security policy).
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
kagent.controller.vpa.enabled resolved: "true" when the connectivity chart
renders the kagent controller's VerticalPodAutoscaler. `auto` follows whether
autoscaling.k8s.io/v1 is served — the VPA CRD is not part of Kubernetes
conformance; an explicit true / false wins. The key is the connectivity
chart's (components.kagent.omitKeys holds it back from the kagent release).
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
Write .value into .values at .path (a list of keys) when the leaf there is
`auto`. A leaf that is absent or set explicitly is left alone — explicit
overrides win, and a block an operator emptied is not re-created. Emits nothing.
Usage: include "agent-platform.shape.derive" (dict "values" $v "path" (list "muster" "networkPolicy" "flavor") "value" "cilium")
*/}}
{{- define "agent-platform.shape.derive" -}}
{{- $cur := .values -}}
{{- $ok := true -}}
{{- range (initial .path) -}}
{{- if and $ok (kindIs "map" $cur) (hasKey $cur .) -}}
{{- $cur = index $cur . -}}
{{- else -}}
{{- $ok = false -}}
{{- end -}}
{{- end -}}
{{- if and $ok (kindIs "map" $cur) -}}
{{- $leaf := last .path -}}
{{- if and (hasKey $cur $leaf) (eq (toString (index $cur $leaf)) "auto") -}}
{{- $_ := set $cur $leaf .value -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Resolve every cluster-shape knob in .values (a deep copy of .Values) IN PLACE,
once, before the component loop inlines them. Emits nothing.

The six knobs (the five above and modelServing.policies.enabled, a Kyverno
mutate policy that follows the resolved kyvernoPolicies.enabled) and
kyvernoPolicyExceptions.cel.enabled (the policies.kyverno.io/v1 exceptions) are
written with their resolved value. The component-level
copies the standalone overlay used to flip by hand are derived from the same
answers, but only where the leaf is left at `auto`:
  networkPolicy.flavor      -> muster.networkPolicy.flavor,
                               valkey.ciliumNetworkPolicy.enabled (cilium only)
  serviceMonitor.enabled    -> muster.muster.observability.metrics.prometheus.serviceMonitor.enabled,
                               .prometheus.prometheusRule.enabled,
                               muster.muster.observability.grafanaDashboard.enabled
                               (the dashboard ConfigMap is only picked up by the
                               same observability platform),
                               kagent.oauth2-proxy.metrics.serviceMonitor.enabled,
                               kagent.otel.traces.enabled / .logs.enabled (the
                               OTLP gateway they export to is part of that platform;
                               off while the signal has no endpoint),
                               agentgateway.monitoring.enabled (the packaging
                               chart's own gate over its controller ServiceMonitor,
                               proxy PodMonitor and dashboard ConfigMap),
                               mcp-kubernetes.mcpKubernetes.instrumentation
                               .serviceMonitor.enabled and
                               mcp-kubernetes.grafanaDashboards.enabled (its
                               monitor and the three boards it ships),
                               klausGateway.serviceMonitor.enabled (the chart's
                               own monitor; the chart takes a boolean),
                               vm-manager.serviceMonitor.enabled,
                               model-manager.observability.metrics.serviceMonitor.enabled,
                               agent-manager.serviceMonitor.enabled,
                               cluster-manager.serviceMonitor.enabled,
                               workspace-manager.serviceMonitor.enabled,
                               kserve-llmisvc-resources.kserve.llmisvc
                               .controller.serviceMonitor.enabled,
                               substrate.metrics.podMonitor.enabled (the six
                               workloads of the Substrate control plane),
                               kagent.controller.metrics.serviceMonitor.enabled
                               (the controller's own, from the line's 1.0.2)
The OTLP destination of every exporter comes from global.observability.traces.otlp
the same way, before the gates below read it (agent-platform.shape.otlp).
Two leaves have no `auto` form and are derived directly, off only:
  valkey.valkey.metrics.podMonitor.enabled — the valkey chart's own default is
      on; written false when monitors are off, left absent otherwise so the
      fleet's HelmRelease values are unchanged. An explicit value is kept.
  kagent.controller.env[name=OTEL_EXPORTER_OTLP_HEADERS] — the tenant header
      of the OTLP gateway; dropped when both kagent OTel exporters resolve off.
  kagent.harness.env — the actors' copy: OTEL_EXPORTER_OTLP_HEADERS dropped
      the same way (agent-platform.shape.dropEnv).
  klausGateway.observability.otlpEndpoint / .otlpHeaders — emptied when
      klausGateway.observability.enabled (auto | true | false; auto follows the
      monitors) resolves off, so the klaus-gateway release exports nothing; the
      knob itself is dropped from that release by components.klaus-gateway
      .omitKeys (the chart's observability block is closed).
mcp-kubernetes' Cilium policy joins this list once mcp-kubernetes is a component.
Usage: include "agent-platform.shape.apply" (dict "root" $ "values" $shaped)
*/}}
{{- define "agent-platform.shape.apply" -}}
{{- $root := .root -}}
{{- $v := .values -}}
{{- $kyverno := eq (include "agent-platform.shape.kyvernoPolicies" $root) "true" -}}
{{- $celExceptions := eq (include "agent-platform.shape.kyvernoCelPolicyExceptions" $root) "true" -}}
{{- $flavor := include "agent-platform.shape.networkPolicyFlavor" $root -}}
{{- $monitors := eq (include "agent-platform.shape.serviceMonitor" $root) "true" -}}
{{- $dicebearRoute := eq (include "agent-platform.shape.dicebearRoute" $root) "true" -}}
{{- $podSecurity := eq (include "agent-platform.shape.agentSandboxPodSecurity" $root) "true" -}}
{{- $servingPolicies := eq (include "agent-platform.shape.modelServingPolicies" $root) "true" -}}
{{- $controllerVpa := eq (include "agent-platform.shape.kagentControllerVpa" $root) "true" -}}
{{- /* The knobs themselves: written resolved whatever they held. */ -}}
{{- $_ := set $v.kyvernoPolicies "enabled" $kyverno -}}
{{- /* kyvernoPolicyExceptions.cel.enabled: the policies.kyverno.io/v1 gate,
written whatever it held. The connectivity release reads kyvernoPolicies.enabled
resolved, so its own `auto` here would follow that kyverno.io/v1 answer, not
the CEL API's. */ -}}
{{- if not (kindIs "map" (index $v "kyvernoPolicyExceptions")) -}}{{- $_ := set $v "kyvernoPolicyExceptions" dict -}}{{- end -}}
{{- if not (kindIs "map" (index $v.kyvernoPolicyExceptions "cel")) -}}{{- $_ := set $v.kyvernoPolicyExceptions "cel" dict -}}{{- end -}}
{{- $_ := set $v.kyvernoPolicyExceptions.cel "enabled" $celExceptions -}}
{{- $_ := set $v.networkPolicy "flavor" $flavor -}}
{{- $_ := set $v.global.observability.metrics.serviceMonitor "enabled" $monitors -}}
{{- if kindIs "map" (dig "route" nil (index $v "dicebear" | default dict)) -}}
{{- $_ := set (index $v "dicebear" "route") "enabled" $dicebearRoute -}}
{{- end -}}
{{- if kindIs "map" (dig "podSecurity" nil (index $v "agentSandbox" | default dict)) -}}
{{- $_ := set (index $v "agentSandbox" "podSecurity") "enabled" $podSecurity -}}
{{- end -}}
{{- if kindIs "map" (dig "policies" nil (index $v "modelServing" | default dict)) -}}
{{- $_ := set (index $v "modelServing" "policies") "enabled" $servingPolicies -}}
{{- end -}}
{{- if kindIs "map" (dig "controller" "vpa" nil (index $v "kagent" | default dict)) -}}
{{- $_ := set (index $v "kagent" "controller" "vpa") "enabled" $controllerVpa -}}
{{- end -}}
{{- include "agent-platform.shape.otlp" (dict "root" $root "values" $v) -}}
{{- /* klausGateway.refusals.enabled: auto | true | false, resolved to the
answer agent-platform.klausGateway.refusalsOn gives, so the connectivity
release opens the gateway's refusal egress exactly while the notices run. */ -}}
{{- if kindIs "map" (index $v "klausGateway") -}}
{{- $kgv := index $v "klausGateway" -}}
{{- if not (kindIs "map" (index $kgv "refusals")) -}}{{- $_ := set $kgv "refusals" dict -}}{{- end -}}
{{- $_ := set (index $kgv "refusals") "enabled" (eq (include "agent-platform.klausGateway.refusalsOn" $root) "true") -}}
{{- end -}}
{{- /* Derived component copies: only a leaf left at auto is written. */ -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "muster" "networkPolicy" "flavor") "value" $flavor) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "valkey" "ciliumNetworkPolicy" "enabled") "value" (eq $flavor "cilium")) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "muster" "muster" "observability" "metrics" "prometheus" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "muster" "muster" "observability" "metrics" "prometheus" "prometheusRule" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "muster" "muster" "observability" "grafanaDashboard" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "kagent" "oauth2-proxy" "metrics" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "agentgateway" "monitoring" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "mcp-kubernetes" "mcpKubernetes" "instrumentation" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "mcp-kubernetes" "grafanaDashboards" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "substrate" "metrics" "podMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "kagent" "controller" "metrics" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- range $signal := list "traces" "logs" -}}
{{- $kagent := index $v "kagent" | default dict -}}
{{- $endpoint := dig "otel" $signal "endpoint" "" $kagent | default (dig "otel" "exporter" "otlp" "endpoint" "" $kagent) | toString | trim -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "kagent" "otel" $signal "enabled") "value" (and $monitors (ne $endpoint ""))) -}}
{{- end -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "vm-manager" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "model-manager" "observability" "metrics" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "agent-manager" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "cluster-manager" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "workspace-manager" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "skill-manager" "observability" "metrics" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "toolchain-manager" "observability" "metrics" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "kserve-llmisvc-resources" "kserve" "llmisvc" "controller" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- /* valkey PodMonitor: the chart's own default is on, so only "off" is written. */ -}}
{{- if not $monitors -}}
{{- $metrics := dig "valkey" "metrics" nil (index $v "valkey" | default dict) -}}
{{- if kindIs "map" $metrics -}}
{{- $pm := index $metrics "podMonitor" -}}
{{- if kindIs "invalid" $pm -}}
{{- $_ := set $metrics "podMonitor" (dict "enabled" false) -}}
{{- else if and (kindIs "map" $pm) (not (hasKey $pm "enabled")) -}}
{{- $_ := set $pm "enabled" false -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- /* kagent OTLP env: the tenant header on the controller and on the Harness
(the actors) is gone when neither OTel exporter is on. */ -}}
{{- $kagent := index $v "kagent" | default dict -}}
{{- if kindIs "map" $kagent -}}
{{- $traces := eq (toString (dig "otel" "traces" "enabled" false $kagent)) "true" -}}
{{- $logs := eq (toString (dig "otel" "logs" "enabled" false $kagent)) "true" -}}
{{- $drop := list -}}
{{- if and (not $traces) (not $logs) -}}
{{- $drop = append $drop "OTEL_EXPORTER_OTLP_HEADERS" -}}
{{- end -}}
{{- include "agent-platform.shape.dropEnv" (dict "owner" (index $kagent "controller") "names" $drop) -}}
{{- include "agent-platform.shape.dropEnv" (dict "owner" (index $kagent "harness") "names" $drop) -}}
{{- end -}}
{{- /* The kagent-extensions binary's settings (agent-platform.kagent.extensions)
reach the controller as extensions.yaml: the map at controller.extensionsConfig
(held back from the kagent chart by omitKeys) becomes the connectivity
release's ConfigMap, mounted read-only at /etc/kagent-extensions, the binary's
default path. An own key of controller.extensionsConfig wins over the
derived one. The pod annotation restarts the controller when the file
changes; it joins the pods' annotations, as the kagent chart reads
controller.podAnnotations in place of podAnnotations. An own volume or mount
named kagent-extensions stands. */ -}}
{{- with (include "agent-platform.kagent.extensions" $root | fromJson) -}}
{{- $kagent := index $v "kagent" -}}
{{- $controller := index $kagent "controller" -}}
{{- $config := mergeOverwrite . (deepCopy (index $controller "extensionsConfig" | default dict)) -}}
{{- $_ := set $controller "extensionsConfig" $config -}}
{{- $name := "kagent-extensions" -}}
{{- $volumes := index $controller "volumes" | default list -}}
{{- $mounts := index $controller "volumeMounts" | default list -}}
{{- $volumeNames := list -}}{{- range $volumes -}}{{- $volumeNames = append $volumeNames (toString .name) -}}{{- end -}}
{{- $mountNames := list -}}{{- range $mounts -}}{{- $mountNames = append $mountNames (toString .name) -}}{{- end -}}
{{- if not (has $name $volumeNames) -}}
{{- $volumes = append $volumes (dict "name" $name "configMap" (dict "name" (printf "%s-controller-extensions" ($kagent.fullnameOverride | default "kagent")))) -}}
{{- end -}}
{{- if not (has $name $mountNames) -}}
{{- $mounts = append $mounts (dict "name" $name "mountPath" "/etc/kagent-extensions" "readOnly" true) -}}
{{- end -}}
{{- $_ := set $controller "volumes" $volumes -}}
{{- $_ := set $controller "volumeMounts" $mounts -}}
{{- $annotations := deepCopy (index $controller "podAnnotations" | default (index $kagent "podAnnotations") | default dict) -}}
{{- $_ := set $annotations "checksum/kagent-extensions" (toYaml $config | sha256sum) -}}
{{- $_ := set $controller "podAnnotations" $annotations -}}
{{- end -}}
{{- /* klaus-gateway's trace export follows the same answer: the knob resolved
from auto, and the endpoint and headers the klaus-gateway chart reads emptied
when it is off (giantswarm/klaus-gateway#263). */ -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "klausGateway" "observability" "enabled") "value" $monitors) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "klausGateway" "serviceMonitor" "enabled") "value" $monitors) -}}
{{- $kgObs := dig "observability" nil (index $v "klausGateway" | default dict) -}}
{{- if and (kindIs "map" $kgObs) (hasKey $kgObs "enabled") (ne (toString (index $kgObs "enabled")) "true") -}}
{{- $_ := set $kgObs "otlpEndpoint" "" -}}
{{- $_ := set $kgObs "otlpHeaders" dict -}}
{{- end -}}
{{- end -}}

{{/*
Every OTLP exporter's destination from ONE block, global.observability.traces.otlp
(endpoint, protocol, tenant, headers), written into the component copies on the
shaped values tree where they are `auto` (agent-platform.shape.derive: a copy set
to anything else wins, and nothing fails over the difference: the same rule as
the monitor gates). Runs inside agent-platform.shape.apply before the kagent and
klaus-gateway gates read the endpoints. Emits nothing.
  endpoint -> kagent.otel.exporter.otlp.endpoint,
              muster.muster.observability.otel.endpoint,
              klausGateway.observability.otlpEndpoint, substrate.otel.endpoint,
              gateway.parameters.dataPlaneEnv[OTEL_EXPORTER_OTLP_ENDPOINT]
              (the entry dropped when the endpoint is empty); with no endpoint, every
              Substrate signal that names no endpoint of its own is turned off
              (substrate.otel.<signal>.enabled: false);
              kserve-runtime-configs.kserve.llmisvcConfigs.tracing.exporterEndpoint
              (the model pods' tracing preset; dropped when empty), then
              modelServing.networkPolicy.otlpEndpoint from that preset's
              resolved endpoint (the model pods' egress);
              <manager>.observability.otel.endpoint (model-manager,
              agent-manager, skill-manager, vm-manager, cluster-manager, workspace-manager,
              toolchain-manager, backstage);
              mcp-kubernetes.mcpKubernetes.instrumentation.otlpEndpoint as
              host:port (the scheme and path dropped, the port the scheme's or
              protocol's default when it names none), with .otlpInsecure false for an
              https:// endpoint, true otherwise, and .tracingExporter otlp,
              none when the endpoint is empty
  protocol -> kagent.otel.exporter.otlp.protocol,
              muster.muster.observability.otel.protocol,
              <manager>.observability.otel.protocol,
              mcp-kubernetes.mcpKubernetes.instrumentation.otlpProtocol,
              gateway.parameters.dataPlaneEnv[OTEL_EXPORTER_OTLP_PROTOCOL];
              empty is grpc
  tenant   -> the X-Scope-OrgID header of the exporters that send headers,
              and the pod label observability.giantswarm.io/tenant of the two
              that send none: substrate.podLabels, gateway.parameters.podLabels,
              kserve-runtime-configs.kserve.llmisvcConfigs.tracing.podLabels
              (the label dropped when the tenant is empty)
  headers  -> with the tenant: muster.muster.observability.otel.headers,
              <manager>.observability.otel.headers,
              mcp-kubernetes.mcpKubernetes.instrumentation.otlpHeaders and
              kagent.{controller,harness}.env[OTEL_EXPORTER_OTLP_HEADERS]
              ("k=v,k=v"; the entry dropped when empty),
              klausGateway.observability.otlpHeaders (a map)
klaus-gateway, Substrate and the model pods' tracing preset (vLLM, the llm-d
endpoint picker) speak gRPC only: an http/protobuf protocol fails the render
while one of them is on and would take the endpoint, naming the key to set
instead.
Usage: include "agent-platform.shape.otlp" (dict "root" $ "values" $shaped)
*/}}
{{- define "agent-platform.shape.otlp" -}}
{{- $root := .root -}}
{{- $v := .values -}}
{{- $otlp := dig "observability" "traces" "otlp" dict (index $v "global" | default dict) | default dict -}}
{{- $endpoint := dig "endpoint" "" $otlp | default "" | toString | trim -}}
{{- $protocol := dig "protocol" "" $otlp | default "grpc" | toString | lower -}}
{{- $tenant := dig "tenant" "" $otlp | default "" | toString | trim -}}
{{- $headers := dict -}}
{{- range $k, $val := (dig "headers" dict $otlp | default dict) -}}
{{- if eq (lower $k) "x-scope-orgid" -}}
{{- if and $tenant (ne (toString $val) $tenant) -}}
{{- fail (printf "global.observability.traces.otlp.headers.%s (%s) differs from global.observability.traces.otlp.tenant (%s): the tenant is one value, so set it in tenant and drop the header" $k $val $tenant) -}}
{{- end -}}
{{- if not $tenant -}}{{- $_ := set $headers $k (toString $val) -}}{{- end -}}
{{- else -}}
{{- $_ := set $headers $k (toString $val) -}}
{{- end -}}
{{- end -}}
{{- with $tenant -}}{{- $_ := set $headers "X-Scope-OrgID" . -}}{{- end -}}
{{- $pairs := list -}}
{{- range $k, $val := $headers -}}{{- $pairs = append $pairs (printf "%s=%s" $k $val) -}}{{- end -}}
{{- $joined := join "," $pairs -}}
{{- /* The gRPC-only exporters that would take an http/protobuf endpoint. */ -}}
{{- if eq $protocol "http/protobuf" -}}
{{- $grpcOnly := list -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $root "name" "klaus-gateway")) (include "agent-platform.shape.isAuto" (dict "values" $v "path" (list "klausGateway" "observability" "otlpEndpoint"))) -}}
{{- $grpcOnly = append $grpcOnly "klausGateway.observability.otlpEndpoint" -}}
{{- end -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $root "name" "substrate")) (include "agent-platform.shape.isAuto" (dict "values" $v "path" (list "substrate" "otel" "endpoint"))) -}}
{{- $grpcOnly = append $grpcOnly "substrate.otel.endpoint" -}}
{{- end -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $root "name" "kserve-runtime-configs")) (include "agent-platform.shape.isAuto" (dict "values" $v "path" (list "kserve-runtime-configs" "kserve" "llmisvcConfigs" "tracing" "exporterEndpoint"))) -}}
{{- $grpcOnly = append $grpcOnly "kserve-runtime-configs.kserve.llmisvcConfigs.tracing.exporterEndpoint" -}}
{{- end -}}
{{- with $grpcOnly -}}
{{- fail (printf "global.observability.traces.otlp.protocol is http/protobuf, but these exporters speak OTLP over gRPC only and would take its endpoint: %s. Set each to the collector's gRPC endpoint" (join ", " .)) -}}
{{- end -}}
{{- end -}}
{{- /* Substrate with no endpoint: each signal that names no endpoint of its own
is turned off, where the chart would export to the SDK's localhost default. */ -}}
{{- if and (not $endpoint) (include "agent-platform.shape.isAuto" (dict "values" $v "path" (list "substrate" "otel" "endpoint"))) -}}
{{- $otel := index $v "substrate" "otel" -}}
{{- range $signal := list "traces" "metrics" "logs" -}}
{{- $cfg := index $otel $signal | default dict -}}
{{- if and (kindIs "map" $cfg) (not (dig "endpoint" "" $cfg)) (not (hasKey $cfg "enabled")) -}}
{{- $_ := set $otel $signal (merge (dict "enabled" false) $cfg) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $path := list (list "kagent" "otel" "exporter" "otlp" "endpoint") (list "muster" "muster" "observability" "otel" "endpoint") (list "klausGateway" "observability" "otlpEndpoint") (list "substrate" "otel" "endpoint") -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" $path "value" $endpoint) -}}
{{- end -}}
{{- range $path := list (list "kagent" "otel" "exporter" "otlp" "protocol") (list "muster" "muster" "observability" "otel" "protocol") -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" $path "value" $protocol) -}}
{{- end -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "muster" "muster" "observability" "otel" "headers") "value" $joined) -}}
{{- range $name := list "model-manager" "agent-manager" "skill-manager" "vm-manager" "cluster-manager" "workspace-manager" "toolchain-manager" "backstage" -}}
{{- $base := list $name "observability" "otel" -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $base "endpoint") "value" $endpoint) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $base "protocol") "value" $protocol) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $base "headers") "value" $joined) -}}
{{- end -}}
{{- /* mcp-kubernetes takes host:port and a separate insecure flag, and exports
nothing unless tracingExporter names otlp. */ -}}
{{- $instr := list "mcp-kubernetes" "mcpKubernetes" "instrumentation" -}}
{{- $hostport := regexReplaceAll "^[a-zA-Z][a-zA-Z0-9+.-]*://" $endpoint "" | splitList "/" | first -}}
{{- if and $hostport (not (regexMatch ":[0-9]+$" $hostport)) -}}
{{- $hostport = printf "%s:%s" $hostport (ternary "443" (ternary "4318" "4317" (eq $protocol "http/protobuf")) (hasPrefix "https://" (lower $endpoint))) -}}
{{- end -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $instr "tracingExporter") "value" (ternary "otlp" "none" (ne $endpoint ""))) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $instr "otlpEndpoint") "value" $hostport) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $instr "otlpInsecure") "value" (not (hasPrefix "https://" (lower $endpoint)))) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $instr "otlpProtocol") "value" $protocol) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (append $instr "otlpHeaders") "value" $joined) -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "klausGateway" "observability" "otlpHeaders") "value" (deepCopy $headers)) -}}
{{- $kagent := index $v "kagent" | default dict -}}
{{- if kindIs "map" $kagent -}}
{{- range $owner := list "controller" "harness" -}}
{{- include "agent-platform.shape.deriveEnv" (dict "owner" (index $kagent $owner) "name" "OTEL_EXPORTER_OTLP_HEADERS" "value" $joined) -}}
{{- end -}}
{{- end -}}
{{- $params := dig "gateway" "parameters" nil $v -}}
{{- if kindIs "map" $params -}}
{{- include "agent-platform.shape.deriveEnv" (dict "owner" $params "key" "dataPlaneEnv" "name" "OTEL_EXPORTER_OTLP_ENDPOINT" "value" $endpoint) -}}
{{- include "agent-platform.shape.deriveEnv" (dict "owner" $params "key" "dataPlaneEnv" "name" "OTEL_EXPORTER_OTLP_PROTOCOL" "value" $protocol) -}}
{{- end -}}
{{- range $path := list (list "substrate" "podLabels") (list "gateway" "parameters" "podLabels") (list "kserve-runtime-configs" "kserve" "llmisvcConfigs" "tracing" "podLabels") -}}
{{- include "agent-platform.shape.deriveOrDrop" (dict "values" $v "path" (append $path "observability.giantswarm.io/tenant") "value" $tenant) -}}
{{- end -}}
{{- /* The model pods: the tracing preset's endpoint, then its resolved value
mirrored for the connectivity release's egress (the kserve-runtime-configs
block does not reach that release). */ -}}
{{- include "agent-platform.shape.deriveOrDrop" (dict "values" $v "path" (list "kserve-runtime-configs" "kserve" "llmisvcConfigs" "tracing" "exporterEndpoint") "value" $endpoint) -}}
{{- $presetEndpoint := dig "kserve-runtime-configs" "kserve" "llmisvcConfigs" "tracing" "exporterEndpoint" "" $v | toString | trim -}}
{{- include "agent-platform.shape.derive" (dict "values" $v "path" (list "modelServing" "networkPolicy" "otlpEndpoint") "value" $presetEndpoint) -}}
{{- end -}}

{{/*
"true" when the leaf at .path (a list of keys) in .values is `auto`, else empty.
*/}}
{{- define "agent-platform.shape.isAuto" -}}
{{- $cur := .values -}}
{{- $ok := true -}}
{{- range .path -}}
{{- if and $ok (kindIs "map" $cur) (hasKey $cur .) -}}
{{- $cur = index $cur . -}}
{{- else -}}
{{- $ok = false -}}
{{- end -}}
{{- end -}}
{{- if and $ok (eq (toString $cur) "auto") -}}true{{- end -}}
{{- end -}}

{{/*
agent-platform.shape.derive, except that an empty .value deletes the leaf
instead of writing it (a label whose value would be empty). Emits nothing.
*/}}
{{- define "agent-platform.shape.deriveOrDrop" -}}
{{- if include "agent-platform.shape.isAuto" . -}}
{{- if .value -}}
{{- include "agent-platform.shape.derive" . -}}
{{- else -}}
{{- $cur := .values -}}
{{- range (initial .path) -}}{{- $cur = index $cur . -}}{{- end -}}
{{- $_ := unset $cur (last .path) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
In the env list .owner.<key> (key: env by default), a list of name/value maps,
write .value into the entry named .name whose value is `auto`, or drop that
entry when .value is empty. An entry set to anything else wins. Emits nothing.
*/}}
{{- define "agent-platform.shape.deriveEnv" -}}
{{- $owner := .owner -}}
{{- $key := .key | default "env" -}}
{{- if and (kindIs "map" $owner) (kindIs "slice" (index $owner $key)) -}}
{{- $env := list -}}
{{- range (index $owner $key) -}}
{{- if and (kindIs "map" .) (eq (toString (index . "name")) $.name) (eq (toString (index . "value")) "auto") -}}
{{- if $.value -}}{{- $env = append $env (merge (dict "value" $.value) (omit . "value")) -}}{{- end -}}
{{- else -}}
{{- $env = append $env . -}}
{{- end -}}
{{- end -}}
{{- $_ := set $owner $key $env -}}
{{- end -}}
{{- end -}}

{{/*
Drop the entries of .owner.env (a list of name/value maps — kagent.controller.env,
kagent.harness.env) whose name is in .names, in place on the shaped values tree.
A missing owner or env, or no names, changes nothing. Emits nothing.
*/}}
{{- define "agent-platform.shape.dropEnv" -}}
{{- $owner := .owner -}}
{{- if and .names (kindIs "map" $owner) (kindIs "slice" (index $owner "env")) -}}
{{- $env := list -}}
{{- range (index $owner "env") -}}
{{- if not (and (kindIs "map" .) (has (toString (index . "name")) $.names)) -}}
{{- $env = append $env . -}}
{{- end -}}
{{- end -}}
{{- $_ := set $owner "env" $env -}}
{{- end -}}
{{- end -}}

{{/*
Placement of the stateful singletons (giantswarm/agent-platform#439): merge
scheduling.singletons.nodeSelector into, and append scheduling.singletons.tolerations
to, the scheduling knobs of the four single-replica stateful components on the
shaped values tree — muster (the muster chart's nodeSelector / tolerations),
valkey (valkey.valkey.*, the upstream subchart's), the kagent controller
(kagent.controller.*) and klaus-gateway (klausGateway.*). A key a component's
own nodeSelector already holds wins (sprig merge: the destination's keys stay);
the component's own tolerations come first. Empty knobs write nothing, so the
default render is byte-identical to a chart without the block. Runs on the
$shaped copy in components.yaml after agent-platform.shape.apply, so every
component release — and the connectivity release, which sees the components'
blocks — reads the merged copies; scheduling itself is held back from the
connectivity release (components.agent-platform-connectivity.omitKeys).
Usage: include "agent-platform.scheduling.apply" (dict "values" $shaped)
*/}}
{{- define "agent-platform.scheduling.apply" -}}
{{- $v := .values -}}
{{- $singletons := dig "singletons" dict (index $v "scheduling" | default dict) -}}
{{- $selector := index $singletons "nodeSelector" | default dict -}}
{{- $tolerations := index $singletons "tolerations" | default list -}}
{{- if or $selector $tolerations -}}
{{- range $path := list (list "muster") (list "valkey" "valkey") (list "kagent" "controller") (list "klausGateway") -}}
{{- $node := $v -}}
{{- range $key := $path -}}
{{- if not (kindIs "map" (index $node $key)) }}{{ $_ := set $node $key dict }}{{ end -}}
{{- $node = index $node $key -}}
{{- end -}}
{{- with $selector }}{{ $_ := set $node "nodeSelector" (merge (deepCopy (index $node "nodeSelector" | default dict)) .) }}{{ end -}}
{{- with $tolerations }}{{ $_ := set $node "tolerations" (concat (index $node "tolerations" | default list) .) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The installation's login facts in the managers that call the Kubernetes API as
the person (oauth.downstream): model-manager, agent-manager and
cluster-manager, and connector-manager and toolchain-manager with the
forwarded token. What a block
leaves unset is filled from global.identity:
muster.mcpServer.auth.requiredAudiences from kubernetes.audiences, the
audiences muster requests at login so the forwarded ID token passes the API
server (AuthenticationConfiguration
jwt[].issuer.audiences). A value in the block wins, an empty list included.
The provider needs no fill: the managers on mcp-oauth's values layout,
connector-manager's helm-mcp-lib layout included, fall back to
global.identity.type themselves. Emits nothing.
Usage: include "agent-platform.identity.defaults" (dict "values" $shaped)
*/}}
{{- define "agent-platform.identity.defaults" -}}
{{- $v := .values -}}
{{- $identity := dig "global" "identity" dict $v -}}
{{- $audiences := dig "kubernetes" "audiences" list $identity -}}
{{- range $name := list "agent-manager" "cluster-manager" "connector-manager" "toolchain-manager" -}}
{{- $block := index $v $name -}}
{{- if kindIs "map" $block -}}
{{- if $audiences -}}
{{- $node := $block -}}
{{- range $key := list "muster" "mcpServer" "auth" -}}
{{- if not (kindIs "map" (index $node $key)) }}{{ $_ := set $node $key dict }}{{ end -}}
{{- $node = index $node $key -}}
{{- end -}}
{{- if not (hasKey $node "requiredAudiences") }}{{ $_ := set $node "requiredAudiences" (deepCopy $audiences) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The platform's one login in the managers' OAuth blocks
(giantswarm/agent-platform#484). model-manager, agent-manager, vm-manager,
cluster-manager, workspace-manager and skill-manager are OAuth resource servers
of the login muster's OAuth server names (skill-manager's block does not reach
the connectivity release: its own chart opens its identity-provider egress).
Each chart resolves its issuer, client, Secret and trusted audiences from its
own oauth block, else global.identity; what both leave unset is filled
here from muster.muster.oauth.server — oauth.dex.issuerURL from dex.issuerUrl,
oauth.dex.clientID from dex.clientId (and oauth.trustedAudiences [that client],
the charts' own default from global.identity.clientId), oauth.existingSecret
from existingSecret (key dex-client-secret, the key every manager chart and
muster read) — so an installation that names muster's login names the
managers' too, a customer's own Dex client included, which a fleet-wide
global.identity.clientId cannot carry. Defaults, not the single-source rule: a
manager's own value wins, and so does global.identity (the connectivity chart
fails the render when either disagrees with muster's; skill-manager's own
values are guarded here, agent-platform.identity.validate). Only for the dex
provider, while muster's OAuth server is on (with it off, model-manager's oauth
is off: componentDerivedValues).
model-manager, agent-manager and cluster-manager are on mcp-oauth's values
layout: agent-platform.identity.applyLayout fills their keys instead.
connector-manager is not here: it is a resource server only, its block has no
oauth key by default while its OAuth is on, and
agent-platform.connectorManager.derived fills its
oauth.authorizationServer.openIDProvider from the same login, by the rule of
agent-platform.identity.applyLayout without the client Secret.
agent-manager's oauth.authorizationServer.issuer is https://<host><pathPrefix>,
the hostname and prefix of its route (agentManager.route.hostname, else
agentgateway.<global.domain>); without a host it stays unset and the
connectivity chart's guard names the key.
Runs on the $shaped copy in components.yaml after scheduling.apply, so each
manager release and the connectivity release — its guards, the managers'
identity-provider egress — read the same filled block. Emits nothing.
Usage: include "agent-platform.identity.apply" (dict "values" $shaped)
*/}}
{{- define "agent-platform.identity.apply" -}}
{{- $v := .values -}}
{{- $global := index $v "global" | default dict -}}
{{- $identity := dig "identity" dict $global -}}
{{- $domain := dig "domain" "" $global -}}
{{- $login := include "agent-platform.identity.musterLogin" $v | fromJson -}}
{{- range $name := list "model-manager" "agent-manager" "vm-manager" "cluster-manager" "workspace-manager" "skill-manager" -}}
{{- $block := index $v $name -}}
{{- /* vm-manager has no oauth.enabled: it is a resource server, always. */ -}}
{{- if and (kindIs "map" $block) (kindIs "map" (index $block "oauth")) (or (eq $name "vm-manager") (dig "oauth" "enabled" false $block)) -}}
{{- $oauth := index $block "oauth" -}}
{{- if eq $name "model-manager" -}}
{{- $issuer := "" -}}
{{- if $domain }}{{ $issuer = printf "https://agentgateway.%s/model-manager" $domain }}{{ end -}}
{{- $signIn := and (dig "model-manager" "enabled" true ($v.components | default dict)) (dig "oauth" "resourceServer" "requireResourceAccessTokens" false $block) (dig "oauth" "authorizationServer" "openIDProvider" "client" "id" "" $block) -}}
{{- if and $domain (or $signIn (dig "github" "oauth" "client" "id" "" $block) (dig "githubOAuth" "provider" "" $block) (dig "github" "oauthClient" "existingSecret" "" $block)) -}}
{{- $issuer = printf "https://%s.%s" ($block.fullnameOverride | default "model-manager") $domain -}}
{{- end -}}
{{- if $signIn -}}
{{- include "agent-platform.modelManager.applySignIn" (dict "block" $block "identity" $identity "issuer" $issuer) -}}
{{- end -}}
{{- include "agent-platform.identity.applyLayout" (dict "oauth" $oauth "identity" $identity "login" $login "issuer" $issuer "openIDProviderKey" "openIDProvider") -}}
{{- else if eq $name "agent-manager" -}}
{{- $route := dig "agentManager" "route" dict $v -}}
{{- $host := $route.hostname -}}
{{- if and (not $host) $domain }}{{ $host = printf "agentgateway.%s" $domain }}{{ end -}}
{{- $issuer := "" -}}
{{- if and $host $route.pathPrefix }}{{ $issuer = printf "https://%s%s" $host $route.pathPrefix }}{{ end -}}
{{- include "agent-platform.identity.applyLayout" (dict "oauth" $oauth "identity" $identity "login" $login "issuer" $issuer) -}}
{{- else if eq $name "cluster-manager" -}}
{{- include "agent-platform.identity.applyLayout" (dict "oauth" $oauth "identity" $identity "login" $login "issuer" "") -}}
{{- else if eq $name "skill-manager" -}}
{{- include "agent-platform.skillManager.applyIdentity" (dict "oauth" $oauth "identity" $identity "login" $login) -}}
{{- else -}}
{{- if and $login (eq (toString (dig "provider" "dex" $oauth)) "dex") -}}
{{- if not (kindIs "map" (index $oauth "dex")) }}{{ $_ := set $oauth "dex" dict }}{{ end -}}
{{- $dex := index $oauth "dex" -}}
{{- if and $login.issuerURL (not $dex.issuerURL) (not $identity.issuerUrl) }}{{ $_ := set $dex "issuerURL" $login.issuerURL }}{{ end -}}
{{- if and $login.clientID (not $dex.clientID) (not $identity.clientId) -}}
{{- $_ := set $dex "clientID" $login.clientID -}}
{{- if not $oauth.trustedAudiences }}{{ $_ := set $oauth "trustedAudiences" (list $login.clientID) }}{{ end -}}
{{- end -}}
{{- if and $login.existingSecret (not $oauth.existingSecret) (not $dex.clientSecret) (not $identity.existingSecret) }}{{ $_ := set $oauth "existingSecret" $login.existingSecret }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.modelManager.applySignIn" -}}
{{- $block := .block -}}
{{- $oauth := $block.oauth -}}
{{- $identity := .identity -}}
{{- $authorizationServer := $oauth.authorizationServer | default dict -}}
{{- $provider := $authorizationServer.openIDProvider | default dict -}}
{{- if ne (toString ($provider.type | default $identity.type | default "dex")) "dex" -}}
{{- fail "model-manager.oauth.resourceServer.requireResourceAccessTokens requires Dex" -}}
{{- end -}}
{{- if not (dig "enabled" true $authorizationServer) -}}
{{- fail "model-manager.oauth.resourceServer.requireResourceAccessTokens requires model-manager's OAuth authorization server" -}}
{{- end -}}
{{- if or (dig "github" "oauth" "tokenExchange" "tokenEndpoint" "" $block) (dig "github" "tokenExchange" "tokenEndpoint" "" $block) -}}
{{- fail "model-manager.oauth.resourceServer.requireResourceAccessTokens cannot be combined with model-manager.github.tokenExchange" -}}
{{- end -}}
{{- $issuer := urlParse (required "model-manager.oauth.resourceServer.requireResourceAccessTokens needs an HTTPS issuer or global.domain" ($authorizationServer.issuer | default .issuer)) -}}
{{- if or (ne $issuer.scheme "https") (not $issuer.host) (not (has ($issuer.path | default "") (list "" "/"))) -}}
{{- fail "model-manager.oauth.resourceServer.requireResourceAccessTokens requires an HTTPS issuer on a dedicated host" -}}
{{- end -}}
{{- $audiences := required "model-manager.oauth.resourceServer.requireResourceAccessTokens requires global.identity.kubernetes.audiences" (dig "kubernetes" "audiences" list $identity) -}}
{{- $scopes := list "openid" "profile" "email" "groups" "offline_access" -}}
{{- range $audience := $audiences -}}
{{- $scopes = append $scopes (printf "audience:server:client_id:%s" $audience) -}}
{{- end -}}
{{- $_ := set $provider "scopes" (uniq (concat $scopes ($provider.scopes | default list))) -}}
{{- $client := $provider.client | default dict -}}
{{- $_ := required "model-manager.oauth.authorizationServer.openIDProvider.client.id is required" $client.id -}}
{{- $_ := required "model-manager.oauth.authorizationServer.openIDProvider.client.secretKeyRef.name is required" (dig "secretKeyRef" "name" "" $client) -}}
{{- $_ := set $authorizationServer "openIDProvider" $provider -}}
{{- $_ := set $oauth "authorizationServer" $authorizationServer -}}
{{- $resourceServer := $oauth.resourceServer | default dict -}}
{{- $_ := set $resourceServer "requireResourceAccessTokens" true -}}
{{- $_ := set $oauth "resourceServer" $resourceServer -}}
{{- $_ := mergeOverwrite $block (dict "muster" (dict "mcpServer" (dict "auth" (dict "forwardToken" false "grantScope" "subject")))) -}}
{{- end -}}

{{/*
agent-platform.identity.apply for a manager on mcp-oauth's values layout
(model-manager from 1.25.0, cluster-manager from 0.40.0-rc.1, agent-manager
from 4.0.0): the same defaults, written to oauth.authorizationServer instead of
the deprecated keys —
upstream.issuer from muster's issuer, upstream.client.id from its client,
upstream.client.secretKeyRef from its existingSecret (key dex-client-secret),
and authorizationServer.issuer from .issuer when it is not empty
(model-manager: https://agentgateway.<global.domain>/model-manager, the
resource URL it has always announced; agent-manager: its route's URL;
cluster-manager passes none, its chart derives https://<fullname>.<global.domain>). A key is filled
only when the new key, its deprecated key and global.identity all leave it
unset, so an installation's own value in either layout stands. The client's
audiences need no fill: the chart derives the trusted issuer's audiences from
upstream.client.id. Only for the dex provider (upstream.type, else the
deprecated provider, else global.identity.type, else dex). Emits nothing.
The OpenID Provider block is authorizationServer.<openIDProviderKey>:
openIDProvider for model-manager from 2.0.0-rc.2 (helm-mcp-lib v0.5.0),
upstream for the managers still on the earlier layout.
Usage: include "agent-platform.identity.applyLayout" (dict "oauth" $oauth "identity" $identity "login" $login "issuer" $issuer "openIDProviderKey" "openIDProvider")
*/}}
{{- define "agent-platform.identity.applyLayout" -}}
{{- $oauth := .oauth -}}
{{- $key := .openIDProviderKey | default "upstream" -}}
{{- $identity := .identity -}}
{{- $login := .login -}}
{{- if not (kindIs "map" (index $oauth "authorizationServer")) }}{{ $_ := set $oauth "authorizationServer" dict }}{{ end -}}
{{- $as := index $oauth "authorizationServer" -}}
{{- $dex := dig "dex" dict $oauth -}}
{{- $provider := dig $key "type" "" $as | default (dig "provider" "" $oauth) | default (dig "type" "" $identity) | default "dex" -}}
{{- if and $login (eq (toString $provider) "dex") -}}
{{- if not (kindIs "map" (index $as $key)) }}{{ $_ := set $as $key dict }}{{ end -}}
{{- $openIDProvider := index $as $key -}}
{{- if not (kindIs "map" (index $openIDProvider "client")) }}{{ $_ := set $openIDProvider "client" dict }}{{ end -}}
{{- $client := index $openIDProvider "client" -}}
{{- if and $login.issuerURL (not $openIDProvider.issuer) (not $dex.issuerURL) (not $identity.issuerUrl) }}{{ $_ := set $openIDProvider "issuer" $login.issuerURL }}{{ end -}}
{{- if and $login.clientID (not $client.id) (not $dex.clientID) (not $identity.clientId) }}{{ $_ := set $client "id" $login.clientID }}{{ end -}}
{{- if and $login.existingSecret (not (dig "secretKeyRef" "name" "" $client)) (not $oauth.existingSecret) (not $dex.clientSecret) (not $identity.existingSecret) -}}
{{- $_ := set $client "secretKeyRef" (dict "name" $login.existingSecret "key" "dex-client-secret") -}}
{{- end -}}
{{- if not $client }}{{ $_ := unset $openIDProvider "client" }}{{ end -}}
{{- if not $openIDProvider }}{{ $_ := unset $as $key }}{{ end -}}
{{- end -}}
{{- if and .issuer (not $as.issuer) (not $oauth.baseURL) }}{{ $_ := set $as "issuer" .issuer }}{{ end -}}
{{- if not $as }}{{ $_ := unset $oauth "authorizationServer" }}{{ end -}}
{{- end -}}

{{/*
agent-platform.oauth.applyDexIDTokenCompatibility: a component with
dexIDTokenCompatibility.enabled trusts the Dex ID tokens muster forwards
(docs/reference.md). Left alone: a block that sets its own trustedIssuers or
requires resource access tokens, and a component whose valuesFromRefs can set
its sign-in, which Flux resolves after this render: a reference to whole values,
or one whose targetPath is under oauth, global or muster. So is one while the
login names no issuer, or no audience to accept. Emits nothing.
*/}}
{{- define "agent-platform.oauth.applyDexIDTokenCompatibility" -}}
{{- $component := .component -}}
{{- $refSetsSignIn := false -}}
{{- range ($component.valuesFromRefs | default list) -}}
{{- if has (regexReplaceAll "[.[].*$" (.targetPath | default "") "") (list "" "oauth" "global" "muster") -}}
{{- $refSetsSignIn = true -}}
{{- end -}}
{{- end -}}
{{- if and $component.valuesFrom (not $refSetsSignIn) -}}
{{- $values := .values -}}
{{- $componentValues := index $values $component.valuesFrom | default dict -}}
{{- $oauth := $componentValues.oauth | default dict -}}
{{- $resourceServer := $oauth.resourceServer | default dict -}}
{{- $mcpServer := dig "muster" "mcpServer" dict $componentValues -}}
{{- if and (dig "enabled" true $oauth) (dig "enabled" true $mcpServer) (dig "auth" "forwardToken" true $mcpServer) (not (hasKey $resourceServer "trustedIssuers")) (not $resourceServer.requireResourceAccessTokens) -}}
{{- $global := merge (deepCopy ($componentValues.global | default dict)) $values.global -}}
{{- $identity := dig "identity" dict $global -}}
{{- $authorizationServer := $oauth.authorizationServer | default dict -}}
{{- $provider := $authorizationServer.openIDProvider | default $authorizationServer.upstream | default dict -}}
{{- $login := include "agent-platform.identity.musterLogin" $values | fromJson -}}
{{- if and $login (eq ($provider.type | default $identity.type | default "dex") "dex") -}}
{{- $platformIdentity := dig "identity" dict $values.global -}}
{{- $issuer := $login.issuerURL | default $platformIdentity.issuerUrl -}}
{{- $audiences := list ($login.clientID | default $platformIdentity.clientId) -}}
{{- if $component.dexIDTokenCompatibility.acceptKubernetesAudiences -}}
{{- $audiences = concat $audiences (dig "kubernetes" "audiences" list $identity) -}}
{{- end -}}
{{- $audiences = $audiences | compact | uniq -}}
{{- if and $issuer $audiences -}}
{{- $entry := dict "issuer" $issuer "jwksURI" (printf "%s/keys" (trimSuffix "/" $issuer)) "openIDProvider" true
    "audiences" $audiences "acceptedTypHeaders" (list "" "JWT") "allowPrivateIPJWKSHosts" (list (urlParse $issuer).hostname) -}}
{{- $ca := dig "certificateAuthority" "secretKeyRef" dict $provider -}}
{{- if and $ca.name (eq ($provider.issuer | default $identity.issuerUrl | default $issuer) $issuer) -}}
{{- $_ := set $entry "certificateAuthority" (dict "secretKeyRef" (dict "name" $ca.name "key" ($ca.key | default "ca.crt"))) -}}
{{- else if dig "ca" "secretName" "" $identity -}}
{{- $_ := set $entry "certificateAuthority" (dict "secretKeyRef" (dict "name" $identity.ca.secretName "key" ($identity.ca.key | default "ca.crt"))) -}}
{{- end -}}
{{- $_ := set $resourceServer "requireResourceAccessTokens" false -}}
{{- $_ := set $resourceServer "trustedIssuers" (list $entry) -}}
{{- $_ := set $oauth "resourceServer" $resourceServer -}}
{{- $_ := set $componentValues "oauth" $oauth -}}
{{- $_ := set $values $component.valuesFrom $componentValues -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
agent-platform.identity.apply for the skill-manager, on helm-mcp-lib's oauth
layout. It signs people in at the OpenID Provider as its own client,
skill-manager, whose redirect URI is <its issuer>/oauth/callback, with the
client secret in the Secret skill-manager-dex-client (key dex-client-secret);
the installation registers both at Dex. The OpenID Provider's issuer comes
from global.identity, else muster's login. Its resource server accepts the
OpenID Provider's ID tokens of muster's client, which agent-manager and the
portal forward on their calls (resourceServer.trustedIssuers: issuer, its
/keys, audiences [muster's client], openIDProvider, Dex's ID tokens carry no
typ, the issuer's host may resolve to a private address, the CA of
global.identity.ca). A key the block sets is kept, and a trustedIssuers list
it sets replaces the derived one. Emits nothing.
Usage: include "agent-platform.skillManager.applyIdentity" (dict "oauth" $oauth "identity" $identity "login" $login)
*/}}
{{- define "agent-platform.skillManager.applyIdentity" -}}
{{- $oauth := .oauth -}}
{{- $identity := .identity -}}
{{- $login := .login -}}
{{- $provider := dig "authorizationServer" "openIDProvider" "type" "" $oauth | default (dig "type" "" $identity) | default "dex" -}}
{{- if eq (toString $provider) "dex" -}}
{{- if not (kindIs "map" (index $oauth "authorizationServer")) }}{{ $_ := set $oauth "authorizationServer" dict }}{{ end -}}
{{- $as := index $oauth "authorizationServer" -}}
{{- if not (kindIs "map" (index $as "openIDProvider")) }}{{ $_ := set $as "openIDProvider" dict }}{{ end -}}
{{- $openIDProvider := index $as "openIDProvider" -}}
{{- if not (kindIs "map" (index $openIDProvider "client")) }}{{ $_ := set $openIDProvider "client" dict }}{{ end -}}
{{- $client := index $openIDProvider "client" -}}
{{- $issuer := $openIDProvider.issuer | default $identity.issuerUrl | default $login.issuerURL | default "" -}}
{{- if and $issuer (not $openIDProvider.issuer) }}{{ $_ := set $openIDProvider "issuer" $issuer }}{{ end -}}
{{- if not $client.id }}{{ $_ := set $client "id" "skill-manager" }}{{ end -}}
{{- if not (dig "secretKeyRef" "name" "" $client) }}{{ $_ := set $client "secretKeyRef" (dict "name" "skill-manager-dex-client" "key" "dex-client-secret") }}{{ end -}}
{{- $audience := $identity.clientId | default $login.clientID | default "" -}}
{{- $rs := index $oauth "resourceServer" | default dict -}}
{{- if and $issuer $audience (kindIs "map" $rs) (not $rs.trustedIssuers) -}}
{{- $entry := include "agent-platform.identity.dexTrustedIssuer" (dict "issuer" $issuer "audiences" (list $audience) "identity" $identity) | fromJson -}}
{{- $_ := set $rs "trustedIssuers" (list $entry) -}}
{{- if not (hasKey $rs "requireResourceAccessTokens") -}}{{- $_ := set $rs "requireResourceAccessTokens" false -}}{{- end -}}
{{- $_ := set $oauth "resourceServer" $rs -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The resource server's trusted issuer for the platform's Dex login, in
helm-mcp-lib's oauth.resourceServer.trustedIssuers shape: the ID tokens
muster, agent-manager and the portal forward as a call's bearer. issuer
without its trailing slash, jwksURI <issuer>/keys, .audiences, openIDProvider
(the issuer the protected-resource metadata advertises), Dex's ID tokens carry
no typ, the issuer's host may resolve to a private address, and the CA of
global.identity.ca (.identity) while it names one. Emits JSON.
Usage: include "agent-platform.identity.dexTrustedIssuer" (dict "issuer" $issuer "audiences" $audiences "identity" $identity) | fromJson
*/}}
{{- define "agent-platform.identity.dexTrustedIssuer" -}}
{{- $issuer := trimSuffix "/" .issuer -}}
{{- $host := regexReplaceAll ":[0-9]+$" (urlParse $issuer).host "" -}}
{{- $entry := dict "issuer" $issuer "jwksURI" (printf "%s/keys" $issuer) "audiences" .audiences "openIDProvider" true "acceptedTypHeaders" (list "" "JWT") "allowPrivateIPJWKSHosts" (list $host) -}}
{{- with dig "ca" "secretName" "" .identity -}}
{{- $_ := set $entry "certificateAuthority" (dict "secretKeyRef" (dict "name" . "key" (dig "ca" "key" "ca.crt" $.identity))) -}}
{{- end -}}
{{- $entry | toJson -}}
{{- end -}}

{{/*
The one-login guard for a manager whose oauth block does not reach the
connectivity release, where the other managers' guards run (their
validate.yaml): today the skill-manager (giantswarm/agent-platform#1382). Runs
on the $shaped copy after agent-platform.identity.apply, so it reads the block
the manager's release runs with. While the block's OAuth is on with the dex
provider, an OpenID Provider issuer that disagrees with global.identity.issuerUrl
fails the render, naming both values: the platform has one login provider.
Its client is its own (agent-platform.skillManager.applyIdentity), so no
client is compared. Once the installation names muster's login
(agent-platform.identity.musterLogin has an issuer), its authorization
server's issuer without global.domain fails the render too: the chart derives
https://<fullname>.<global.domain>. Emits nothing.
Usage: include "agent-platform.identity.validate" (dict "name" "skill-manager" "values" $shaped)
*/}}
{{- define "agent-platform.identity.validate" -}}
{{- $name := .name -}}
{{- $v := .values -}}
{{- $block := index $v $name | default dict -}}
{{- $oauth := dig "oauth" dict $block -}}
{{- $global := index $v "global" | default dict -}}
{{- $identity := dig "identity" dict $global -}}
{{- if and (kindIs "map" $oauth) (dig "enabled" false $oauth) (eq (toString (dig "authorizationServer" "openIDProvider" "type" "" $oauth | default (dig "type" "dex" $identity))) "dex") -}}
{{- $own := dig "authorizationServer" "openIDProvider" "issuer" "" $oauth -}}
{{- $want := dig "issuerUrl" "" $identity -}}
{{- if and $own $want (ne (trimSuffix "/" (toString $own)) (trimSuffix "/" (toString $want))) -}}
{{- fail (printf "%s.oauth.authorizationServer.openIDProvider.issuer (%s) differs from global.identity.issuerUrl (%s); the platform has one OpenID Provider" $name $own $want) -}}
{{- end -}}
{{- $login := include "agent-platform.identity.musterLogin" $v | fromJson -}}
{{- if and $login.issuerURL (dig "authorizationServer" "enabled" true $oauth) (not (dig "authorizationServer" "issuer" "" $oauth)) (not (dig "domain" "" $global)) -}}
{{- fail (printf "%s.oauth.authorizationServer.issuer is empty and global.domain is not set: muster signs in at %s's authorization server, whose chart derives https://<fullname>.<global.domain>; set global.domain, or %s.oauth.authorizationServer.issuer" $name $name $name) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Whether the bundled Flux engine is on — components.flux.enabled, read through
the same helper as every other roster entry (a missing entry counts as on, as
Helm treats a dependency whose condition path is absent). Emits "true" or "".
*/}}
{{- define "agent-platform.engineEnabled" -}}
{{- include "agent-platform.componentEnabled" (dict "root" . "name" "flux") -}}
{{- end -}}

{{/*
The namespace the kagent component installs its workloads into, when it is one
the install would not otherwise create — the bundled engine's pre-install /
pre-upgrade hook creates it (templates/hooks/kagent-namespace.yaml). Empty
unless ALL of: the bundled engine is on (with the engine off this chart is a
pure renderer for a cluster's own Flux, and that cluster creates the namespace
out of band — the fleet's bases do), the kagent component is on,
kagent.namespaceOverride is set, and it differs from the namespace the platform
HelmReleases target (gitops.targetNamespace, else the release namespace — that
one helm-controller creates itself, install.createNamespace).
Why a hook, and why here: the kagent chart renders its objects into
kagent.namespaceOverride while its HelmRelease targets the platform namespace,
so helm-controller's createNamespace never creates `kagent`; the one chart
object that does — the connectivity chart's Namespace — sits in a release that
dependsOn kagent. A first install on a cluster without the namespace failed
every kagent attempt with `namespaces "kagent" not found` until the retries
were exhausted, and everything behind kagent waited
(giantswarm/agent-platform#306). The Namespace is deliberately NOT an object of
this release: the connectivity release renders and tracks it (adopting the
existing one on its install), and two Helm releases must never track one
object — a second tracked owner flips meta.helm.sh/release-name and the other
release's next upgrade fails on ownership metadata. A hook resource is not a
release object, and a Job that runs `kubectl create namespace` when it is
missing leaves exactly what the bases and the lab leave: a bare Namespace the
connectivity release adopts.
Usage: include "agent-platform.kagent.hookNamespace" .
*/}}
{{- define "agent-platform.kagent.hookNamespace" -}}
{{- if and (eq (include "agent-platform.engineEnabled" .) "true") (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- $ns := dig "namespaceOverride" "" (.Values.kagent | default dict) -}}
{{- $target := include "agent-platform.targetNamespace" . -}}
{{- if and $ns (ne $ns $target) }}{{ $ns }}{{ end -}}
{{- end -}}
{{- end -}}

{{/*
The namespace the kagent component's objects live in: kagent.namespaceOverride,
else the namespace the platform HelmReleases target (gitops.targetNamespace,
else the release namespace).
Usage: include "agent-platform.kagent.namespace" .
*/}}
{{- define "agent-platform.kagent.namespace" -}}
{{- dig "namespaceOverride" "" (.Values.kagent | default dict) | default (include "agent-platform.targetNamespace" .) -}}
{{- end -}}

{{/*
The first release of the workspace-manager line (giantswarm/workspace-manager)
whose chart takes kagent.address, kagent.namespace and kagent.port (the session
directories' cleanup from kagent's record of each Session's last turn); every
earlier release's closed values schema refuses a kagent block. From it on
(a release candidate of it included) the chart derives
workspace-manager.kagent.address (agent-platform.componentDerivedValues). One
line, no comment inside the define.
*/}}
{{- define "agent-platform.workspaceManager.kagentFloor" -}}0.4.0{{- end -}}

{{/*
The first release of the workspace-manager line that calls the kagent
controller with a projected ServiceAccount token of kagent.tokenAudience, which
the controller's kubernetes authorization mode needs (agent-platform.kagent.authorization).
*/}}
{{- define "agent-platform.workspaceManager.tokenFloor" -}}0.10.0{{- end -}}

{{/*
The first release of the workspace-manager line whose token store is
oauth.storage; its values schema refuses oauth.authorizationServer.storage.
*/}}
{{- define "agent-platform.workspaceManager.oauthStorageFloor" -}}0.20.0-rc.6{{- end -}}

{{/*
The first release of the toolchain-manager line whose values schema takes the
helm-mcp-lib layout agent-platform.toolchainManager.derived renders.
*/}}
{{- define "agent-platform.toolchainManager.layoutFloor" -}}0.8.0-rc.6{{- end -}}

{{/*
agent-manager's organization values, as JSON. tenants.enabled follows the
organization switch. The 2.20.0 floor keeps the connectivity chart as the
only owner of agent-platform-tenant-flux. Credential UI URLs are explicit
client configuration; this chart does not derive them from Backstage. One
form serves organization and installation models, with or without the
organization switch.
tenants.fluxNamespace is agentPlatformOrganizations.fluxNamespace while
agent-manager reads the organizations' Kustomizations there
(agent-platform.agentManager.kustomizationReader: the organizations and
agent-manager on, fluxNamespace set, no remote target) and the floor of
components.agent-manager.versionRange as Flux reads it (after
gitops.prereleases widens it), its prerelease included, is
agent-platform.agentManager.fluxNamespaceFloor or later. agent-manager then
takes an organization's own Kustomization only where the release's namespace
label names that namespace, and its ServiceAccount reads nowhere else
(--organizations-flux-namespace, giantswarm/agent-manager#556). Below the
floor nothing is derived and the render does not fail: every earlier chart's
values schema refuses an unknown tenants key, and that agent-manager keeps its
fallback where the name label alone names the organization's Kustomization
(the namespace label is trusted). An own tenants.fluxNamespace is refused,
as every own tenants key but enabled and commit.
Usage: include "agent-platform.agentManager.organizations" $root | fromJson
*/}}
{{- define "agent-platform.agentManager.organizations" -}}
{{- $am := index .Values "agent-manager" | default dict -}}
{{- $on := eq (include "agent-platform.organizations.on" .) "true" -}}
{{- if hasKey $am "devPortal" -}}
{{- fail "agent-manager.devPortal is unsupported: configure agent-manager.credentials.uiURL with the client's HTTPS URL template containing {operation}" -}}
{{- end -}}
{{- if or (hasKey $am "credentials") (hasKey $am "githubTokenExchange") -}}
{{- if not (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" "2.22.0")) -}}
{{- fail "agent-manager credential operations and GitHub token exchange need components.agent-manager.versionRange with a floor of 2.22.0 or later" -}}
{{- end -}}
{{- end -}}
{{- if hasKey (dig "github" dict $am | default dict) "tokenExchange" -}}
{{- $managerFloor := include "agent-platform.semverRangeFloor" (dig "agent-manager" "versionRange" "" .Values.components) -}}
{{- if or (not $managerFloor) (lt ((semver $managerFloor).Compare (semver "3.0.0-rc.10")) 0) -}}
{{- fail "agent-manager.github.tokenExchange needs components.agent-manager.versionRange with a floor of 3.0.0-rc.10 or later" -}}
{{- end -}}
{{- $musterFloor := include "agent-platform.semverRangeFloor" (dig "muster" "versionRange" "" .Values.components) -}}
{{- if or (not $musterFloor) (lt ((semver $musterFloor).Compare (semver "5.63.2")) 0) -}}
{{- fail "agent-manager.github.tokenExchange needs components.muster.versionRange with a floor of 5.63.2 or later" -}}
{{- end -}}
{{- end -}}
{{- if and (dig "credentials" "uiURL" "" $am) (not (and (dig "oauth" "enabled" false $am) (dig "oauth" "downstream" "enabled" false $am))) -}}
{{- fail "agent-manager.credentials.uiURL needs agent-manager.oauth.enabled and agent-manager.oauth.downstream.enabled: the credential form posts the value to agent-manager as the person" -}}
{{- end -}}
{{- $uiURL := dig "credentials" "uiURL" "" $am -}}
{{- if $uiURL -}}
{{- if contains "#" $uiURL -}}
{{- fail "agent-manager.credentials.uiURL must not contain #: agent-manager refuses a fragment in the template" -}}
{{- end -}}
{{- $variables := list -}}
{{- range $expression := regexFindAll `\{[^{}]*\}` $uiURL -1 -}}
{{- range $variable := splitList "," (regexReplaceAll `^\{[+./;?&]?|\}$` $expression "") -}}
{{- $variables = append $variables (regexReplaceAll `(:[0-9]+|\*)$` $variable "") -}}
{{- end -}}
{{- end -}}
{{- if and (not $on) (not (include "agent-platform.agentManager.installationModelsFloor" .)) -}}
{{- fail "agent-manager.credentials.uiURL without agentPlatformOrganizations.enabled needs components.agent-manager.versionRange with a floor of 3.1.0-rc.11 or later" -}}
{{- end -}}
{{- if and (has "namespace" $variables) (not (include "agent-platform.agentManager.installationModelsFloor" .)) -}}
{{- fail "agent-manager.credentials.uiURL with a {namespace} expression needs components.agent-manager.versionRange with a floor of 3.1.0-rc.11 or later: earlier agent-manager releases refuse {namespace} when the server starts" -}}
{{- end -}}
{{- if and (not $on) (or (not (has "namespace" $variables)) (has "parent" $variables) (has "organization" $variables)) -}}
{{- fail "agent-manager.credentials.uiURL needs a {namespace} expression and no {parent} or {organization} without agentPlatformOrganizations.enabled: installation model links name the kagent namespace, and agent-manager refuses any other template" -}}
{{- end -}}
{{- if and $on (has "parent" $variables) -}}
{{- fail "agent-manager.credentials.uiURL must not have a {parent} expression with agentPlatformOrganizations.enabled: use {organization} or {namespace}. This chart's organizations have no parent namespace, and agent-manager 4 refuses {parent}" -}}
{{- end -}}
{{- end -}}
{{- $own := dig "tenants" dict $am | default dict -}}
{{- range $k, $_ := $own -}}
{{- if not (has $k (list "enabled" "commit")) -}}
{{- fail (printf "agent-manager.tenants.%s is unsupported: configure tenants.commit for organization GitOps writes; the chart derives tenants.enabled from agentPlatformOrganizations.enabled and tenants.fluxNamespace from agentPlatformOrganizations.fluxNamespace (agent-manager %s and later), so leave both unset" $k (include "agent-platform.agentManager.fluxNamespaceFloor" $)) -}}
{{- end -}}
{{- end -}}
{{- if and (hasKey $own "commit") (not (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" "2.20.0"))) -}}
{{- fail "agent-manager.tenants.commit needs components.agent-manager.versionRange with a floor of 2.20.0 or later" -}}
{{- end -}}
{{- if and (dig "commit" "platformModelsPath" "" $own) (not (include "agent-platform.agentManager.installationModelsFloor" .)) -}}
{{- fail "agent-manager.tenants.commit.platformModelsPath needs components.agent-manager.versionRange with a floor of 3.1.0-rc.11 or later" -}}
{{- end -}}
{{- if and (hasKey $own "enabled") (ne (toString $own.enabled) (toString $on)) -}}
{{- fail (printf "agent-manager.tenants.enabled (%v) differs from agentPlatformOrganizations.enabled (%v): agent-manager serves the organization tools exactly while the operator keeps the organization namespaces — set agentPlatformOrganizations.enabled and leave agent-manager.tenants.enabled unset" $own.enabled $on) -}}
{{- end -}}
{{- $out := dict "tenants" (dict "enabled" $on) -}}
{{- if $on -}}
{{- $floor := include "agent-platform.agentManager.organizationsFloor" . -}}
{{- if not (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" $floor)) -}}
{{- fail (printf "agentPlatformOrganizations.enabled needs agent-manager %s or later: components.agent-manager.versionRange (%s) admits a chart that renders the ClusterRole agent-platform-tenant-flux beside the connectivity chart's, and the two releases' upgrades end without it — raise the range's floor to %s" $floor (dig "agent-manager" "versionRange" "" .Values.components) $floor) -}}
{{- end -}}
{{- if not (and (dig "oauth" "enabled" false $am) (dig "oauth" "downstream" "enabled" false $am)) -}}
{{- fail "agentPlatformOrganizations.enabled needs agent-manager.oauth.enabled and agent-manager.oauth.downstream.enabled: the organization tools run as the caller, whose RoleBindings in the organization namespace grant the writes" -}}
{{- end -}}
{{- /* The floor of the range as Flux reads it (agent-platform.componentRef):
gitops.prereleases widens it as components.yaml does, so >=4.2.0 is >=4.2.0-0
there and admits the release candidates before the floor. A branch build's floor
(X.Y.Z-r<branch-hash>t<time>h<sha>) says nothing about the values its chart
takes, and its prerelease sorts by the hash: nothing is derived for it, as for
a floor below the release. */ -}}
{{- $amRange := (include "agent-platform.componentRef" (dict "root" . "key" "agent-manager") | fromJson).range -}}
{{- $amFloor := include "agent-platform.semverRangeFloor" $amRange -}}
{{- if and $amFloor (not (regexMatch "^r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" (toString (semver $amFloor).Prerelease))) (ge ((semver $amFloor).Compare (semver (include "agent-platform.agentManager.fluxNamespaceFloor" .))) 0) (include "agent-platform.agentManager.kustomizationReader" . | fromJson) -}}
{{- $_ := set $out.tenants "fluxNamespace" (dig "fluxNamespace" "" (.Values.agentPlatformOrganizations | default dict)) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
muster's organization values, as JSON, while agentPlatformOrganizations.enabled
is on, {} while it is off. muster then serves the MCPServers of every
namespace the operator labels as an organization's, next to its own
namespace's, each to a person whom Kubernetes RBAC lets list mcpservers there
(giantswarm/muster#1783), by the organization selector
(agent-platform.muster.organizationSelector):
  * {"mcpServerNamespaceSelector": <the organization selector>} below the
    muster floor agent-platform.muster.namespaceSelectorsFloor;
  * {"mcpServerNamespaceSelectors": [<the organization selector>,
    {"matchLabels": {"kubernetes.io/metadata.name": "public-agents"}}]} from
    it (agent-platform.muster.servesPlatformPublic,
    giantswarm/giantswarm#39882): muster's list of selectors, ORed
    (giantswarm/muster#2092, #2097), so muster serves the platform public
    namespace public-agents as an organization's namespace too. The API server
    sets the name label, and nobody can change it. The list replaces the
    single key: muster refuses both.
  * with it, from the muster floor of agent-platform.muster.takesPlatformNamespaces
    (5.78.0-rc.1 on the 5.x line), and while public-agents is not muster's own
    namespace, {"platformNamespaces":
    ["public-agents"]} (giantswarm/giantswarm#39884): muster exposes the
    tools, prompts and resources of public-agents' servers without the
    namespace, x_slack_<tool> and not x_public-agents_slack_<tool>, as before
    the connectors moved there; the server keys (public-agents/slack, in
    server: selectors) keep it. A server of muster's namespace that exposes
    the same names keeps them, and the one of public-agents reads Failed
    while it exists (giantswarm/muster#2142). Below that floor the names keep
    the namespace.
The organizations' label is the same one the connectivity chart's policies
select the organization namespaces by, and only the operator sets it
(agent-platform-organization-labels). With the switch off an own
muster.muster.mcpServerNamespaceSelector or mcpServerNamespaceSelectors
travels unchanged; an own muster.muster.platformNamespaces fails the render
then: the chart derives none. The render fails, naming what is missing, when the switch
is on and:
  * an own muster.muster.mcpServerNamespaceSelector differs from the derived
    one, or is set at all from the floor: mergeOverwrite cannot remove it, so
    it would reach muster beside the derived list;
  * an own muster.muster.mcpServerNamespaceSelectors (an empty list is none)
    differs from the derived list, or is set at all below the floor, where
    the chart derives the single selector;
  * an own muster.muster.platformNamespaces (an empty list too) differs from
    the derived one, or is set at all where the chart derives none: below the
    floor muster's chart refuses the key;
  * the floor of components.muster.versionRange is below
    agent-platform.muster.organizationsFloor, whose chart takes the selector
    (an earlier chart refuses the key);
  * the floor of components.muster.versionRange is below
    agent-platform.muster.outboundSafetyFloor: organization admins and the
    organizations' Flux role write connectors, which muster may call only
    through its outbound guard (giantswarm/giantswarm#39603);
  * muster's OAuth server is off or not on the dex provider: muster lists the
    servers with the person's Dex token and refuses to start otherwise;
  * muster's MCP-server viewers are empty (musterMcpServerViewers, or
    tenants.platform.users while it is unset; giantswarm/agent-platform#1331):
    muster lists the servers of its own namespace as the person too, and with
    no subject the connectivity release binds nobody to list them
    (agent-platform:mcpserver-viewer). The connectivity chart resolves the
    viewers the same way (agent-platform.muster.mcpServerViewers): change
    both together.
Called from agent-platform.componentDerivedValues, i.e. only while
components.muster is on.
Usage: include "agent-platform.muster.organizations" $root | fromJson
*/}}
{{- define "agent-platform.muster.organizations" -}}
{{- if not (include "agent-platform.organizations.on" .) -}}
{{- /* With the switch off muster serves no namespace but its own, and the chart derives no platformNamespaces: an own value (an empty list too) fails, as it does where the chart derives none with the switch on. */ -}}
{{- $ownPlatform := dig "muster" "platformNamespaces" nil (.Values.muster | default dict) -}}
{{- if not (kindIs "invalid" $ownPlatform) -}}
{{- fail (printf "muster.muster.platformNamespaces (%s) is set, but agentPlatformOrganizations.enabled is off: muster serves no namespace but its own, and the chart derives muster.platformNamespaces itself once the organizations are on: leave muster.muster.platformNamespaces unset" (toJson $ownPlatform)) -}}
{{- end -}}
{{- dict | toJson -}}
{{- else -}}
{{- $m := dig "muster" dict (.Values.muster | default dict) | default dict -}}
{{- $selector := include "agent-platform.muster.organizationSelector" . | fromJson -}}
{{- $listFloor := include "agent-platform.muster.namespaceSelectorsFloor" . -}}
{{- $list := list -}}
{{- if include "agent-platform.muster.servesPlatformPublic" . -}}
{{- $list = list $selector (dict "matchLabels" (dict "kubernetes.io/metadata.name" (include "agent-platform.platformPublicNamespace" .))) -}}
{{- end -}}
{{- $own := dig "mcpServerNamespaceSelector" nil $m -}}
{{- $ownList := dig "mcpServerNamespaceSelectors" list $m | default list -}}
{{- if $list -}}
{{- if not (kindIs "invalid" $own) -}}
{{- fail (printf "muster.muster.mcpServerNamespaceSelector (%s) is set, but from muster %s agentPlatformOrganizations.enabled derives muster's list muster.mcpServerNamespaceSelectors (%s: the organization namespaces and public-agents), and muster refuses both: leave muster.muster.mcpServerNamespaceSelector unset" (toJson $own) $listFloor (toJson $list)) -}}
{{- end -}}
{{- if and $ownList (ne (toJson $ownList) (toJson $list)) -}}
{{- fail (printf "muster.muster.mcpServerNamespaceSelectors (%s) differs from the list agentPlatformOrganizations.enabled derives (%s): muster serves exactly the namespaces the operator labels as an organization's and public-agents — leave muster.muster.mcpServerNamespaceSelectors unset" (toJson $ownList) (toJson $list)) -}}
{{- end -}}
{{- else -}}
{{- with $own -}}
{{- if ne (toJson .) (toJson $selector) -}}
{{- fail (printf "muster.muster.mcpServerNamespaceSelector (%s) differs from the one agentPlatformOrganizations.enabled derives (%s): muster serves exactly the namespaces the operator labels as an organization's — leave muster.muster.mcpServerNamespaceSelector unset" (toJson .) (toJson $selector)) -}}
{{- end -}}
{{- end -}}
{{- /* Any value, an empty list too: muster's chart below the floor has a closed schema without the key. */ -}}
{{- if not (kindIs "invalid" (dig "mcpServerNamespaceSelectors" nil $m)) -}}
{{- fail (printf "muster.muster.mcpServerNamespaceSelectors (%s) is set, but below muster %s (components.muster.versionRange %q) agentPlatformOrganizations.enabled derives the single muster.mcpServerNamespaceSelector, and muster refuses both: leave muster.muster.mcpServerNamespaceSelectors unset, or raise the range's floor to %s or later (the chart's default range is at it: remove an own components.muster.versionRange), from which the chart derives the list itself" (toJson $ownList) $listFloor (dig "muster" "versionRange" "" .Values.components) $listFloor) -}}
{{- end -}}
{{- end -}}
{{- $floor := include "agent-platform.muster.organizationsFloor" . -}}
{{- if not (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" $floor)) -}}
{{- fail (printf "agentPlatformOrganizations.enabled needs muster %s or later, whose chart takes muster.mcpServerNamespaceSelector (giantswarm/muster#1783; an earlier chart refuses the key): components.muster.versionRange (%s) — raise the range's floor to %s" $floor (dig "muster" "versionRange" "" .Values.components) $floor) -}}
{{- end -}}
{{- $outbound := include "agent-platform.muster.outboundSafetyFloor" . -}}
{{- if not (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" $outbound)) -}}
{{- fail (printf "agentPlatformOrganizations.enabled needs muster %s or later, which guards its calls to an organization's connectors (giantswarm/muster#1996): organization admins and the organizations' Flux role write connectors: components.muster.versionRange (%s) — raise the range's floor to %s" $outbound (dig "muster" "versionRange" "" .Values.components) $outbound) -}}
{{- end -}}
{{- if not (and (dig "oauth" "server" "enabled" false $m) (eq (toString (dig "oauth" "server" "provider" "dex" $m)) "dex")) -}}
{{- fail "agentPlatformOrganizations.enabled needs muster.muster.oauth.server.enabled with the provider dex: muster lists the organizations' MCP servers with the person's Dex token and refuses to start with mcpServerNamespaceSelector otherwise" -}}
{{- end -}}
{{- $viewers := .Values.musterMcpServerViewers -}}
{{- if kindIs "invalid" $viewers -}}
{{- $viewers = dig "platform" "users" list (.Values.tenants | default dict) -}}
{{- end -}}
{{- if not $viewers -}}
{{- fail "agentPlatformOrganizations.enabled needs muster's MCP-server viewers, musterMcpServerViewers (or tenants.platform.users while musterMcpServerViewers is unset): muster lists the MCP servers of its own namespace as the person, and with no subject there the connectivity release binds nobody to list them (agent-platform:mcpserver-viewer)" -}}
{{- end -}}
{{- $platformFloor := include "agent-platform.muster.platformNamespacesFloor" . -}}
{{- $platform := list -}}
{{- $public := include "agent-platform.platformPublicNamespace" . -}}
{{- /* muster refuses its own namespace as a platform namespace: its servers' names carry none already. */ -}}
{{- if and $list (include "agent-platform.muster.takesPlatformNamespaces" .) (ne $public (include "agent-platform.muster.ownNamespace" .)) -}}
{{- $platform = list $public -}}
{{- end -}}
{{- $ownPlatform := dig "platformNamespaces" nil $m -}}
{{- if and $platform (not (kindIs "invalid" $ownPlatform)) (ne (toJson $ownPlatform) (toJson $platform)) -}}
{{- fail (printf "muster.muster.platformNamespaces (%s) differs from the one agentPlatformOrganizations.enabled derives (%s): muster exposes the servers of public-agents without the namespace, and of no other namespace — leave muster.muster.platformNamespaces unset" (toJson $ownPlatform) (toJson $platform)) -}}
{{- end -}}
{{- /* Any value, an empty list too: muster's chart below the floor has a closed schema without the key. */ -}}
{{- if and (not $platform) (not (kindIs "invalid" $ownPlatform)) -}}
{{- fail (printf "muster.muster.platformNamespaces (%s) is set, but below muster %s on the 5.x line or %s on the 6.x line (components.muster.versionRange %q, which muster's OCIRepository selects as %q), or while muster does not serve public-agents, the chart derives none, and muster's chart refuses the key: leave muster.muster.platformNamespaces unset, or raise the selected range's floor to that release or later, from which the chart derives it itself (where gitops.prereleases widens a floor such as >=6.0.0 to 6.0.0-0, which admits earlier release candidates, keep it as written with components.muster.prereleases: false or an exact version)" (toJson $ownPlatform) $platformFloor (include "agent-platform.muster.platformNamespacesFloor6" .) (dig "muster" "versionRange" "" .Values.components) (include "agent-platform.componentRef" (dict "root" . "key" "muster") | fromJson).range) -}}
{{- end -}}
{{- if $list -}}
{{- $out := dict "mcpServerNamespaceSelectors" $list -}}
{{- with $platform -}}{{- $_ := set $out "platformNamespaces" . -}}{{- end -}}
{{- $out | toJson -}}
{{- else -}}
{{- dict "mcpServerNamespaceSelector" $selector | toJson -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The organization selector, as JSON: the namespaces that carry the
organizations' label (agent-platform.orgNamespaces.label), whatever its value.
muster serves the organizations' MCPServers by it
(agent-platform.muster.organizations), and connector-manager writes
connectors by it (agent-platform.connectorManager.namespaceSelector).
Usage: include "agent-platform.muster.organizationSelector" . | fromJson
*/}}
{{- define "agent-platform.muster.organizationSelector" -}}
{{- dict "matchExpressions" (list (dict "key" (include "agent-platform.orgNamespaces.label" .) "operator" "Exists")) | toJson -}}
{{- end -}}

{{/*
The first muster release whose chart takes muster.mcpServerNamespaceSelector
(giantswarm/muster#1783). One line, no comment inside the define.
*/}}
{{- define "agent-platform.muster.organizationsFloor" -}}5.58.0{{- end -}}

{{/*
The first muster release whose chart takes muster.mcpServerNamespaceSelectors,
a list of namespace selectors, ORed (giantswarm/muster#2092; on the 5.75 line
by the backport giantswarm/muster#2097, first in 5.75.0-rc.1). The same
release scopes an entry of outbound.privateHosts to some namespaces
(giantswarm/muster#2093). One line, no comment inside the define.
*/}}
{{- define "agent-platform.muster.namespaceSelectorsFloor" -}}5.75.0-rc.1{{- end -}}

{{/*
The first muster release that takes muster.platformNamespaces, the namespaces
whose servers it exposes without the namespace segment (giantswarm/muster#2142;
on the 5.68 line by the backport giantswarm/muster#2143, first in 5.78.0-rc.1).
One line, no comment inside the define.
*/}}
{{- define "agent-platform.muster.platformNamespacesFloor" -}}5.78.0-rc.1{{- end -}}

{{/*
The first muster release of the 6.x line that takes muster.platformNamespaces
(giantswarm/muster#2142). One line, no comment inside the define.
*/}}
{{- define "agent-platform.muster.platformNamespacesFloor6" -}}6.0.0-rc.76{{- end -}}

{{/*
"true" when the floor of each alternative (split on "||") of the range muster's
OCIRepository selects is at or above the release that takes
muster.platformNamespaces on its line, else empty. The range is the one
templates/components.yaml renders (agent-platform.componentRef): with
gitops.prereleases widened where it widens it, and as written where it does not
(an exact version, a semverFilter, components.muster.prereleases: false). An
alternative without a floor (agent-platform.semverRangeFloor) never holds. The
floor of its line:
  - 5.x and below: agent-platform.muster.platformNamespacesFloor, its
    pre-release ignored as agent-platform.componentFloorAtLeast does, so a
    floor of 5.78.0 widened to 5.78.0-0 by gitops.prereleases holds (5.78.0's
    first release candidate takes the key);
  - 6.x and later: agent-platform.muster.platformNamespacesFloor6, compared with
    its release candidate number, because the 6.0.0 release candidates before
    it refuse the key; a floor of 6.0.0 widened to 6.0.0-0 does not hold, the
    exact version 6.0.0 or an unwidened >=6.0.0 does.
The limit: it reads the floors only, as every muster floor of this chart does.
An alternative with a pre-release floor and a plain <6.0.0 bound (Flux then
admits 6.0.0 release candidates), or a bound above 6.0.0-0, also admits the
6.0.0 release candidates before agent-platform.muster.platformNamespacesFloor6,
which refuse the key. Flux takes the newest admitted tag, which takes it; only
a registry whose newest such tag is older fails, loudly, at the muster
release. Hold a 5.x release candidate floor with <6.0.0-0.
Usage: include "agent-platform.muster.takesPlatformNamespaces" .
*/}}
{{- define "agent-platform.muster.takesPlatformNamespaces" -}}
{{- $range := (include "agent-platform.componentRef" (dict "root" . "key" "muster") | fromJson).range -}}
{{- $floor5 := semver (regexReplaceAll "-.*$" (include "agent-platform.muster.platformNamespacesFloor" .) "") -}}
{{- $floor6 := semver (include "agent-platform.muster.platformNamespacesFloor6" .) -}}
{{- $ok := and (trim $range) true -}}
{{- range $alt := splitList "||" $range -}}
{{- $raw := include "agent-platform.semverRangeFloor" $alt -}}
{{- if not $raw -}}
{{- $ok = false -}}
{{- else if lt ((semver $raw).Major | int) 6 -}}
{{- if lt ((semver (regexReplaceAll "-.*$" $raw "")).Compare $floor5) 0 -}}{{- $ok = false -}}{{- end -}}
{{- else -}}
{{- if lt ((semver $raw).Compare $floor6) 0 -}}{{- $ok = false -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if $ok -}}true{{- end -}}
{{- end -}}

{{/*
"true" while muster serves the platform public namespace public-agents
(giantswarm/giantswarm#39882), else empty: the organizations on (the
namespace exists, agent-platform.platformPublicNamespace), muster on, and the
floor of components.muster.versionRange at
agent-platform.muster.namespaceSelectorsFloor or later, a release candidate of
its version included (agent-platform.componentFloorAtLeast: with
gitops.prereleases a floor of 5.75.0 widens to 5.75.0-0 and still holds). The
chart's default range is at it; an installation that holds a range
below it does not get it.
It is the one condition of three things that go together, so that nobody
loses mcpserver-editor in muster's namespace while muster does not serve
public-agents:
  - muster's derived mcpServerNamespaceSelectors (agent-platform.muster.organizations);
  - with the change-over, mcpserver-editor without tenants.platformTeam
    (agent-platform.muster.closesOwnNamespace);
  - with the change-over, the guard on muster's own mcpserver-editor subjects
    (agent-platform.validateMusterConnectorAdmins).
Below the floor muster keeps the single organization selector and serves no
MCPServer of public-agents.
*/}}
{{- define "agent-platform.muster.servesPlatformPublic" -}}
{{- if and (include "agent-platform.platformPublicNamespace" .) (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.namespaceSelectorsFloor" .))) -}}true{{- end -}}
{{- end -}}

{{/*
"true" while muster's own namespace is closed to tenants.platformTeam
(giantswarm/giantswarm#39882, Q27 of the platform-public-namespace plan),
else empty: muster serves public-agents
(agent-platform.muster.servesPlatformPublic) and the change-over is on
(agent-platform.changeOver). muster calls the servers of its own namespace
without its outbound guard, so from then on the team writes connectors in
public-agents only: muster's mcpserver-editor binds muster's own subjects,
the admin groups (the muster release's derived rbac), and the render fails
while they name a subject of the team
(agent-platform.validateMusterConnectorAdmins). The team keeps
workflow-editor, and agent-platform:admin in public-agents
(agent-platform.organizations.platformPublicAdmins).
*/}}
{{- define "agent-platform.muster.closesOwnNamespace" -}}
{{- if and (include "agent-platform.muster.servesPlatformPublic" .) (include "agent-platform.changeOver" .) -}}true{{- end -}}
{{- end -}}

{{/*
An RBAC subject as the identity RBAC grants to, as a string, the key the
admission policies compare subjects by (agent-platform.operator.everyone, and
agent-platform.organizations.everyone in the connectivity chart):
"<kind>/<name>" for a User or a Group, and a ServiceAccount as its User name,
"User/system:serviceaccount:<namespace>:<name>", its namespace else the given
one (the namespace RBAC reads a missing one as). So a ServiceAccount and the
User of its name are one identity; apiGroup and a User's or Group's namespace
change nothing.
Usage: include "agent-platform.rbacIdentity" (dict "subject" $subject "namespace" $ns)
*/}}
{{- define "agent-platform.rbacIdentity" -}}
{{- $s := .subject | default dict -}}
{{- if eq (toString $s.kind) "ServiceAccount" -}}
{{- printf "User/system:serviceaccount:%s:%s" (toString ($s.namespace | default .namespace)) (toString $s.name) -}}
{{- else -}}
{{- printf "%s/%s" (toString $s.kind) (toString $s.name) -}}
{{- end -}}
{{- end -}}

{{/*
Fail the render while muster's namespace is closed to tenants.platformTeam
(agent-platform.muster.closesOwnNamespace) and muster's own
muster.rbac.mcpServerEditor.subjects names a subject of the team (SR15 of the
platform-public-namespace plan, giantswarm/giantswarm#39882): the chart no
longer appends the team there, so muster's own list must not name it either.
Subjects are compared as RBAC identities (agent-platform.rbacIdentity), a
ServiceAccount as the User of its name. A ServiceAccount of muster's list
that names no namespace is of muster's own namespace
(agent-platform.muster.ownNamespace), where muster binds it. One of the team
that names none is both: of the kagent namespace, where the platform tenant
binds it, and of muster's own, where the chart appended it to muster's
binding before; the guard refuses either.
*/}}
{{- define "agent-platform.validateMusterConnectorAdmins" -}}
{{- if include "agent-platform.muster.closesOwnNamespace" . -}}
{{- $musterNs := include "agent-platform.muster.ownNamespace" . -}}
{{- $kagentNs := include "agent-platform.kagent.namespace" . -}}
{{- $team := dict -}}
{{- range ((.Values.tenants | default dict).platformTeam | default list) -}}
{{- $_ := set $team (include "agent-platform.rbacIdentity" (dict "subject" . "namespace" $musterNs)) true -}}
{{- $_ := set $team (include "agent-platform.rbacIdentity" (dict "subject" . "namespace" $kagentNs)) true -}}
{{- end -}}
{{- $floor := include "agent-platform.muster.namespaceSelectorsFloor" . -}}
{{- range (dig "rbac" "mcpServerEditor" "subjects" list (.Values.muster | default dict) | default list) -}}
{{- if hasKey $team (include "agent-platform.rbacIdentity" (dict "subject" . "namespace" $musterNs)) -}}
{{- fail (printf "muster.rbac.mcpServerEditor.subjects names %s, a subject of tenants.platformTeam: with platformPublicNamespace.changeOver and muster %s or later the platform team writes connectors in public-agents only, not in muster's namespace %s, whose servers muster calls without its outbound guard. Remove it from muster.rbac.mcpServerEditor.subjects: the team keeps workflow-editor, and agent-platform:admin in public-agents" (toJson .) $floor $musterNs) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The first muster release with outbound safety for organizations' connectors
(giantswarm/muster#1996, #2002): it refuses internal addresses, drops
credentials on a cross-origin redirect and drops the grants on a new
destination. The connectivity chart lets organization admins and the
organizations' Flux role write MCPServers (giantswarm/giantswarm#39603), so
agentPlatformOrganizations.enabled refuses a lower muster floor
(agent-platform.muster.organizations). One line, no comment inside the define.
*/}}
{{- define "agent-platform.muster.outboundSafetyFloor" -}}5.68.0-rc.1{{- end -}}

{{/*
The first muster release that reads the governance configuration
(muster.governance: the mode and the servers it names per role) and enforces
tool approval (Governing tool calls): 5.67.0-rc.61 (giantswarm/muster#1912).
A guessed floor would render the configuration for a muster that ignores
it, so a `governed` platform would not be governed. The
same floor gates the approval block and the redirect allowlist entries below
(agent-platform.muster.approval, agent-platform.muster.redirectAllowlist), and
tests/verify-tool-approval.py takes it from here. Below it the meta chart
forwards none of them. One line, no comment inside the define.
*/}}
{{- define "agent-platform.muster.governanceFloor" -}}5.67.0-rc.61{{- end -}}

{{/*
The platform's governance mode (top-level `governance`: trusted, the default,
or governed), validated: anything else fails the render naming the key.
Usage: include "agent-platform.governance" $root
*/}}
{{- define "agent-platform.governance" -}}
{{- $g := .Values.governance | default dict -}}
{{- if not (kindIs "map" $g) -}}
{{- fail (printf "governance %q: governance is a map mirroring muster's governance configuration, {mode: trusted|governed, roleFloors: {role: [tools]}}: set governance.mode: %v" (toString $g) (toString $g)) -}}
{{- end -}}
{{- range $k, $_ := $g -}}
{{- if not (has $k (list "mode" "roleFloors")) -}}
{{- fail (printf "governance.%s: unknown key (want mode and roleFloors)" $k) -}}
{{- end -}}
{{- end -}}
{{- $mode := toString ($g.mode | default "trusted") -}}
{{- if not (has $mode (list "trusted" "governed")) -}}
{{- fail (printf "governance.mode %q: want trusted or governed (Governing tool calls: trusted lets agents create and start agents freely, governed asks a person first)" $mode) -}}
{{- end -}}
{{- $mode -}}
{{- end -}}

{{/*
The namespace a component's release installs its workloads (and its muster
MCPServer) into, as components.yaml places it: the platform's shared place
(agent-platform.platformNamespace) with components.<name>.inPlatformNamespace
(always for default-agent: agent-platform.validateDefaultAgentPlacement),
else the kagent namespace with components.<name>.inKagentNamespace, else
components.<name>.targetNamespace, else the platform's
(agent-platform.targetNamespace).
Usage: include "agent-platform.componentNamespace" (dict "root" $ "name" "model-manager")
*/}}
{{- define "agent-platform.componentNamespace" -}}
{{- $c := index (.root.Values.components | default dict) .name | default dict -}}
{{- if $c.inPlatformNamespace -}}
{{- include "agent-platform.platformNamespace" .root -}}
{{- else if $c.inKagentNamespace -}}
{{- include "agent-platform.kagent.namespace" .root -}}
{{- else -}}
{{- $c.targetNamespace | default (include "agent-platform.targetNamespace" .root) -}}
{{- end -}}
{{- end -}}

{{/*
muster's own namespace: muster.muster.namespace, else the muster release's
(agent-platform.muster.namespace). muster keys the servers there by name, and
its chart puts its editor bindings (mcpserver-editor, workflow-editor) there.
Usage: include "agent-platform.muster.ownNamespace" .
*/}}
{{- define "agent-platform.muster.ownNamespace" -}}
{{- dig "muster" "namespace" "" (.Values.muster | default dict) | default (include "agent-platform.muster.namespace" .) -}}
{{- end -}}

{{/*
muster's key for an MCPServer (muster's api.MCPServerKey): the name for a
server in muster's own namespace (agent-platform.muster.ownNamespace),
namespace/name for one outside it.
Usage: include "agent-platform.muster.serverKey" (dict "root" $ "namespace" $ns "name" $name)
*/}}
{{- define "agent-platform.muster.serverKey" -}}
{{- $musterNs := include "agent-platform.muster.ownNamespace" .root -}}
{{- if or (not .namespace) (eq .namespace $musterNs) -}}{{- .name -}}{{- else -}}{{- printf "%s/%s" .namespace .name -}}{{- end -}}
{{- end -}}

{{/*
The muster server keys of a governedServers source (top-level
governedServers.<source>), as a JSON list: the MCPServers the platform ships
for it while they render.
  - the manager components (agent-manager, model-manager, vm-manager,
    cluster-manager, workspace-manager, toolchain-manager, skill-manager):
    <component>.muster.mcpServer.name (default the component's name) in the
    component's namespace, while the component is on;
  - kagent: the connectivity chart's MCPServer kagent (kagent's session and
    sandbox tools), while the kagent component is on;
  - mcp-kubernetes: the connectivity chart's [<managementCluster>-]mcp-kubernetes
    while the mcp-kubernetes component and mcp-kubernetes.mcpServer.enabled are
    on;
  - connector-manager: connector-manager.muster.mcpServer.name (default
    connector-manager) in muster's namespace, where its chart puts its
    MCPServer, while the component and muster are on;
  - any other source without a family is a server key itself.
The optional family adds matching agent-platform-mcps registrations, whose
group selects the family. mcpServers takes precedence over mcpServersByName by namespace/name.
Usage: include "agent-platform.muster.governedKeys" (dict "root" $ "source" $source "family" $family) | fromJsonArray
*/}}
{{- define "agent-platform.muster.governedKeys" -}}
{{- $root := .root -}}
{{- $keys := list -}}
{{- $managers := list "agent-manager" "model-manager" "vm-manager" "cluster-manager" "workspace-manager" "toolchain-manager" "skill-manager" -}}
{{- $connNs := dig "agent-platform-connectivity" "targetNamespace" "" ($root.Values.components | default dict) | default (include "agent-platform.targetNamespace" $root) -}}
{{- if has .source $managers -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $root "name" .source)) (dig "muster" "mcpServer" "enabled" true (index $root.Values .source | default dict)) -}}
{{- $name := dig "muster" "mcpServer" "name" .source (index $root.Values .source | default dict) -}}
{{- $keys = append $keys (include "agent-platform.muster.serverKey" (dict "root" $root "namespace" (include "agent-platform.componentNamespace" (dict "root" $root "name" .source)) "name" $name)) -}}
{{- end -}}
{{- else if eq .source "connector-manager" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $root "name" "connector-manager")) (include "agent-platform.componentEnabled" (dict "root" $root "name" "muster")) (dig "muster" "mcpServer" "enabled" true (index $root.Values "connector-manager" | default dict)) -}}
{{- $name := dig "muster" "mcpServer" "name" "connector-manager" (index $root.Values "connector-manager" | default dict) -}}
{{- $keys = append $keys (include "agent-platform.muster.serverKey" (dict "root" $root "namespace" (include "agent-platform.muster.namespace" $root) "name" $name)) -}}
{{- end -}}
{{- else if eq .source "kagent" -}}
{{- if include "agent-platform.componentEnabled" (dict "root" $root "name" "kagent") -}}
{{- $keys = append $keys (include "agent-platform.muster.serverKey" (dict "root" $root "namespace" $connNs "name" "kagent")) -}}
{{- end -}}
{{- else if eq .source "mcp-kubernetes" -}}
{{- $mcpk := index $root.Values "mcp-kubernetes" | default dict -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $root "name" "mcp-kubernetes")) (dig "mcpServer" "enabled" true $mcpk) -}}
{{- $cluster := dig "mcpServer" "managementCluster" "" $mcpk -}}
{{- $keys = append $keys (include "agent-platform.muster.serverKey" (dict "root" $root "namespace" $connNs "name" (printf "%smcp-kubernetes" (ternary (printf "%s-" $cluster) "" (ne $cluster ""))))) -}}
{{- end -}}
{{- else if not .family -}}
{{- $keys = append $keys .source -}}
{{- end -}}
{{- if and .family (include "agent-platform.componentEnabled" (dict "root" $root "name" "agent-platform-mcps")) -}}
{{- $mcpsNs := include "agent-platform.componentNamespace" (dict "root" $root "name" "agent-platform-mcps") -}}
{{- $config := index $root.Values "agent-platform-mcps" | default dict -}}
{{- $servers := $config.mcpServers | default list -}}
{{- if kindIs "map" $servers -}}
{{- $named := $servers -}}
{{- $servers = list -}}
{{- range $name, $entry := $named -}}
{{- if and (hasKey $entry "name") (ne $entry.name $name) -}}
{{- fail (printf "agent-platform-mcps.mcpServers.%s.name must match its key" $name) -}}
{{- end -}}
{{- $servers = append $servers (merge (dict "name" $name) $entry) -}}
{{- end -}}
{{- end -}}
{{- range $name, $entry := $config.mcpServersByName -}}
{{- $servers = append $servers (merge (dict "name" $name) $entry) -}}
{{- end -}}
{{- $seen := dict -}}
{{- range $servers -}}
{{- $name := .name | default (printf "%s-mcp-%s" .cluster .group) -}}
{{- $key := include "agent-platform.muster.serverKey" (dict "root" $root "namespace" (.namespace | default $mcpsNs) "name" $name) -}}
{{- if and (not (hasKey $seen $key)) (eq .group $.family) (not (has $key $keys)) -}}
{{- $keys = append $keys $key -}}
{{- end -}}
{{- $_ := set $seen $key true -}}
{{- end -}}
{{- end -}}
{{- $keys | toJson -}}
{{- end -}}

{{/*
muster's governance configuration (Governing tool calls), rendered from the
platform's governance mode: `mode` (governance), `roleFloors`
(governance.roleFloors, when it names a role: role -> tool names muster adds to
its built-in floors) and `governedServers`, one entry {server, role, safe} per
MCPServer the platform ships for each source of the top-level governedServers
(agent-platform.muster.governedKeys): its role names the floors muster asks
agents for in both modes, its safe list the tools agents call unasked on
governed (every other tool of a governed server asks agents there, new and
renamed ones too). A source set to null governs nothing. An own
muster.muster.governance.governedServers entry stands for its server key,
first; an own mode that differs from `governance` fails (single source), and
so does an own muster.muster.governance.servers (the earlier shape, which
muster refuses beside governedServers). Only from the muster floor
agent-platform.muster.governanceFloor; {} below it, where `governed` fails the
render rather than silently asking nothing.
Usage: include "agent-platform.muster.governance" $root | fromJson
*/}}
{{- define "agent-platform.muster.governance" -}}
{{- $root := . -}}
{{- $mode := include "agent-platform.governance" . -}}
{{- $out := dict -}}
{{- $floor := include "agent-platform.muster.governanceFloor" . -}}
{{- if include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" $floor) -}}
{{- $own := dig "muster" "governance" dict (.Values.muster | default dict) | default dict -}}
{{- with $own.mode -}}
{{- if ne (toString .) $mode -}}
{{- fail (printf "muster.muster.governance.mode (%v) differs from governance.mode (%s): the platform's governance mode is governance.mode; leave muster.muster.governance.mode unset" . $mode) -}}
{{- end -}}
{{- end -}}
{{- if $own.servers -}}
{{- fail "muster.muster.governance.servers is the earlier governance shape, which muster does not read beside governedServers: name a server's role and safe list in the top-level governedServers (or muster.muster.governance.governedServers entries {server, role, safe})" -}}
{{- end -}}
{{- $servers := list -}}
{{- $seen := list -}}
{{- range ($own.governedServers | default list) -}}
{{- $servers = append $servers . -}}
{{- $seen = append $seen (toString .server) -}}
{{- end -}}
{{- range $source, $entry := (.Values.governedServers | default dict) -}}
{{- if $entry -}}
{{- if not (kindIs "map" $entry) -}}
{{- fail (printf "governedServers.%s: want {role, safe, family} or null, got %v" $source $entry) -}}
{{- end -}}
{{- range $k, $_ := $entry -}}
{{- if not (has $k (list "role" "safe" "family")) -}}
{{- fail (printf "governedServers.%s.%s: unknown key (want role, safe or family)" $source $k) -}}
{{- end -}}
{{- end -}}
{{- if and (hasKey $entry "family") (not (kindIs "string" $entry.family)) -}}
{{- fail (printf "governedServers.%s.family: want a family name" $source) -}}
{{- end -}}
{{- range (include "agent-platform.muster.governedKeys" (dict "root" $root "source" $source "family" $entry.family) | fromJsonArray) -}}
{{- if not (has . $seen) -}}
{{- $server := dict "server" . "safe" ($entry.safe | default list) -}}
{{- with $entry.role -}}{{- $_ := set $server "role" . -}}{{- end -}}
{{- $servers = append $servers $server -}}
{{- $seen = append $seen . -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out = dict "mode" $mode "governedServers" $servers -}}
{{- $floors := dig "roleFloors" dict (.Values.governance | default dict) | default dict -}}
{{- if and $floors $own.roleFloors -}}
{{- fail "muster.muster.governance.roleFloors and governance.roleFloors are both set: name role floors in governance.roleFloors only" -}}
{{- end -}}
{{- $floorPath := "governance.roleFloors" -}}
{{- if and (not $floors) $own.roleFloors -}}
{{- $floors = $own.roleFloors -}}
{{- $floorPath = "muster.muster.governance.roleFloors" -}}
{{- end -}}
{{- if not (kindIs "map" $floors) -}}
{{- fail (printf "%s: want a map of role names to lists of tool names" $floorPath) -}}
{{- end -}}
{{- range $role, $tools := $floors -}}
{{- if not (regexMatch "^[a-z][A-Za-z0-9]*$" $role) -}}
{{- fail (printf "%s: role %q: want a camelCase name (e.g. exampleManager)" $floorPath $role) -}}
{{- end -}}
{{- if not (kindIs "slice" $tools) -}}
{{- fail (printf "%s.%s: want a list of the server's own tool names" $floorPath $role) -}}
{{- end -}}
{{- range $tools -}}
{{- if not (and (kindIs "string" .) (regexMatch "^[A-Za-z0-9_.-]+$" (toString .))) -}}
{{- fail (printf "%s.%s: %v is not a tool name" $floorPath $role .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- /* Muster 5.78 and 5.79 have a built-in floor for add_backend only. */ -}}
{{- if (include "agent-platform.muster.governedKeys" (dict "root" $root "source" "model-manager") | fromJsonArray) -}}
{{- $floors = deepCopy $floors -}}
{{- $tools := get $floors "modelManager" | default list -}}
{{- if not (has "add_serving_backend" $tools) -}}
{{- $_ := set $floors "modelManager" (append $tools "add_serving_backend") -}}
{{- end -}}
{{- end -}}
{{- if $floors -}}
{{- $_ := set $out "roleFloors" $floors -}}
{{- end -}}
{{- else -}}
{{- if dig "roleFloors" nil (.Values.governance | default dict) -}}
{{- fail (printf "governance.roleFloors is set, but this chart renders muster's governance configuration only from the muster release that reads it (agent-platform.muster.governanceFloor%s), so the floors would be dropped and the servers of those roles would not ask: remove governance.roleFloors until then" (ternary ", unset in this chart" (printf " %s, above components.muster.versionRange" $floor) (not $floor))) -}}
{{- end -}}
{{- if dig "muster" "governance" nil (.Values.muster | default dict) -}}
{{- fail "muster.muster.governance is set, but this chart renders muster's governance configuration only from the muster release that reads it (agent-platform.muster.governanceFloor), and none is pinned: a mode passed to muster directly would claim a governed platform that governs nothing. Remove muster.muster.governance; the platform's governance is the governance value (mode, roleFloors)" -}}
{{- end -}}
{{- if ne $mode "trusted" -}}
{{- if not $floor -}}
{{- fail (printf "governance.mode %s: no muster release this chart knows reads the governance configuration yet (agent-platform.muster.governanceFloor is unset until one is released and pinned), so nothing would ask agents; keep governance.mode trusted" $mode) -}}
{{- end -}}
{{- fail (printf "governance.mode %s needs muster %s or later (the first release that reads the governance configuration), but components.muster.versionRange %q allows earlier releases: below it nothing would ask agents. Move components.muster.versionRange to >=%s, or keep governance.mode trusted" $mode $floor (dig "muster" "versionRange" "" .Values.components) $floor) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
agent-manager's ServiceAccount, as JSON {name, namespace}:
agent-manager.serviceAccount.name, else agent-manager.fullnameOverride (the
name its chart gives the ServiceAccount it creates), in agent-manager's
namespace. Every grant this chart makes to agent-manager's ServiceAccount
names it from here: muster-approval-binder
(agent-platform.muster.approvalBinderSubjects), the organizations' release
reader (agent-platform.operator.approvalReader) and the Kustomization reader
in the Flux namespace (agent-platform.agentManager.kustomizationReader). A
ServiceAccount the chart does not create needs its name: the render fails
without one, since the pods
would run as the namespace's `default` ServiceAccount, which other pods may
use, and every grant to agent-manager would be theirs too (security review
SR17 of giantswarm/giantswarm#39706). Include it only where such a grant is on.
Usage: include "agent-platform.agentManager.serviceAccount" $root | fromJson
*/}}
{{- define "agent-platform.agentManager.serviceAccount" -}}
{{- $am := index .Values "agent-manager" | default dict -}}
{{- $name := dig "serviceAccount" "name" "" $am -}}
{{- if not (dig "serviceAccount" "create" true $am) -}}
{{- if not $name -}}
{{- fail "agent-manager.serviceAccount.create is false without agent-manager.serviceAccount.name: this chart's grants to agent-manager (muster-approval-binder, which lets it send approval settings, the organizations' release reader and the Kustomization reader in the Flux namespace) would bind the namespace's default ServiceAccount, which every pod there may run as; name agent-manager's ServiceAccount" -}}
{{- end -}}
{{- else -}}
{{- $name = $name | default (required "agent-manager.fullnameOverride must be set" (dig "fullnameOverride" "" $am)) -}}
{{- end -}}
{{- dict "name" $name "namespace" (include "agent-platform.componentNamespace" (dict "root" . "name" "agent-manager")) | toJson -}}
{{- end -}}

{{/*
muster's ServiceAccount, as JSON {namespace, name}: muster's chart names it
muster.serviceAccount.name or its fullname (agent-platform.musterFullname),
in muster's namespace (agent-platform.muster.namespace). Fails the render
while muster.serviceAccount.create is false without a name: a grant to
muster would bind the namespace's default ServiceAccount.
Usage: include "agent-platform.muster.serviceAccount" . | fromJson
*/}}
{{- define "agent-platform.muster.serviceAccount" -}}
{{- $m := .Values.muster | default dict -}}
{{- $name := dig "serviceAccount" "name" "" $m -}}
{{- if not (dig "serviceAccount" "create" true $m) -}}
{{- if not $name -}}
{{- fail "muster.serviceAccount.create is false without muster.serviceAccount.name: the organizations' Secret reader (agent-platform.operator.musterSecretReader) would bind the namespace's default ServiceAccount, which every pod there may run as; name muster's ServiceAccount" -}}
{{- end -}}
{{- else -}}
{{- $name = $name | default (include "agent-platform.musterFullname" .) -}}
{{- end -}}
{{- dict "name" $name "namespace" (include "agent-platform.muster.namespace" .) | toJson -}}
{{- end -}}

{{/*
connector-manager's ServiceAccount, as JSON {name, namespace}:
connector-manager.serviceAccount.name, else the release name connector-manager
(its chart's full name, as the release name contains the chart name), in
connector-manager's namespace. Fails the render while
connector-manager.serviceAccount.create is false without a name: a grant to
connector-manager would bind the namespace's default ServiceAccount.
Usage: include "agent-platform.connectorManager.serviceAccount" . | fromJson
*/}}
{{- define "agent-platform.connectorManager.serviceAccount" -}}
{{- $cm := index .Values "connector-manager" | default dict -}}
{{- $name := dig "serviceAccount" "name" "" $cm -}}
{{- if and (not (dig "serviceAccount" "create" true $cm)) (not $name) -}}
{{- fail "connector-manager.serviceAccount.create is false without connector-manager.serviceAccount.name: the organizations' credential-api:manager binding (agent-platform.operator.credentialApiManagers) would bind the namespace's default ServiceAccount, which every pod there may run as; name connector-manager's ServiceAccount" -}}
{{- end -}}
{{- dict "name" ($name | default "connector-manager") "namespace" (include "agent-platform.componentNamespace" (dict "root" . "name" "connector-manager")) | toJson -}}
{{- end -}}

{{/*
muster's approval-binder subjects (muster.rbac.approvalBinder.subjects): the
muster chart ships the Role muster-approval-binder and binds it, in muster's
namespace where muster's sender review asks, to these subjects. The platform
binds agent-manager's ServiceAccount (agent-platform.agentManager.serviceAccount)
and nothing else, while agent-manager is on. An own
muster.rbac.approvalBinder.subjects stands. Only from the muster floor
agent-platform.muster.governanceFloor; [] below it.
Usage: include "agent-platform.muster.approvalBinderSubjects" $root | fromJsonArray
*/}}
{{- define "agent-platform.muster.approvalBinderSubjects" -}}
{{- $out := list -}}
{{- if and (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.governanceFloor" .))) (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) (not (dig "rbac" "approvalBinder" "subjects" list (.Values.muster | default dict))) -}}
{{- $sa := include "agent-platform.agentManager.serviceAccount" . | fromJson -}}
{{- $out = list (dict "kind" "ServiceAccount" "name" $sa.name "namespace" $sa.namespace) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
muster's approval-decider subjects (muster.rbac.approvalDecider.subjects): the
muster chart ships the Role muster-approval-decider (verb decide on
toolapprovals) and binds it, in muster's namespace where muster's workload
review asks, to these subjects. muster takes a trusted client's decision or
handoff request only with that client's own workload token beside the
person's (IA-01 of the inline approval security review). The platform binds
the portal's ServiceAccount (backstage.name, default backstage, in the
portal's namespace) and nothing else, while the portal is on and muster's
approval trusts a client (agent-platform.muster.approval renders
trustedClients) from agent-platform.muster.trustedClientsFloor, the first
muster that reviews the workload. An own muster.rbac.approvalDecider.subjects
stands (a portal deployed as its own release names its ServiceAccount there
and projects the token itself), but every entry must be a ServiceAccount: any
other kind fails the render, since a bound group or user could approve for
any person whose token it holds. [] otherwise.
Usage: include "agent-platform.muster.approvalDeciderSubjects" $root | fromJsonArray
*/}}
{{- define "agent-platform.muster.approvalDeciderSubjects" -}}
{{- range $s := (dig "rbac" "approvalDecider" "subjects" list (.Values.muster | default dict)) -}}
{{- if ne (toString (get ($s | default dict) "kind")) "ServiceAccount" -}}
{{- fail (printf "muster.rbac.approvalDecider.subjects lists a %s (%v): bind only the portal backend's ServiceAccount, the one workload that sends its token beside a person's; a bound group or user could approve for any person whose token it holds" (toString (get ($s | default dict) "kind") | default "subject without a kind") (get ($s | default dict) "name")) -}}
{{- end -}}
{{- end -}}
{{- $out := list -}}
{{- if and (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.trustedClientsFloor" .))) (include "agent-platform.componentEnabled" (dict "root" . "name" "backstage")) (not (dig "rbac" "approvalDecider" "subjects" list (.Values.muster | default dict))) -}}
{{- with (include "agent-platform.muster.approval" . | fromJson).trustedClients -}}
{{- $name := dig "name" "backstage" ($.Values.backstage | default dict) | default "backstage" -}}
{{- $out = list (dict "kind" "ServiceAccount" "name" $name "namespace" (include "agent-platform.componentNamespace" (dict "root" $ "name" "backstage"))) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The portal backend's projected ServiceAccount token for muster (audience
muster, an hour, rotated by the kubelet), at the path its muster backend
reads by default (/var/run/secrets/muster.giantswarm.io/serviceaccount/token),
while the platform binds the portal's ServiceAccount to muster-approval-decider
(agent-platform.muster.approvalDeciderSubjects). Emits JSON {volume, mount},
or {} otherwise.
Usage: include "agent-platform.backstage.musterWorkloadToken" $root | fromJson
*/}}
{{- define "agent-platform.backstage.musterWorkloadToken" -}}
{{- if include "agent-platform.muster.approvalDeciderSubjects" . | fromJsonArray -}}
{{- dict "volume" (dict "name" "muster-workload-token" "projected" (dict "sources" (list (dict "serviceAccountToken" (dict "audience" "muster" "expirationSeconds" 3600 "path" "token"))))) "mount" (dict "name" "muster-workload-token" "mountPath" "/var/run/secrets/muster.giantswarm.io/serviceaccount" "readOnly" true) | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/*
muster's approval configuration (muster.approval, rendered as `approval` into
config.yaml): installation, the name the approval page shows, from
backstage.installationName (the name the portal shows for this platform,
default agent-platform) unless muster.muster.approval.installation names its
own; any other own key (ttl) is kept. trustedClients, the OAuth clients muster
trusts with a person's approvals (the portal decides them inline in chat with
the person's token, and opens muster's connector sign-in signed in through a
one-time handoff ticket): the portal's own client
(agent-platform.backstage.oidcClient) while the portal is on with a dedicated
client, backstage.signInHandoff is on and muster is at least
agent-platform.muster.trustedClientsFloor, and none below it (an earlier
muster issues handoff tickets without the workload review and the sign-in
confirmation). An own list under either name (handoffClients, the earlier
one) stands from that floor (below it a non-empty one fails the render), and every entry must be the portal's dedicated
client: one naming the platform's shared client (global.identity.clientId,
else muster's login client) fails the render (every holder of such a token,
muster, an agent's delegation, a CLI, could then approve without the page's
own sign-in), and so does any other id (dex-k8s-authenticator, the kagent
UI's or klaus-gateway's client, a CLI's: people hold tokens of those too). Only from the muster floor
agent-platform.muster.governanceFloor; {} below it.
Usage: include "agent-platform.muster.approval" $root | fromJson
*/}}
{{- define "agent-platform.muster.approval" -}}
{{- $out := dict -}}
{{- if include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.governanceFloor" .)) -}}
{{- $own := dig "muster" "approval" dict (.Values.muster | default dict) | default dict -}}
{{- $out = mergeOverwrite (dict "installation" (include "agent-platform.portalInstallationName" .)) $own -}}
{{- $portal := include "agent-platform.backstage.oidcClient" . | fromJson -}}
{{- if and (not (hasKey $own "handoffClients")) (not (hasKey $own "trustedClients")) $portal.dedicated (dig "signInHandoff" true (.Values.backstage | default dict)) (include "agent-platform.componentEnabled" (dict "root" . "name" "backstage")) -}}
{{- if include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.trustedClientsFloor" .)) -}}
{{- $_ := set $out "trustedClients" (list $portal.clientId) -}}
{{- end -}}
{{- end -}}
{{- range $key := list "trustedClients" "handoffClients" -}}
{{- if and (get $out $key | default list) (not (include "agent-platform.componentFloorAtLeast" (dict "root" $ "name" "muster" "version" (include "agent-platform.muster.trustedClientsFloor" $)))) -}}
{{- fail (printf "muster.muster.approval.%s is set, but muster is below agent-platform.muster.trustedClientsFloor (or the floor is unset): an earlier muster issues handoff tickets without the workload review and the sign-in confirmation, so it must trust no client; raise components.muster.versionRange or drop the list" $key) -}}
{{- end -}}
{{- range $client := (get $out $key | default list) -}}
{{- if and $portal.platformClientId (eq (toString $client) $portal.platformClientId) -}}
{{- fail (printf "muster.muster.approval.%s lists %q, the platform's shared OAuth client: every holder of a token of that client (muster itself, agents acting for a person, CLIs) could approve a person's requests without muster's sign-in; list only the portal's own client (backstage.oidcClientId)" $key $portal.platformClientId) -}}
{{- end -}}
{{- if not (and $portal.dedicated (eq (toString $client) $portal.clientId)) -}}
{{- fail (printf "muster.muster.approval.%s lists %q, which is not the portal's own OAuth client (backstage.oidcClientId, set and other than the platform's shared client): muster trusts a listed client with a person's approvals, and people sign in to other clients (dex-k8s-authenticator, the kagent UI, klaus-gateway, CLIs) with tokens of their own; list only the portal's dedicated client" $key (toString $client)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The OAuth client the portal signs people in with: backstage.oidcClientId, else
the platform's shared client (global.identity.clientId). dedicated is true when
the portal's client is set and differs from the platform's client (global
.identity.clientId, else muster's login client); only a dedicated client may
be trusted for sign-in handoff (agent-platform.muster.approval). Emits JSON
{clientId, platformClientId, dedicated}.
Usage: include "agent-platform.backstage.oidcClient" $root | fromJson
*/}}
{{- define "agent-platform.backstage.oidcClient" -}}
{{- $login := include "agent-platform.identity.musterLogin" .Values | fromJson -}}
{{- $platform := toString (dig "identity" "clientId" "" (.Values.global | default dict) | default ($login.clientID | default "")) -}}
{{- $own := toString (dig "oidcClientId" "" (.Values.backstage | default dict) | default "") -}}
{{- dict "clientId" ($own | default $platform) "platformClientId" $platform "dedicated" (and (ne $own "") (ne $own $platform)) | toJson -}}
{{- end -}}

{{/*
The pages muster may send the browser back to after an approval
(muster.oauth.mcpClient.postLoginRedirectAllowlist; muster compares scheme and
host with its port exactly, and an entry admits its path and everything below
it at a segment boundary): the portal's Sessions pages,
https://<portal host>[:<backstage.publicPort>]/sessions, while the portal is on
and has a host (backstage.hostname, else backstage.<global.domain>; the port
only when backstage.publicPort is set and not 443, as on a lab edge on 8443),
and klaus-gateway's return, <klausGateway.obo.callbackBaseUrl>/auth/slack/return
(scheme, host and port as written; an http(s) URL with a host, else the
render fails naming the key), while klaus-gateway is on and names its
callbackBaseUrl. An own list's entries stay, first, each entry once. Only
from the muster floor agent-platform.muster.governanceFloor; [] below it.
muster renders the list only while muster.muster.oauth.mcpClient.enabled is
on (NOTES.txt says so when the list is not empty and it is off).
Usage: include "agent-platform.muster.redirectAllowlist" $root | fromJsonArray
*/}}
{{- define "agent-platform.muster.redirectAllowlist" -}}
{{- $out := list -}}
{{- if include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "muster" "version" (include "agent-platform.muster.governanceFloor" .)) -}}
{{- $out = dig "muster" "oauth" "mcpClient" "postLoginRedirectAllowlist" list (.Values.muster | default dict) | default list -}}
{{- $derived := list -}}
{{- $backstage := .Values.backstage | default dict -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "backstage") -}}
{{- $host := dig "hostname" "" $backstage -}}
{{- if and (not $host) .Values.global.domain -}}{{- $host = printf "backstage.%s" .Values.global.domain -}}{{- end -}}
{{- $port := toString (dig "publicPort" "" $backstage | default "") -}}
{{- if and $port (or (not (regexMatch "^[1-9][0-9]{0,4}$" $port)) (gt (atoi $port) 65535)) -}}
{{- fail (printf "backstage.publicPort %q: want the port the portal's public URL carries (1-65535), or empty for 443" $port) -}}
{{- end -}}
{{- if $host -}}{{- $derived = append $derived (printf "https://%s%s/sessions" $host (ternary (printf ":%s" $port) "" (and (ne $port "") (ne $port "443")))) -}}{{- end -}}
{{- end -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "klaus-gateway") -}}
{{- $base := dig "obo" "callbackBaseUrl" "" (.Values.klausGateway | default dict) | trimSuffix "/" -}}
{{- if $base -}}
{{- $u := urlParse $base -}}
{{- if or (not (has $u.scheme (list "http" "https"))) (not $u.host) $u.userinfo $u.query $u.fragment -}}
{{- fail (printf "klausGateway.obo.callbackBaseUrl %q: want an http(s) URL with a host (and port, if not the scheme's default), no user, query or fragment, e.g. https://gw.example.com" $base) -}}
{{- end -}}
{{- $derived = append $derived (printf "%s/auth/slack/return" $base) -}}
{{- end -}}
{{- end -}}
{{- range $derived -}}{{- if not (has . $out) -}}{{- $out = append $out . -}}{{- end -}}{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
Icons of the shipped presets (infrastructure, agent-platform, default), for
each one muster.muster.toolsetPresets still defines and leaves without an icon.
Emits JSON, {} when none is left without one.
Usage: include "agent-platform.muster.presetIcons" $root | fromJson
*/}}
{{- define "agent-platform.muster.presetIcons" -}}
{{- $out := dict -}}
{{- $icons := dict
      "infrastructure" "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMiAzMiI+PGNpcmNsZSBjeD0iMTYiIGN5PSIxNiIgcj0iMTYiIGZpbGw9IiM5OTNDMUQiLz48ZyBmaWxsPSJub25lIiBzdHJva2U9IiNmZmYiIHN0cm9rZS13aWR0aD0iMiIgc3Ryb2tlLWxpbmVjYXA9InJvdW5kIiBzdHJva2UtbGluZWpvaW49InJvdW5kIj48cmVjdCB4PSIxMCIgeT0iOSIgd2lkdGg9IjEyIiBoZWlnaHQ9IjYiIHJ4PSIxLjUiLz48cmVjdCB4PSIxMCIgeT0iMTciIHdpZHRoPSIxMiIgaGVpZ2h0PSI2IiByeD0iMS41Ii8+PHBhdGggZD0iTTEzIDEyaC4wMU0xMyAyMGguMDEiLz48L2c+PC9zdmc+"
      "agent-platform" "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMiAzMiI+PGNpcmNsZSBjeD0iMTYiIGN5PSIxNiIgcj0iMTYiIGZpbGw9IiM1MzRBQjciLz48ZyBmaWxsPSJub25lIiBzdHJva2U9IiNmZmYiIHN0cm9rZS13aWR0aD0iMiIgc3Ryb2tlLWxpbmVjYXA9InJvdW5kIiBzdHJva2UtbGluZWpvaW49InJvdW5kIj48cGF0aCBkPSJNMTYgOWwxLjggNS4yTDIzIDE2bC01LjIgMS44TDE2IDIzbC0xLjgtNS4yTDkgMTZsNS4yLTEuOHoiLz48L2c+PC9zdmc+"
      "default" "data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAzMiAzMiI+PGNpcmNsZSBjeD0iMTYiIGN5PSIxNiIgcj0iMTYiIGZpbGw9IiM1MzRBQjciLz48ZyBmaWxsPSJub25lIiBzdHJva2U9IiNmZmYiIHN0cm9rZS13aWR0aD0iMiIgc3Ryb2tlLWxpbmVjYXA9InJvdW5kIiBzdHJva2UtbGluZWpvaW49InJvdW5kIj48cGF0aCBkPSJNMTYgOWwxLjggNS4yTDIzIDE2bC01LjIgMS44TDE2IDIzbC0xLjgtNS4yTDkgMTZsNS4yLTEuOHoiLz48L2c+PC9zdmc+" -}}
{{- $presets := dig "muster" "toolsetPresets" dict (.Values.muster | default dict) -}}
{{- range $name, $icon := $icons -}}
{{- $p := get $presets $name -}}
{{- if and (kindIs "map" $p) (not $p.icon) -}}
{{- $_ := set $out $name (dict "icon" $icon) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The first release of the workspace-manager line whose manager has the provider
kind gitlab (gitlab.com or a self-managed GitLab: url, apiURL, a group access
token as the sync credential, an OAuth application as the sign-in); an earlier
manager refuses the kind at start. A gitlab provider instance needs the floor of
components.workspace-manager.versionRange at it or later (a release candidate
of it included), or the render fails (agent-platform.validateWorkspaces). One
line, no comment inside the define.
*/}}
{{- define "agent-platform.workspaceManager.gitlabFloor" -}}0.5.0{{- end -}}

{{/*
The first release of the workspace-manager line that admits an Organization's
members by verified email or email domain (organizations.<name>.memberEmails,
.memberDomains), for an identity provider that sends no groups claim; an
earlier release's closed values schema refuses both keys. An Organization in
workspaces.organizations with either needs the floor of
components.workspace-manager.versionRange at it or later (a release candidate
of it included), or the render fails
(agent-platform.workspaces.organizations.validate). One line, no comment inside
the define.
*/}}
{{- define "agent-platform.workspaceManager.memberEmailsFloor" -}}0.12.0{{- end -}}

{{/*
The first release of the workspace-manager line whose person's provider token
is muster's grant of a provider instance's App (muster.mcpServer.auth.provider)
and which keeps no sign-in store of its own; an earlier manager with provider
instances and OAuth needs the sign-in keys this chart no longer creates. With
provider instances and oauth.enabled the floor of
components.workspace-manager.versionRange is at it or later (a release
candidate of it included), or the render fails
(agent-platform.validateWorkspaceAuth). One line, no comment inside the define.
*/}}
{{- define "agent-platform.workspaceManager.musterGrantFloor" -}}0.10.0{{- end -}}

{{/*
The first workspace-manager release that takes the person's token per provider
instance from muster's provider Apps (muster.mcpServer.auth.providerApps,
X-Muster-Grant-<instance>; giantswarm/workspace-manager#129), and the first
muster release that keeps provider Apps apart from any MCPServer
(muster.providerApps; giantswarm/muster#1604). While the registration receives
the grants of provider Apps (agent-platform.workspaceManager.providerApps) the
floors of components.workspace-manager.versionRange and
components.muster.versionRange are at them or later, or the render fails
(agent-platform.validateWorkspaceAuth). One line each, no comment inside the
define.
*/}}
{{- define "agent-platform.workspaceManager.providerAppsFloor" -}}0.12.0{{- end -}}
{{- define "agent-platform.muster.providerAppsFloor" -}}5.48.0{{- end -}}

{{/*
The first release of the klaus-gateway line (giantswarm/klaus-gateway) whose
chart takes workspaces.toolsPrefix (the workspace-manager client over muster);
every earlier release's closed values schema refuses a workspaces block. From
it on (a release candidate of it included) the chart derives
klausGateway.workspaces.toolsPrefix while workspaces are on
(agent-platform.componentDerivedValues). One line, no comment inside the define.
*/}}
{{- define "agent-platform.klausGateway.workspacesFloor" -}}4.3.0{{- end -}}

{{/*
The minimum klaus-gateway release with exchanged Dex ID-token verification,
A2A extension request forwarding and per-agent cards. Compare the full
prerelease because earlier release candidates omit parts of this behavior.
*/}}
{{- define "agent-platform.klausGateway.a2aServerFloor" -}}4.20.0-rc.6{{- end -}}

{{- define "agent-platform.klausGateway.validateA2AAudiences" -}}
{{- if not (and (kindIs "slice" .) .) -}}
{{- fail "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences must be a nonempty list of audience strings" -}}
{{- end -}}
{{- range $index, $audience := . -}}
{{- if or (not (kindIs "string" $audience)) (not (regexMatch `^[\x21\x23-\x5b\x5d-\x7e]+$` (toString $audience))) -}}
{{- fail (printf "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences[%d] must be a nonempty string using OAuth scope-token characters to form a Dex cross-client scope" $index) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
klaus-gateway's a2aServer values, as JSON, while
klausGateway.agentgatewayRoute.a2aServer is on: the card's issuers from that
block's issuers, the platform token agentgateway's exchange issues (the
installation's issuer, the first exchange audience, the exchange client) and
the public URL. An own klausGateway.a2aServer value that differs fails the
render: the connectivity chart routes and checks from the same block. jwksUrl,
allowPrivateIpJwksHosts and the other keys of klausGateway.a2aServer stay the
operator's. Empty while the block is off.
*/}}
{{- define "agent-platform.klausGateway.a2aServerValues" -}}
{{- $kg := .Values.klausGateway | default dict -}}
{{- $route := $kg.agentgatewayRoute | default dict -}}
{{- $a2a := $route.a2aServer | default dict -}}
{{- if and $a2a.enabled (include "agent-platform.componentEnabled" (dict "root" . "name" "klaus-gateway")) -}}
{{- $kgFloor := include "agent-platform.semverRangeFloor" (dig "klaus-gateway" "versionRange" "" .Values.components) | default "0.0.0" -}}
{{- /* A branch build (X.Y.Z-r<branch-hash>t<time>h<sha>) carries the last
release's version, so its floor says nothing about which values its chart
takes: nothing is derived for it, and the operator sets klausGateway.a2aServer
by hand. */ -}}
{{- if not (regexMatch "^r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" (toString (semver $kgFloor).Prerelease)) -}}
{{- if lt ((semver $kgFloor).Compare (semver (include "agent-platform.klausGateway.a2aServerFloor" .))) 0 -}}
{{- fail (printf "klausGateway.agentgatewayRoute.a2aServer.enabled is true but the floor of components.klaus-gateway.versionRange (%s) is below %s, required for exchanged Dex ID-token verification and per-agent cards: raise the range's floor to %s" $kgFloor (include "agent-platform.klausGateway.a2aServerFloor" .) (include "agent-platform.klausGateway.a2aServerFloor" .)) -}}
{{- end -}}
{{- $issuer := required "klausGateway.agentgatewayRoute.a2aServer.enabled needs global.identity.issuerUrl: agentgateway's exchange issues the platform token there" (dig "identity" "issuerUrl" "" (.Values.global | default dict)) -}}
{{- $hostname := $a2a.hostname | default $route.hostname | default "" -}}
{{- if not $hostname -}}
{{- fail "klausGateway.agentgatewayRoute.a2aServer.enabled is true but neither its hostname nor klausGateway.agentgatewayRoute.hostname is set: the A2A server needs a public hostname" -}}
{{- end -}}
{{- $exchange := $a2a.exchange | default dict -}}
{{- include "agent-platform.klausGateway.validateA2AAudiences" $exchange.audiences -}}
{{- if include "agent-platform.klausGateway.platformMuster" . -}}
{{- /* muster lists as the caller while it serves other namespaces than its
own: the organizations', or an own selector or list of selectors. */ -}}
{{- $visibility := or (include "agent-platform.organizations.on" .) (kindIs "map" (dig "muster" "mcpServerNamespaceSelector" nil (.Values.muster | default dict))) (dig "muster" "mcpServerNamespaceSelectors" list (.Values.muster | default dict)) -}}
{{- $musterAudience := include "agent-platform.muster.kubernetesAudience" . -}}
{{- if and $visibility (not (has $musterAudience ($exchange.audiences | default list))) -}}
{{- fail (printf "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences must include %q, required by muster.muster.writesAsCaller.kubernetesAudience for caller visibility and session-start calls" $musterAudience) -}}
{{- end -}}
{{- $apiAudiences := dig "identity" "kubernetes" "audiences" list (.Values.global | default dict) -}}
{{- $managerOAuth := dig "oauth" dict (index .Values "agent-manager" | default dict) -}}
{{- $managerDownstream := and (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) ($managerOAuth.enabled | default false) (dig "downstream" "enabled" false $managerOAuth) -}}
{{- if and $apiAudiences (or $visibility $managerDownstream) -}}
{{- $accepted := false -}}
{{- range $audience := $apiAudiences -}}
{{- if has $audience ($exchange.audiences | default list) -}}{{- $accepted = true -}}{{- end -}}
{{- end -}}
{{- if not $accepted -}}
{{- fail "klausGateway.agentgatewayRoute.a2aServer.exchange.audiences must include an audience from global.identity.kubernetes.audiences: muster starts the session with the person's Kubernetes identity" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $cards := list -}}
{{- range ($a2a.issuers | default list) -}}
{{- $card := dict "name" .name "issuer" .issuer "audience" .audience -}}
{{- range $k, $v := (.card | default dict) -}}
{{- if $v -}}{{- $_ := set $card $k $v -}}{{- end -}}
{{- end -}}
{{- $cards = append $cards $card -}}
{{- end -}}
{{- $want := dict
  "enabled" true
  "publicUrl" (printf "https://%s" $hostname)
  "issuers" $cards
  "token" (dict "issuer" $issuer "audience" (first ($exchange.audiences | default (list ""))) "allowedClients" (list ($exchange.clientId | default ""))) -}}
{{- $own := $kg.a2aServer | default dict -}}
{{- range $k := list "enabled" "publicUrl" "issuers" -}}
{{- if and (hasKey $own $k) (index $own $k) (ne (toJson (index $own $k)) (toJson (index $want $k))) -}}
{{- fail (printf "klausGateway.a2aServer.%s differs from what klausGateway.agentgatewayRoute.a2aServer gives the gateway: leave klausGateway.a2aServer.%s unset" $k $k) -}}
{{- end -}}
{{- end -}}
{{- $ownToken := $own.token | default dict -}}
{{- range $k, $v := $want.token -}}
{{- if and (index $ownToken $k) (ne (toJson (index $ownToken $k)) (toJson $v)) -}}
{{- fail (printf "klausGateway.a2aServer.token.%s differs from what klausGateway.agentgatewayRoute.a2aServer gives the gateway: leave klausGateway.a2aServer.token.%s unset" $k $k) -}}
{{- end -}}
{{- end -}}
{{- $token := deepCopy $want.token -}}
{{- $_ := set $token "jwksUrl" ($ownToken.jwksUrl | default (printf "%s/keys" (trimSuffix "/" $issuer))) -}}
{{- $_ := set $want "token" $token -}}
{{- $identityCA := dig "identity" "ca" dict (.Values.global | default dict) -}}
{{- if and $identityCA.secretName (not $own.caSecret) (not $own.caFile) -}}
{{- $_ := set $want "caSecret" $identityCA.secretName -}}
{{- $_ := set $want "caSecretKey" ($own.caSecretKey | default ($identityCA.key | default "ca.crt")) -}}
{{- end -}}
{{- $want | toJson -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The first release of the agent-manager line (giantswarm/agent-manager) whose
chart takes muster.toolchainsToolsPrefix (start_session starts a toolchain
only at a version the toolchain-manager's list_toolchains lists); an earlier
release's closed values schema refuses the key. From it on (a release
candidate of it included) the chart derives agent-manager.muster.toolchainsToolsPrefix
while components.toolchain-manager is on (agent-platform.componentDerivedValues).
One line, no comment inside the define.
*/}}
{{- define "agent-platform.agentManager.toolchainsFloor" -}}2.14.0{{- end -}}

{{/*
muster's resource identifier as agent-manager composes it into every agent
(agent-manager.muster.resourceIdentifier, the muster RemoteMCPServer's
spec.actorJwt audience), so the egress gateway adds the Actor's JWT: the
audience muster accepts Actor JWTs for, its actorBearer audience, else its
oauth.server.baseUrl, while muster trusts the actor JWT and agent-manager and the agent chart line take the keys
(agent-platform.agentManager.musterResourceIdentifierFloor,
agent-platform.agentChart.musterActorJwtFloor). Empty when one of those does
not hold or agent-manager.muster.resourceIdentifier is set: an own value stands
and is forwarded as it is.
*/}}
{{- define "agent-platform.agentManager.musterResourceIdentifier" -}}
{{- $am := index .Values "agent-manager" | default dict -}}
{{- $bearer := (include "agent-platform.muster.credentialProvider" . | fromJson).actorBearer | default dict -}}
{{- $wantChart := include "agent-platform.agentChart.musterActorJwtFloor" . -}}
{{- $amFloor := include "agent-platform.semverRangeFloor" (include "agent-platform.componentRef" (dict "root" . "key" "agent-manager") | fromJson).range -}}
{{- if and $bearer.enabled $wantChart (not (dig "muster" "resourceIdentifier" "" $am)) $amFloor (not (regexMatch "^r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" (toString (semver $amFloor).Prerelease))) (ge ((semver $amFloor).Compare (semver (include "agent-platform.agentManager.musterResourceIdentifierFloor" .))) 0) -}}
{{- $chartFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "agentChart" "semver" "" $am) | default "0.0.0") "" -}}
{{- if ge ((semver $chartFloor).Compare (semver $wantChart)) 0 -}}
{{- $bearer.audience | default (dig "muster" "oauth" "server" "baseUrl" "" (.Values.muster | default dict)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The first release of the agent-manager line whose chart takes
muster.resourceIdentifier (giantswarm/agent-manager#679: composed into every
agent as muster.actorJwt.audiences); an earlier release's closed values schema
refuses the key. Compared with its prerelease: a floor at an earlier release
candidate of 5.0.0, or a branch build's floor, derives nothing. One line, no
comment inside the define.
*/}}
{{- define "agent-platform.agentManager.musterResourceIdentifierFloor" -}}5.0.0-rc.68{{- end -}}

{{/*
The first Generic agent chart release of the 2.x line that takes
muster.actorJwt (giantswarm/agent#160: the muster RemoteMCPServer's
spec.actorJwt); an earlier release's closed values schema refuses the key, so
agent-manager composes it only while agent-manager.agentChart.semver's floor is
at least this. One line, no comment inside the define.
*/}}
{{- define "agent-platform.agentChart.musterActorJwtFloor" -}}2.7.0{{- end -}}

{{/*
The first release of the agent-manager line whose chart takes
toolchains.registryConfig.secretName (a toolchain read from a private
registry with the credentials of a dockerconfigjson Secret); an earlier
release's closed values schema refuses the key. From it on (a release
candidate of it included) the chart derives it from
toolchain-manager.registryPullSecret. One line, no comment inside the define.
*/}}
{{- define "agent-platform.agentManager.registryConfigFloor" -}}2.16.0{{- end -}}

{{/*
PLACEHOLDER (giantswarm/backstage#3355, unreleased; 3.37.1 takes URLs alone):
the first release of the portal (backstage) that takes a skill repository as
{url, ref, path, readOnly}; below it the portal gets URLs alone and no
platform source. Set it to the backstage release that carries #3355 before
raising components.backstage.versionRange to it. One line, no comment inside
the define.
*/}}
{{- define "agent-platform.backstage.skillSourcesFloor" -}}3.31.0{{- end -}}

{{/*
The first agent-manager release that takes skillManager.url and pins skills
through the skill-manager, and takes installation and defaultAgentModel
(giantswarm/agent-manager#290, giantswarm/giantswarm#38322); an earlier
release's closed values schema refuses the keys. A release candidate of it
counts (componentFloorAtLeast), so a range floor below the candidate that
carries #290 (2.24.0-rc.6 and earlier) gets keys it refuses. The default
floor of components.agent-manager.versionRange is this release. One line, no
comment inside the define.
*/}}
{{- define "agent-platform.agentManager.skillManagerFloor" -}}2.24.0{{- end -}}

{{/*
The first verified agent-manager release with scoped issuance, durable
retirement and release-revision fencing (agent-manager#664 / #690).
The published chart and image carry 893bc88619d206a5ef15c075f28903b242d36813;
see docs/shared-private-skills.md for artifact digests. Earlier candidates
and the v4 line lack it. A stable v4 backport needs separate verification.
*/}}
{{- define "agent-platform.agentManager.sharedSkillsFloor" -}}5.0.0-rc.50{{- end -}}

{{/*
The shared skills credential (skillManager.sharedCredential.enabled): a Secret
agent-manager keeps in every organization namespace with a token of the
skills GitHub App that reads only the GitHub repositories of
skillManager.sources, read-only. agent-manager attaches it only to the
configured git skills and plugins; unlisted public sources fetch anonymously.
The connectivity chart's admission admits it only there. Turning it on shares
those repositories with everyone who may write or run an agent in any
organization. JSON {secretName, repositories}; {} while off.
Usage: include "agent-platform.skills.sharedCredential" $ | fromJson
*/}}
{{- define "agent-platform.skills.sharedCredential" -}}
{{- if dig "sharedCredential" "enabled" false (.Values.skillManager | default dict) -}}
{{- if not (include "agent-platform.organizations.on" .) -}}
{{- fail "skillManager.sharedCredential.enabled needs agentPlatformOrganizations.enabled: the shared skills credential is the organization namespaces'" -}}
{{- end -}}
{{- if not (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) -}}
{{- fail "skillManager.sharedCredential.enabled needs components.agent-manager: agent-manager keeps the shared skills credential" -}}
{{- end -}}
{{- $repos := list -}}
{{- $owner := "" -}}
{{- range (dig "sources" list (.Values.skillManager | default dict)) -}}
{{- $url := "" -}}
{{- if kindIs "map" . }}{{ $url = dig "url" "" . }}{{ else }}{{ $url = toString . }}{{ end -}}
{{- $url = trimSuffix ".git" (trimSuffix "/" (lower (trim $url))) -}}
{{- if or (not (regexMatch "^https://github\\.com/[a-z0-9]([a-z0-9-]*[a-z0-9])?/[a-z0-9_.-]+$" $url)) (has (last (splitList "/" $url)) (list "." "..")) -}}
{{- fail (printf "skillManager.sharedCredential.enabled: each skill source must be a canonical HTTPS github.com repository URL, not %s: the shared credential is a GitHub token and reads no other host" $url) -}}
{{- end -}}
{{- $nextOwner := index (splitList "/" $url) 3 -}}
{{- if and $owner (ne $owner $nextOwner) -}}
{{- fail "skillManager.sharedCredential.enabled: all shared repositories must belong to one GitHub account" -}}
{{- end -}}
{{- $owner = $nextOwner -}}
{{- if not (has $url $repos) }}{{ $repos = append $repos $url }}{{ end -}}
{{- end -}}
{{- if not $repos -}}
{{- fail "skillManager.sharedCredential.enabled needs skillManager.sources: the shared skills credential reads only those repositories" -}}
{{- end -}}
{{- if gt (len $repos) 500 -}}
{{- fail "skillManager.sharedCredential.enabled accepts at most 500 repositories" -}}
{{- end -}}
{{- if ne (dig "sharedCredential" "secretName" "agent-platform-shared-skills-token" .Values.skillManager) "agent-platform-shared-skills-token" -}}
{{- fail "skillManager.sharedCredential.secretName must be agent-platform-shared-skills-token" -}}
{{- end -}}
{{- $floor := include "agent-platform.agentManager.sharedSkillsFloor" . -}}
{{/* Keep the prerelease, as installationModelsFloor does: componentFloorAtLeast
would admit earlier 5.0.0 candidates whose charts refuse sharedCredential. */}}
{{- $configuredFloor := include "agent-platform.semverRangeFloor" (dig "agent-manager" "versionRange" "" .Values.components) -}}
{{- if not (and $configuredFloor (ge ((semver $configuredFloor).Compare (semver $floor)) 0)) -}}
{{- fail (printf "skillManager.sharedCredential.enabled needs an agent-manager versionRange floor of %s or later" $floor) -}}
{{- end -}}
{{- dict "secretName" (dig "sharedCredential" "secretName" "agent-platform-shared-skills-token" .Values.skillManager) "repositories" $repos | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/*
The first portal (backstage) release that reads skills from the skill-manager
through muster as the person and checks a skill pull request against its
sources (giantswarm/backstage#3432, giantswarm/giantswarm#38322). One line, no
comment inside the define.
*/}}
{{- define "agent-platform.backstage.skillManagerFloor" -}}3.36.0{{- end -}}

{{/*
"true" when the portal reads skills from the skill-manager: both components
on and the floor of components.backstage.versionRange at or above
agent-platform.backstage.skillManagerFloor. The portal then gets no skill
repositories of its own.
Usage: include "agent-platform.backstage.viaSkillManager" $
*/}}
{{- define "agent-platform.backstage.viaSkillManager" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "backstage")) (include "agent-platform.componentEnabled" (dict "root" . "name" "skill-manager")) (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "backstage" "version" (include "agent-platform.backstage.skillManagerFloor" .))) -}}true{{- end -}}
{{- end -}}

{{/*
The installation's name in the portal: the key of its entries in the
app-config the connectivity chart renders (backstage.installationName).
Usage: include "agent-platform.portalInstallationName" $
*/}}
{{- define "agent-platform.portalInstallationName" -}}
{{- dig "installationName" "" (.Values.backstage | default dict) | default "agent-platform" -}}
{{- end -}}

{{/*
"true" when this chart is a published release: a version without a
pre-release, packaged with appVersion = version (the pipeline stamps both). A
pre-release (a branch build, a candidate) and the working tree (appVersion
0.1.0) are not; they have no release tag and no stamped commit.
Usage: include "agent-platform.publishedRelease" $
*/}}
{{- define "agent-platform.publishedRelease" -}}
{{- if and (not (semver .Chart.Version).Prerelease) (eq (toString .Chart.AppVersion) .Chart.Version) }}true{{ end -}}
{{- end -}}

{{/*
The commit skills.platformSource.ref pins the platform's skills to: "" unset;
anything but a full 40-hex commit id fails the render, since the default
agent's pins take a commit only (the agent chart refuses a branch, a tag and a
short SHA) and helm resolves nothing at render.
Usage: include "agent-platform.skills.platformRef" $
*/}}
{{- define "agent-platform.skills.platformRef" -}}
{{- $ref := dig "platformSource" "ref" "" (.Values.skills | default dict) | toString -}}
{{- if and $ref (not (regexMatch "^[0-9a-f]{40}$" $ref)) -}}
{{- fail (printf "skills.platformSource.ref %q: give a full 40-hex commit id; the default agent's skills pin a commit, never a branch, a tag or a short SHA" $ref) -}}
{{- end -}}
{{- $ref -}}
{{- end -}}

{{/*
The platform's own skill source: skills/ of this repository, read-only, at
skills.platformSource.ref when set, else this chart's release tag
(agent-platform.publishedRelease), else the commit a dev build was built from
(the h<sha> of X.Y.Z-r<branch-hash>t<time>h<sha>), else no ref (the default
branch).
Usage: include "agent-platform.skills.platformSource" $ | fromJson
*/}}
{{- define "agent-platform.skills.platformSource" -}}
{{- $source := dict "url" "https://github.com/giantswarm/agent-platform" "path" "skills" "readOnly" true -}}
{{- $pre := toString (semver .Chart.Version).Prerelease -}}
{{- $ref := include "agent-platform.skills.platformRef" . -}}
{{- if $ref -}}
{{- $_ := set $source "ref" $ref -}}
{{- else if include "agent-platform.publishedRelease" . -}}
{{- $_ := set $source "ref" (printf "v%s" (include "agent-platform.chartVersion" .)) -}}
{{- else if regexMatch "^r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" $pre -}}
{{- $_ := set $source "ref" (regexReplaceAll "^.*h([0-9a-f]+)$" $pre "${1}") -}}
{{- end -}}
{{- $source | toJson -}}
{{- end -}}

{{/*
A skill source's identity, url + ref + path, the URL without a trailing `/` or
`.git`. Usage: include "agent-platform.skills.sourceKey" $entry
*/}}
{{- define "agent-platform.skills.sourceKey" -}}
{{- $e := ternary . (dict "url" .) (kindIs "map" .) -}}
{{- $url := trimSuffix "/" (toString $e.url) | trimSuffix ".git" | trimSuffix "/" -}}
{{- printf "%s|%s|%s" $url (toString ($e.ref | default "")) (trimSuffix "/" (toString ($e.path | default ""))) -}}
{{- end -}}

{{/*
The skill sources one consumer offers, as JSON {"list": [...]}, all from
skillManager.sources:
- skill-manager (sources): the platform's source first
  (skills.platformSource.enabled), then skillManager.sources, as written (a
  URL or {url, ref, path, readOnly});
- backstage (skillsRepositories): the same, from the portal's
  skillSourcesFloor on; below it URLs alone and no platform source;
- agent-manager (skills.repositories, deprecated): URLs alone and no platform
  source, for an agent-manager that does not pin through the skill-manager
  (agent-platform.agentManager.viaSkillManager).
A consumer's own deprecated list (agent-manager.skills.repositories,
backstage.skillsRepositories), when set, replaces skillManager.sources for
that consumer. One entry per url + ref + path. An installation entry for the
platform's repository while its source is on fails the render.
Usage: include "agent-platform.skills.repositories" (dict "root" $ "consumer" "backstage") | fromJson
*/}}
{{- define "agent-platform.skills.repositories" -}}
{{- $v := .root.Values -}}
{{- $platform := include "agent-platform.skills.platformSource" .root | fromJson -}}
{{- $platformOn := ne (toString (dig "platformSource" "enabled" true ($v.skills | default dict))) "false" -}}
{{- $own := list -}}
{{- if eq .consumer "agent-manager" }}{{- $own = dig "skills" "repositories" list (index $v "agent-manager" | default dict) -}}
{{- else if eq .consumer "backstage" }}{{- $own = dig "skillsRepositories" list ($v.backstage | default dict) -}}
{{- end -}}
{{- $installation := $own | default (dig "sources" list ($v.skillManager | default dict)) | default list -}}
{{- $objects := eq .consumer "skill-manager" -}}
{{- if eq .consumer "backstage" -}}
{{- $objects = eq (include "agent-platform.componentFloorAtLeast" (dict "root" .root "name" "backstage" "version" (include "agent-platform.backstage.skillSourcesFloor" .root))) "true" -}}
{{- end -}}
{{- $platformKey := include "agent-platform.skills.sourceKey" (dict "url" $platform.url) | splitList "|" | first -}}
{{- $seen := dict -}}
{{- $out := list -}}
{{- if and $platformOn $objects -}}
{{- $out = append $out $platform -}}
{{- $_ := set $seen (include "agent-platform.skills.sourceKey" $platform) true -}}
{{- end -}}
{{- range $installation -}}
{{- $key := include "agent-platform.skills.sourceKey" . -}}
{{- if and $platformOn (eq (first (splitList "|" $key)) $platformKey) -}}
{{- fail (printf "the skill source %v names the platform's own repository, which the chart already offers read-only at its release (skills.platformSource); remove the entry, or set skills.platformSource.enabled=false to list the repository yourself" .) -}}
{{- end -}}
{{- $entry := . -}}
{{- if and (kindIs "map" .) (not $objects) }}{{ $entry = .url }}{{ end -}}
{{- $key = include "agent-platform.skills.sourceKey" $entry -}}
{{- if not (hasKey $seen $key) -}}
{{- $_ := set $seen $key true -}}
{{- $out = append $out $entry -}}
{{- end -}}
{{- end -}}
{{- dict "list" $out | toJson -}}
{{- end -}}

{{/*
"true" when agent-manager pins and lists skills through the skill-manager:
both components on and the floor of components.agent-manager.versionRange at
or above agent-platform.agentManager.skillManagerFloor. agent-manager then
gets skillManager.url and no skill sources; otherwise its deprecated
skills.repositories (agent-platform.skills.repositories).
Usage: include "agent-platform.agentManager.viaSkillManager" $
*/}}
{{- define "agent-platform.agentManager.viaSkillManager" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager")) (include "agent-platform.componentEnabled" (dict "root" . "name" "skill-manager")) (include "agent-platform.componentFloorAtLeast" (dict "root" . "name" "agent-manager" "version" (include "agent-platform.agentManager.skillManagerFloor" .))) -}}true{{- end -}}
{{- end -}}

{{/*
agent-manager.skills.gitHosts, the GitLab instances whose private skills agents
clone with one Secret per instance, as a JSON list: each is a host of
skill-manager.gitHosts, which reads the same projects as the person, and takes
that host's caSecretRef unless it names its own. The Secret must be in
agent-manager's namespace, so the derivation needs both components in one.
Usage: include "agent-platform.agentManager.skillsGitHosts" $ | fromJsonArray
*/}}
{{- define "agent-platform.agentManager.skillsGitHosts" -}}
{{- $root := . -}}
{{- $known := dict -}}
{{- range (dig "gitHosts" list (index .Values "skill-manager" | default dict)) -}}
{{- $_ := set $known (trimSuffix "/" (lower .url)) . -}}
{{- end -}}
{{- $out := list -}}
{{- range (dig "skills" "gitHosts" list (index .Values "agent-manager" | default dict)) -}}
{{- $host := deepCopy . -}}
{{- $read := index $known (trimSuffix "/" (lower (toString .url))) -}}
{{- if not $read -}}
{{- fail (printf "agent-manager.skills.gitHosts: %v is no host of skill-manager.gitHosts, which reads its projects as the person who picks a skill: configure it there with the same url" .url) -}}
{{- end -}}
{{- if and $read.caSecretRef (not $host.caSecretRef) -}}
{{- $ns := include "agent-platform.componentNamespace" (dict "root" $root "name" "agent-manager") -}}
{{- $smNs := include "agent-platform.componentNamespace" (dict "root" $root "name" "skill-manager") -}}
{{- if ne $ns $smNs -}}
{{- fail (printf "agent-manager.skills.gitHosts: %v has a private CA in the Secret %s of %s, but agent-manager runs in %s: set caSecretRef to a copy there" .url $read.caSecretRef.name $smNs $ns) -}}
{{- end -}}
{{- $_ := set $host "caSecretRef" $read.caSecretRef -}}
{{- end -}}
{{- $out = append $out $host -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The skill-manager's in-cluster REST URL, the one agent-manager calls:
http://<skill-manager.fullnameOverride>.<its namespace>.svc.cluster.local:<skill-manager.service.port, 8080>.
Usage: include "agent-platform.skillManager.url" $
*/}}
{{- define "agent-platform.skillManager.url" -}}
{{- $sm := index .Values "skill-manager" | default dict -}}
{{- $ns := dig "skill-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- printf "http://%s.%s.svc.cluster.local:%v" ($sm.fullnameOverride | default "skill-manager") $ns (dig "service" "port" 8080 $sm) -}}
{{- end -}}

{{/*
The namespaces of the skill-manager's callers other than its own, as JSON
{"list": [...]}: muster's (the MCP tools), the portal's while
components.backstage is on, and, while agent-manager pins through it
(agent-platform.agentManager.viaSkillManager), agent-manager's (its REST
calls). Each once.
Usage: (include "agent-platform.skillManager.callerNamespaces" . | fromJson).list
*/}}
{{- define "agent-platform.skillManager.callerNamespaces" -}}
{{- $platform := include "agent-platform.targetNamespace" . -}}
{{- $own := dig "skill-manager" "targetNamespace" "" .Values.components | default $platform -}}
{{- $out := list (dig "muster" "targetNamespace" "" .Values.components | default $platform) -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "backstage") -}}
{{- $out = append $out (dig "backstage" "targetNamespace" "" .Values.components | default $platform) -}}
{{- end -}}
{{- if include "agent-platform.agentManager.viaSkillManager" . -}}
{{- $out = append $out (dig "agent-manager" "targetNamespace" "" .Values.components | default $platform) -}}
{{- end -}}
{{- dict "list" (without (uniq $out) $own) | toJson -}}
{{- end -}}

{{/*
The skill-manager's user on the platform Valkey, as JSON, while the
skill-manager and the valkey component are on and the installation declares
the user (valkey.valkey.auth.aclUsers.skill-manager with its passwordKey, the
key of its password in the Valkey's users Secret,
agent-platform.valkeySecretName). Keys: username, passwordKey, secret,
address (agent-platform.valkeyAddress), port, namespace (the Valkey's),
clientNamespace and name (the skill-manager's namespace and pod name),
keyPrefix (<the skill-manager's namespace>:skill-manager:) and permissions
(that prefix's keys, no channels, the commands mcp-oauth's Valkey storage
sends, cluster|shards on start included). The skill-manager reads the password
from the Valkey's Secret, so both are in one namespace, else the render fails.
{} otherwise.
Usage: include "agent-platform.skillManager.valkey" . | fromJson
*/}}
{{- define "agent-platform.skillManager.valkey" -}}
{{- include "agent-platform.valkeyACLUser" (dict "root" . "name" "skill-manager") -}}
{{- end -}}

{{- define "agent-platform.modelManager.valkey" -}}
{{- $model := index .Values "model-manager" | default dict -}}
{{- $modern := include "agent-platform.modelManager.usesTopLevelStorage" . -}}
{{- $authorizationServer := and (or (dig "github" "oauth" "client" "id" "" $model) (dig "githubOAuth" "provider" "" $model) (dig "github" "oauthClient" "existingSecret" "" $model) (dig "muster" "oauth" "server" "enabled" true (.Values.muster | default dict))) (dig "oauth" "authorizationServer" "enabled" true $model) -}}
{{- if and (or $modern $authorizationServer) (dig "oauth" "enabled" true $model) (not (dig "oauth" "storage" "type" "" $model)) (not (dig "oauth" "authorizationServer" "storage" "type" "" $model)) -}}
{{- include "agent-platform.valkeyACLUser" (dict "root" . "name" "model-manager") -}}
{{- else -}}{}{{- end -}}
{{- end -}}

{{- define "agent-platform.modelManager.usesTopLevelStorage" -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "model-manager" "versionRange" "" .Values.components) -}}
{{- if and $floor (ge ((semver $floor).Compare (semver "2.2.0-rc.13")) 0) -}}true{{- end -}}
{{- end -}}

{{- define "agent-platform.modelManager.connectRoute" -}}
{{- $chart := index .Values "model-manager" | default dict -}}
{{- $route := dict -}}
{{- $signIn := and (dig "oauth" "resourceServer" "requireResourceAccessTokens" false $chart) (dig "oauth" "authorizationServer" "openIDProvider" "client" "id" "" $chart) -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "model-manager")) (or $signIn (dig "github" "oauth" "client" "id" "" $chart) (dig "githubOAuth" "provider" "" $chart) (dig "github" "oauthClient" "existingSecret" "" $chart)) -}}
{{- if and $signIn (or (not (dig "oauth" "enabled" true $chart)) (not (include "agent-platform.componentEnabled" (dict "root" . "name" "muster"))) (not (dig "muster" "oauth" "server" "enabled" true (.Values.muster | default dict)))) -}}
{{- fail "model-manager.oauth.resourceServer.requireResourceAccessTokens requires OAuth on Model Manager and Muster" -}}
{{- end -}}
{{- $paths := list "/connect/github" -}}
{{- if $signIn -}}{{- $paths = list -}}{{- end -}}
{{- $route = include "agent-platform.managerBrowserRoute" (dict "root" . "name" "model-manager" "paths" $paths) | fromJson -}}
{{- if $signIn -}}{{- $_ := set $route "oauthSignIn" true -}}{{- end -}}
{{- end -}}
{{- toJson $route -}}
{{- end -}}

{{/*
A manager's public browser route for the connectivity release, on the host of
its OAuth issuer: <name>.oauth.authorizationServer.issuer, else
agent-platform.managerIssuer. pathPrefixes are .paths below the issuer's path,
the whole host ("/") without paths; namespace, the Service
(<name>.fullnameOverride, else .name) and its port (service.port, 8080), and
name, its pods' app.kubernetes.io/name (nameOverride, else .name). An issuer
that is not https with a host fails the render.
Usage: include "agent-platform.managerBrowserRoute" (dict "root" $ "name" "<component>" "paths" (list "/connect/github")) | fromJson
*/}}
{{- define "agent-platform.managerBrowserRoute" -}}
{{- $name := .name -}}
{{- $paths := .paths -}}
{{- with .root -}}
{{- $block := index .Values $name | default dict -}}
{{- $base := urlParse (dig "oauth" "authorizationServer" "issuer" "" $block | default (include "agent-platform.managerIssuer" (dict "root" . "name" $name))) -}}
{{- if or (ne $base.scheme "https") (not $base.host) -}}{{- fail (printf "%s's GitHub App needs an HTTPS OAuth issuer" $name) -}}{{- end -}}
{{- $prefixes := list -}}
{{- range $paths -}}{{- $prefixes = append $prefixes (printf "%s%s" (trimSuffix "/" $base.path) .) -}}{{- end -}}
{{- toJson (dict "hostname" (regexReplaceAll ":[0-9]+$" $base.host "") "pathPrefixes" ($prefixes | default (list "/")) "namespace" (include "agent-platform.componentNamespace" (dict "root" . "name" $name)) "service" ($block.fullnameOverride | default $name) "port" (dig "service" "port" 8080 $block | int) "name" ($block.nameOverride | default $name | trunc 63 | trimSuffix "-")) -}}
{{- end -}}
{{- end -}}

{{/*
A manager's own OAuth issuer on its own host, https://<fullnameOverride, else
.name>.<global.domain>, the issuer its chart defaults to; empty without
global.domain.
Usage: include "agent-platform.managerIssuer" (dict "root" $ "name" "<component>")
*/}}
{{- define "agent-platform.managerIssuer" -}}
{{- with dig "domain" "" (.root.Values.global | default dict) -}}
{{- printf "https://%s.%s" (dig "fullnameOverride" "" (index $.root.Values $.name | default dict) | default $.name) . -}}
{{- end -}}
{{- end -}}

{{/*
A client's platform Valkey user (agent-platform.valkeyACLUser) as
helm-mcp-lib's oauth storage valkey block: address, keyPrefix, username, no
TLS, the password from the Valkey's users Secret. Emits JSON.
Usage: include "agent-platform.valkeyACLUserStorage" $user | fromJson
*/}}
{{- define "agent-platform.valkeyACLUserStorage" -}}
{{- toJson (dict "address" .address "keyPrefix" .keyPrefix "username" .username "tls" false "password" (dict "secretKeyRef" (dict "name" .secret "key" .passwordKey))) -}}
{{- end -}}

{{/*
credential-api's user on the platform Valkey, while credential-api is on and
the installation declares valkey.valkey.auth.aclUsers.credential-api; {}
otherwise. Its keys are its session store's prefix credential-api:, its
commands the handshake, cluster|shards, which its Valkey client sends on start
to tell a cluster from a single server, and those of its session store, no
channels.
credential-api runs in its own namespace and reads its Valkey URL from its own
Secret, so this sets only the user's permissions.
Usage: include "agent-platform.credentialApi.valkeyACLUser" $root | fromJson
*/}}
{{- define "agent-platform.credentialApi.valkeyACLUser" -}}
{{- $users := dig "valkey" "auth" "aclUsers" dict (.Values.valkey | default dict) | default dict -}}
{{- if and (hasKey $users "credential-api") (include "agent-platform.componentEnabled" (dict "root" . "name" "credential-api")) (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "valkey")) "true") -}}
{{- toJson (dict "username" "credential-api" "permissions" "resetchannels -@all ~credential-api:* +hello +client|setinfo +ping +get +set +getdel +del +cluster|shards") -}}
{{- else -}}{}{{- end -}}
{{- end -}}

{{/*
klaus-gateway's user on the platform Valkey (agent-platform.valkeyACLUser),
while its routing store is the platform Valkey (klausGateway.routing.store
valkey, no own routing.valkey.url) and the installation declares
valkey.valkey.auth.aclUsers.klaus-gateway; {} otherwise. Its keys share the
base of the routing prefix (routing.valkey.keyPrefix, default
klaus-gateway:route:, without route:): routes, reviews, delivery dedup,
elicitation and idempotency records and the Slack locks. A routing prefix that
does not end in route: fails the render. Its commands: the handshake, GET,
SET, DEL, MGET, SCAN, the compare-and-set script (EVAL) and the lock scripts
(EVALSHA, PEXPIREAT).
Usage: include "agent-platform.klausGateway.valkey" $root | fromJson
*/}}
{{- define "agent-platform.klausGateway.valkey" -}}
{{- $kg := .Values.klausGateway | default dict -}}
{{- if and (eq (dig "routing" "store" "" $kg) "valkey") (not (dig "routing" "valkey" "url" "" $kg)) -}}
{{- $route := dig "routing" "valkey" "keyPrefix" "" $kg | default "klaus-gateway:route:" -}}
{{- if not (hasSuffix "route:" $route) -}}
{{- fail (printf "klausGateway.routing.valkey.keyPrefix %q must end in route:: klaus-gateway keeps its other keys next to the routes, under the prefix without route:" $route) -}}
{{- end -}}
{{- include "agent-platform.valkeyACLUser" (dict "root" . "name" "klaus-gateway" "prefix" (trimSuffix "route:" $route) "commands" (list "hello" "client|setname" "client|setinfo" "ping" "get" "set" "del" "mget" "scan" "eval" "evalsha" "pexpireat")) -}}
{{- else -}}{}{{- end -}}
{{- end -}}

{{/*
The bundled mcp-kubernetes's user on the platform Valkey
(agent-platform.valkeyACLUser), while its OAuth store is the platform Valkey
and the installation declares valkey.valkey.auth.aclUsers.mcp-kubernetes; {}
otherwise. Its keys are its store's prefix
(mcp-kubernetes.mcpKubernetes.oauth.storage.valkey.keyPrefix, default
<namespace>:mcp-kubernetes:), its commands mcp-oauth's Valkey storage's. A
components.mcp-kubernetes.versionRange below 1.18.0, which has no named user,
keeps mcp-kubernetes on the default user, and the declared user is denied
everything.
Usage: include "agent-platform.mcpKubernetes.valkey" $root | fromJson
*/}}
{{- define "agent-platform.mcpKubernetes.valkey" -}}
{{- $oauth := dig "mcpKubernetes" "oauth" dict (index .Values "mcp-kubernetes" | default dict) -}}
{{- $users := dig "valkey" "auth" "aclUsers" dict (.Values.valkey | default dict) | default dict -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "mcp-kubernetes" "versionRange" "" .Values.components) | default "0.0.0" -}}
{{- if and (hasKey $users "mcp-kubernetes") $oauth.enabled (eq (dig "storage" "type" "valkey" $oauth) "valkey") (not (dig "storage" "valkey" "url" "" $oauth)) (ge ((semver $floor).Compare (semver "1.18.0")) 0) -}}
{{- $prefix := dig "storage" "valkey" "keyPrefix" "" $oauth | default (printf "%s:mcp-kubernetes:" .Release.Namespace) -}}
{{- include "agent-platform.valkeyACLUser" (dict "root" . "name" "mcp-kubernetes" "prefix" $prefix) -}}
{{- else -}}{}{{- end -}}
{{- end -}}

{{/*
muster's user on the platform Valkey (agent-platform.valkeyACLUser), while its
OAuth store is the platform Valkey (muster.muster.oauth.server.storage.type
valkey at agent-platform.valkeyAddress) and the installation declares
valkey.valkey.auth.aclUsers.muster; {} otherwise. Its keys are its store's
prefix (storage.valkey.keyPrefix, default muster:), its one channel
<prefix>approval:{a}:completed, its commands those muster's installation guide
lists (+select on a db other than 0) and cluster|shards, which its Valkey
client sends on start to tell a cluster from a single server. A
components.muster.versionRange below 5.80.0-rc.8, which has no named user,
keeps muster on the default user, and the declared user is denied everything.
Usage: include "agent-platform.muster.valkey" $root | fromJson
*/}}
{{- define "agent-platform.muster.valkey" -}}
{{- $server := dig "muster" "oauth" "server" dict (.Values.muster | default dict) -}}
{{- $store := dig "storage" "valkey" dict $server -}}
{{- $users := dig "valkey" "auth" "aclUsers" dict (.Values.valkey | default dict) | default dict -}}
{{- $floor := include "agent-platform.semverRangeFloor" (dig "muster" "versionRange" "" .Values.components) | default "0.0.0" -}}
{{- if and (hasKey $users "muster") $server.enabled (eq (dig "storage" "type" "" $server) "valkey") (has ($store.url | default "") (list "" (include "agent-platform.valkeyAddress" .))) (ge ((semver $floor).Compare (semver "5.80.0-rc.8")) 0) -}}
{{- $prefix := $store.keyPrefix | default "muster:" -}}
{{- $commands := list "hello" "client|setinfo" "ping" "info" "get" "set" "del" "exists" "getdel" "incr" "expire" "pexpire" "pttl" "persist" "scan" "hget" "hset" "hdel" "hexists" "hgetall" "hkeys" "hlen" "sadd" "srem" "smembers" "sismember" "zadd" "zrem" "zrange" "zcard" "zremrangebyscore" "eval" "evalsha" "publish" "subscribe" "unsubscribe" "punsubscribe" "sunsubscribe" "discard" "cluster|shards" -}}
{{- if $store.db -}}{{- $commands = append $commands "select" -}}{{- end -}}
{{- include "agent-platform.valkeyACLUser" (dict "root" . "name" "muster" "prefix" $prefix "commands" $commands "channels" (list (printf "%sapproval:{a}:completed" $prefix))) -}}
{{- else -}}{}{{- end -}}
{{- end -}}

{{/*
The platform Valkey's clients that log in as their own ACL user, as JSON
{"list": [...]}: each one's agent-platform.valkeyACLUser while it is in use
(skill-manager, workspace-manager, model-manager, toolchain-manager,
klaus-gateway, the bundled mcp-kubernetes, muster). The Valkey release declares their permissions and admits
their pods.
Usage: (include "agent-platform.valkeyACLUsers" $root | fromJson).list
*/}}
{{- define "agent-platform.valkeyACLUsers" -}}
{{- $users := list -}}
{{- range $helper := list "skillManager" "workspaceManager" "modelManager" "toolchainManager" "klausGateway" "mcpKubernetes" "muster" -}}
{{- with include (printf "agent-platform.%s.valkey" $helper) $ | fromJson -}}{{- $users = append $users . -}}{{- end -}}
{{- end -}}
{{- toJson (dict "list" $users) -}}
{{- end -}}

{{/*
Whether the toolchain-manager holds its people's GitHub grants itself: "true"
while the component is on and the installation names the GitHub App's OAuth
client (toolchain-manager.github.oauth.client.id), empty otherwise (muster's
grant, github.grantApp). The person connects the App at
<its issuer>/connect/github after signing in through its own authorization
server.
Usage: include "agent-platform.toolchainManager.ownGrants" $root
*/}}
{{- define "agent-platform.toolchainManager.ownGrants" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "toolchain-manager")) (dig "github" "oauth" "client" "id" "" (index .Values "toolchain-manager" | default dict)) -}}true{{- end -}}
{{- end -}}

{{/*
The toolchain-manager's user on the platform Valkey
(agent-platform.valkeyACLUser), while it holds its people's GitHub grants
(agent-platform.toolchainManager.ownGrants) and the installation declares
valkey.valkey.auth.aclUsers.toolchain-manager; {} otherwise.
Usage: include "agent-platform.toolchainManager.valkey" $root | fromJson
*/}}
{{- define "agent-platform.toolchainManager.valkey" -}}
{{- if include "agent-platform.toolchainManager.ownGrants" . -}}
{{- include "agent-platform.valkeyACLUser" (dict "root" . "name" "toolchain-manager") -}}
{{- else -}}{}{{- end -}}
{{- end -}}

{{/*
The toolchain-manager's public route for the connectivity release
(toolchainManager.connectRoute), while it holds its people's GitHub grants
(agent-platform.toolchainManager.ownGrants): the connect flow
(<issuer>/connect/github and its /callback) and the redirection endpoint of
its sign-in at the platform's Dex (<issuer>/oauth/callback), nothing else of
the server. {} otherwise.
Usage: include "agent-platform.toolchainManager.connectRoute" $root | fromJson
*/}}
{{- define "agent-platform.toolchainManager.connectRoute" -}}
{{- if include "agent-platform.toolchainManager.ownGrants" . -}}
{{- include "agent-platform.managerBrowserRoute" (dict "root" . "name" "toolchain-manager" "paths" (list "/connect/github" "/oauth/callback")) -}}
{{- else -}}{}{{- end -}}
{{- end -}}

{{- define "agent-platform.valkeyACLUser" -}}
{{- $name := .name -}}
{{- with .root -}}
{{- $out := dict -}}
{{- $users := dig "valkey" "auth" "aclUsers" dict (.Values.valkey | default dict) | default dict -}}
{{- $user := get $users $name | default dict -}}
{{- if and (hasKey $users $name) (include "agent-platform.componentEnabled" (dict "root" . "name" $name)) (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "valkey")) "true") -}}
{{- $passwordKey := dig "passwordKey" "" $user -}}
{{- $secret := "" -}}
{{- if $passwordKey -}}
{{- $secret = required (printf "valkey.valkey.auth.aclUsers.%s needs the Valkey's users Secret (valkey.valkey.auth.usersExistingSecret)" $name) (include "agent-platform.valkeySecretName" .) -}}
{{- else -}}
{{- range dig "valkey" "valuesFromRefs" list .Values.components -}}
{{- if and (eq .kind "Secret") (eq .targetPath (printf "valkey.auth.aclUsers.%s.password" $name)) -}}
{{- $secret = .name -}}
{{- $passwordKey = default "values.yaml" .valuesKey -}}
{{- end -}}
{{- end -}}
{{- $_ := required (printf "valkey.valkey.auth.aclUsers.%s.passwordKey is required when the Valkey HelmRelease has no Secret reference for the user's password" $name) $secret -}}
{{- end -}}
{{- $ns := include "agent-platform.componentNamespace" (dict "root" . "name" $name) -}}
{{- $valkeyNs := include "agent-platform.componentNamespace" (dict "root" . "name" "valkey") -}}
{{- if ne $ns $valkeyNs -}}
{{- fail (printf "valkey.valkey.auth.aclUsers.%s: the %s (%s) and the Valkey (%s) are in different namespaces: install both in one namespace" $name $name $ns $valkeyNs) -}}
{{- end -}}
{{- $prefix := $.prefix | default (printf "%s:%s:" $ns $name) -}}
{{- $commands := $.commands | default (list "hello" "client|setinfo" "ping" "info" "get" "set" "del" "exists" "expire" "pexpire" "persist" "pttl" "incr" "scan" "sadd" "srem" "sismember" "smembers" "zadd" "zcard" "zrange" "zrem" "zremrangebyscore" "eval" "cluster|shards") -}}
{{- $channels := "" -}}
{{- range $.channels -}}{{- $channels = printf "%s &%s" $channels . -}}{{- end -}}
{{- $permissions := printf "resetchannels%s -@all ~%s* +%s" $channels $prefix (join " +" $commands) -}}
{{- $v := .Values.valkey | default dict -}}
{{- $podName := dig "nameOverride" "" (index .Values $name | default dict) | default $name | trunc 63 | trimSuffix "-" -}}
{{- $out = dict "username" $name "passwordKey" $passwordKey "secret" $secret "address" (include "agent-platform.valkeyAddress" .) "port" (dig "valkey" "service" "port" 6379 $v) "namespace" $valkeyNs "clientNamespace" $ns "name" $podName "keyPrefix" $prefix "permissions" $permissions -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}
{{- end -}}

{{/*
The skill-manager's public route for the connectivity release
(skillManager.route), while the skill-manager is on with its OAuth and its
authorization server: the host of its issuer
(skill-manager.oauth.authorizationServer.issuer, else the chart's
https://<fullname>.<global.domain>), its namespace, Service and port, and its
pods' app.kubernetes.io/name. Emits
JSON, {} otherwise or without a host.
Usage: include "agent-platform.skillManager.route" . | fromJson
*/}}
{{- define "agent-platform.skillManager.route" -}}
{{- $out := dict -}}
{{- $sm := index .Values "skill-manager" | default dict -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "skill-manager")) (dig "oauth" "enabled" false $sm) (dig "oauth" "authorizationServer" "enabled" true $sm) -}}
{{- $service := $sm.fullnameOverride | default "skill-manager" -}}
{{- $issuer := dig "oauth" "authorizationServer" "issuer" "" $sm -}}
{{- $domain := dig "domain" "" (.Values.global | default dict) -}}
{{- $host := "" -}}
{{- if $issuer -}}{{- $host = regexReplaceAll ":[0-9]+$" (urlParse $issuer).host "" -}}{{- else if $domain -}}{{- $host = printf "%s.%s" $service $domain -}}{{- end -}}
{{- if $host -}}
{{- $out = dict "hostname" $host "namespace" (include "agent-platform.componentNamespace" (dict "root" . "name" "skill-manager")) "service" $service "port" (int (dig "service" "port" 8080 $sm)) "name" (include "agent-platform.skillManager.name" $sm) -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The skill-manager's MCP backend entry for the connectivity release
(networkPolicy.mcpBackends.skill-manager), while the component is on: its
pods in its release's namespace on its Service port, so the ingress policy
admits muster (its MCP tools) and the namespace's own pods (agent-manager's
REST calls); the connectivity chart opens agent-manager's egress to it. Emits
JSON, {} while the component is off.
Usage: include "agent-platform.skillManager.mcpBackend" . | fromJson
*/}}
{{- define "agent-platform.skillManager.mcpBackend" -}}
{{- $out := dict -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "skill-manager") -}}
{{- $sm := index .Values "skill-manager" | default dict -}}
{{- $ns := dig "skill-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- $out = dict "namespace" $ns "ports" (list (int (dig "service" "port" 8080 $sm))) "podSelector" (dict "app.kubernetes.io/name" (include "agent-platform.skillManager.name" $sm)) -}}
{{- with include "agent-platform.managerMetricsPort" $sm -}}
{{- $_ := set $out "ports" (append $out.ports (int .)) -}}
{{- $_ := set $out "metrics" true -}}
{{- end -}}
{{- $amNs := dig "agent-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- if and (include "agent-platform.agentManager.viaSkillManager" .) (ne $amNs $ns) -}}
{{- $_ := set $out "additionalPeers" (list (dict "namespace" $amNs "matchLabels" (dict "app.kubernetes.io/name" (dig "nameOverride" "agent-manager" (index .Values "agent-manager" | default dict))))) -}}
{{- end -}}
{{- /* Only while the chart's own NetworkPolicy selects the pods: the entry's
egress policy only adds to it, and alone it would deny the pods' other egress
(GitHub, the registries, OTLP). */ -}}
{{- if dig "networkPolicy" "enabled" true $sm -}}
{{- with include "agent-platform.skillManager.openIDProviderIssuer" . -}}
{{- $_ := set $out "identityProvider" (dict "provider" "dex" "issuerUrl" .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The skill-manager pods' app.kubernetes.io/name label, as its chart's
skill-manager.name renders it: nameOverride, an empty one meaning the chart
name, cut to 63 characters without a trailing hyphen. The MCP backend entry's
podSelector, so its ingress and egress policies select the running pods.
Usage: include "agent-platform.skillManager.name" (index .Values "skill-manager" | default dict)
*/}}
{{- define "agent-platform.skillManager.name" -}}
{{- dig "nameOverride" "" . | default "skill-manager" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
The issuer the skill-manager validates tokens of, while its OAuth is on: its
own oauth.dex.issuerURL, else global.identity.issuerUrl, else muster's login
(muster.muster.oauth.server.dex.issuerUrl, while that server is on with the dex
provider) — the order its chart and agent-platform.identity.apply resolve it
in. Its MCP backend entry carries it (identityProvider), so the connectivity
chart opens the pods' egress to it as it does for the other managers
(agent-platform.openIDProviderEgress.cilium): by name, and the in-cluster peers
(networkPolicy.identityProvider.inClusterPeers) for an issuer served through an
in-cluster Gateway — on Cilium the
chart's own NetworkPolicy, an ipBlock on 443, matches no in-cluster endpoint.
Empty with its OAuth off or no issuer named.
Usage: include "agent-platform.skillManager.openIDProviderIssuer" .
*/}}
{{- define "agent-platform.skillManager.openIDProviderIssuer" -}}
{{- $sm := index .Values "skill-manager" | default dict -}}
{{- if dig "oauth" "enabled" false $sm -}}
{{- $login := include "agent-platform.identity.musterLogin" .Values | fromJson -}}
{{- dig "oauth" "authorizationServer" "openIDProvider" "issuer" "" $sm | default (dig "identity" "issuerUrl" "" (.Values.global | default dict)) | default ($login.issuerURL | default "") -}}
{{- end -}}
{{- end -}}

{{/*
muster's login, the platform's one login, as the managers take it: the
issuer, client and Secret of muster.muster.oauth.server while that server is on
with the dex provider; {} otherwise. Read by agent-platform.identity.apply and
agent-platform.skillManager.openIDProviderIssuer, so the issuer a manager runs with and the
one its egress opens follow one rule.
Usage: include "agent-platform.identity.musterLogin" $values | fromJson
*/}}
{{- define "agent-platform.identity.musterLogin" -}}
{{- $server := dig "muster" "oauth" "server" dict (index . "muster" | default dict) -}}
{{- $login := dict -}}
{{- if and (dig "enabled" true $server) (eq (toString (dig "provider" "dex" $server)) "dex") -}}
{{- $login = dict "issuerURL" (dig "dex" "issuerUrl" "" $server) "clientID" (dig "dex" "clientId" "" $server) "existingSecret" (dig "existingSecret" "" $server) -}}
{{- end -}}
{{- $login | toJson -}}
{{- end -}}

{{/*
The values the default agent's release (components.default-agent)
takes from the platform, merged over agents/default-agent/values.yaml: the
muster URL every agent targets and the audience of its Actor's JWT there
(muster.actorJwt.audiences: agent-manager.muster.resourceIdentifier, its own
or the derived one, while components.default-agent.versionRange's floor is at
least agent-platform.agentChart.musterActorJwtFloor), its display name and description
(defaultAgent.displayName, defaultAgent.description; the display name also
replaces `[[ .DisplayName ]]` in the file's system message), its avatar on the
DiceBear host (the route's first hostname, else avatars.<global.domain>; none
without either), the
toolset preset:full (it acts as the person), the component's labels on the
Agent too (components.default-agent.labels) with managed-by, which
agent-manager lists read-only, and default, which it reports as the
installation's default agent, always set.
Usage: include "agent-platform.defaultAgent.derived" $ | fromJson
*/}}
{{- define "agent-platform.defaultAgent.derived" -}}
{{- $agent := dict -}}
{{- $host := "" -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "dicebear") -}}
{{- $host = first (dig "route" "hostnames" list (.Values.dicebear | default dict) | default (list "")) -}}
{{- with .Values.global.domain -}}{{- $host = $host | default (printf "avatars.%s" .) -}}{{- end -}}
{{- end -}}
{{- with $host -}}
{{- $_ := set $agent "iconUrl" (printf "https://%s/v1/default-agent.png" .) -}}
{{- end -}}
{{- $da := .Values.defaultAgent | default dict -}}
{{- $displayName := $da.displayName | default "General Assistant" -}}
{{- $_ := set $agent "displayName" $displayName -}}
{{- with $da.description }}{{- $_ := set $agent "description" . -}}{{- end -}}
{{- $file := .Files.Get (index .Values.components "default-agent").valuesFile | fromYaml -}}
{{- with dig "agent" "systemMessage" "" $file -}}
{{- $_ := set $agent "systemMessage" (replace "[[ .DisplayName ]]" $displayName .) -}}
{{- end -}}
{{- $labels := mustMergeOverwrite (deepCopy ((index .Values.components "default-agent").labels | default dict)) (dict "agent-platform.giantswarm.io/default" "true" "agent-platform.giantswarm.io/managed-by" "agent-platform") -}}
{{- $defaults := .Values.default | default dict -}}
{{- $override := dig "agent" "modelName" "" $defaults -}}
{{- $legacyOverride := dig "modelConfig" "" $da -}}
{{- if and $override $legacyOverride (ne $override $legacyOverride) -}}
{{- fail "default.agent.modelName conflicts with deprecated defaultAgent.modelConfig" -}}
{{- end -}}
{{- $model := coalesce $override $legacyOverride (dig "model" "name" "" $defaults) | default "" -}}
{{- $muster := dict "url" (include "agent-platform.musterMcpUrl" .) -}}
{{- $audience := dig "muster" "resourceIdentifier" "" (index .Values "agent-manager" | default dict) | default (include "agent-platform.agentManager.musterResourceIdentifier" .) -}}
{{- $chartFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" ((index .Values.components "default-agent").versionRange | default "") | default "0.0.0") "" -}}
{{- if and $audience (ge ((semver $chartFloor).Compare (semver (include "agent-platform.agentChart.musterActorJwtFloor" .))) 0) -}}
{{- $_ := set $muster "actorJwt" (dict "audiences" (list $audience)) -}}
{{- end -}}
{{- $out := dict "muster" $muster "tools" (list "preset:full") "labels" $labels "modelConfig" (dict "name" $model) -}}
{{- $_ := set $out "agent" $agent -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The default agent as agent-manager's muster.toolApproval.platformAgents entry,
for a remote target (gitops.target.kubeConfig), where agent-manager runs on
the target and cannot read the release on this cluster: the Agent (the
platform's namespace, agent-platform.platformNamespace, where the release
installs it; values agent.name else the release name default-agent), the
release its Flux labels name (.release: {namespace, name}) and the approval
values of the release's spec.values — tools, toolApproval and
muster.requireApproval / muster.enabled — taken from the values the release
is rendered with (components.default-agent.valuesFile under
agent-platform.defaultAgent.derived, as components.yaml merges them).
Usage: include "agent-platform.defaultAgent.approval" (dict "root" $ "release" $release) | fromJson
*/}}
{{- define "agent-platform.defaultAgent.approval" -}}
{{- $c := index .root.Values.components "default-agent" -}}
{{- $vals := include "agent-platform.componentValuesFile" (dict "root" .root "path" $c.valuesFile) | fromJson -}}
{{- $vals = mergeOverwrite (deepCopy $vals) (include "agent-platform.defaultAgent.derived" .root | fromJson) -}}
{{- $approval := dict -}}
{{- range $key := list "tools" "toolApproval" -}}
{{- if and (hasKey $vals $key) (not (kindIs "invalid" (get $vals $key))) -}}{{- $_ := set $approval $key (get $vals $key) -}}{{- end -}}
{{- end -}}
{{- $muster := dict -}}
{{- range $key := list "requireApproval" "enabled" -}}
{{- if hasKey ($vals.muster | default dict) $key -}}{{- $_ := set $muster $key (get $vals.muster $key) -}}{{- end -}}
{{- end -}}
{{- with $muster -}}{{- $_ := set $approval "muster" . -}}{{- end -}}
{{- $out := dict "namespace" (include "agent-platform.platformNamespace" .root) "name" (dig "agent" "name" "default-agent" $vals) "release" .release -}}
{{- with $approval -}}{{- $_ := set $out "values" . -}}{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
A component's values file (components.<name>.valuesFile, a path in this chart),
as JSON. The release pipeline stamps the tag's commit over the `[[ .SHA ]]`
placeholder (hack/stamp-release-commit.sh). skills.platformSource.ref, when
set, replaces the commit of every skills[] entry of the platform's repository,
stamped or not. A skills[] entry still carrying the placeholder
is dropped where the chart is no published release
(agent-platform.publishedRelease), and fails the render of a published
release: such a chart was packaged without the stamp.
Usage: include "agent-platform.componentValuesFile" (dict "root" $ "path" $c.valuesFile) | fromJson
*/}}
{{- define "agent-platform.componentValuesFile" -}}
{{- $vals := .root.Files.Get .path | fromYaml -}}
{{- if not $vals -}}
{{- fail (printf "%s is missing from the chart or empty" .path) -}}
{{- end -}}
{{- $released := include "agent-platform.publishedRelease" .root -}}
{{- $ref := include "agent-platform.skills.platformRef" .root -}}
{{- $platform := (include "agent-platform.skills.platformSource" .root | fromJson).url -}}
{{- if hasKey $vals "skills" -}}
{{- $pinned := list -}}
{{- range $vals.skills -}}
{{- if and $ref (kindIs "map" .) (kindIs "map" .git) (eq (trimSuffix ".git" (toString .git.url)) $platform) -}}
{{- $_ := set .git "commit" $ref -}}
{{- end -}}
{{- if eq (toString (dig "git" "commit" "" (ternary . dict (kindIs "map" .)))) "[[ .SHA ]]" -}}
{{- if $released -}}
{{- fail (printf "%s: skill %s still carries the [[ .SHA ]] placeholder in release %s: the chart was published without hack/stamp-release-commit.sh" $.path .name $.root.Chart.Version) -}}
{{- end -}}
{{- else -}}
{{- $pinned = append $pinned . -}}
{{- end -}}
{{- end -}}
{{- $_ := set $vals "skills" $pinned -}}
{{- end -}}
{{- $vals | toJson -}}
{{- end -}}

{{/*
The first agent-manager release whose tenants.enabled leaves the ClusterRole
agent-platform-tenant-flux to the connectivity chart
(giantswarm/agent-manager#305), the floor agentPlatformOrganizations.enabled
needs (agent-platform.agentManager.organizations).
*/}}
{{- define "agent-platform.agentManager.organizationsFloor" -}}2.20.0{{- end -}}

{{/*
The first connector-manager release whose chart takes namespaces.flux (the
flag --flux-namespace and its Role on Kustomizations there,
giantswarm/connector-manager#86), from which the chart derives it
(agent-platform.connectorManager.derived).
*/}}
{{- define "agent-platform.connectorManager.fluxNamespaceFloor" -}}0.5.0{{- end -}}

{{/*
Whether connector-manager's range admits only releases that take
namespaces.flux: "true", else empty. The floor is read as Flux reads it
(agent-platform.componentRef: gitops.prereleases widens >=0.5.0 to >=0.5.0-0)
and compared with its prerelease, unlike componentFloorAtLeast: a floor of
0.5.0-0 or 0.5.0-rc.N admits release candidates before 0.5.0. The threshold is a
release, so every prerelease of 0.5.0, a branch build's
(X.Y.Z-r<branch-hash>t<time>h<sha>) included, sorts below it, and a branch
build of a later version (0.5.1-r…) above it, as its code follows 0.5.0.
Usage: include "agent-platform.connectorManager.takesFluxNamespace" .
*/}}
{{- define "agent-platform.connectorManager.takesFluxNamespace" -}}
{{- $range := (include "agent-platform.componentRef" (dict "root" . "key" "connector-manager") | fromJson).range -}}
{{- $floor := include "agent-platform.semverRangeFloor" $range -}}
{{- if and $floor (ge ((semver $floor).Compare (semver (include "agent-platform.connectorManager.fluxNamespaceFloor" .))) 0) -}}true{{- end -}}
{{- end -}}

{{/*
The first model-manager release whose chart takes organizations.fluxNamespace
(the flag --organizations-flux-namespace and its Role on Kustomizations and
GitRepositories there, giantswarm/model-manager#602), from which the chart
derives it (agent-platform.modelManager.organizations). The compare includes
the prerelease: the earlier release candidates' schemas refuse the key. One
line, no comment inside the define.
*/}}
{{- define "agent-platform.modelManager.fluxNamespaceFloor" -}}2.2.0-rc.29{{- end -}}

{{/*
model-manager's organization values, as JSON {organizations: {fluxNamespace}},
or {} while off. organizations.fluxNamespace is
agentPlatformOrganizations.fluxNamespace, the namespace whose Flux
Kustomizations (agent-platform-operator's agents-<name> and
public-agents-<name>) model-manager follows into an organization namespace by
spec.targetNamespace to commit a model there, while the organizations are on
(agent-platform.organizations.on), fluxNamespace is set, there is no remote
target (agent-platform.targetSecretName, as for agent-manager's Kustomization
reader, agent-platform.agentManager.kustomizationReader) and the floor of
components.model-manager.versionRange as Flux reads it (after
gitops.prereleases widens it), its prerelease included, is
agent-platform.modelManager.fluxNamespaceFloor or later; a branch build's
floor (X.Y.Z-r<branch-hash>t<time>h<sha>) derives nothing. Below the floor
nothing is derived and the render does not fail: an organization namespace
then has no commit target. model-manager's own release renders the Role (get
and list on Kustomizations, get on GitRepositories) and its RoleBinding in
that namespace. An own model-manager.organizations.fluxNamespace that differs
fails the render; an equal one renders.
Usage: include "agent-platform.modelManager.organizations" $root | fromJson
*/}}
{{- define "agent-platform.modelManager.organizations" -}}
{{- $mm := index .Values "model-manager" | default dict -}}
{{- $flux := "" -}}
{{- $fluxNs := dig "fluxNamespace" "" (.Values.agentPlatformOrganizations | default dict) | default "" | toString -}}
{{- $range := (include "agent-platform.componentRef" (dict "root" . "key" "model-manager") | fromJson).range -}}
{{- $floor := include "agent-platform.semverRangeFloor" $range -}}
{{- $takes := and $floor (not (regexMatch "^r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" (toString (semver $floor).Prerelease))) (ge ((semver $floor).Compare (semver (include "agent-platform.modelManager.fluxNamespaceFloor" .))) 0) -}}
{{- if and (include "agent-platform.organizations.on" .) $fluxNs (not (include "agent-platform.targetSecretName" .)) $takes -}}
{{- $flux = $fluxNs -}}
{{- end -}}
{{- $own := "" -}}
{{- $ownRaw := dig "organizations" "fluxNamespace" nil $mm -}}
{{- if not (kindIs "invalid" $ownRaw) -}}{{- $own = toString $ownRaw -}}{{- end -}}
{{- if and $own (ne $own $flux) -}}
{{- fail (printf "model-manager.organizations.fluxNamespace (%s) differs from the Flux namespace the chart derives (%q: agentPlatformOrganizations.fluxNamespace while the organizations are on, without a remote target and with a model-manager range whose floor is %s or later, its prerelease included, else none): leave model-manager.organizations.fluxNamespace unset" $own $flux (include "agent-platform.modelManager.fluxNamespaceFloor" .)) -}}
{{- end -}}
{{- $out := dict -}}
{{- with $flux -}}{{- $out = dict "organizations" (dict "fluxNamespace" .) -}}{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The first agent-manager release whose chart takes tenants.fluxNamespace (the
flag --organizations-flux-namespace, giantswarm/agent-manager#556), from which
the chart derives it (agent-platform.agentManager.organizations). The compare
includes the prerelease, unlike componentFloorAtLeast: the earlier 4.2.0
release candidates' schemas refuse the key. One line, no comment inside the
define.
*/}}
{{- define "agent-platform.agentManager.fluxNamespaceFloor" -}}4.2.0-rc.20{{- end -}}

{{/*
The first release of the toolchain-manager line whose chart takes
klausGateway (url, audience) and a source's team and slackChannel (the
outdated notices through klaus-gateway); an earlier
release's closed values schema refuses them. From it on (a release candidate
of it included) the chart derives klausGateway and lists the manager in
klaus-gateway's reviews.allowedCallers (agent-platform.toolchainManager.reviews).
One line, no comment inside the define.
*/}}
{{- define "agent-platform.toolchainManager.reviewsFloor" -}}0.4.0{{- end -}}

{{/*
The kagent controller's in-cluster gRPC API (in-cluster h2c), straight to its
Service: grpc://<kagent.fullnameOverride>-controller.<kagent namespace>.svc:8083
while the kagent component is on, "" otherwise. 8083 is the port the kagent
controller serves its API on, the one the connectivity chart's policies and
controller route name.
Usage: include "agent-platform.kagent.controllerAddress" .
*/}}
{{- define "agent-platform.kagent.controllerAddress" -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "kagent") -}}
{{- printf "grpc://%s-controller.%s.svc:8083" (dig "fullnameOverride" "" (.Values.kagent | default dict) | default "kagent") (include "agent-platform.kagent.namespace" .) -}}
{{- end -}}
{{- end -}}

{{/*
The base URL the kagent controller's agent cards advertise
(kagent.controller.a2aGatewayUrl): JSON-RPC at <url>/agents/<namespace>/<name>,
gRPC at <url>. https://<kagent.controllerRoute.hostname, else
agentgateway.<global.domain>>, the hostname the connectivity release's public
controller routes serve (agent-platform.kagent.controllerHostname there), on
the HTTPS default port like the Dev Portal's apiBaseUrl, while the controller
route renders (agent-platform.kagentControllerTarget). "" while the block sets
its own value, the route is off or no hostname derives: the kagent chart then
advertises its own, the controller's in-cluster Service.
Usage: include "agent-platform.kagent.a2aGatewayUrl" .
*/}}
{{- define "agent-platform.kagent.a2aGatewayUrl" -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- if and (include "agent-platform.kagentControllerTarget" .) (not (dig "config" "gateway" "publicUrl" "" $kagent)) -}}
{{- $host := dig "controllerRoute" "hostname" "" $kagent -}}
{{- if and (not $host) (dig "domain" "" (.Values.global | default dict)) }}{{ $host = printf "agentgateway.%s" .Values.global.domain }}{{ end -}}
{{- with $host }}{{ printf "https://%s" . }}{{ end -}}
{{- end -}}
{{- end -}}

{{/*
The audience of the ServiceAccount tokens the kagent controller's TokenReview
admits (kagent.controller.authorization.serviceAccountTokenAudience): the
block's own, else workspace-manager's (workspace-manager.kagent.tokenAudience),
else kagent, both charts' default. Every caller with a ServiceAccount token
(workspace-manager, klaus-gateway's session reads) projects it for this one.
*/}}
{{- define "agent-platform.kagent.tokenAudience" -}}
{{- $own := toString (dig "controller" "authorization" "serviceAccountTokenAudience" "" (.Values.kagent | default dict)) -}}
{{- $own | default (dig "kagent" "tokenAudience" "" (index .Values "workspace-manager" | default dict)) | default "kagent" -}}
{{- end -}}

{{/*
klaus-gateway's release namespace and the name of its ServiceAccount and pods
(klausGateway.fullnameOverride, else klaus-gateway).
*/}}
{{- define "agent-platform.klausGateway.namespace" -}}
{{- $component := index .Values.components "klaus-gateway" | default dict -}}
{{- if $component.inKagentNamespace -}}
{{- include "agent-platform.kagent.namespace" . -}}
{{- else -}}
{{- $component.targetNamespace | default (include "agent-platform.targetNamespace" .) -}}
{{- end -}}
{{- end -}}
{{- define "agent-platform.klausGateway.name" -}}
{{- dig "fullnameOverride" "" (.Values.klausGateway | default dict) | default "klaus-gateway" -}}
{{- end -}}

{{/*
The release the refusal notices need: klaus-gateway 4.11.0, whose closed
values schema knows klausGateway.refusals. Truthy (emits "true") while the
floor of components.klaus-gateway.versionRange is at or above it; below, the
notices stay off and nothing of them renders.
*/}}
{{- define "agent-platform.klausGateway.refusalsFloor" -}}4.11.0{{- end -}}
{{- define "agent-platform.klausGateway.refusalsFloorsMet" -}}
{{- $kgFloor := regexReplaceAll "-.*$" (include "agent-platform.semverRangeFloor" (dig "klaus-gateway" "versionRange" "" .Values.components) | default "0.0.0") "" -}}
{{- if ge ((semver $kgFloor).Compare (semver (include "agent-platform.klausGateway.refusalsFloor" .))) 0 -}}true{{- end -}}
{{- end -}}

{{/*
Truthy (emits "true") while the egress refusal notices run
(giantswarm/giantswarm#38667): klaus-gateway with Slack on
(klausGateway.slack.enabled), klausGateway.refusals.enabled not false (auto by default),
kagent and Substrate on, and the controller in the kubernetes authorization
mode, whose session reader admits the gateway, and the klaus-gateway range at
or above the release that carries the notices
(agent-platform.klausGateway.refusalsFloorsMet). The gateway then reads the
Substrate egress's refusal counter and tells each agent's creator by direct
message. The connectivity chart asks the same (its copy of this define).
*/}}
{{- define "agent-platform.klausGateway.refusalsOn" -}}
{{- $kg := .Values.klausGateway | default dict -}}
{{- if and (eq (toString (dig "refusals" "enabled" "auto" $kg)) "true") (not (include "agent-platform.klausGateway.refusalsFloorsMet" .)) -}}
{{- fail (printf "klausGateway.refusals.enabled is true, but components.klaus-gateway.versionRange admits a klaus-gateway before %s, which cannot run the refusal notices — raise the floor, or leave klausGateway.refusals.enabled at auto" (include "agent-platform.klausGateway.refusalsFloor" .)) -}}
{{- end -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "klaus-gateway")) (dig "slack" "enabled" false $kg) (ne (toString (dig "refusals" "enabled" "auto" $kg)) "false") (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (include "agent-platform.componentEnabled" (dict "root" . "name" "substrate")) (eq (toString (dig "controller" "authorization" "mode" "" (.Values.kagent | default dict))) "kubernetes") (include "agent-platform.klausGateway.refusalsFloorsMet" .) -}}true{{- end -}}
{{- end -}}

{{/*
The Helm hook events the hook ServiceAccount + ClusterRoleBinding (hooks/rbac.yaml)
are created for, in Helm's order: pre-install,pre-upgrade while the kagent
namespace hook renders (it runs as that account — creating a namespace is
cluster-scoped, the namespaced <release>-self identity cannot); with the
bundled engine pre-install, pre-upgrade for the Flux Operator CRD hook and
pre-delete and post-delete for the ordered teardown; and the serving
teardown's event while it renders
(agent-platform.serving.teardownEvent: pre-delete, or pre-upgrade when the
slice is switched off in place). Empty when none of them renders — rbac.yaml
renders nothing then.
*/}}
{{- define "agent-platform.hooks.serviceAccountEvents" -}}
{{- $events := list -}}
{{- if include "agent-platform.kagent.hookNamespace" . }}{{ $events = concat $events (list "pre-install" "pre-upgrade") }}{{ end -}}
{{- if eq (include "agent-platform.engineEnabled" .) "true" }}{{ $events = concat $events (list "pre-install" "pre-upgrade" "pre-delete" "post-delete") }}{{ end -}}
{{- with include "agent-platform.serving.teardownEvent" . }}{{ $events = append $events . }}{{ end -}}
{{- join "," (uniq $events) -}}
{{- end -}}

{{/*
The tenant ServiceAccount the platform HelmReleases run under: the one the
flux-engine subchart renders (agent-platform-flux) whenever the engine is on,
nothing otherwise. gitops.serviceAccountName overrides it either way (see
components.yaml). The name is fixed on both sides — the subchart renders it,
this helper spells it — so the two cannot drift apart through a value.
*/}}
{{- define "agent-platform.tenantServiceAccountName" -}}
{{- if eq (include "agent-platform.engineEnabled" .) "true" -}}agent-platform-flux{{- end -}}
{{- end -}}

{{/*
Render guard of the bundled engine. Two refusals, both only with the engine on:

1. A cluster that already runs Flux. A second, locked-down helm-controller would
   watch every namespace and reconcile every HelmRelease in the cluster as the
   default account (measured), and the operator would take over the cluster's
   Flux CRDs. Foreign = an apps/v1 Deployment labelled
   app.kubernetes.io/component=helm-controller outside the release namespace
   (the label Flux's distribution and the operator's manifests stamp — the
   engine's own helm-controller lives in the release namespace), or a
   FluxInstance outside the release namespace (the engine's is `flux` in the
   release namespace; the FluxInstance kind is looked up only when the API is
   served, so a cluster without the operator CRDs is not an error). `lookup` is
   live under install/upgrade, --dry-run=server and helm-controller, and empty
   under `helm template`, where this guard is therefore silent.
2. gitops.namespace set to another namespace: the platform HelmReleases would
   then name a tenant ServiceAccount (agent-platform-flux) that exists only in
   the release namespace. The exempt-namespace layout is the fleet's, and the
   fleet runs with the engine off.

And one with the engine off: turning it off on an installation that runs it.
`helm upgrade` deletes the objects that left the manifest in one pass — the
operator together with the FluxInstance whose finalizer it processes — and
hangs like an unordered uninstall would; the pre-delete hooks do not run on an
upgrade. Looked up only when the FluxInstance API is served and gitops.namespace
is empty (a CLI installation with the engine never sets it, see 2.), so the
fleet's render — engine off, exempt namespace — makes no API call at all.
*/}}
{{- define "agent-platform.validateEngine" -}}
{{- if ne (include "agent-platform.engineEnabled" .) "true" -}}
{{- if and (not .Values.gitops.namespace) (.Capabilities.APIVersions.Has "fluxcd.controlplane.io/v1") -}}
{{- $own := lookup "fluxcd.controlplane.io/v1" "FluxInstance" .Release.Namespace "flux" -}}
{{- if and $own (eq (dig "metadata" "labels" "app.kubernetes.io/instance" "" $own) .Release.Name) -}}
{{- fail (printf "components.flux.enabled=false on an installation that runs the bundled Flux engine (FluxInstance %s/flux belongs to release %s): the upgrade would delete the operator together with the FluxInstance it finalizes and hang. Uninstall the release instead (helm uninstall --wait tears it down in order), or delete the FluxInstance first" .Release.Namespace .Release.Name) -}}
{{- end -}}
{{- end -}}
{{- else -}}
{{- $ns := .Values.gitops.namespace -}}
{{- if and $ns (ne $ns .Release.Namespace) -}}
{{- fail (printf "gitops.namespace=%s cannot be combined with the bundled Flux engine: the platform HelmReleases run as the tenant ServiceAccount agent-platform-flux, which the engine renders in the release namespace (%s). Leave gitops.namespace empty, or set components.flux.enabled=false on a cluster that runs its own Flux" $ns .Release.Namespace) -}}
{{- end -}}
{{- $foreign := list -}}
{{- range ((lookup "apps/v1" "Deployment" "" "").items | default list) -}}
{{- if and (eq (dig "metadata" "labels" "app.kubernetes.io/component" "" .) "helm-controller") (ne .metadata.namespace $.Release.Namespace) -}}
{{- $foreign = append $foreign (printf "Deployment %s/%s" .metadata.namespace .metadata.name) -}}
{{- end -}}
{{- end -}}
{{- if .Capabilities.APIVersions.Has "fluxcd.controlplane.io/v1" -}}
{{- range ((lookup "fluxcd.controlplane.io/v1" "FluxInstance" "" "").items | default list) -}}
{{- if ne .metadata.namespace $.Release.Namespace -}}
{{- $foreign = append $foreign (printf "FluxInstance %s/%s" .metadata.namespace .metadata.name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- with $foreign -}}
{{- fail (printf "this cluster runs Flux; set components.flux.enabled=false or install the chart through it (found %s)" (join ", " .)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The target cluster's kubeconfig Secret (gitops.target.kubeConfig.secretRef.name,
giantswarm/agent-platform#328): its name when this release installs its
components into another cluster, "" otherwise. One release of this chart per
target cluster — the slices are toggles in its values, never two releases of the
chart on one cluster (both need the same cluster-scoped CRDs).
*/}}
{{- define "agent-platform.targetSecretName" -}}
{{- dig "target" "kubeConfig" "secretRef" "name" "" (.Values.gitops | default dict) -}}
{{- end -}}

{{/*
The namespace the component releases install their workloads into on the
cluster they land on: gitops.targetNamespace; empty, the release namespace, or
with the target knob `agent-platform` — the release namespace is an org
namespace of the installation, and on the target the components get a
namespace of the platform's own (giantswarm/agent-platform#688).
Usage: include "agent-platform.targetNamespace" .
*/}}
{{- define "agent-platform.targetNamespace" -}}
{{- .Values.gitops.targetNamespace | default (ternary "agent-platform" .Release.Namespace (ne (include "agent-platform.targetSecretName" .) "")) -}}
{{- end -}}

{{/*
The name of a component's OCIRepository and HelmRelease on the installation:
the component's chart name; with the target knob `<gitops.target.name>-<chart>`
(target.name empty = the release name), so two targeted releases in one
namespace never share a child (giantswarm/agent-platform#688).
Usage: include "agent-platform.childName" (dict "root" $ "name" $chart)
*/}}
{{- define "agent-platform.childName" -}}
{{- if include "agent-platform.targetSecretName" .root -}}
{{- printf "%s-%s" (dig "target" "name" "" .root.Values.gitops | default .root.Release.Name) .name -}}
{{- else -}}
{{- .name -}}
{{- end -}}
{{- end -}}

{{/*
The name of a component's OCIRepository, which its HelmRelease's chartRef names:
the child name, and for a chart released with this chart at an exact version
(components.<name>.releasedWithChart) `<child>-<version>`. Helm applies the two
objects in kind order, HelmRelease before OCIRepository, so with one name for
every version helm-controller would apply a step's new values to the previous
chart, whose closed schema refuses a key the step adds, and spend a retry
(giantswarm/agent-platform#1019). A versioned name moves the version into the
HelmRelease's own spec: helm-controller waits until the source of that name
holds that version's artifact, and the previous source is pruned with the step.
A range or a dev channel keeps the child name.
Usage: include "agent-platform.sourceName" (dict "child" $child "entry" $c "semver" $semver)
*/}}
{{- define "agent-platform.sourceName" -}}
{{- if and .entry.releasedWithChart (regexMatch "^v?[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$" .semver) -}}
{{- printf "%s-%s" .child (regexReplaceAll "[^a-z0-9.-]+" (lower (trimPrefix "v" .semver)) "-") -}}
{{- else -}}
{{- .child -}}
{{- end -}}
{{- end -}}

{{/*
Render guard of the target knob: the components install into the target through
the installation's helm-controller, so the bundled engine has no place in such a
release — no Flux is ever installed into a workload cluster, nor into a cluster
that runs one.
*/}}
{{- define "agent-platform.validateTarget" -}}
{{- with (include "agent-platform.targetSecretName" .) -}}
{{- if eq (include "agent-platform.engineEnabled" $) "true" -}}
{{- fail (printf "gitops.target.kubeConfig.secretRef.name=%s cannot be combined with the bundled Flux engine: the components install into the target cluster through the installation's helm-controller, and no Flux is installed into a workload cluster or into a cluster that runs one. Set components.flux.enabled=false" .) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
One owner per cluster-scoped component (components.<name>.ownedCrds): a CRD the
component installs that already exists and whose Flux labels name another
HelmRelease than the one this render produces (<gitops.namespace | release
namespace>/<chart>) fails the render naming that release. helm-controller stamps
helm.toolkit.fluxcd.io/name and /namespace on every object of a release, the
crds/ directory's CRDs included, so the labels are the owner. A CRD without them
is left to Helm as before (adoption is not this chart's). Skipped with
gitops.target set: the lookups see the installation while the components land
on the target, so there the detection is the composer's. `lookup` is empty
under `helm template`, where this guard is therefore silent.
*/}}
{{- define "agent-platform.validateCrdOwners" -}}
{{- if not (include "agent-platform.targetSecretName" .) -}}
{{- $ns := .Values.gitops.namespace | default .Release.Namespace -}}
{{- $foreign := list -}}
{{- range $key, $c := .Values.components -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $ "name" $key)) (hasKey $c "chart") -}}
{{- range ($c.ownedCrds | default list) -}}
{{- with (lookup "apiextensions.k8s.io/v1" "CustomResourceDefinition" "" .) -}}
{{- $owner := dig "metadata" "labels" "helm.toolkit.fluxcd.io/name" "" . -}}
{{- $ownerNs := dig "metadata" "labels" "helm.toolkit.fluxcd.io/namespace" "" . -}}
{{- if and $owner (or (ne $owner $key) (ne $ownerNs $ns)) -}}
{{- $foreign = append $foreign (printf "%s (components.%s) belongs to HelmRelease %s/%s" .metadata.name $key $ownerNs $owner) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- with $foreign -}}
{{- fail (printf "a cluster-scoped component has exactly one owner per cluster, and release %s (HelmReleases in %s) would be a second one: %s. Remove that release first, or set components.<name>.enabled=false here — a slice release beside the platform's own leaves the controller and its CRDs to the platform's release" $.Release.Name $ns (join "; " .)) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
One GPU operator per cluster (components.gpu-operator, giantswarm/agent-platform#327).
NVIDIA's operator owns one ClusterPolicy and one set of DaemonSets, so with the
component on the render fails when the cluster it renders against already runs an
operator that is not this release's: a ClusterPolicy whose owner — the Flux labels
helm.toolkit.fluxcd.io/name + /namespace, else Helm's meta.helm.sh/release-name +
/release-namespace annotations — is another release or none; a HelmRelease of the
gpu-operator chart under another name or in another namespace (cluster-manager's
<cluster>-gpu-operator, before or after its ClusterPolicy exists); an App of it.
The message names what was seen and the handover: delete that release
(cluster-manager's detection then sees this component and never re-creates it),
then switch the toggle on — or leave it off. Adopting the running objects is not
this chart's. Skipped with the target knob, as agent-platform.validateCrdOwners
is: the lookups see the installation while the component lands on the target,
where the detection is cluster-manager's. Each lookup is gated on its API being
served, and `lookup` is empty under `helm template`, where the guard is silent —
tests/fixtures/gpu-operator-foreign-owner.yaml on a cluster and --dry-run=server
show it (README, "The GPU operator").
*/}}
{{- define "agent-platform.validateGpuOperatorOwner" -}}
{{- $c := index .Values.components "gpu-operator" | default dict -}}
{{- if and $c (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "gpu-operator")) "true") (not (include "agent-platform.targetSecretName" .)) -}}
{{- $ns := .Values.gitops.namespace | default .Release.Namespace -}}
{{- $release := "gpu-operator" -}}
{{- $releaseNs := $c.targetNamespace | default (include "agent-platform.targetNamespace" .) -}}
{{- $foreign := list -}}
{{- if .Capabilities.APIVersions.Has "nvidia.com/v1" -}}
{{- range ((lookup "nvidia.com/v1" "ClusterPolicy" "" "").items | default list) -}}
{{- $fluxName := dig "metadata" "labels" "helm.toolkit.fluxcd.io/name" "" . -}}
{{- $fluxNs := dig "metadata" "labels" "helm.toolkit.fluxcd.io/namespace" "" . -}}
{{- $helmName := dig "metadata" "annotations" "meta.helm.sh/release-name" "" . -}}
{{- $helmNs := dig "metadata" "annotations" "meta.helm.sh/release-namespace" "" . -}}
{{- if $fluxName -}}
{{- if or (ne $fluxName $release) (ne $fluxNs $ns) -}}
{{- $foreign = append $foreign (printf "ClusterPolicy %s belongs to HelmRelease %s/%s (labels helm.toolkit.fluxcd.io/name=%s, helm.toolkit.fluxcd.io/namespace=%s)" .metadata.name $fluxNs $fluxName $fluxName $fluxNs) -}}
{{- end -}}
{{- else if $helmName -}}
{{- if or (ne $helmName $release) (ne $helmNs $releaseNs) -}}
{{- $foreign = append $foreign (printf "ClusterPolicy %s belongs to the Helm release %s in %s (annotations meta.helm.sh/release-name=%s, meta.helm.sh/release-namespace=%s — installed by hand or as an App)" .metadata.name $helmName $helmNs $helmName $helmNs) -}}
{{- end -}}
{{- else -}}
{{- $foreign = append $foreign (printf "ClusterPolicy %s carries no owner (no helm.toolkit.fluxcd.io/name label, no meta.helm.sh/release-name annotation)" .metadata.name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if .Capabilities.APIVersions.Has "helm.toolkit.fluxcd.io/v2" -}}
{{- range ((lookup "helm.toolkit.fluxcd.io/v2" "HelmRelease" "" "").items | default list) -}}
{{- $chart := dig "spec" "chart" "spec" "chart" "" . -}}
{{- $chartRef := dig "spec" "chartRef" "name" "" . -}}
{{- if and (or (eq $chart $release) (eq $chartRef $release) (hasSuffix "-gpu-operator" $chartRef) (hasSuffix "-gpu-operator" .metadata.name)) (not (and (eq .metadata.name $release) (eq .metadata.namespace $ns))) -}}
{{- $foreign = append $foreign (printf "HelmRelease %s/%s installs the operator" .metadata.namespace .metadata.name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if .Capabilities.APIVersions.Has "application.giantswarm.io/v1alpha1" -}}
{{- range ((lookup "application.giantswarm.io/v1alpha1" "App" "" "").items | default list) -}}
{{- if eq (dig "spec" "name" "" .) $release -}}
{{- $foreign = append $foreign (printf "App %s/%s installs the operator" .metadata.namespace .metadata.name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- with $foreign -}}
{{- fail (printf "components.gpu-operator.enabled=true, but this cluster already runs a GPU operator, and NVIDIA's operator is one per cluster (one ClusterPolicy, one set of DaemonSets): %s. This release would be a second owner (HelmRelease %s/%s, the Helm release %s in %s). Hand the operator over first: delete that release — cluster-manager's <cluster>-gpu-operator, whose detection then sees this component and never re-creates it, or the operator installed by hand — then switch the toggle on; or leave components.gpu-operator.enabled=false and keep the operator where it is. Adopting the running objects is not this chart's. The component configures the operator from the gpu-operator block, one of two rows: Flatcar — driver and toolkit off (the default); nodes with a pre-installed driver — gpu-operator.toolkit.enabled=true" (join "; " .) $ns $release $release $releaseNs) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Names of the platform HelmReleases this chart renders (every enabled roster
entry with a chart, by its key), in roster order. The teardown hook deletes exactly these.
Usage: include "agent-platform.platformReleaseNames" . | fromYamlArray
*/}}
{{- define "agent-platform.platformReleaseNames" -}}
{{- $names := list -}}
{{- range $key, $c := .Values.components -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $ "name" $key)) (hasKey $c "chart") -}}
{{- $names = append $names $key -}}
{{- end -}}
{{- end -}}
{{- toYaml $names -}}
{{- end -}}

{{/*
The platform HelmReleases in teardown order: waves of release names, each wave
the releases no release still standing dependsOn — so a release is uninstalled
only after every release whose objects are its CRs. Helm's uninstall deletes a
release's objects and fails ("failed to delete release: <name>") when one of
their kinds is already gone — its CRD chart uninstalled first — and
helm-controller then retries that uninstall until the teardown hook times out
(measured on the ATS kind smoke: substrate's SandboxConfig racing
substrate-crds). The releases of one wave uninstall concurrently. The graph is
the roster's dependsOn, filtered as components.yaml filters it (a reference to a
toggled-off component names no release); a cycle fails the render.
Usage: include "agent-platform.teardownWaves" . | fromYamlArray  (a list of lists)
*/}}
{{- define "agent-platform.teardownWaves" -}}
{{- $root := . -}}
{{- $deps := dict -}}
{{- range $key, $c := .Values.components -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" $root "name" $key)) (hasKey $c "chart") -}}
{{- $on := list -}}
{{- range ($c.dependsOn | default list) -}}
{{- if and (hasKey $root.Values.components .) (include "agent-platform.componentEnabled" (dict "root" $root "name" .)) (hasKey (index $root.Values.components .) "chart") -}}
{{- $on = append $on . -}}
{{- end -}}
{{- end -}}
{{- $_ := set $deps $key $on -}}
{{- end -}}
{{- end -}}
{{- $waves := list -}}
{{- $remaining := keys $deps | sortAlpha -}}
{{- range until (len $deps) -}}
{{- if $remaining -}}
{{- $wave := list -}}
{{- range $name := $remaining -}}
{{- $needed := false -}}
{{- range $other := $remaining -}}
{{- if has $name (index $deps $other) -}}{{- $needed = true -}}{{- end -}}
{{- end -}}
{{- if not $needed -}}{{- $wave = append $wave $name -}}{{- end -}}
{{- end -}}
{{- if not $wave -}}{{- fail (printf "components.*.dependsOn is cyclic among %s; the ordered teardown needs an acyclic graph" (join ", " $remaining)) -}}{{- end -}}
{{- $waves = append $waves $wave -}}
{{- $next := list -}}
{{- range $name := $remaining -}}{{- if not (has $name $wave) -}}{{- $next = append $next $name -}}{{- end -}}{{- end -}}
{{- $remaining = $next -}}
{{- end -}}
{{- end -}}
{{- toYaml $waves -}}
{{- end -}}

{{/*
The teardown-releases hook's script: one `kubectl delete --wait` per wave of
agent-platform.teardownWaves, in gitops.namespace (the release namespace with
the engine on). Each wave's releases uninstall concurrently; the next wave
starts when helm-controller has removed the last HelmRelease of the previous one.
*/}}
{{- define "agent-platform.teardownScript" -}}
{{- $ns := .Values.gitops.namespace | default .Release.Namespace -}}
# The platform HelmReleases in reverse dependency order (a CRD chart's release
# only after the releases whose objects are its CRs); kubectl waits for
# helm-controller to uninstall a wave before the next one starts.
{{- range $i, $wave := include "agent-platform.teardownWaves" . | fromYamlArray }}
echo "wave {{ add1 $i }}: {{ join " " $wave }}"
kubectl delete helmreleases.helm.toolkit.fluxcd.io --namespace {{ $ns }} --ignore-not-found --wait --timeout=5m {{ join " " $wave }}
{{- end }}
{{- end -}}

{{/*
Self-management resolved: "true" when this release renders its own
OCIRepository + HelmRelease (templates/self/) and the admission policy that
makes the Helm CLI day-0 only, empty otherwise. gitops.self.enabled is
`auto` (follows the bundled engine: components.flux.enabled), `true` or
`false`. `true` without the engine is refused: on a cluster that runs its own
Flux that Flux holds the chart's HelmRelease (README, "Clusters that run
Flux"), and a self HelmRelease under a foreign helm-controller would run as
whatever account that controller impersonates.
*/}}
{{- define "agent-platform.selfEnabled" -}}
{{- $v := (.Values.gitops.self | default dict).enabled -}}
{{- $engine := eq (include "agent-platform.engineEnabled" .) "true" -}}
{{- if or (kindIs "invalid" $v) (and (kindIs "string" $v) (eq $v "auto")) -}}
{{- if $engine }}true{{ end -}}
{{- else if eq (toString $v) "true" -}}
{{- if not $engine -}}
{{- fail "gitops.self.enabled=true needs the bundled Flux engine (components.flux.enabled=true): with the engine off, the cluster's own Flux holds this chart's HelmRelease (README, Clusters that run Flux). Set gitops.self.enabled to auto (the default) or false" -}}
{{- end -}}
true
{{- else if eq (toString $v) "false" -}}
{{- else -}}
{{- fail (printf "gitops.self.enabled=%v is not one of auto, true, false" $v) -}}
{{- end -}}
{{- end -}}

{{/*
The identity the self-management hooks run as: a ServiceAccount in the release
namespace with a namespaced Role (templates/self/rbac.yaml) — a regular chart
object, not a hook: the detached resumer Job runs AFTER the post-install hooks
completed, when a hook-managed ServiceAccount (hook-succeeded) is already gone.
*/}}
{{- define "agent-platform.self.serviceAccountName" -}}
{{- printf "%s-self" .Release.Name -}}
{{- end -}}

{{/*
The Secret the self HelmRelease reads its values from (valuesFrom, optional:
false) and the values hook writes (the USER-SUPPLIED values of the release —
`helm get values` — never the merged tree, which would pin every component
versionRange at first-install time). Fixed name: the admission policy's message
and the README name it.
*/}}
{{- define "agent-platform.self.valuesSecretName" -}}
agent-platform-values
{{- end -}}

{{/*
The ValidatingAdmissionPolicy (cluster-scoped) and its binding that make the
Helm CLI day-0 only, one pair per release: <release>-self-managed-<namespace>.
*/}}
{{- define "agent-platform.self.policyName" -}}
{{- printf "%s-self-managed-%s" .Release.Name .Release.Namespace -}}
{{- end -}}

{{/*
The hand-back annotation on the release namespace: with it present the
admission policy admits the Helm CLI's storage write again, so
`helm upgrade --set gitops.self.enabled=false --force-conflicts` can hand the
release back to the CLI.
*/}}
{{- define "agent-platform.self.handBackAnnotation" -}}
agent-platform.giantswarm.io/helm-cli
{{- end -}}

{{/*
The ServiceAccount the self HelmRelease runs as and the only identity the
admission policy admits to write this release's Helm storage: the bundled
engine's tenant identity, or gitops.serviceAccountName when set (the same
resolution the platform HelmReleases use in components.yaml).
*/}}
{{- define "agent-platform.self.releaseServiceAccountName" -}}
{{- .Values.gitops.serviceAccountName | default (include "agent-platform.tenantServiceAccountName" .) -}}
{{- end -}}

{{/*
Semver range the self OCIRepository follows. gitops.self.versionRange when set;
otherwise derived from the running chart's version: `>=<version> <next
major>.0.0` — a release follows patch and minor releases of its own major, never
a downgrade (a fixed floor would let source-controller pick a LOWER tag than the
one the CLI just installed), and the range moves forward with every version
the controller applies. Build metadata (helm-controller renders the chart as
<version>+<oci digest>) is dropped; a pre-release floor is kept.
*/}}
{{- define "agent-platform.self.versionRange" -}}
{{- (include "agent-platform.self.ref" . | fromJson).range -}}
{{- end -}}

{{/*
The self-management OCIRepository's range as written or derived, and whether
gitops.prereleases widened it to admit pre-releases, as JSON {"range",
"admits"}; a range with a semverFilter of its own is left as written.
*/}}
{{- define "agent-platform.self.ref" -}}
{{- $range := .Values.gitops.self.versionRange | default (printf ">=%s <%d.0.0" (include "agent-platform.chartVersion" .) (add1 (semver .Chart.Version).Major)) -}}
{{- if and .Values.gitops.prereleases (not .Values.gitops.self.semverFilter) -}}
{{- include "agent-platform.admitPrereleases" (dict "range" $range "key" "gitops.self.versionRange") -}}
{{- else -}}
{{- dict "range" $range "admits" false | toJson -}}
{{- end -}}
{{- end -}}

{{/*
gitops.prereleases on the agent chart line agent-manager composes into every
agent's OCIRepository (agent-manager.agentChart): its semver admits
pre-releases and its semverFilter is the release tag filter, as for the
components' ranges. A block with a semverFilter of its own is left as written.
agent-manager reads agentChart.semverFilter since giantswarm/agent-manager#86.
*/}}
{{- define "agent-platform.prereleases.apply" -}}
{{- if .root.Values.gitops.prereleases -}}
{{- $chart := dig "agentChart" nil (index .values "agent-manager" | default dict) -}}
{{- if and (kindIs "map" $chart) $chart.semver (not $chart.semverFilter) -}}
{{- $widened := include "agent-platform.admitPrereleases" (dict "range" (toString $chart.semver) "key" "agent-manager.agentChart.semver") | fromJson -}}
{{- $_ := set $chart "semver" $widened.range -}}
{{- if $widened.admits -}}
{{- $_ := set $chart "semverFilter" (include "agent-platform.releaseTagFilter" .root) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The self-management OCIRepository's tag filter: gitops.self.semverFilter, else
the release tag filter where gitops.prereleases widens the self range.
*/}}
{{- define "agent-platform.self.semverFilter" -}}
{{- if .Values.gitops.self.semverFilter -}}
{{- .Values.gitops.self.semverFilter -}}
{{- else if (include "agent-platform.self.ref" . | fromJson).admits -}}
{{- include "agent-platform.releaseTagFilter" . -}}
{{- end -}}
{{- end -}}

{{/*
The tags a range widened by gitops.prereleases may select: stable releases and
release candidates (X.Y.Z, X.Y.Z-rc.N). The branch builds pushed to the same
repositories (gitsemver's dev shape X.Y.Z-r<hash>t<time>h<sha>, and the older
X.Y.Z-dev.<branch>...) carry a pre-release too, and a `-0` range alone would
select them.
*/}}
{{- define "agent-platform.releaseTagFilter" -}}
^v?[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$
{{- end -}}

{{/*
A semver range that also admits pre-release versions (gitops.prereleases), as
JSON {"range": ..., "admits": bool}. Flux (Masterminds/semver v3) evaluates
pre-releases for a range only when one of its comparators carries one, so a
comparator that carries none gets `-0`: ">=5.31.4 <6.0.0" is
">=5.31.4-0 <6.0.0-0", "0.x" is "0.x-0". Left as written: an exact version
(`1.2.3`, `=1.2.3`, `==1.2.3`), which `-0` would turn into a version that does
not exist, an exclusion (`!=1.2.3`), which `-0` would stop excluding, and a
comparator that carries a pre-release already. `admits` says the range selects
pre-releases: false for a range of exact versions and exclusions only, which
stays as written with no tag filter. Comparators are split on spaces; `||`
passes through. A range with no version at all (`*`) fails the render rather
than silently staying stable-only.
*/}}
{{- define "agent-platform.admitPrereleases" -}}
{{- $version := "^([<>=~^!]*)(v?[0-9]+(\\.([0-9]+|[xX*])){0,2})(-[0-9A-Za-z.-]+)?(,?)$" -}}
{{- $exactCore := "^v?[0-9]+\\.[0-9]+\\.[0-9]+$" -}}
{{- $out := list -}}
{{- $versions := false -}}
{{- $admits := false -}}
{{- range (splitList " " .range) -}}
{{- if regexMatch $version . -}}
{{- $versions = true -}}
{{- $op := regexReplaceAll $version . "${1}" -}}
{{- $core := regexReplaceAll $version . "${2}" -}}
{{- $pre := regexReplaceAll $version . "${5}" -}}
{{- if $pre -}}
{{- $out = append $out . -}}
{{- $admits = true -}}
{{- else if or (eq $op "!=") (and (has $op (list "" "=" "==")) (regexMatch $exactCore $core)) -}}
{{- $out = append $out . -}}
{{- else -}}
{{- $out = append $out (regexReplaceAll $version . "${1}${2}-0${6}") -}}
{{- $admits = true -}}
{{- end -}}
{{- else -}}
{{- $out = append $out . -}}
{{- end -}}
{{- end -}}
{{- if not $versions -}}
{{- fail (printf "gitops.prereleases: %s=%q has no version to admit pre-releases for; write the range with explicit bounds (>=A <B)" .key .range) -}}
{{- end -}}
{{- dict "range" (join " " $out) "admits" $admits | toJson -}}
{{- end -}}

{{/*
The version constraint the OCIRepository of components.<key> selects with, as
JSON {"range": ..., "filter": ...} — the one templates/components.yaml renders,
and the one a check reads where the widening matters (muster's platformNamespaces
floor, agent-manager's fluxNamespace floor), rather than an estimate of its own
that could differ from it: the entry's range, or — for a chart released
off this chart's tag (releasedWithChart) — this chart's exact version.
gitops.prereleases widens a range (agent-platform.admitPrereleases; never the
exact version, a dev channel's filtered one, nor a component with prereleases:
false) and filters the tags to releases and release candidates
(agent-platform.releaseTagFilter). A range whose own bound carries a pre-release
gets the same filter whatever gitops.prereleases says. Empty strings where
there is none.
Usage: include "agent-platform.componentRef" (dict "root" $root "key" "<component>") | fromJson
*/}}
{{- define "agent-platform.componentRef" -}}
{{- $root := .root -}}
{{- $key := .key -}}
{{- $g := $root.Values.gitops | default dict -}}
{{- $c := index ($root.Values.components | default dict) $key | default dict -}}
{{- $semver := toString ($c.versionRange | default "") -}}
{{- $filter := toString ($c.semverFilter | default "") -}}
{{- if $c.releasedWithChart -}}
{{- $ownVersion := include "agent-platform.chartVersion" $root -}}
{{- $selfRepo := trimSuffix "/" (($g.self | default dict).repository | default "") -}}
{{- if and $semver (not $c.semverFilter) (eq (trimSuffix "/" ($c.repository | default "")) $selfRepo) -}}
{{- fail (printf "components.%s.versionRange=%q pins a chart that is released with this chart: its version is this chart's own (%s), and a pin behind or ahead of it fails the release on every installation (giantswarm/agent-platform#431, #441, #339). Remove the pin. A development build keeps its knobs: a semverFilter selects a dev channel, another repository a chart pushed by hand" $key $semver $ownVersion) -}}
{{- end -}}
{{- if not $semver }}{{ $semver = $ownVersion }}{{ end -}}
{{- else if and $semver $g.prereleases (not $c.semverFilter) (ne (toString $c.prereleases) "false") -}}
{{- $widened := include "agent-platform.admitPrereleases" (dict "range" $semver "key" (printf "components.%s.versionRange" $key)) | fromJson -}}
{{- $semver = $widened.range -}}
{{- if $widened.admits }}{{ $filter = include "agent-platform.releaseTagFilter" $root }}{{ end -}}
{{- else if and $semver (not $filter) (regexMatch "(^|[ ,])[<>=~^]+v?[0-9]+(\\.[0-9]+){0,2}-" $semver) -}}
{{- $filter = include "agent-platform.releaseTagFilter" $root -}}
{{- end -}}
{{- dict "range" $semver "filter" $filter | toJson -}}
{{- end -}}

{{/*
This chart's own version as its releases are published: <major>.<minor>.<patch>
with a pre-release kept (a dev build is X.Y.Z-r<branch-hash>t<time>h<sha>, one
version for the two charts of a commit) and build metadata dropped
(helm-controller renders the chart as <version>+<oci digest>). The floor of
the self range above, and the exact version of every component released off
the same tag as this chart (components.<name>.releasedWithChart).
*/}}
{{- define "agent-platform.chartVersion" -}}
{{- $v := semver .Chart.Version -}}
{{- $out := printf "%d.%d.%d" $v.Major $v.Minor $v.Patch -}}
{{- with $v.Prerelease }}{{ $out = printf "%s-%s" $out . }}{{ end -}}
{{- $out -}}
{{- end -}}

{{/*
Render guard of self-management, evaluated only when it is on: the hand-back
annotation together with self-management on. The policy would admit the Helm
CLI while the bundled helm-controller holds the release — two writers on one
release, which is what the whole shape forbids (a CLI revision pending while
the controller reconciles is unlocked and upgraded with whatever the values
Secret holds). The hand-back upgrade carries gitops.self.enabled=false; a stale
annotation is removed. `lookup` is live under the Helm CLI, --dry-run=server
and helm-controller (where the guard surfaces on the self HelmRelease for the
duration of a hand-back), empty under `helm template`.
*/}}
{{- define "agent-platform.validateSelf" -}}
{{- if eq (include "agent-platform.selfEnabled" .) "true" -}}
{{- $ns := lookup "v1" "Namespace" "" .Release.Namespace -}}
{{- $ann := include "agent-platform.self.handBackAnnotation" . -}}
{{- if and $ns (eq (dig "metadata" "annotations" $ann "" $ns) "allow") -}}
{{- fail (printf "namespace %s carries the hand-back annotation %s=allow while gitops.self.enabled resolves to true: the Helm CLI and the bundled helm-controller would both write release %s. Finish the hand-back — helm upgrade … --set gitops.self.enabled=false --force-conflicts — or remove the annotation to keep the release self-managed" .Release.Namespace $ann .Release.Name) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The helm-and-shell image the hooks that need helm run (gitops.hooks.helmImage).
*/}}
{{- define "agent-platform.hooks.helmImage" -}}
{{- $i := .Values.gitops.hooks.helmImage -}}
{{- include "agent-platform.mirror.ref" (dict "ref" (printf "%s/%s:%s" $i.registry $i.repository $i.tag) "mirror" (include "agent-platform.mirror.registry" .)) -}}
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
"true" while agentPlatformOrganizations.enabled is on, else empty; the label of
the organizations' namespaces, as the connectivity chart selects them.
*/}}
{{- define "agent-platform.organizations.on" -}}
{{- if dig "enabled" false (.Values.agentPlatformOrganizations | default dict) }}true{{ end -}}
{{- end -}}

{{- define "agent-platform.orgNamespaces.label" -}}
agent-platform.giantswarm.io/organization
{{- end -}}

{{/*
The workers' network policies a keeper of an organization namespace copies
from the kagent namespace, by flavor, as a JSON list (the connectivity
chart's substrate/netpol.yaml renders them).
Usage: include "agent-platform.workerPolicyNames" (dict "flavor" $flavor) | fromJsonArray
*/}}
{{- define "agent-platform.workerPolicyNames" -}}
{{- if eq .flavor "cilium" -}}
{{- list "substrate-workers" | toJson -}}
{{- else -}}
{{- list "substrate-workers-ingress" "substrate-workers-egress" | toJson -}}
{{- end -}}
{{- end -}}

{{/*
agent-platform-operator's names, as JSON, made in this one place
(giantswarm/agent-platform#1278). This chart installs the operator and tells
it these names; it derives them onto the connectivity release too
(agentPlatformOrganizations.operator), whose policies, bindings, network
policies and objects for the operator read them there and hold no copy:
  - serviceAccountName: the operator's chart names its ServiceAccount after
    itself (.Chart.Name), the chart components.agent-platform-operator
    installs;
  - podLabels: its pods' selector label app.kubernetes.io/name, the same name;
  - snapshotSecret, with RustFS (substrate.rustfs.enabled): the Secret of
    RustFS's keys the connectivity chart renders beside the operator, its
    snapshots.credentials.existingSecret;
  - awsRoleName, with the Crossplane AWS snapshot store: the IAM role the
    connectivity chart renders for the operator beside Substrate's, the
    store's role name and -operator, named on the operator's ServiceAccount
    (IRSA). IAM takes 64 characters; a longer name fails the render rather
    than be cut, which could give it Substrate's role's name.
Usage: include "agent-platform.organizations.operator" . | fromJson
*/}}
{{- define "agent-platform.organizations.operator" -}}
{{- $name := (index .Values.components "agent-platform-operator").chart -}}
{{- $out := dict "serviceAccountName" $name "podLabels" (dict "app.kubernetes.io/name" $name) -}}
{{- if dig "rustfs" "enabled" false (.Values.substrate | default dict) -}}
{{- $_ := set $out "snapshotSecret" "substrate-rustfs-operator" -}}
{{- end -}}
{{- if eq (include "agent-platform.substrateStore.crossplane" .) "aws" -}}
{{- $role := printf "%s-operator" (include "agent-platform.substrateStore.awsRoleName" .) -}}
{{- if gt (len $role) 64 -}}
{{- fail (printf "agentPlatformOrganizations: the operator's IAM role %s is longer than 64 characters: set a shorter kagent.harness.snapshotStore.crossplane.aws.roleName (at most 55)" $role) -}}
{{- end -}}
{{- $_ := set $out "awsRoleName" $role -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
agent-platform-operator's ServiceAccount, as JSON {name, namespace}: the name
of agent-platform.organizations.operator, in the connectivity release's
namespace, where the component installs (agent-platform.validateOrganizations
refuses another) and where the connectivity chart names it with the name this
chart derives (agent-platform.organizations.operatorServiceAccount there).
*/}}
{{- define "agent-platform.organizations.operatorServiceAccount" -}}
{{- $connNs := dig "agent-platform-connectivity" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- dict "name" (include "agent-platform.organizations.operator" . | fromJson).serviceAccountName "namespace" $connNs | toJson -}}
{{- end -}}

{{/*
Fail the render for an organizations setup that cannot work
(agentPlatformOrganizations.enabled, giantswarm/giantswarm#38891):
  - an explicit components.agent-platform-operator.enabled that disagrees
    with the switch, or a targetNamespace other than the connectivity
    release's (the policies there name the operator's ServiceAccount in it);
  - an own agentPlatformOrganizations.operator,
    agentPlatformOrganizations.approvalReader,
    agentPlatformOrganizations.musterSecretReader,
    agentPlatformOrganizations.kustomizationReader, credentialApi.managers,
    credentialApi.serviceAccount.name, credentialApi.managerPort or
    agentPlatformOrganizations.platformPublicAdmins value: the chart derives
    them, and the connectivity chart's admission policies admit and its
    bindings grant what they name;
  - the switch on without kagent or Agent Substrate: the operator copies the
    curated kagent objects and the WorkerPool;
    without kagent.fluxServiceAccountName, without the llm listener's routing
    of ModelConfigs (llmRouting.enabled, llmRouting.modelConfigPolicy.enabled),
    and without the installation's API hostnames (global.domain or
    agentPlatformOrganizations.apiHostnames);
  - components.substrate.targetNamespace other than ate-system: the
    connectivity chart's Substrate policies, the operator's way to the bundled
    snapshot store among them, name ate-system
    (agent-platform.substrate.namespace there).
*/}}
{{- define "agent-platform.validateOrganizations" -}}
{{- $on := include "agent-platform.organizations.on" . -}}
{{- $c := index .Values.components "agent-platform-operator" | default dict -}}
{{- if and (hasKey $c "enabled") (not (kindIs "invalid" $c.enabled)) (ne (toString $c.enabled) (toString (eq $on "true"))) -}}
{{- fail (printf "components.agent-platform-operator.enabled is %v but agentPlatformOrganizations.enabled is %v: the operator follows the one switch — set agentPlatformOrganizations.enabled and leave components.agent-platform-operator.enabled unset" $c.enabled (eq $on "true")) -}}
{{- end -}}
{{- range $k, $v := dig "operator" dict (.Values.agentPlatformOrganizations | default dict) | default dict -}}
{{- if $v -}}
{{- fail (printf "agentPlatformOrganizations.operator.%s is set: the chart derives agent-platform-operator's names (agent-platform.organizations.operator) — leave agentPlatformOrganizations.operator unset" $k) -}}
{{- end -}}
{{- end -}}
{{- $ownReader := dig "approvalReader" dict (.Values.agentPlatformOrganizations | default dict) | default dict -}}
{{- if or $ownReader.clusterRole (dig "serviceAccount" "namespace" "" $ownReader) (dig "serviceAccount" "name" "" $ownReader) -}}
{{- fail "agentPlatformOrganizations.approvalReader is set: the chart derives agent-manager's entry of the operator's additionalRoleBindings (agent-platform.operator.approvalReader), and the connectivity chart's admission policies admit the pair it names in every organization namespace — leave agentPlatformOrganizations.approvalReader unset" -}}
{{- end -}}
{{- if dig "managers" list (.Values.credentialApi | default dict) -}}
{{- fail "credentialApi.managers is set: the chart derives the managers the operator binds to credential-api:manager (agent-platform.operator.credentialApiManagers), and the connectivity chart's admission policies admit the ServiceAccounts it names in every organization namespace; leave credentialApi.managers unset" -}}
{{- end -}}
{{- if dig "serviceAccount" "name" "" (.Values.credentialApi | default dict) -}}
{{- fail "credentialApi.serviceAccount.name is set: the chart derives credential-api's ServiceAccount from credential-api.serviceAccount.name (agent-platform.credentialApi.serviceAccount) and binds it to credential-api:writer beside the managers; set credential-api.serviceAccount.name and leave credentialApi.serviceAccount unset" -}}
{{- end -}}
{{- if ne (dig "managerPort" 8080 (.Values.credentialApi | default dict) | int) 8080 -}}
{{- fail "credentialApi.managerPort is set: the chart derives the port of credential-api's manager API from the floor of components.credential-api.versionRange (agent-platform.credentialApi.managerPort); leave credentialApi.managerPort unset" -}}
{{- end -}}
{{- $ownMusterReader := dig "musterSecretReader" dict (.Values.agentPlatformOrganizations | default dict) | default dict -}}
{{- if or $ownMusterReader.clusterRole (dig "serviceAccount" "namespace" "" $ownMusterReader) (dig "serviceAccount" "name" "" $ownMusterReader) -}}
{{- fail "agentPlatformOrganizations.musterSecretReader is set: the chart derives muster's Secret reader entry of the operator's additionalRoleBindings (agent-platform.operator.musterSecretReader), and the connectivity chart's admission policies admit the pair it names in every organization namespace; leave agentPlatformOrganizations.musterSecretReader unset" -}}
{{- end -}}
{{- $ownKustomizationReader := dig "kustomizationReader" "serviceAccount" dict (.Values.agentPlatformOrganizations | default dict) | default dict -}}
{{- if or $ownKustomizationReader.namespace $ownKustomizationReader.name -}}
{{- fail "agentPlatformOrganizations.kustomizationReader is set: the chart derives agent-manager's ServiceAccount (agent-platform.agentManager.kustomizationReader), which the connectivity chart binds in agentPlatformOrganizations.fluxNamespace to read Kustomizations — leave agentPlatformOrganizations.kustomizationReader unset" -}}
{{- end -}}
{{- if dig "platformPublicAdmins" list (.Values.agentPlatformOrganizations | default dict) -}}
{{- fail "agentPlatformOrganizations.platformPublicAdmins is set: the chart derives the admins of the platform public namespace public-agents from muster's mcpserver-editor subjects (muster.rbac.mcpServerEditor.subjects and tenants.platformTeam, agent-platform.organizations.platformPublicAdmins), which the connectivity chart binds to agent-platform:admin there; set those and leave agentPlatformOrganizations.platformPublicAdmins unset" -}}
{{- end -}}
{{- if $on -}}
{{- $op := include "agent-platform.organizations.operatorServiceAccount" . | fromJson -}}
{{- with $c.targetNamespace -}}
{{- if ne . $op.namespace -}}
{{- fail (printf "components.agent-platform-operator.targetNamespace (%s) differs from the connectivity release's namespace (%s): the admission policies and bindings there name the operator's ServiceAccount in that namespace — leave it unset" . $op.namespace) -}}
{{- end -}}
{{- end -}}
{{- if not (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- fail "agentPlatformOrganizations.enabled needs kagent (components.kagent.enabled): agent-platform-operator copies the curated kagent objects into every organization namespace" -}}
{{- end -}}
{{- if not (include "agent-platform.componentEnabled" (dict "root" . "name" "substrate")) -}}
{{- fail "agentPlatformOrganizations.enabled needs Agent Substrate (components.substrate): an organization's agents run on its copy of the platform WorkerPool" -}}
{{- end -}}
{{- /* The namespace the substrate HelmRelease installs into, as
components.yaml derives it: the kagent namespace with inKagentNamespace,
else targetNamespace, else the platform's. */ -}}
{{- $sc := index .Values.components "substrate" | default dict -}}
{{- $ateNs := toString ($sc.targetNamespace | default (include "agent-platform.targetNamespace" .)) -}}
{{- if $sc.inKagentNamespace -}}{{- $ateNs = include "agent-platform.kagent.namespace" . -}}{{- end -}}
{{- if ne $ateNs "ate-system" -}}
{{- fail (printf "components.substrate.targetNamespace: Agent Substrate installs into %s, not ate-system: with agentPlatformOrganizations.enabled the connectivity chart's policies for Substrate and its snapshot store name ate-system — set components.substrate.targetNamespace to ate-system and leave components.substrate.inKagentNamespace unset" $ateNs) -}}
{{- end -}}
{{- if not (include "agent-platform.kagent.fluxServiceAccountName" .) -}}
{{- fail "agentPlatformOrganizations.enabled needs kagent.fluxServiceAccountName: it is the operator's helmReleaseServiceAccount, the ServiceAccount an organization's HelmReleases run as" -}}
{{- end -}}
{{- if not (and (dig "enabled" false (.Values.llmRouting | default dict)) (dig "modelConfigPolicy" "enabled" true (.Values.llmRouting | default dict))) -}}
{{- fail "agentPlatformOrganizations.enabled needs llmRouting.enabled and llmRouting.modelConfigPolicy.enabled: an organization's ModelConfigs go through the llm listener, whose MutatingAdmissionPolicy fills in the base URL (an API server that serves admissionregistration.k8s.io/v1 MutatingAdmissionPolicy)" -}}
{{- end -}}
{{- if not (or .Values.global.domain (dig "apiHostnames" list (.Values.agentPlatformOrganizations | default dict))) -}}
{{- fail "agentPlatformOrganizations.enabled needs the installation's Kubernetes API hostnames: set global.domain (api.<global.domain> is derived) or agentPlatformOrganizations.apiHostnames; an organization's EgressPolicy may not name them" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The values the meta chart derives onto the agent-platform-operator release
(the agent-platform-operator block's comment lists them), as JSON. An own
value of one of these keys that differs fails the render, naming it.
*/}}
{{- define "agent-platform.operator.derived" -}}
{{- $kagent := .Values.kagent | default dict -}}
{{- $derived := dict "platformNamespace" (include "agent-platform.kagent.namespace" .) -}}
{{- $np := dict "flavor" "" "names" list -}}
{{- if .Values.networkPolicy.enabled -}}
{{- $flavor := include "agent-platform.shape.networkPolicyFlavor" . -}}
{{- $np = dict "flavor" $flavor "names" (include "agent-platform.workerPolicyNames" (dict "flavor" $flavor) | fromJsonArray) -}}
{{- end -}}
{{- $_ := set $derived "networkPolicy" $np -}}
{{- $_ := set $derived "helmReleaseServiceAccount" (include "agent-platform.kagent.fluxServiceAccountName" .) -}}
{{- /* The agent chart line, as agent-manager composes it (gitops.prereleases
widens it the same way). */ -}}
{{- $am := deepCopy (index .Values "agent-manager" | default dict) -}}
{{- include "agent-platform.prereleases.apply" (dict "root" . "values" (dict "agent-manager" $am)) -}}
{{- $chart := dig "agentChart" dict $am | default dict -}}
{{- $agentChart := dict "ociUrl" ($chart.ociUrl | default "oci://gsoci.azurecr.io/charts/giantswarm/agent") "semver" (toString ($chart.semver | default "2.x")) -}}
{{- with $chart.semverFilter }}{{- $_ := set $agentChart "semverFilter" . -}}{{- end -}}
{{- $_ := set $derived "agentChart" $agentChart -}}
{{- /* Substrate 2.x serves WorkerPool only at ate.dev/v1. */ -}}
{{- $_ := set $derived "curated" (dict "enabled" true "workerPool" (dig "substrateWorkerPool" "name" "" $kagent) "workerPoolApiVersion" "ate.dev/v1") -}}
{{- /* The organizations' snapshots sit beside the platform Harness's, in the
same bucket (or the container behind the s3proxy façade): s3://<bucket>/<uid>. */ -}}
{{- $location := include "agent-platform.kagent.snapshotLocation" . -}}
{{- $bucket := regexReplaceAll "/.*$" (trimPrefix "s3://" $location) "" -}}
{{- if not $bucket -}}
{{- fail "agentPlatformOrganizations.enabled needs the Harness snapshot location (kagent.harness.snapshotLocation, or kagent.harness.snapshotStore): an organization's Harness copies keep their snapshots under s3://<bucket>/<organization UID> in its bucket" -}}
{{- end -}}
{{- $snapshots := include "agent-platform.operator.snapshots" . | fromJson -}}
{{- $_ := set $snapshots "bucket" $bucket -}}
{{- $aws := eq (include "agent-platform.substrateStore.crossplane" .) "aws" -}}
{{- if $aws -}}
{{- $xp := (include "agent-platform.substrateStore.block" . | fromJson).crossplane -}}
{{- with $xp.region }}{{- $_ := set $snapshots "region" . -}}{{- end -}}
{{- /* The role the connectivity chart renders beside Substrate's
(organization-erasure/crossplane-aws.yaml), named by
agent-platform.organizations.operator, in the store's account. */ -}}
{{- $role := (include "agent-platform.organizations.operator" . | fromJson).awsRoleName -}}
{{- $_ := set $derived "serviceAccount" (dict "annotations" (dict "eks.amazonaws.com/role-arn" (include "agent-platform.substrateStore.awsRoleArnOf" (dict "root" . "role" $role)))) -}}
{{- end -}}
{{- $_ := set $derived "snapshots" $snapshots -}}
{{- $op := include "agent-platform.organizations.operatorServiceAccount" . | fromJson -}}
{{- $_ := set $derived "erasure" (dict "fluxNamespace" (dig "fluxNamespace" "" (.Values.agentPlatformOrganizations | default dict))) -}}
{{- $_ := set $derived "kagent" (dict "target" (include "agent-platform.kagent.controllerAddress" .) "audience" (include "agent-platform.kagent.tokenAudience" .)) -}}
{{- with include "agent-platform.operator.additionalRoleBindings" . | fromJsonArray -}}
{{- $_ := set $derived "additionalRoleBindings" . -}}
{{- end -}}
{{- $own := index .Values "agent-platform-operator" | default dict -}}
{{- /* The installation's "everyone", forwarded only when it names a subject
(empty is the operator's default: no flag, no binding). An own value is
held to the derived list, an empty one included. */ -}}
{{- $everyone := include "agent-platform.operator.everyone" . | fromJson -}}
{{- if $everyone.everyone -}}
{{- $_ := set $derived "publicNamespace" (dict "everyone" $everyone.everyone) -}}
{{- else if hasKey $everyone "everyone" -}}
{{- include "agent-platform.operator.checkOwn" (dict "own" $own "derived" (dict "publicNamespace" (dict "everyone" list)) "path" "agent-platform-operator") -}}
{{- end -}}
{{- /* The platform public namespace, from the operator floor that takes it
(agent-platform.operator.platformPublicNamespace). */ -}}
{{- with (include "agent-platform.operator.platformPublicNamespace" . | fromJson).platformPublicNamespace -}}
{{- $_ := set $derived "platformPublicNamespace" . -}}
{{- end -}}
{{- /* Commit mode follows the Flux values the organizations' admission policy
holds the operator's Kustomizations to: the source, the path under
fluxPathPrefix and the SOPS key Secret, so the operator writes exactly what
the policy admits. Its interval and installationKustomization (the
installation's own Kustomization that applies the organizations) are the
operator block's own. Without fluxNamespace there is no commit mode. */ -}}
{{- $orgs := .Values.agentPlatformOrganizations | default dict -}}
{{- if $orgs.fluxNamespace -}}
{{- $source := $orgs.fluxSource | default dict -}}
{{- if not $source.name -}}
{{- fail "agentPlatformOrganizations.fluxSource.name is required with fluxNamespace: an organization's Kustomization applies its path from the installation's Flux source" -}}
{{- end -}}
{{- $_ := set $derived "commitMode" (dict
      "sourceRef" (dict "kind" ($source.kind | default "GitRepository") "name" $source.name)
      "path" (printf "%s{name}" ($orgs.fluxPathPrefix | default ""))
      "decryptionSecret" ($orgs.fluxDecryptionSecret | default "")) -}}
{{- else if dig "commitMode" "sourceRef" "name" "" $own -}}
{{- fail "agent-platform-operator.commitMode.sourceRef.name is set but agentPlatformOrganizations.fluxNamespace is not: commit mode needs the installation's Flux namespace, where the operator keeps the organizations' Kustomizations; set agentPlatformOrganizations.fluxNamespace and fluxSource, and leave agent-platform-operator.commitMode.sourceRef unset" -}}
{{- end -}}
{{- include "agent-platform.operator.checkOwn" (dict "own" $own "derived" $derived "path" "agent-platform-operator") -}}
{{- $derived | toJson -}}
{{- end -}}

{{/*
Fail when an own value under `own` differs from the derived value at the same
path (a leaf of `derived`; maps are walked, lists compared whole).
Usage: include "agent-platform.operator.checkOwn" (dict "own" $own "derived" $derived "path" "agent-platform-operator")
*/}}
{{- define "agent-platform.operator.checkOwn" -}}
{{- $own := .own -}}
{{- range $k, $v := .derived -}}
{{- $path := printf "%s.%s" $.path $k -}}
{{- if hasKey $own $k -}}
{{- $mine := index $own $k -}}
{{- if and (kindIs "map" $v) (kindIs "map" $mine) -}}
{{- include "agent-platform.operator.checkOwn" (dict "own" $mine "derived" $v "path" $path) -}}
{{- else if and (not (kindIs "invalid" $mine)) (ne (toJson $mine) (toJson $v)) -}}
{{- fail (printf "%s (%s) differs from what the chart derives (%s): agentPlatformOrganizations.enabled wires the operator to the platform — leave %s unset" $path (toJson $mine) (toJson $v) $path) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
=== The mirror (gitops.mirror, giantswarm/agent-platform#1259) ===

An air-gapped installation pulls every chart and image from one registry of its
own. gitops.mirror.registry names its host (host or host:port, no scheme, no
path); every source this chart renders on gsoci.azurecr.io moves there, the
path, tag and digest kept: the component and self-management OCIRepositories,
every string of the values forwarded to a component release (registries,
repositories, image references, oci:// chart URLs), the hook images. Empty
renders every source as written.
*/}}
{{- define "agent-platform.mirror.source" -}}gsoci.azurecr.io{{- end -}}

{{/*
The mirror host, validated; empty when unset.
Usage: include "agent-platform.mirror.registry" $root
*/}}
{{- define "agent-platform.mirror.registry" -}}
{{- $registry := toString (dig "mirror" "registry" "" .Values.gitops) -}}
{{- if and $registry (not (regexMatch "^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$" $registry)) -}}
{{- fail (printf "gitops.mirror.registry %q must be a registry host — host or host:port, no scheme, no path; it replaces gsoci.azurecr.io in every chart and image source, the path stays" $registry) -}}
{{- end -}}
{{- $registry -}}
{{- end -}}

{{/*
A source reference on the mirror: the source host, alone or followed by a path,
with or without oci://, is replaced by the mirror host; any other string is
returned as written.
Usage: include "agent-platform.mirror.ref" (dict "ref" $s "mirror" $registry)
*/}}
{{- define "agent-platform.mirror.ref" -}}
{{- $ref := toString .ref -}}
{{- $source := include "agent-platform.mirror.source" . -}}
{{- $scheme := "" -}}
{{- if hasPrefix "oci://" $ref -}}{{- $scheme = "oci://" -}}{{- $ref = trimPrefix "oci://" $ref -}}{{- end -}}
{{- if and .mirror (or (eq $ref $source) (hasPrefix (printf "%s/" $source) $ref)) -}}
{{- printf "%s%s%s" $scheme .mirror (trimPrefix $source $ref) -}}
{{- else -}}
{{- printf "%s%s" $scheme $ref -}}
{{- end -}}
{{- end -}}

{{/*
Move every source reference of a values tree onto the mirror, in place: maps
and lists are walked, each string is passed through agent-platform.mirror.ref.
Numbers and booleans stay untouched (no JSON round trip). Keys that name DNS
names rather than sources (Cilium FQDN selectors: fqdns, matchName,
matchPattern) are left as written: a host:port is no FQDN. A list nested
directly in a list is kept as written too; no values carry one.
Usage: include "agent-platform.mirror.values" (dict "values" $vals "mirror" $registry)
*/}}
{{- define "agent-platform.mirror.values" -}}
{{- $mirror := .mirror -}}
{{- $v := .values -}}
{{- range $k, $x := $v -}}
{{- if has $k (list "fqdns" "matchName" "matchPattern") -}}
{{- else if kindIs "string" $x -}}
{{- $_ := set $v $k (include "agent-platform.mirror.ref" (dict "ref" $x "mirror" $mirror)) -}}
{{- else if kindIs "map" $x -}}
{{- include "agent-platform.mirror.values" (dict "values" $x "mirror" $mirror) -}}
{{- else if kindIs "slice" $x -}}
{{- $list := list -}}
{{- range $x -}}
{{- if kindIs "string" . -}}
{{- $list = append $list (include "agent-platform.mirror.ref" (dict "ref" . "mirror" $mirror)) -}}
{{- else -}}
{{- if kindIs "map" . -}}{{- include "agent-platform.mirror.values" (dict "values" . "mirror" $mirror) -}}{{- end -}}
{{- $list = append $list . -}}
{{- end -}}
{{- end -}}
{{- $_ := set $v $k $list -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The mirror's credentials and CA on an OCIRepository spec: secretRef and
certSecretRef from gitops.mirror, each only when set (indent 2 under spec).
Usage: include "agent-platform.mirror.sourceAuth" $root
*/}}
{{- define "agent-platform.mirror.sourceAuth" -}}
{{- $m := .Values.gitops.mirror | default dict -}}
{{- with $m.secretRef }}
secretRef:
  name: {{ . }}
{{- end }}
{{- with $m.certSecretRef }}
certSecretRef:
  name: {{ . }}
{{- end }}
{{- end -}}

{{/* The operator uses the same endpoint and credential references as the snapshot store. */}}
{{- define "agent-platform.operator.snapshots" -}}
{{- $snapshots := dict -}}
{{- $substrate := .Values.substrate | default dict -}}
{{- $namespace := dig "substrate" "targetNamespace" "ate-system" .Values.components -}}
{{- if include "agent-platform.substrateStore.s3proxy" . -}}
{{- $_ := set $snapshots "endpoint" (include "agent-platform.substrateStore.s3proxyUrl" .) -}}
{{- $_ := set $snapshots "usePathStyle" true -}}
{{- $_ := set $snapshots "region" "us-east-1" -}}
{{- $_ := set $snapshots "credentials" (dict "existingSecret" (include "agent-platform.substrateStore.s3proxyName" .)) -}}
{{- else if dig "rustfs" "enabled" false $substrate -}}
{{- $_ := set $snapshots "endpoint" (printf "http://rustfs.%s.svc:9000" $namespace) -}}
{{- $_ := set $snapshots "usePathStyle" true -}}
{{- $_ := set $snapshots "region" "us-east-1" -}}
{{- $_ := set $snapshots "credentials" (dict "existingSecret" (include "agent-platform.organizations.operator" . | fromJson).snapshotSecret) -}}
{{- else -}}
{{- range dig "objectStorePlugin" "extraEnv" list $substrate -}}
{{- if eq .name "AWS_ENDPOINT_URL" -}}
{{- $_ := set $snapshots "endpoint" (required "substrate.objectStorePlugin.extraEnv AWS_ENDPOINT_URL needs a value" .value) -}}
{{- else if eq .name "AWS_S3_USE_PATH_STYLE" -}}
{{- $_ := set $snapshots "usePathStyle" (eq .value "true") -}}
{{- else if eq .name "AWS_REGION" -}}
{{- $_ := set $snapshots "region" .value -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $snapshots | toJson -}}
{{- end -}}

{{/*
agent-platform.driftDetection renders a component HelmRelease's
spec.driftDetection from components.<name>.driftDetection (passed through)
plus the ignore rules its pod-certificate workloads need
(giantswarm/agent-platform#879). helm-controller before v1.4 (Flux 2.6, whose
API types predate Kubernetes 1.35) decodes a Deployment through types without
the projected volume source podCertificate: with drift detection on, its
correction re-applies the pod template with that source emptied ({}), the next
ReplicaSet's pods start without their Substrate identity and crash-loop. The
rules leave /spec/template/spec/volumes of those workloads to Helm's own
upgrades, which apply the chart's manifest as it is; every other field of them
and every other object stays corrected. While drift detection is on (mode
enabled or warn) the rules are appended to the entry's own ignore list, so an
installation that sets one keeps them; mode disabled or no driftDetection key
renders the entry unchanged.

The table names the releases whose charts project podCertificate volumes:
kagent's controller (its Substrate pod identity, service DNS and Postgres
client certificates; its fullname follows the forwarded naming values) and
every Substrate workload (ate-api-server, ate-controller, atenet, atelet, the
bundled Postgres, the credential provider; Substrate carries no drift
detection by default, the rules hold for the day it is turned on). A release
whose chart starts projecting podCertificate gets its row here.
*/}}
{{- define "agent-platform.driftDetection" -}}
{{- $volumes := list "/spec/template/spec/volumes" -}}
{{- $kagent := .root.Values.kagent | default dict -}}
{{- $fullname := "kagent" -}}
{{- with $kagent.nameOverride }}{{ $fullname = printf "kagent-%s" . }}{{ end -}}
{{- $fullname = $kagent.fullnameOverride | default $fullname | trunc 63 | trimSuffix "-" -}}
{{- $carriers := dict
  "kagent" (list (dict "kind" "Deployment" "name" (printf "%s-controller" $fullname)))
  "substrate" (list (dict "kind" "Deployment") (dict "kind" "StatefulSet") (dict "kind" "DaemonSet"))
-}}
{{- $dd := deepCopy .spec -}}
{{- $targets := get $carriers .name | default list -}}
{{- if and $targets (ne (toString (get $dd "mode")) "disabled") -}}
{{- $ignore := get $dd "ignore" | default list -}}
{{- $present := list -}}
{{- range $ignore }}{{ $present = append $present (toJson .) }}{{ end -}}
{{- range $targets -}}
{{- $rule := dict "paths" $volumes "target" . -}}
{{- if not (has (toJson $rule) $present) -}}
{{- $ignore = append $ignore $rule -}}
{{- end -}}
{{- end -}}
{{- $_ := set $dd "ignore" $ignore -}}
{{- end -}}
{{- toYaml $dd -}}
{{- end -}}

{{/*
The init container that turns an existing snapshot into Valkey's append-only
file, derived into valkey.extraInitContainers while valkey.valkeyConfig enables
appendonly. Valkey started with appendonly on and no append-only file loads an
empty dataset and ignores dump.rdb, so enabling it, or restoring a snapshot
backup onto a volume without the file, would empty the store. The container
acts only when the config enables appendonly, dump.rdb is present and
appendonlydir is not: it loads the snapshot into a server reachable only on a
socket on the volume, enables appendonly at runtime, waits for the rewrite to
succeed and moves the finished directory into place, leaving dump.rdb
unchanged. It runs the server's own image (valkey.image, whose tag must be set)
with the server's resources, since it holds the whole dataset in memory.
Emits JSON, {"container": …} or {}.
*/}}
{{- define "agent-platform.valkey.appendOnlyConversion" -}}
{{- $v := dig "valkey" dict (.Values.valkey | default dict) -}}
{{- $enabled := regexMatch "(?m)^[[:space:]]*appendonly[[:space:]]+yes[[:space:]]*$" (toString (dig "valkeyConfig" "" $v)) -}}
{{- if not $enabled -}}{}
{{- else -}}
{{- $image := dig "image" dict $v -}}
{{- if not $image.tag -}}
{{- fail "valkey.valkey.valkeyConfig enables appendonly but valkey.valkey.image.tag is unset: the append-only conversion must run the server's own image, so pin the tag" -}}
{{- end -}}
{{- $container := dict
  "name" "append-only-conversion"
  "image" (printf "%s/%s:%s" $image.registry $image.repository $image.tag)
  "command" (list "sh" "-c" (include "agent-platform.valkey.appendOnlyConversionScript" .))
  "volumeMounts" (list (dict "name" "valkey-data" "mountPath" "/data")) -}}
{{- with $v.securityContext -}}{{- $_ := set $container "securityContext" . -}}{{- end -}}
{{- with $v.resources -}}{{- $_ := set $container "resources" . -}}{{- end -}}
{{- dict "container" $container | toJson -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.valkey.appendOnlyConversionScript" -}}
set -eu
grep -Eq '^[[:space:]]*appendonly[[:space:]]+yes[[:space:]]*$' /data/conf/valkey.conf || exit 0
[ -e /data/appendonlydir ] && exit 0
[ -s /data/dump.rdb ] || exit 0
stage=/data/.append-only-conversion
rm -rf "$stage"
mkdir "$stage"
ln /data/dump.rdb "$stage/dump.rdb"
socket="$stage/valkey.sock"
valkey-server --dir "$stage" --dbfilename dump.rdb --appendonly no --save "" --port 0 --unixsocket "$socket" --unixsocketperm 700 &
server=$!
cli() { valkey-cli -s "$socket" "$@"; }
persistence() { cli INFO persistence | tr -d '\r'; }
tries=0
until cli PING 2>/dev/null | grep -q PONG; do
  tries=$((tries + 1)); [ "$tries" -lt 600 ] || { echo "snapshot did not load" >&2; exit 1; }
  kill -0 "$server" || { echo "server exited while loading the snapshot" >&2; exit 1; }
  sleep 1
done
keys=$(cli DBSIZE)
cli CONFIG SET appendonly yes >/dev/null
tries=0
until persistence | grep -qx 'aof_rewrite_in_progress:0' && persistence | grep -qx 'aof_rewrite_scheduled:0' && persistence | grep -qx 'aof_last_bgrewrite_status:ok' && [ -f "$stage/appendonlydir/appendonly.aof.manifest" ]; do
  tries=$((tries + 1)); [ "$tries" -lt 600 ] || { echo "append-only rewrite did not complete" >&2; exit 1; }
  persistence | grep -qx 'aof_last_bgrewrite_status:err' && { echo "append-only rewrite failed" >&2; exit 1; }
  sleep 1
done
cli SHUTDOWN NOSAVE >/dev/null 2>&1 || true
wait "$server" || true
mv "$stage/appendonlydir" /data/appendonlydir
rm -rf "$stage"
echo "converted dump.rdb ($keys keys) into /data/appendonlydir"
{{- end -}}

{{- define "agent-platform.workspaceManager.valkey" -}}
{{- $wm := index .Values "workspace-manager" | default dict -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "workspace-manager")) (or (dig "github" "oauth" "client" "providerName" "" $wm) (dig "githubOAuth" "provider" "" $wm)) -}}
{{- if not (and (dig "oauth" "enabled" false $wm) (dig "oauth" "authorizationServer" "enabled" true $wm) (dig "oauth" "authorizationServer" "openIDProvider" dict $wm)) -}}
{{- fail "workspace-manager.githubOAuth needs OAuth authorizationServer with openIDProvider" -}}
{{- end -}}
{{- $store := include "agent-platform.valkeyACLUser" (dict "root" . "name" "workspace-manager") | fromJson -}}
{{- if not $store -}}
{{- fail "workspace-manager.githubOAuth needs an enabled platform Valkey and valkey.valkey.auth.aclUsers.workspace-manager" -}}
{{- end -}}
{{- if not (dig "oauth" "encryptionKey" "secretKeyRef" "name" "" $wm) -}}
{{- fail "workspace-manager.githubOAuth needs oauth.encryptionKey.secretKeyRef.name" -}}
{{- end -}}
{{- if not (dig "oauth" "resourceServer" "trustedIssuers" list $wm) -}}
{{- fail "workspace-manager.githubOAuth needs oauth.resourceServer.trustedIssuers for forwarded Dex callers" -}}
{{- end -}}
{{- $issuer := include "agent-platform.workspaceManager.baseURL" . | urlParse -}}
{{- if not (and (eq $issuer.scheme "https") $issuer.host (empty $issuer.path)) -}}
{{- fail "workspace-manager.githubOAuth needs an HTTPS issuer without a path" -}}
{{- end -}}
{{- toJson $store -}}
{{- else -}}{}{{- end -}}
{{- end -}}
