{{/* vim: set filetype=mustache: */}}
{{/*
Helpers of the per-installation cut-over Job (templates/kagent/migrate-*.yaml):
`agent-manager migrate` run once per installation as an identity of its own
(giantswarm/agent-platform#346, bumblebee-plans#51 D11).
*/}}

{{/*
Truthy when the migrate Job renders: kagent and agent-manager on, and
agentManager.migration.enabled (the escape hatch, default true).
*/}}
{{- define "agent-platform.kagent.migration" -}}
{{- if and (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) (include "agent-platform.agentManager.enabled" .) .Values.agentManager.migration.enabled -}}true{{- end -}}
{{- end -}}

{{/*
The name every object of the migration shares (the network policy, the Role per
GitOps namespace; the CRD ClusterRole and its binding add -crds; the Job adds
the 8-hex hash of its spec).
*/}}
{{- define "agent-platform.kagent.migration.name" -}}
{{- printf "%s-agent-manager-migrate" (include "name" .) -}}
{{- end -}}

{{/*
The name of one of the migration's CronJobs: <name>-<suffix>, the migrate
run's agent-manager-migrate (the migration's own name) and the preflight's
agent-manager-preflight. A CronJob's name is at most 52 characters (the
CronJob controller appends 11 to name its Jobs); a longer one is cut to 43
and ends in an 8-hex hash of the whole name, so it fits whatever the chart is
named and two names never meet. UPGRADE.md names both. Takes a dict: root,
suffix.
*/}}
{{- define "agent-platform.kagent.migration.cronJobName" -}}
{{- $full := printf "%s-%s" (include "name" .root) .suffix -}}
{{- if le (len $full) 52 -}}
{{- $full -}}
{{- else -}}
{{- printf "%s-%s" ($full | trunc 43 | trimSuffix "-") ($full | sha256sum | trunc 8) -}}
{{- end -}}
{{- end -}}

{{/*
The labels of the migration's objects; the component label is the pod
selector of its network policy.
*/}}
{{- define "agent-platform.kagent.migration.labels" -}}
{{ include "labels.common" . }}
app.kubernetes.io/component: agent-manager-migrate
{{- end -}}

{{/*
The labels of the Job's pod template: the stable subset only — never
helm.sh/chart or app.kubernetes.io/version, which change on every chart
release while the Job's name (a hash of its image, args and environment) does
not. Job.spec.template is immutable: a chart release that re-applied the
completed Job with the new chart version in its pod template was refused by
the apiserver (`spec.template: Invalid value: … field is immutable`), and the
connectivity upgrade stalled until the Job's TTL removed it
(giantswarm/agent-platform#399). The component label keeps the pods under the
migration's network policy.
*/}}
{{- define "agent-platform.kagent.migration.podLabels" -}}
{{ include "labels.selector" . }}
app.kubernetes.io/component: agent-manager-migrate
application.giantswarm.io/team: {{ index .Chart.Annotations "io.giantswarm.application.team" | quote }}
{{- end -}}

{{/*
The run's pod template, rendered once: migrate-cronjob.yaml hashes it into
the name of the run the start hook creates (a changed template starts a new
run, an unchanged one finds its run started) and emits it under the CronJob's
jobTemplate. Takes a dict: root (the chart context),
serviceAccountName (the migration's identity), image, args (list), env (list),
and optionally probeNamespace: the runs of a connector move set it while
agent-platform-organization-migrate-scope renders, and an init container
(agent-platform.kagent.migration.scopeProbe) then checks the policy before
migrate starts. The main run passes none, so its template and hash are as
they were.

The Secrets of a private chart registry
(agent-platform.agentManager.registryFiles) are read from the run's own
namespace, the kagent namespace, under the names agent-manager reads in its
own: a pod mounts no Secret of another namespace, and Flux needs both beside
the OCIRepository in the kagent namespace anyway. The chart copies neither.
They are optional, as in agent-manager's own chart: without one the run goes on
as when the registry is unreachable, and its log names the missing file, where
a required one would hold the pod in ContainerCreating until its deadline.
*/}}
{{- define "agent-platform.kagent.migration.podTemplate" -}}
{{- $registryFiles := include "agent-platform.agentManager.registryFiles" .root | fromJsonArray -}}
metadata:
  labels:
    {{- include "agent-platform.kagent.migration.podLabels" .root | nindent 4 }}
