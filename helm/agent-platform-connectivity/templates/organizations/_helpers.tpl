{{/* vim: set filetype=mustache: */}}
{{/*
Helpers of the Agent Platform organizations' role and admission policies
(templates/organizations/, giantswarm/agent-platform#1267). An organization
is an `Organization` (security.giantswarm.io/v1alpha1, cluster-scoped) with
spec.capabilities.agentPlatform.enabled (giantswarm/giantswarm#39492). The
names are the agent-platform-operator's (giantswarm/agent-platform-operator,
internal/controller): the labels it puts on the organization namespace
agents-<name>, the label of what it writes there, and its finalizer.
*/}}

{{/*
"true" when the organizations' role and policies render
(agentPlatformOrganizations.enabled), else empty. They need kagent: the
organizations-admin role binds kagent's user and editor roles, and the
HelmRelease lock names kagent.fluxServiceAccountName.
*/}}
{{- define "agent-platform.organizations.enabled" -}}
{{- if dig "enabled" false (.Values.agentPlatformOrganizations | default dict) -}}
{{- if not (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- fail "agentPlatformOrganizations.enabled needs kagent (components.kagent.enabled): the organizations-admin role binds agent-platform:user and editor, which render with kagent" -}}
{{- end -}}
true
{{- end -}}
{{- end -}}

{{/* The label that marks an organization namespace: the Organization's name. */}}
{{- define "agent-platform.organizations.label" -}}
agent-platform.giantswarm.io/organization
{{- end -}}

{{/* The two labels of an organization namespace, as a JSON list: the Organization's name and UID. */}}
{{- define "agent-platform.organizations.labels" -}}
{{- list "agent-platform.giantswarm.io/organization" "agent-platform.giantswarm.io/organization-uid" | toJson -}}
{{- end -}}

{{/*
The label of an organization's public namespace, public-agents-<name>
(giantswarm/giantswarm#39641): `public` there, absent on its private
namespace agents-<name>. A namespace is public only with this label set to
`public`, and only the operator sets, changes or removes it.
*/}}
{{- define "agent-platform.organizations.spaceLabel" -}}
agent-platform.giantswarm.io/space
{{- end -}}

{{/*
The installation's "everyone" (tenants.platform.users, the subjects of
agent-platform:platform-user in the kagent namespace) as RBAC identities, each
once, in JSON, which is also a CEL list literal: "Group/<name>",
"User/<name>", and a ServiceAccount as its User
"User/system:serviceaccount:<namespace>:<name>" (no namespace: the kagent
namespace, where the platform tenant binds it). RBAC ignores the namespace of
a Group or User subject. The operator binds exactly these subjects to
agent-platform:platform-user in every public namespace, by the RoleBinding
agent-platform:everyone; agent-platform-organization-rolebinding-subjects
compares a binding's subjects with them the same way.
*/}}
{{- define "agent-platform.organizations.everyone" -}}
{{- $kagentNs := dig "namespaceOverride" "" (.Values.kagent | default dict) | default .Release.Namespace -}}
{{- $keys := list -}}
{{- range (dig "platform" "users" list (.Values.tenants | default dict) | default list) -}}
{{- $key := printf "%s/%s" .kind .name -}}
{{- if eq .kind "ServiceAccount" -}}
{{- $key = printf "User/system:serviceaccount:%s:%s" (.namespace | default $kagentNs) .name -}}
{{- end -}}
{{- if not (has $key $keys) }}{{ $keys = append $keys $key }}{{ end -}}
{{- end -}}
{{- $keys | toJson -}}
{{- end -}}

{{/*
The finalizer agent-platform-operator puts on an Organization with the Agent
Platform enabled, which holds its deletion until the operator erased the
organization's Agent Platform: the one change it makes to an Organization
besides its status.
*/}}
{{- define "agent-platform.organizations.finalizer" -}}
agent-platform.giantswarm.io/erasure
{{- end -}}

{{/*
The label of the objects the operator keeps for one organization outside its
namespace (the Kustomization and Flux ServiceAccount in fluxNamespace): the
organization's UID, the label it finds the namespace by.
*/}}
{{- define "agent-platform.organizations.uidLabel" -}}
agent-platform.giantswarm.io/organization-uid
{{- end -}}

{{/* The label of what the operator writes in an organization namespace (its copies and mirrors). */}}
{{- define "agent-platform.organizations.objectLabel" -}}
agent-platform.giantswarm.io/organization-object
{{- end -}}

{{/* The label of a curated source in the kagent namespace, which agent-platform-operator copies into every organization namespace. */}}
{{- define "agent-platform.organizations.curatedLabel" -}}
agent-platform.giantswarm.io/curated
{{- end -}}

{{/* The annotation that names the object a copy was made from. */}}
{{- define "agent-platform.organizations.copiedFromAnnotation" -}}
agent-platform.giantswarm.io/copied-from
{{- end -}}

{{/*
agent-platform-operator's names, as JSON: agentPlatformOrganizations.operator,
which the meta chart derives onto this release while the organizations are on
(agent-platform.organizations.operator there, giantswarm/agent-platform#1278).
The meta chart installs the operator and tells it the same names, so this
chart holds no copy of them. Fails the render while the name is missing.
*/}}
{{- define "agent-platform.organizations.operator" -}}
{{- $op := dig "operator" dict (.Values.agentPlatformOrganizations | default dict) | default dict -}}
{{- $_ := required "agentPlatformOrganizations.operator.serviceAccountName is required with agentPlatformOrganizations.enabled: the meta chart derives it (agent-platform.organizations.operator), the name of agent-platform-operator's ServiceAccount" $op.serviceAccountName -}}
{{- if not $op.podLabels -}}
{{- fail "agentPlatformOrganizations.operator.podLabels is required with agentPlatformOrganizations.enabled: the meta chart derives it (agent-platform.organizations.operator), the selector labels of agent-platform-operator's pods" -}}
{{- end -}}
{{- $op | toJson -}}
{{- end -}}

{{/*
agent-platform-operator's ServiceAccount, as JSON {name, namespace}: the name
the meta chart derives (agent-platform.organizations.operator), in this
release's namespace (the meta chart refuses another targetNamespace for the
operator, so the two cannot disagree). Every policy, binding and role here
names it from this one place.
*/}}
{{- define "agent-platform.organizations.operatorServiceAccount" -}}
{{- $op := include "agent-platform.organizations.operator" . | fromJson -}}
{{- dict "name" $op.serviceAccountName "namespace" .Release.Namespace | toJson -}}
{{- end -}}

{{/*
The binding map: the ServiceAccounts of other namespaces the operator binds in
every organization namespace (its additionalRoleBindings, derived by the meta
chart), as a JSON map "<namespace>/<name>" of the ServiceAccount -> the list
of ClusterRoles it is bound to, each by its own RoleBinding. The operator
names each RoleBinding after its ClusterRole, and the admission policies
admit these bindings from the operator alone. Every entry has a written
reason and rights on one kind only, so the map never becomes a general door
into organization namespaces:
  - Substrate's bundled provider (release substrate) and the Google
    access-token plugin (release google-access-token-credential-provider),
    both in Substrate's namespace, each with its Secret reader
    (giantswarm/agent-platform#1269): they read the Secret an actor's
    credential names. With Substrate 1.18 and the plugin 0.3 those releases
    bind their readers in the platform namespace only, so these bindings are
    what lets a provider read an organization's credential Secrets.
  - agent-manager, while agentPlatformOrganizations.approvalReader is set
    (agent-platform.organizations.approvalReader), with get on HelmReleases
    (giantswarm/giantswarm#39706): with tool approval on it reads an agent's
    tool approval settings in the agent's release before it starts a Session,
    which the starter may not read.
  - each manager of credentialApi.managers (agent-manager and
    connector-manager, which the meta chart derives), with
    credential-api:manager: create on operations.credential.giantswarm.io,
    which credential-api reviews before it opens an operation in the
    namespace; the API server serves no such resource, so the role grants no
    Kubernetes access.
  - credential-api, with credential-api:writer, while credentialApi.managers
    names a manager: impersonate-on:user-info create and update on Secrets.
    credential-api writes the Secret of an operation a manager opened in the
    namespace by impersonating the person, so the person's RBAC and admission
    still decide; the role lets it read nothing and do nothing as itself.
  - muster, while agentPlatformOrganizations.musterSecretReader is set
    (agent-platform.organizations.musterSecretReader), with get on Secrets:
    it reads the Secret a connector of the namespace names in headersFrom or
    a clientCredentialsSecretRef and sends it to the connector's endpoints.
    Which Secret a connector may name is the admission policies'
    (agent-platform-tenant-credential-refs).
*/}}
{{- define "agent-platform.organizations.additionalRoleBindings" -}}
{{- $ns := include "agent-platform.substrate.namespace" . -}}
{{- $bindings := dict
      (printf "%s/k8s-credential-provider" $ns) (list "k8s-credential-provider-secret-reader")
      (printf "%s/google-access-token-credential-provider" $ns) (list "google-access-token-credential-provider-secret-reader") -}}
{{- range $pair := list (include "agent-platform.organizations.approvalReader" . | fromJson) (include "agent-platform.organizations.musterSecretReader" . | fromJson) -}}
{{- with $pair -}}
{{- $key := printf "%s/%s" .serviceAccount.namespace .serviceAccount.name -}}
{{- $_ := set $bindings $key (append (get $bindings $key | default list) .clusterRole) -}}
{{- end -}}
{{- end -}}
{{- range (.Values.credentialApi | default dict).managers -}}
{{- if not (and .namespace .name) -}}
{{- fail "credentialApi.managers needs namespace and name in every entry: the meta chart derives them (agent-platform.operator.credentialApiManagers)" -}}
{{- end -}}
{{- $key := printf "%s/%s" .namespace .name -}}
{{- $_ := set $bindings $key (append (get $bindings $key | default list) "credential-api:manager") -}}
{{- end -}}
{{- with include "agent-platform.credentialApi.writer" . | fromJson -}}
{{- $key := printf "%s/%s" .namespace .name -}}
{{- $_ := set $bindings $key (append (get $bindings $key | default list) "credential-api:writer") -}}
{{- end -}}
{{- $bindings | toJson -}}
{{- end -}}

{{/*
A pair of the operator's additionalRoleBindings the meta chart derives onto
agentPlatformOrganizations.<key>, as JSON {clusterRole, serviceAccount:
{namespace, name}}, or {} while unset. Fails the render while it is set in
part.
Usage: include "agent-platform.organizations.bindingPair" (dict "root" . "key" "approvalReader" "source" "agent-platform.operator.approvalReader")
*/}}
{{- define "agent-platform.organizations.bindingPair" -}}
{{- $r := dig .key dict (.root.Values.agentPlatformOrganizations | default dict) | default dict -}}
{{- $sa := $r.serviceAccount | default dict -}}
{{- if or $r.clusterRole $sa.namespace $sa.name -}}
{{- if not (and $r.clusterRole $sa.namespace $sa.name) -}}
{{- fail (printf "agentPlatformOrganizations.%s needs clusterRole, serviceAccount.namespace and serviceAccount.name together: the meta chart derives them (%s)" .key .source) -}}
{{- end -}}
{{- dict "clusterRole" $r.clusterRole "serviceAccount" (dict "namespace" $sa.namespace "name" $sa.name) | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/*
agent-manager's release reader entry of the operator's additionalRoleBindings
(agent-platform.organizations.bindingPair): agentPlatformOrganizations.approvalReader,
which the meta chart derives (agent-platform.operator.approvalReader there),
so this chart holds no copy of agent-manager's names. Set, the ClusterRole
renders (organizations/clusterrole.yaml) and the binding map admits the pair
(agent-platform.organizations.additionalRoleBindings).
*/}}
{{- define "agent-platform.organizations.approvalReader" -}}
{{- include "agent-platform.organizations.bindingPair" (dict "root" . "key" "approvalReader" "source" "agent-platform.operator.approvalReader") -}}
{{- end -}}

{{/*
muster's Secret reader entry of the operator's additionalRoleBindings
(agent-platform.organizations.bindingPair): agentPlatformOrganizations.musterSecretReader,
which the meta chart derives (agent-platform.operator.musterSecretReader
there), so this chart holds no copy of muster's names. Set, the ClusterRole
renders (organizations/clusterrole.yaml) and the binding map admits the pair
(agent-platform.organizations.additionalRoleBindings).
*/}}
{{- define "agent-platform.organizations.musterSecretReader" -}}
{{- include "agent-platform.organizations.bindingPair" (dict "root" . "key" "musterSecretReader" "source" "agent-platform.operator.musterSecretReader") -}}
{{- end -}}

{{/*
agent-manager's ServiceAccount for its Kustomization reader in
agentPlatformOrganizations.fluxNamespace, as JSON {serviceAccount:
{namespace, name}}, or {} while unset:
agentPlatformOrganizations.kustomizationReader, which the meta chart derives
(agent-platform.agentManager.kustomizationReader there), so this chart holds
no copy of agent-manager's names. Set, with fluxNamespace, the Role and its
RoleBinding render (organizations/kustomization-reader.yaml). Fails the
render while it is set in part.
*/}}
{{- define "agent-platform.organizations.kustomizationReader" -}}
{{- $sa := dig "kustomizationReader" "serviceAccount" dict (.Values.agentPlatformOrganizations | default dict) | default dict -}}
{{- if or $sa.namespace $sa.name -}}
{{- if not (and $sa.namespace $sa.name) -}}
{{- fail "agentPlatformOrganizations.kustomizationReader needs serviceAccount.namespace and serviceAccount.name together: the meta chart derives them (agent-platform.agentManager.kustomizationReader)" -}}
{{- end -}}
{{- dict "serviceAccount" (dict "namespace" $sa.namespace "name" $sa.name) | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{/* The labels of agent-platform-operator's pods (the operator chart's selector labels), as YAML: the ones the meta chart derives. */}}
{{- define "agent-platform.organizations.operatorPodLabels" -}}
{{- (include "agent-platform.organizations.operator" . | fromJson).podLabels | toYaml -}}
{{- end -}}

{{/* The operator's ServiceAccount, as a username. */}}
{{- define "agent-platform.organizations.operatorUser" -}}
{{- $sa := include "agent-platform.organizations.operatorServiceAccount" . | fromJson -}}
{{- printf "system:serviceaccount:%s:%s" $sa.namespace $sa.name -}}
{{- end -}}

{{/*
The installation's Kubernetes API hostnames an organization's EgressPolicy
may not name, as a JSON list in lower case: api.<global.domain> (the Giant
Swarm installation's API hostname beside the platform's own <prefix>.<domain>
hostnames) while global.domain is set, then agentPlatformOrganizations.apiHostnames,
each once. Fails the render while the list is empty.
*/}}
{{- define "agent-platform.organizations.apiHostnames" -}}
{{- $hosts := list -}}
{{- with .Values.global.domain -}}{{- $hosts = append $hosts (printf "api.%s" . | lower) -}}{{- end -}}
{{- range (dig "apiHostnames" list (.Values.agentPlatformOrganizations | default dict)) -}}
{{- if not (has (lower .) $hosts) -}}{{- $hosts = append $hosts (lower .) -}}{{- end -}}
{{- end -}}
{{- if not $hosts -}}
{{- fail "agentPlatformOrganizations.enabled needs the installation's Kubernetes API hostnames: set global.domain (api.<global.domain> is derived) or agentPlatformOrganizations.apiHostnames; an organization's EgressPolicy may not name them" -}}
{{- end -}}
{{- $hosts | toJson -}}
{{- end -}}

{{/*
The agent chart's OCIRepository in an organization namespace: the last
segment of agent-manager.agentChart.ociUrl, the name the operator and
agent-manager both give it.
*/}}
{{- define "agent-platform.organizations.chartSource" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- base (dig "agentChart" "ociUrl" "oci://gsoci.azurecr.io/charts/giantswarm/agent" $chart) -}}
{{- end -}}

{{/*
The platform public namespace (giantswarm/giantswarm#39639): public-agents,
where the platform's editors write the agents the Agent Platform offers to
every person, apart from the kagent namespace, which runs the kagent
components. A fixed name, no value: the policies select it by name, and no
organization's public namespace public-agents-<name> can take it (an
organization's name is not empty). It exists exactly while the organizations
are on (agent-platform.organizations.enabled), and is empty otherwise. It
carries no organization label, so no organization policy selects it.
agent-platform-operator keeps in it the copies of the kagent namespace's
Harnesses, of its WorkerPool with the pool's ServiceAccount and of the
workers' network policies, and the agent chart's OCIRepository (its
platformPublicNamespace, which the meta chart derives).
*/}}
{{- define "agent-platform.platformPublicNamespace" -}}
{{- if include "agent-platform.organizations.enabled" . }}public-agents{{ end -}}
{{- end -}}

{{/*
"true" while the change-over to the platform public namespace is on
(platformPublicNamespace.changeOver, giantswarm/giantswarm#39703, which the
meta chart derives onto this release only while on) and the namespace exists
(agent-platform.platformPublicNamespace), else empty.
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
(kagent.namespaceOverride) until the change-over, the platform public
namespace public-agents after it (agent-platform.changeOver). Every template
of this chart that names the shared place takes it from here; one that names
the kagent namespace for the kagent components or the curated sources keeps
kagent.namespaceOverride (make verify-platform-change-over lists them). The
meta chart has the same helper, from the same value.
Usage: include "agent-platform.platformNamespace" .
*/}}
{{- define "agent-platform.platformNamespace" -}}
{{- if include "agent-platform.changeOver" . -}}
{{- include "agent-platform.platformPublicNamespace" . -}}
{{- else -}}
{{- .Values.kagent.namespaceOverride | default .Release.Namespace -}}
{{- end -}}
{{- end -}}

{{/*
Fail the render for platformPublicNamespace.changeOver without the
organizations: there is no platform public namespace to move to.
*/}}
{{- define "agent-platform.validatePlatformChangeOver" -}}
{{- if and (dig "changeOver" false (.Values.platformPublicNamespace | default dict)) (not (include "agent-platform.platformPublicNamespace" .)) -}}
{{- fail "platformPublicNamespace.changeOver needs agentPlatformOrganizations.enabled: the platform public namespace public-agents, where the change-over moves the platform's shared agents, exists only with the organizations" -}}
{{- end -}}
{{- end -}}

{{/*
The platform namespaces whose objects the platform's editors write, as a
JSON list: the kagent namespace, and the platform public namespace while it
exists (agent-platform.platformPublicNamespace). The HelmRelease lock and the
credential-reference rule hold both by name.
*/}}
{{- define "agent-platform.platformNamespaces" -}}
{{- $out := list (.Values.kagent.namespaceOverride | default .Release.Namespace) -}}
{{- with include "agent-platform.platformPublicNamespace" . }}{{ $out = append $out . }}{{ end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The platform namespaces (agent-platform.platformNamespaces) as the
namespaceSelector of a policy, in YAML: by name, never by a label. The kagent
namespace alone (the organizations off) keeps the matchLabels form it always
had.
*/}}
{{- define "agent-platform.platformNamespaces.selector" -}}
{{- $namespaces := include "agent-platform.platformNamespaces" . | fromJsonArray -}}
{{- if eq (len $namespaces) 1 -}}
matchLabels:
  kubernetes.io/metadata.name: {{ first $namespaces | quote }}
{{- else -}}
matchExpressions:
  - key: kubernetes.io/metadata.name
    operator: In
    values: {{ $namespaces | toJson }}
{{- end -}}
{{- end -}}

{{/*
The platform namespaces (agent-platform.platformNamespaces) in the words of a
refusal: "the kagent namespace" alone, else each by its name.
*/}}
{{- define "agent-platform.platformNamespaces.where" -}}
{{- $namespaces := include "agent-platform.platformNamespaces" . | fromJsonArray -}}
{{- if eq (len $namespaces) 1 -}}
the kagent namespace
{{- else -}}
the namespaces {{ join " and " $namespaces }}
{{- end -}}
{{- end -}}

{{/*
The platform public namespace's writer with `get` (giantswarm/giantswarm#39879),
as a CEL expression: a requester whom the authorizer allows `get` on the
Secrets of the request's namespace, asked for the whole namespace (no name,
so a grant limited by resourceNames does not count). Cluster-admins, Flux,
the Helm ServiceAccount of the agents' releases
(kagent/flux-service-account.yaml), the chart's own writer and the cluster's
controllers read Secrets there. agent-platform:admin, which the platform team
holds there (organizations/platform-public-namespace.yaml), writes Secrets but
reads none: the policies of organizations/platform-public-admission.yaml hold
a writer without it.
*/}}
{{- define "agent-platform.platformPublic.readsSecrets" -}}
authorizer.group('').resource('secrets').namespace(request.namespace).check('get').allowed()
{{- end -}}

{{/*
The namespace controller and the garbage collector, as a CEL list of their
user names: the namespace controller empties a terminating namespace and the
garbage collector acts on owners. The RoleBinding rules except their deletes,
and their updates that keep what a binding grants.
*/}}
{{- define "agent-platform.organizations.collectors" -}}
['system:serviceaccount:kube-system:namespace-controller', 'system:serviceaccount:kube-system:generic-garbage-collector']
{{- end -}}

{{/*
The egress floor of the organization namespaces, as the CEL variables hosts,
names and refused in YAML: refused lists the hosts of an EgressPolicy's
destinations that are cluster-internal or host-local (*.svc,
*.cluster.local, kubernetes.default, localhost, *.localhost, *.internal, a
name without a dot) or the installation's Kubernetes API
(agent-platform.organizations.apiHostnames). The object is read untyped; an
origin is <scheme>://<host>[:<port>], the host lower-case (the CRD's pattern).
agent-platform-organization-egress-floor holds the organization namespaces
with them, agent-platform-platform-public-egress-floor the platform public
namespace.
*/}}
{{- define "agent-platform.organizations.egressFloorVariables" -}}
{{- $apiHosts := list -}}
{{- range (include "agent-platform.organizations.apiHostnames" . | fromJsonArray) -}}{{- $apiHosts = append $apiHosts (squote .) -}}{{- end -}}
- name: hosts
  expression: >-
    (has(object.spec) && has(object.spec.destinations) ? dyn(object.spec.destinations) : dyn([]))
    .filter(d, has(d.origin)).map(d, string(d.origin))
    .map(o, o.substring(o.indexOf('://') + 3))
    .map(r, r.indexOf(':') < 0 ? r : r.substring(0, r.indexOf(':')))
# The names never reached: exactly, or through a wildcard of their
# leftmost label.
- name: names
  expression: {{ printf "['localhost', 'kubernetes.default'%s]" (ternary (printf ", %s" (join ", " $apiHosts)) "" (gt (len $apiHosts) 0)) | quote }}
- name: refused
  expression: >-
    variables.hosts.filter(h, !h.contains('.') ||
    ['.svc', '.cluster.local', '.localhost', '.internal'].exists(s, h.endsWith(s) || h == s.substring(1)) ||
    variables.names.exists(n, h == n || (h.startsWith('*.') && n.contains('.') && n.substring(n.indexOf('.')) == h.substring(1))))
{{- end -}}

{{/*
The ServiceAccount of the platform WorkerPool's workers, as the kagent chart
names it: kagent.substrateWorkerPool.serviceAccount.name, else the pool's
name (kagent.substrateWorkerPool.name). agent-platform-operator copies it with
the pool into the platform public namespace, and
agent-platform-organization-operator-objects admits that one ServiceAccount
there by this name.
*/}}
{{- define "agent-platform.kagent.workerServiceAccountName" -}}
{{- $pool := .Values.kagent.substrateWorkerPool | default dict -}}
{{- dig "serviceAccount" "name" "" $pool | default ($pool.name | default "") -}}
{{- end -}}

{{/*
The namespace selector of the organization namespaces, as YAML: the label,
never a list of names.
*/}}
{{- define "agent-platform.organizations.namespaces" -}}
matchExpressions:
  - key: {{ include "agent-platform.organizations.label" . }}
    operator: Exists
{{- end -}}

{{/*
credential-api's ServiceAccount, bound to credential-api:writer wherever a
manager is bound to credential-api:manager, as JSON {namespace, name}, or {}
while credentialApi.managers is empty.
Usage: include "agent-platform.credentialApi.writer" . | fromJson
*/}}
{{- define "agent-platform.credentialApi.writer" -}}
{{- $api := .Values.credentialApi | default dict -}}
{{- if $api.managers -}}
{{- dict "namespace" $api.namespace "name" (dig "serviceAccount" "name" "" $api | default "credential-api") | toJson -}}
{{- else -}}
{}
{{- end -}}
{{- end -}}
