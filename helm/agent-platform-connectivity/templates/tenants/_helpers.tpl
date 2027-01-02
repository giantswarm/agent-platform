{{/* vim: set filetype=mustache: */}}
{{/*
Helpers of the agent tenants' RBAC (templates/tenants/, giantswarm/agent-platform#706).
*/}}

{{/*
The rules of agent-platform:user: see the tenant's agents, templates,
RemoteMCPServers, ModelConfigs, Harnesses, EgressPolicies (what its Agents may
select) and muster MCPServers; start a Session; read the tenant's members
(giantswarm/agent-platform#1368): agent-manager's list_organization_members
lists the namespace's RoleBindings as the caller and keeps those to the three
roles. RBAC cannot narrow a list by roleRef, so a member reads every
RoleBinding of the tenant namespace: its subjects and roleRefs, no credential.
get and list only, no watch. The kagent namespace binds
agent-platform:platform-user instead, without the EgressPolicies and the
RoleBindings.
*/}}
{{- define "agent-platform.tenants.userRules" -}}
{{ include "agent-platform.tenants.platformUserRules" . }}
- apiGroups: ["api.kagent.dev"]
  resources: ["egresspolicies"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["rbac.authorization.k8s.io"]
  resources: ["rolebindings"]
  verbs: ["get", "list"]
{{- end -}}

{{/*
The rules of agent-platform:platform-user, what every signed-in person holds
in the kagent namespace (platform-tenant.yaml): agent-platform:user's but the
EgressPolicies and the RoleBindings. The platform tenant's policies name the
platform's egress origins and the Secrets they authenticate with, and its
RoleBindings the platform's own identities; its editors read them.
*/}}
{{- define "agent-platform.tenants.platformUserRules" -}}
- apiGroups: ["api.kagent.dev"]
  resources: ["agents", "agenttemplates", "remotemcpservers", "modelconfigs", "harnesses"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["muster.giantswarm.io"]
  resources: ["mcpservers"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["api.kagent.dev"]
  resources: ["sessions"]
  verbs: ["create"]
{{- end -}}

{{/*
The rules agent-platform:editor adds: the writes and reads agent-manager
performs as the caller. The agent chart's OCIRepository is read only: its
writer is the namespace's keeper (agent-platform-operator in an organization
namespace), never an
editor (giantswarm/agent-platform#1267).
*/}}
{{- define "agent-platform.tenants.editorRules" -}}
- apiGroups: ["helm.toolkit.fluxcd.io"]
  resources: ["helmreleases"]
  verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
- apiGroups: ["source.toolkit.fluxcd.io"]
  resources: ["ocirepositories"]
  verbs: ["get", "list", "watch"]
- apiGroups: ["api.kagent.dev"]
  resources: ["agents", "agenttemplates", "remotemcpservers"]
  verbs: ["create", "update", "patch", "delete"]
- apiGroups: [""]
  resources: ["events"]
  verbs: ["get", "list", "watch"]
{{- end -}}

{{/*
The prefix of the Secrets a tenant's credential references may name
(giantswarm/agent-platform#1040): the tenant's own credentials. Every other
Secret of a tenant namespace, the platform's copied model key among them, is
the platform's.
*/}}
{{- define "agent-platform.tenants.credentialPrefix" -}}
tenant-credential-
{{- end -}}

{{/*
The installation's skills credential, current and earlier names, as a JSON
list (agent-platform.agentManager.skillsGitAuth; empty when agent-manager's
values name none): the installation's, never a tenant's credential, whatever
its name. agent-platform-tenant-credential-refs refuses each of them in an
organization namespace, and agent-platform-platform-tenant-credential-refs
lets none of them pass by its prefix in the platform public namespace. Read
whether agent-manager is on or off: a Secret of the names outlives the
component.
Usage: include "agent-platform.tenants.installationCredentials" . | fromJsonArray
*/}}
{{- define "agent-platform.tenants.installationCredentials" -}}
{{- $out := list -}}
{{- $skillsAuth := include "agent-platform.agentManager.skillsGitAuth" . | fromJson -}}
{{- range prepend $skillsAuth.previous $skillsAuth.current -}}
{{- if . -}}{{- $out = append $out . -}}{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
The shared skills credential (agentManager.skills.sharedCredential, which the
meta chart derives from skillManager.sharedCredential): a
Secret agent-manager keeps in every organization namespace, filled with a
token of the skills GitHub App that reads only the installation's skill
sources (skillManager.sources), read-only. A tenant may name it only as the
git credentialRef of a skill or plugin whose source is one of those
repositories (agent-platform-tenant-credential-refs), and only agent-manager
writes it (agent-platform-shared-skills-credential). JSON: {name, urls}, the
URLs lower-cased without a trailing "/" or ".git", as the policy compares
them; {} while off.
Usage: include "agent-platform.tenants.sharedSkillsCredential" . | fromJson
*/}}
{{- define "agent-platform.tenants.sharedSkillsCredential" -}}
{{- $shared := dig "skills" "sharedCredential" dict (.Values.agentManager | default dict) -}}
{{- $name := dig "secretName" "" $shared -}}
{{- if $name -}}
{{- if ne $name "agent-platform-shared-skills-token" -}}
{{- fail "agentManager.skills.sharedCredential.secretName must be agent-platform-shared-skills-token: one reserved name protects its token history and consumers" -}}
{{- end -}}
{{- if hasPrefix (include "agent-platform.tenants.credentialPrefix" .) $name -}}
{{- fail (printf "agentManager.skills.sharedCredential.secretName %q carries the tenant credential prefix: the shared skills credential is the platform's, never a tenant's" $name) -}}
{{- end -}}
{{- $urls := list -}}
{{- range (dig "repositories" list $shared) -}}
{{- $u := lower (trimSuffix "/" (toString .)) -}}
{{- $u = trimSuffix ".git" $u -}}
{{- if or (not (regexMatch "^https://github\\.com/[a-z0-9]([a-z0-9-]*[a-z0-9])?/[a-z0-9_.-]+$" $u)) (has (last (splitList "/" $u)) (list "." "..")) -}}
{{- fail (printf "agentManager.skills.sharedCredential.repositories: %q is not https://github.com/<owner>/<repository>" .) -}}
{{- end -}}
{{- $urls = append $urls $u -}}
{{- end -}}
{{- if not $urls -}}
{{- fail "agentManager.skills.sharedCredential.secretName is set without repositories: the shared skills credential reads only listed repositories" -}}
{{- end -}}
{{- if gt (len (uniq $urls)) 500 -}}
{{- fail "agentManager.skills.sharedCredential.repositories accepts at most 500 repositories" -}}
{{- end -}}
{{- dict "name" $name "urls" (uniq $urls) | toJson -}}
{{- else -}}
{{- dict | toJson -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.tenants.modelProviderRefsVariable" -}}
- name: modelProviderRefs
  expression: >-
    request.resource.resource == 'modelproviderconfigs' ?
    [string(variables.spec.?discoveryAuth.?secretRef.?name.orValue('')),
     string(variables.spec.?modelConfigTemplate.?auth.?secretRef.?name.orValue(''))].filter(n, n != '') : dyn([])
{{- end -}}

{{/*
The Secrets a muster MCPServer names, as the CEL variable musterRefs in YAML
(it reads variables.spec): its headersFrom Secrets (valueFrom.type Secret, or
none) and the clientCredentialsSecretRef of its authorization server and of
its token exchange. A client Secret of another namespace is spelled
<namespace>/<name>, which no prefix matches. Empty for any other kind. The
credential-reference rules of the organization namespaces
(agent-platform-tenant-credential-refs) and of the platform namespaces
(agent-platform-platform-tenant-credential-refs) read it.
*/}}
{{- define "agent-platform.tenants.musterRefsVariable" -}}
- name: musterRefs
  expression: >-
    request.resource.resource != 'mcpservers' ? dyn([]) :
    ('headersFrom' in variables.spec ?
      dyn(variables.spec.headersFrom).filter(h, has(h.valueFrom) && (!has(h.valueFrom.type) || h.valueFrom.type == 'Secret'))
      .map(h, has(h.valueFrom.name) ? string(h.valueFrom.name) : '') : dyn([])) +
    ('auth' in variables.spec ?
      ['authorizationServer', 'tokenExchange'].filter(k, k in variables.spec.auth &&
        'clientCredentialsSecretRef' in variables.spec.auth[k])
      .map(k, dyn(variables.spec.auth[k].clientCredentialsSecretRef))
      .map(r, ('namespace' in r && string(r.namespace) != '' && string(r.namespace) != request.namespace ?
        string(r.namespace) + '/' : '') + ('name' in r ? string(r.name) : '')) : dyn([]))
{{- end -}}

{{/*
The Vertex AI part of a ModelConfig rule, as CEL variables in YAML (they read
variables.spec and variables.provider): directVertex, the provider is
AnthropicVertexAI or GeminiVertexAI; vertexBlock and vertex, its spec block;
vertexValid, the block's projectID is a Google project ID and its location
global, us, eu or a Google region. kagent builds the Vertex host from
location. agent-platform-tenant-model-routing (an organization namespace) and
agent-platform-platform-public-vertex (the platform public namespace) read
them.
*/}}
{{- define "agent-platform.tenants.vertexVariables" -}}
- name: directVertex
  expression: "variables.provider in ['AnthropicVertexAI', 'GeminiVertexAI']"
# kagent builds the Vertex host from location, so both fields are held
# to Google's formats.
- name: vertexBlock
  expression: "variables.provider == 'AnthropicVertexAI' ? 'anthropicVertexAI' : 'geminiVertexAI'"
- name: vertex
  expression: >-
    variables.directVertex && variables.vertexBlock in variables.spec ? dyn(variables.spec[variables.vertexBlock]) : dyn({})
- name: vertexValid
  expression: >-
    'location' in variables.vertex && string(variables.vertex.location).matches('^(global|us|eu|[a-z]+-[a-z]+[0-9]+)$') &&
    'projectID' in variables.vertex && string(variables.vertex.projectID).matches('^[a-z][a-z0-9-]{4,28}[a-z0-9]$')
{{- end -}}

{{/*
"true" when a tenant's own ModelConfigs are admitted under the platform's
rules (kagent on and agentPlatformOrganizations.enabled;
giantswarm/agent-platform#759, templates/tenants/modelconfig-admission.yaml),
else empty.
*/}}
{{- define "agent-platform.tenants.modelConfigs" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (include "agent-platform.orgNamespaces.enabled" .) }}true{{ end -}}
{{- end -}}

{{/*
The providers an organization's ModelConfig reaches the LLM listener with, as a
JSON list: agent-platform.llmRouting.providers, plus openai when model-manager
serves (agent-platform.modelManager.serves). Its models attach to the listener
as AgentgatewayModels and are called in the OpenAI format, at the listener's
/v1. The extra openai is the organizations' only: in the kagent namespace an
OpenAI ModelConfig without a baseUrl keeps calling its provider directly, as
the listener has no route to the OpenAI API unless llmRouting.models names it.
Usage: include "agent-platform.tenants.providers" . | fromJsonArray
*/}}
{{- define "agent-platform.tenants.providers" -}}
{{- $out := include "agent-platform.llmRouting.providers" . | fromJsonArray -}}
{{- if and (include "agent-platform.modelManager.serves" .) (not (has "openai" $out)) -}}
{{- $out = append $out "openai" -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}

{{/*
The subjects of a binding, as a YAML list: the lists given, each subject once.
Usage: include "agent-platform.tenants.subjects" (list .Values.tenants.platform.editors .Values.tenants.platformTeam)
*/}}
{{- define "agent-platform.tenants.subjects" -}}
{{- $subjects := list -}}
{{- range . -}}{{- range . -}}{{- if not (has . $subjects) -}}{{- $subjects = append $subjects . -}}{{- end -}}{{- end -}}{{- end -}}
{{- with $subjects }}{{ toYaml . }}{{ end -}}
{{- end -}}

{{/*
The subjects of muster's MCP-server viewers (muster-mcpservers.yaml), as a
YAML list, each subject once: musterMcpServerViewers, or
tenants.platform.users while musterMcpServerViewers is unset (null), so an
installation's viewers stay as they are until it sets the key. An empty list
binds nobody. giantswarm/agent-platform#1331: the platform tenant's
tenants.platform.* can then go without muster's viewers. The meta chart's
guard (agent-platform.muster.organizations) resolves the viewers the same way:
change both together, and drop the fallback in both when tenants.platform.*
is retired (giantswarm/giantswarm#38990, giantswarm/agent-manager#166).
*/}}
{{- define "agent-platform.muster.mcpServerViewers" -}}
{{- $viewers := .Values.musterMcpServerViewers -}}
{{- if kindIs "invalid" $viewers -}}
{{- $viewers = dig "platform" "users" list (.Values.tenants | default dict) -}}
{{- end -}}
{{- include "agent-platform.tenants.subjects" (list $viewers) -}}
{{- end -}}

{{/*
The organizations' namespaces: agent-platform-operator's organization
namespaces, labelled agent-platform.giantswarm.io/organization, while
agentPlatformOrganizations.enabled is on. Every policy that holds or admits an
organization's namespace selects it by that label, never by a list of names.
*/}}

{{/* "true" while agentPlatformOrganizations.enabled is on, else empty. The
policies of the organizations' namespaces (substrate/, tenants/, llm/) name
these two helpers, so the namespaces they hold have one definition here. */}}
{{- define "agent-platform.orgNamespaces.enabled" -}}
{{- include "agent-platform.organizations.enabled" . -}}
{{- end -}}

{{/* The label of the organizations' namespaces. */}}
{{- define "agent-platform.orgNamespaces.label" -}}
{{- include "agent-platform.organizations.label" . -}}
{{- end -}}

{{/*
The organizations' namespaces but the kagent namespace (the platform tenant),
as a namespaceSelector in YAML.
*/}}
{{- define "agent-platform.orgNamespaces.selector" -}}
matchExpressions:
  - key: {{ include "agent-platform.orgNamespaces.label" . }}
    operator: Exists
  - key: kubernetes.io/metadata.name
    operator: NotIn
    values: [{{ .Values.kagent.namespaceOverride | default .Release.Namespace | quote }}]
{{- end -}}

{{/*
The worker pods of every organization namespace, as one peer of a policy
rule: a Cilium endpoint selector (Cilium carries a namespace's labels on its
pods as io.cilium.k8s.namespace.labels.<key>), or a NetworkPolicy peer. The
namespaces are selected by the label (agent-platform.orgNamespaces.label),
never listed.
Usage: include "agent-platform.tenants.organizationWorkers" (dict "root" $ "flavor" "cilium")
*/}}
{{- define "agent-platform.tenants.organizationWorkers" -}}
{{- $label := include "agent-platform.orgNamespaces.label" .root -}}
{{- if eq .flavor "cilium" -}}
- matchExpressions:
    - key: ate.dev/worker-pool
      operator: Exists
    - key: io.cilium.k8s.namespace.labels.{{ $label }}
      operator: Exists
{{- else -}}
- namespaceSelector:
    matchExpressions:
      - key: {{ $label }}
        operator: Exists
  podSelector:
    matchExpressions:
      - key: ate.dev/worker-pool
        operator: Exists
{{- end -}}
{{- end -}}

{{/*
The worker pods of the platform public namespace public-agents
(agent-platform.platformPublicNamespace, giantswarm/giantswarm#39639), as one
peer of a policy rule, beside the organizations' workers: agent-platform-operator
keeps a copy of the platform WorkerPool there. By the namespace's name, never
by the worker label alone, which would admit every labelled pod of any
namespace (SR3 of the plan's security review). Empty while the namespace does
not exist.
Usage: include "agent-platform.tenants.platformPublicWorkers" (dict "root" $ "flavor" "cilium")
*/}}
{{- define "agent-platform.tenants.platformPublicWorkers" -}}
{{- with include "agent-platform.platformPublicNamespace" .root -}}
{{- if eq $.flavor "cilium" -}}
- matchExpressions:
    - key: ate.dev/worker-pool
      operator: Exists
    - key: io.kubernetes.pod.namespace
      operator: In
      values:
        - {{ . }}
{{- else -}}
- namespaceSelector:
    matchLabels:
      kubernetes.io/metadata.name: {{ . }}
  podSelector:
    matchExpressions:
      - key: ate.dev/worker-pool
        operator: Exists
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The writers of the Substrate workers in the organizations' namespaces
(agentPlatformOrganizations.enabled), by kind, as JSON {kind: [ServiceAccount
subject]}: Substrate's controller chain. ate-controller writes the Deployment
(and marks the busy workers' pods), the deployment controller the ReplicaSet
(and the Deployment's revision), the ReplicaSet controller the Pods. The
substrate-workers PolicyException excepts only these writers there, and the
admission policy agent-platform-organization-workers lets no one else write a worker
there.
*/}}
{{- define "agent-platform.tenants.workerWriters" -}}
{{- $ateController := dict "kind" "ServiceAccount" "name" "ate-controller" "namespace" (include "agent-platform.substrate.namespace" .) -}}
{{- $deploymentController := dict "kind" "ServiceAccount" "name" "deployment-controller" "namespace" "kube-system" -}}
{{- $replicaSetController := dict "kind" "ServiceAccount" "name" "replicaset-controller" "namespace" "kube-system" -}}
{{- dict "Deployment" (list $ateController $deploymentController) "ReplicaSet" (list $deploymentController) "Pod" (list $replicaSetController $ateController) | toJson -}}
{{- end -}}

{{/*
The HelmRelease spec fields an agent release never sets, as a CEL list
literal: through them helm-controller acts as itself (spec.chart's
HelmChart, valuesFrom, postRenderers, kubeConfig) or moves the release out
of its namespace (targetNamespace, storageNamespace). Held in the kagent
namespace (platform-helmreleases.yaml) and in the organization namespaces
(organizations/admission.yaml).
*/}}
{{- define "agent-platform.helmReleases.forbiddenFields" -}}
['chart', 'valuesFrom', 'postRenderers', 'kubeConfig', 'targetNamespace', 'storageNamespace']
{{- end -}}

{{/*
kagent's own HelmRelease in the kagent namespace
(tenants.platform.kagentRelease, giantswarm/agent-platform#1387), as a CEL
expression that is true for a write of it by one of its writers; empty while
it is unset. A deployer that places each workload's HelmRelease in its target
namespace puts kagent's in the kagent namespace, where
agent-platform-platform-helmreleases holds every HelmRelease to an agent's
shape. The meta chart keeps it in its own namespace and needs none of this.
Both keys or neither: a name without writers admits no one, writers without
a name would admit every release they write.
*/}}
{{- define "agent-platform.tenants.kagentReleaseWrite" -}}
{{- $release := dig "platform" "kagentRelease" dict (.Values.tenants | default dict) | default dict -}}
{{- $name := $release.name | default "" -}}
{{- $writers := $release.writers | default list -}}
{{- if and $name (not $writers) -}}
{{- fail "tenants.platform.kagentRelease.name needs tenants.platform.kagentRelease.writers: the identities that write kagent's own HelmRelease (fogctl's kubeconfig user or group, a Flux ServiceAccount)" -}}
{{- end -}}
{{- if and $writers (not $name) -}}
{{- fail "tenants.platform.kagentRelease.writers needs tenants.platform.kagentRelease.name: the writers are admitted for that one HelmRelease only" -}}
{{- end -}}
{{- if $name -}}
{{- $checks := list -}}
{{- range $writers -}}
{{- if not .name -}}
{{- fail "tenants.platform.kagentRelease.writers: every writer names its user, group or ServiceAccount (name)" -}}
{{- end -}}
{{- if eq .kind "User" -}}
{{- $checks = append $checks (printf "request.userInfo.username == %s" (squote .name)) -}}
{{- else if eq .kind "Group" -}}
{{- $checks = append $checks (printf "(has(request.userInfo.groups) && %s in request.userInfo.groups)" (squote .name)) -}}
{{- else if eq .kind "ServiceAccount" -}}
{{- if not .namespace -}}
{{- fail (printf "tenants.platform.kagentRelease.writers: the ServiceAccount %s needs its namespace" .name) -}}
{{- end -}}
{{- $checks = append $checks (printf "request.userInfo.username == %s" (squote (printf "system:serviceaccount:%s:%s" .namespace .name))) -}}
{{- else -}}
{{- fail (printf "tenants.platform.kagentRelease.writers: kind %q is none of User, Group and ServiceAccount" (.kind | default "")) -}}
{{- end -}}
{{- end -}}
request.name == {{ squote $name }} && ({{ join " || " (uniq $checks) }})
{{- end -}}
{{- end -}}

{{/*
The start of a key's name that says which kind uses it
(giantswarm/giantswarm#40002), as a CEL regular expression: models
(model-, and agent-manager's modelconfig-), egress policies and connectors
(connector-, and agent-manager's remotemcpserver-).
*/}}
{{- define "agent-platform.tenants.credentialKindPattern" -}}
^{{ include "agent-platform.tenants.credentialPrefix" . }}(model|modelconfig|egresspolicy|connector|remotemcpserver)-
{{- end -}}

{{/*
What a person does about a key whose name does not say its kind, the end of
agent-platform-tenant-credential-kind-names' messages.
*/}}
{{- define "agent-platform.tenants.credentialKindAdvice" -}}
: a key whose name does not say which kind uses it. A key is shared only by models, only by egress policies or only by connectors. Point the object at a new key entered through its manager, which names it tenant-credential-<kind>-. Keys like this stop being accepted in a coming release, see giantswarm/giantswarm#40002
{{- end -}}

{{/*
The Secrets the overrides of an EgressPolicy's destinations name, as a CEL
list expression of the spec variable given; '' for a secretKeyRef without a
name. The names are joined and split again to flatten a list per destination
into one: a Secret's name carries no comma.
*/}}
{{- define "agent-platform.tenants.overrideSecretNames" -}}
(request.resource.resource == 'egresspolicies' && 'destinations' in {{ . }} &&
  dyn({{ . }}.destinations).exists(d, has(d.overrides) && d.overrides.exists(o,
    has(o.authentication) && has(o.authentication.secretKeyRef))) ?
  dyn({{ . }}.destinations).filter(d, has(d.overrides) && d.overrides.exists(o,
    has(o.authentication) && has(o.authentication.secretKeyRef)))
  .map(d, d.overrides.filter(o, has(o.authentication) && has(o.authentication.secretKeyRef))
    .map(o, has(o.authentication.secretKeyRef.name) ? string(o.authentication.secretKeyRef.name) : '').join(','))
  .join(',').split(',') : dyn([]))
{{- end -}}

{{/*
The Secrets an object names as its credential, as a CEL list expression of
the spec variable given: a ModelConfig's apiKeySecret, an EgressPolicy's
destinations' and overrides' secretKeyRefs, a RemoteMCPServer's headersFrom Secrets, a muster
MCPServer's headersFrom Secrets (valueFrom.type Secret, or none) and the
clientCredentialsSecretRef of its authorization server and token exchange in
its own namespace.
*/}}
{{- define "agent-platform.tenants.credentialRefsOf" -}}
(request.resource.resource == 'modelconfigs' && 'apiKeySecret' in {{ . }} ?
  dyn([string({{ . }}.apiKeySecret)]) : dyn([])) +
(request.resource.resource == 'egresspolicies' && 'destinations' in {{ . }} ?
  dyn({{ . }}.destinations).filter(d, 'authentication' in d && 'secretKeyRef' in d.authentication &&
    'name' in d.authentication.secretKeyRef)
  .map(d, string(d.authentication.secretKeyRef.name)) : dyn([])) +
{{ include "agent-platform.tenants.overrideSecretNames" . }} +
(request.resource.resource in ['remotemcpservers', 'mcpservers'] && 'headersFrom' in {{ . }} ?
  dyn({{ . }}.headersFrom).filter(h, 'valueFrom' in h && 'name' in h.valueFrom &&
    ('type' in h.valueFrom ? h.valueFrom.type == 'Secret' : request.resource.resource == 'mcpservers'))
  .map(h, string(h.valueFrom.name)) : dyn([])) +
(request.resource.resource == 'mcpservers' && 'auth' in {{ . }} ?
  ['authorizationServer', 'tokenExchange'].filter(k, k in {{ . }}.auth &&
    'clientCredentialsSecretRef' in {{ . }}.auth[k] && 'name' in {{ . }}.auth[k].clientCredentialsSecretRef &&
    (!('namespace' in {{ . }}.auth[k].clientCredentialsSecretRef) ||
      string({{ . }}.auth[k].clientCredentialsSecretRef.namespace) in ['', request.namespace]))
  .map(k, string({{ . }}.auth[k].clientCredentialsSecretRef.name)) : dyn([]))
{{- end -}}

{{/*
The origins of an EgressPolicy that receive a credential of the Session, a
credentialProvider's (the person's own grant) or the Actor's JWT, on a
destination or an override: a CEL expression over variables.destinations.
*/}}
{{- define "agent-platform.tenants.sessionCredentialOrigins" -}}
variables.destinations.filter(d, (has(d.authentication) &&
(has(d.authentication.credentialProvider) || has(d.authentication.actorJwt))) ||
(has(d.overrides) && d.overrides.exists(o, has(o.authentication) &&
(has(o.authentication.credentialProvider) || has(o.authentication.actorJwt)))))
.map(d, string(d.origin))
{{- end -}}