spec:
  restartPolicy: Never
  serviceAccountName: {{ .serviceAccountName }}
  securityContext:
    runAsNonRoot: true
    runAsUser: 1000
    runAsGroup: 1000
    seccompProfile:
      type: RuntimeDefault
  {{- with .root.Values.global.imagePullSecrets }}
  imagePullSecrets:
    {{- range . }}
    - name: {{ if kindIs "map" . }}{{ .name }}{{ else }}{{ . }}{{ end }}
    {{- end }}
  {{- end }}
  {{- with .probeNamespace }}
  initContainers:
    {{- include "agent-platform.kagent.migration.scopeProbe" (dict "root" $.root "namespace" .) | nindent 4 }}
  {{- end }}
  containers:
    - name: migrate
      image: {{ .image | quote }}
      args:
        {{- toYaml .args | nindent 8 }}
      env:
        {{- toYaml .env | nindent 8 }}
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
      resources:
        requests:
          cpu: 50m
          memory: 64Mi
          ephemeral-storage: {{ include "agent-platform.hooks.tmpRequest" .root }}
        limits:
          memory: 256Mi
          ephemeral-storage: {{ include "agent-platform.hooks.tmpLimit" .root }}
      volumeMounts:
        - name: tmp
          mountPath: /tmp
        {{- range $registryFiles }}
        - name: {{ .name }}
          mountPath: {{ .dir }}
          readOnly: true
        {{- end }}
  volumes:
    - name: tmp
      emptyDir:
        sizeLimit: {{ include "agent-platform.hooks.tmpLimit" .root }}
    {{- range $registryFiles }}
    - name: {{ .name }}
      secret:
        secretName: {{ .secret }}
        optional: true
        items:
          - key: {{ .key }}
            path: {{ .file }}
    {{- end }}
{{- end -}}

{{/*
The probe of agent-platform-organization-migrate-scope, the init container of
the runs of a connector move while the policy renders (migrate-cronjob.yaml).
The ClusterRole of migrate-rbac.yaml and the policy that holds its writes come
with the same upgrade, and the API server loads a new policy some time after
it is written: a run started in that window would write with the rights and
without the policy. So before migrate starts, the probe asks for a server-side
dry run of a ConfigMap of another name than the reports in the given
namespace (the kagent namespace, where the migration's Role lets the identity
create ConfigMaps), which the policy refuses. Refused by the policy: migrate
starts. Admitted, or refused for another reason: the run stops and writes
nothing. The dry run goes to one API server: on a control plane with several,
another can load the policy later, so a run starts a minute after the upgrade
(UPGRADE.md). The image is the hooks' kubectl (hooks.kubectlImage); agent-manager's
image has no shell. Takes a dict: root, namespace.
*/}}
{{- define "agent-platform.kagent.migration.scopeProbe" -}}
- name: scope-probe
  image: {{ include "agent-platform.hooks.imageRef" .root.Values.hooks.kubectlImage | quote }}
  command: ["/bin/sh", "-eu", "-c"]
  args:
    - |
      probe=agent-manager-moved-connectors-probe
      if out=$(kubectl -n {{ .namespace }} create configmap "$probe" --dry-run=server -o name 2>&1); then
        echo "agent-platform-organization-migrate-scope admitted the ConfigMap $probe in {{ .namespace }} (a server-side dry run, nothing written): the policy that holds this run's writes is not in force yet. The run stops and writes nothing; start it again a minute after the upgrade has applied (UPGRADE.md)." >&2
        exit 1
      fi
      case "$out" in
        *agent-platform-organization-migrate-scope*)
          echo "agent-platform-organization-migrate-scope is in force: $out" ;;
        *)
          echo "the probe of agent-platform-organization-migrate-scope failed for another reason, so the run stops and writes nothing: $out" >&2
          exit 1 ;;
      esac
  env:
    # kubectl keeps its discovery cache under $HOME; the root filesystem is
    # read-only.
    - name: HOME
      value: /tmp
  securityContext:
    allowPrivilegeEscalation: false
    readOnlyRootFilesystem: true
    capabilities:
      drop: ["ALL"]
  resources:
    requests:
      cpu: 10m
      memory: 32Mi
      ephemeral-storage: {{ include "agent-platform.hooks.tmpRequest" .root }}
    limits:
      memory: 128Mi
      ephemeral-storage: {{ include "agent-platform.hooks.tmpLimit" .root }}
  volumeMounts:
    - name: tmp
      mountPath: /tmp
{{- end -}}

{{/*
agent-manager's image for the Job (agentManager.migration.image; the meta
chart sets the tag to the agent-manager release it pins, the floor of
components.agent-manager.versionRange; empty fails the render).
*/}}
{{- define "agent-platform.kagent.migration.image" -}}
{{- $i := .Values.agentManager.migration.image -}}
{{- if not (toString $i.tag) -}}
{{- fail "agentManager.migration.image.tag is empty: the migrate run starts agent-manager's own release; the meta chart sets it to the floor of components.agent-manager.versionRange, a connectivity release of its own names it" -}}
{{- end -}}
{{- printf "%s/%s:%s" $i.registry $i.repository $i.tag -}}
{{- end -}}

{{/*
The start hook's script (migrate-cronjob.yaml): create the run <job> from the
CronJob <cronJob> in <namespace> unless a Job of that name exists — finished,
running or failed, the run of this pod template has been started. Takes a
dict: namespace, cronJob, job, and reportNamespace, where the run writes its
report (its default namespace), named in the message when it is not namespace.
*/}}
{{- define "agent-platform.kagent.migration.startScript" -}}
existing=$(kubectl -n {{ .namespace }} get job {{ .job }} --ignore-not-found -o name)
if [ -n "$existing" ]; then
  echo "{{ .job }} exists: this migration was started; nothing to start"
  exit 0
fi
kubectl -n {{ .namespace }} create job {{ .job }} --from=cronjob/{{ .cronJob }}
echo "{{ .job }} started; its outcome: kubectl -n {{ .namespace }} get job {{ .job }}, the ConfigMap agent-manager-migrate-report{{ if and .reportNamespace (ne .reportNamespace .namespace) }} in {{ .reportNamespace }}{{ end }}"
{{- end -}}

{{/*
Truthy when a range (the argument) admits a release of an agent chart line on
the 3.x values contract (tool approval through default, tools and toolset,
no muster.requireApproval): 3.x, or 4.x, the Agent of kagent 2 on the same
values. Probed as agent-manager's migrate probes it
(agent-platform.agentChart.majors in the meta chart): every version the range
names with its next patch and minor, so each alternative of a `||` range
counts, and per major its .0.0, a late release and the first and a late patch
of every minor below 200.
*/}}
{{- define "agent-platform.kagent.migration.v3Values" -}}
{{- $range := toString . -}}
{{- if and (regexMatch "[0-9]" $range) (not (regexMatch "(^|[\\s|,<>=~^])[A-Za-uwyzA-WYZ]" $range)) -}}
{{- $hit := false -}}
{{- range $major := list "3" "4" -}}
{{- if and (not $hit) (or (semverCompare $range (printf "%s.0.0" $major)) (semverCompare $range (printf "%s.999999.999999" $major))) -}}{{- $hit = true -}}{{- end -}}
{{- range $lit := regexFindAll "[0-9]+(\\.[0-9]+)?(\\.[0-9]+)?" $range -1 -}}
{{- $p := splitList "." $lit -}}
{{- if eq (index $p 0) $major -}}
{{- $min := 0 -}}{{- if gt (len $p) 1 -}}{{- $min = atoi (index $p 1) -}}{{- end -}}
{{- $pat := 0 -}}{{- if gt (len $p) 2 -}}{{- $pat = atoi (index $p 2) -}}{{- end -}}
{{- range $v := list (printf "%s.%d.%d" $major $min $pat) (printf "%s.%d.%d" $major $min (add1 $pat)) (printf "%s.%d.0" $major (add1 $min)) -}}
{{- if and (not $hit) (semverCompare $range $v) -}}{{- $hit = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $n := until 200 -}}
{{- if and (not $hit) (or (semverCompare $range (printf "%s.%d.0" $major $n)) (semverCompare $range (printf "%s.%d.999999" $major $n))) -}}{{- $hit = true -}}{{- end -}}
{{- end -}}
{{- end -}}
{{- if $hit -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Truthy when a run of the migration takes the 2.x -> 3.x path and reads the
organization namespaces (migrate-rbac.yaml): agent-manager.agentChart.semver
(as the run takes it) is a 3.x line, or agentManager.migration.preflightSemver
is, for the dry run before the line moves.
*/}}
{{- define "agent-platform.kagent.migration.v3Line" -}}
{{- $am := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- if or (include "agent-platform.kagent.migration.v3Values" (dig "agentChart" "semver" "2.x" $am)) (include "agent-platform.kagent.migration.v3Values" (dig "migration" "preflightSemver" "" (.Values.agentManager | default dict))) -}}true{{- end -}}
{{- end -}}

{{/*
Truthy while the organizations' cut-over runs: agentManager.migration.cutover
true (a boolean: a string such as "false" fails the render, it would read as
set), agent-manager.agentChart.semver a 3.x line (not the preflight dry run)
and organizations on. Only then the run writes organization releases and its
report there (migrate-rbac.yaml, organizations/migrate-scope.yaml); unset
afterwards, the identity keeps its reads on the 3.x line and no write there.
*/}}
{{- define "agent-platform.kagent.migration.v3Writes" -}}
{{- $am := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- $cutover := dig "migration" "cutover" false (.Values.agentManager | default dict) -}}
{{- if not (or (kindIs "bool" $cutover) (kindIs "invalid" $cutover)) -}}
{{- fail (printf "agentManager.migration.cutover must be the boolean true or false, got the %s %q: only a boolean true grants the migration its organization writes" (kindOf $cutover) (toString $cutover)) -}}
{{- end -}}
{{- if and (eq (toString $cutover) "true") (include "agent-platform.organizations.enabled" .) (include "agent-platform.kagent.migration" .) (include "agent-platform.kagent.migration.v3Values" (dig "agentChart" "semver" "2.x" $am)) -}}true{{- end -}}
{{- end -}}

{{/*
The input of the run by hand of a connector move
(agentManager.migration.connectorMove, giantswarm/giantswarm#39880;
migrate-cronjob.yaml): while the migration renders and movedConnectors names a
connector, a JSON object {movedConnectors, organizationNamespaces,
platformNamespaces}, each a list of non-empty strings without duplicates;
empty otherwise, so nothing of the move renders. platformNamespaces is the
list muster exposes without the namespace segment (its
muster.platformNamespaces), which the meta chart forwards from muster's
release (giantswarm/agent-platform#1696): the runs pass it as
--platform-namespaces, so a move into one of them renames the server:
selectors and keeps every tool: selector. The entries reach agent-manager as
they are: its migrate refuses a malformed one before it reads anything. Fails
on another kind, an empty entry, an organization or platform namespace that
is no namespace name (a DNS label; agent-platform-organization-migrate-scope
names each organization namespace in its rule), organization namespaces while agentPlatformOrganizations is
off (there are none), and organization namespaces while
agent-manager.agentChart.semver is no 3.x line: on the 2.x line migrate's
1.x -> 2.x hop lists the AgentTemplates of every namespace it reads, which the
cut-over's rights (the most the move holds) do not give, so the runs would
fail there before any write.
*/}}
{{- define "agent-platform.kagent.migration.connectorMove" -}}
{{- if include "agent-platform.kagent.migration" . -}}
{{- $cm := dig "connectorMove" dict (.Values.agentManager.migration | default dict) | default dict -}}
{{- if not (kindIs "map" $cm) -}}
{{- fail (printf "agentManager.migration.connectorMove must be a map with movedConnectors, organizationNamespaces and platformNamespaces, got the %s %q" (kindOf $cm) (toString $cm)) -}}
{{- end -}}
{{- $out := dict -}}
{{- range $key := list "movedConnectors" "organizationNamespaces" "platformNamespaces" -}}
{{- $v := dig $key list $cm | default list -}}
{{- if not (kindIs "slice" $v) -}}
{{- fail (printf "agentManager.migration.connectorMove.%s must be a list of non-empty strings, got the %s %q" $key (kindOf $v) (toString $v)) -}}
{{- end -}}
{{- range $v -}}
{{- if or (not (kindIs "string" .)) (not .) -}}
{{- fail (printf "agentManager.migration.connectorMove.%s: every entry is a non-empty string, got the %s %q" $key (kindOf .) (toString .)) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $out $key ($v | uniq) -}}
{{- end -}}
{{- if $out.movedConnectors -}}
{{- range $key := list "organizationNamespaces" "platformNamespaces" -}}
{{- range get $out $key -}}
{{- if or (gt (len .) 63) (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" .)) -}}
{{- fail (printf "agentManager.migration.connectorMove.%s: %q is no namespace name (a DNS label: lower-case letters, digits and '-', at most 63 characters)" $key .) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and $out.organizationNamespaces (not (include "agent-platform.organizations.enabled" .)) -}}
{{- fail (printf "agentManager.migration.connectorMove.organizationNamespaces names %s, but agentPlatformOrganizations is off: there are no organization namespaces; leave the list empty" (join ", " $out.organizationNamespaces)) -}}
{{- end -}}
{{- $line := dig "agentChart" "semver" "2.x" (include "agent-platform.agentManager.chartValues" . | fromJson) | toString -}}
{{- if and $out.organizationNamespaces (not (include "agent-platform.kagent.migration.v3Values" $line)) -}}
{{- fail (printf "agentManager.migration.connectorMove.organizationNamespaces names %s, but the agent chart line (agent-manager.agentChart.semver %q) is not 3.x: there migrate's 1.x -> 2.x hop lists the AgentTemplates of each organization namespace, which the move's rights do not give, so the runs would fail before they write anything; leave the list empty and rename the organizations' server: entries by hand (the dry run reports none of their releases), or move the line to 3.x first" (join ", " $out.organizationNamespaces) $line) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Truthy while the run by hand of a connector move names organization
namespaces (agent-platform.kagent.migration.connectorMove): the migration's
ClusterRole then holds the cut-over's writes, with the move's report in place
of the cut-over's (migrate-rbac.yaml); agent-platform-organization-migrate-scope
holds them to the named namespaces; and the identity reads the organizations'
Kustomizations (agent-platform.kagent.migration.fluxReaderNamespaces).
*/}}
{{- define "agent-platform.kagent.migration.connectorMoveWrites" -}}
{{- with include "agent-platform.kagent.migration.connectorMove" . -}}
{{- if (fromJson .).organizationNamespaces -}}true{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The report ConfigMap of the runs of a connector move (their
--report-configmap), in each namespace they read. It is not the cut-over's
agent-manager-migrate-report: agent-platform-operator reads that one name
(its agentChart.migrationReport) for the ready mark before it moves an
organization's chart source, so a move run never sets or removes that mark,
and it leaves the main run's report alone. The meta chart fails the render
while the operator is set to read this name
(agent-platform.validateConnectorMoveReport).
*/}}
{{- define "agent-platform.kagent.migration.connectorMoveReport" -}}
agent-manager-moved-connectors-report
{{- end -}}

{{/*
Truthy while the migration's ClusterRole holds writes in organization
namespaces: during the cut-over (agent-platform.kagent.migration.v3Writes) or
while a connector move names organization namespaces
(agent-platform.kagent.migration.connectorMoveWrites). Exactly then
agent-platform-organization-migrate-scope renders, and the runs of a move
probe it before they start (agent-platform.kagent.migration.scopeProbe).
*/}}
{{- define "agent-platform.kagent.migration.organizationWrites" -}}
{{- if or (include "agent-platform.kagent.migration.v3Writes" .) (include "agent-platform.kagent.migration.connectorMoveWrites" .) -}}true{{- end -}}
{{- end -}}

{{/*
agent-manager's migrate takes --moved-connectors from 4.4.0-rc.1 on the 4.x
line (giantswarm/agent-manager#637) and from 5.0.0-rc.16 on 5.x
(giantswarm/agent-manager#635). The runs of a connector move pass it as an
argument, so an older migrate fails the run on the unknown flag instead of
renaming nothing; and while agentManager.migration.image.tag reads as a
release version, one below those fails the render here. A tag that does not
read as one (a digest-like or branch name) passes, and so does a branch build
(X.Y.Z-r<branch-hash>t<time>h<sha>): it carries the last release's version
and its prerelease sorts by the hash, so it says nothing about the flag, as
the meta chart reads such a floor. While the runs pass --platform-namespaces
(connectorMove.platformNamespaces not empty), a release below 4.10.0-rc.1 on
4.x (giantswarm/agent-manager#687) or 5.0.0-rc.37 on 5.x
(giantswarm/agent-manager#675) fails the render the same way: its migrate
would fail the run on the unknown flag. Emits nothing.
*/}}
{{- define "agent-platform.kagent.migration.connectorMoveImage" -}}
{{- $tag := toString .Values.agentManager.migration.image.tag -}}
{{- $release := regexFind "^v?[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?(\\+[0-9A-Za-z.-]+)?$" $tag -}}
{{- if and $release (not (regexMatch "^r[0-9a-f]+t[0-9]{14}h[0-9a-f]{7,40}$" (toString (semver $release).Prerelease))) -}}
{{- if not (semverCompare ">=4.4.0-rc.1 <5.0.0-0 || >=5.0.0-rc.16" $release) -}}
{{- fail (printf "agentManager.migration.connectorMove.movedConnectors is set, but the migrate run's agent-manager (agentManager.migration.image.tag %q) has no --moved-connectors: it needs 4.4.0-rc.1 or later on 4.x, 5.0.0-rc.16 or later on 5.x; raise the floor of components.agent-manager.versionRange or set the tag (that starts the main run once, without the moved connectors)" $tag) -}}
{{- end -}}
{{- with (include "agent-platform.kagent.migration.connectorMove" . | default "{}" | fromJson).platformNamespaces -}}
{{- if not (semverCompare ">=4.10.0-rc.1 <5.0.0-0 || >=5.0.0-rc.37" $release) -}}
{{- fail (printf "agentManager.migration.connectorMove.platformNamespaces (%s, muster's platformNamespaces) is set, but the migrate run's agent-manager (agentManager.migration.image.tag %q) has no --platform-namespaces: the runs need 4.10.0-rc.1 or later on 4.x, 5.0.0-rc.37 or later on 5.x; raise the floor of components.agent-manager.versionRange or set the tag (that starts the main run once)" (join ", " .) $tag) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The namespaces where the run reads the Flux Kustomizations that the Flux
labels (kustomize.toolkit.fluxcd.io/name, /namespace) of its releases and
chart sources name, and their GitRepositories, as a JSON list without
duplicates (migrate-rbac.yaml binds get on those two kinds there, nothing
else). agent-manager's migrate counts the labels only where that
Kustomization lists the object in its inventory, and names the repository of
its file from the GitRepository; labels it cannot confirm leave the object
unwritten (giantswarm/agent-manager#546). Empty while the migration is off.
- Every namespace of agentManager.migration.gitopsNamespaces: the GitOps-owned
  agents are applied from there, and the Kustomizations that apply them and
  their GitRepository live there too (the fleet: flux-giantswarm).
- agentPlatformOrganizations.fluxNamespace, where agent-platform-operator
  keeps the organizations' Kustomizations (agents-<name>, public-agents-<name>)
  and their source is the installation's (fluxSource), only while the run
  reads the organization namespaces: the cut-over on the 3.x line
  (agent-platform.kagent.migration.v3Writes), the 3.x preflight on an
  earlier line, or the run by hand of a connector move that names them
  (agent-platform.kagent.migration.connectorMoveWrites); the 3.x line without
  the cut-over leaves them alone
  (AGENT_MANAGER_MIGRATE_ORGANIZATION_NAMESPACES none, migrate-cronjob.yaml).
  And only while the meta chart derives agent-manager's Kustomization reader
  (agentPlatformOrganizations.kustomizationReader: no remote target, where the
  organizations, and so the Flux namespace there, are not proven).
*/}}
{{- define "agent-platform.kagent.migration.fluxReaderNamespaces" -}}
{{- $out := list -}}
{{- if include "agent-platform.kagent.migration" . -}}
{{- $out = .Values.agentManager.migration.gitopsNamespaces | default list -}}
{{- $fluxNs := dig "fluxNamespace" "" (.Values.agentPlatformOrganizations | default dict) -}}
{{- $am := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- $preflight := and (include "agent-platform.kagent.migration.v3Line" .) (not (include "agent-platform.kagent.migration.v3Values" (dig "agentChart" "semver" "2.x" $am))) -}}
{{- $readsOrganizations := or (include "agent-platform.kagent.migration.v3Writes" .) (and (include "agent-platform.organizations.enabled" .) $preflight) (include "agent-platform.kagent.migration.connectorMoveWrites" .) -}}
{{- if and $fluxNs $readsOrganizations (include "agent-platform.organizations.kustomizationReader" . | fromJson).serviceAccount -}}
{{- $out = append $out $fluxNs -}}
{{- end -}}
{{- end -}}
{{- $out | uniq | toJson -}}
{{- end -}}
