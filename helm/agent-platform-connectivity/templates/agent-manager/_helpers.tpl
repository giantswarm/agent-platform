{{/* vim: set filetype=mustache: */}}
{{/*
Helpers of the agent-manager component's wiring (templates/agent-manager/).

Two values blocks feed these templates: agentManager (the umbrella wiring —
route, JWT policy, network policy inputs, guards) and agent-manager (the
component chart's own values: the kagent namespace, the agent chart URL, OAuth,
Service name and port; hyphenated, so reached through index), read here the
way the model-manager templates read theirs — a component release's values
cannot be derived at render time, so the wiring reads what the chart will see.
*/}}

{{/*
Truthy when the agent-manager component is on (components.agent-manager.enabled).
*/}}
{{- define "agent-platform.agentManager.enabled" -}}
{{- include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager") -}}
{{- end -}}

{{/*
The namespace agent-manager opens credential-api operations in for the
installation's own Agents, where the chart binds it to credential-api:manager
and credential-api to credential-api:writer: the platform public namespace
with the organizations on, the kagent namespace without them. Empty unless
agent-manager, credential-api and kagent are on.
*/}}
{{- define "agent-platform.agentManager.credentialApiNamespace" -}}
{{- if and (include "agent-platform.agentManager.enabled" .) (include "agent-platform.optionalComponentEnabled" (dict "root" . "name" "credential-api")) (include "agent-platform.componentEnabled" (dict "root" . "name" "kagent")) -}}
{{- include "agent-platform.platformPublicNamespace" . | default (.Values.kagent.namespaceOverride | default .Release.Namespace) -}}
{{- end -}}
{{- end -}}

{{/*
The component chart's values block, agent-manager (a dict; empty when unset).
*/}}
{{- define "agent-platform.agentManager.chartValues" -}}
{{- index .Values "agent-manager" | default dict | toJson -}}
{{- end -}}

{{/*
The agent-manager Service name. Single source of truth: the umbrella pins
agent-manager.fullnameOverride (values.yaml), which the component chart uses
verbatim for its Service, and the AgentgatewayBackend host and the network
policies target exactly that name — a misconfiguration fails the render
instead of a silent 503.
*/}}
{{- define "agent-platform.agentManager.fullname" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- required "agent-manager.fullnameOverride must be set — the umbrella's route and network policies target this exact Service name" (dig "fullnameOverride" "" $chart) -}}
{{- end -}}

{{/*
The port the agent-manager Service listens on (agent-manager.service.port, default 8080).
*/}}
{{- define "agent-platform.agentManager.servicePort" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- dig "service" "port" 8080 $chart -}}
{{- end -}}

{{/*
The namespace agent-manager creates agents in by default (agent-manager.kagent.namespace).
*/}}
{{- define "agent-platform.agentManager.kagentNamespace" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- dig "kagent" "namespace" "kagent" $chart -}}
{{- end -}}

{{/*
The agent chart's OCI registry (agent-manager.agentChart.ociUrl), the one
destination the service must reach for the chart's versions and values schema,
as a JSON object: host (a name, or an address without brackets), port (443
unless the URL names one) and cidr (the address as a single-address block,
empty for a name: no FQDN selector matches an address).
*/}}
{{- define "agent-platform.agentManager.registry" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- $url := dig "agentChart" "ociUrl" "oci://gsoci.azurecr.io/charts/giantswarm/agent" $chart -}}
{{- if not (regexMatch "^oci://[^/]+/." $url) -}}
{{- fail (printf "agent-manager.agentChart.ociUrl %q is not oci://<registry>[:<port>]/<path>" $url) -}}
{{- end -}}
{{- $parsed := urlParse $url -}}
{{- $host := include "agent-platform.jwks.normalizeHost" $parsed.hostname -}}
{{- $port := regexFind ":[0-9]+$" $parsed.host | trimPrefix ":" | default "443" | int -}}
{{- $cidr := "" -}}
{{- if include "agent-platform.jwks.addrLiteral" $host -}}
{{- $cidr = printf "%s/%s" $host (ternary "128" "32" (contains ":" $host)) -}}
{{- end -}}
{{- dict "host" $host "port" $port "cidr" $cidr | toJson -}}
{{- end -}}

{{/*
The Secrets of the agent chart's registry
(agent-manager.agentChart.registryConfig), as a JSON list of the files a pod
reads them from: env (the variable agent-manager takes the path from), name (of
the volume), secret, key, dir and file. The names, paths and keys are
agent-manager's own chart's. Empty while neither Secret is named.
*/}}
{{- define "agent-platform.agentManager.registryFiles" -}}
{{- $config := dig "agentChart" "registryConfig" dict (include "agent-platform.agentManager.chartValues" . | fromJson) | default dict -}}
{{- $files := list -}}
{{- with $config.secretName -}}
{{- $files = append $files (dict "env" "AGENT_CHART_REGISTRY_CONFIG" "name" "agent-chart-registry" "secret" . "key" ".dockerconfigjson" "dir" "/etc/agent-manager/agent-chart-registry" "file" "config.json") -}}
{{- end -}}
{{- with $config.caSecretName -}}
{{- $files = append $files (dict "env" "AGENT_CHART_REGISTRY_CA_FILE" "name" "agent-chart-registry-ca" "secret" . "key" "ca.crt" "dir" "/etc/agent-manager/agent-chart-registry-ca" "file" "ca.crt") -}}
{{- end -}}
{{- $files | toJson -}}
{{- end -}}

{{/*
Truthy when the component validates the caller's identity itself
(agent-manager.oauth.enabled): the network policies then admit egress to the
identity provider.
*/}}
{{- define "agent-platform.agentManager.oauthEnabled" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- if dig "oauth" "enabled" false $chart }}true{{ end -}}
{{- end -}}

{{/*
The identity provider the component validates tokens with: dex or google, as
the chart resolves it (agent-manager.oauth.authorizationServer.upstream.type,
else the deprecated agent-manager.oauth.provider, else global.identity.type,
else dex).
*/}}
{{- define "agent-platform.agentManager.openIDProviderType" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- dig "oauth" "authorizationServer" "upstream" "type" "" $chart | default (dig "oauth" "provider" "" $chart) | default .Values.global.identity.type | default "dex" -}}
{{- end -}}

{{/*
The issuer URL the component validates tokens against: the dex provider's
agent-manager.oauth.authorizationServer.upstream.issuer, else the deprecated
agent-manager.oauth.dex.issuerURL, else global.identity.issuerUrl (the chart's
own fallbacks). Empty for the google provider (whose public endpoints
agent-platform.openIDProviderHosts names from the provider alone) and when neither is set.
*/}}
{{- define "agent-platform.agentManager.openIDProviderIssuer" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- if eq (include "agent-platform.agentManager.openIDProviderType" .) "dex" -}}
{{- dig "oauth" "authorizationServer" "upstream" "issuer" "" $chart | default (dig "oauth" "dex" "issuerURL" "" $chart) | default .Values.global.identity.issuerUrl -}}
{{- end -}}
{{- end -}}

{{/*
The public hostname of the agent-manager route: the override when set, else
agentgateway.<global.domain> — the same hostname as the kagent controller route.
*/}}
{{- define "agent-platform.agentManager.hostname" -}}
{{- $route := .Values.agentManager.route -}}
{{- include "agent-platform.hostname" (dict "ctx" . "prefix" "agentgateway" "override" $route.hostname "key" "agentManager.route.hostname") -}}
{{- end -}}

{{/*
Labels of every object the umbrella renders for the component.
*/}}
{{- define "agent-platform.agentManager.labels" -}}
{{ include "labels.common" . }}
app.kubernetes.io/component: agent-manager
{{- end -}}

{{/*
The selector labels of the agent-manager pods, as the component chart stamps
them (app.kubernetes.io/name from its chart name or nameOverride). The
component runs as its own release, so it is selected by name only, not by a
release-scoped instance label — like the muster policies.
Rendered as YAML mapping entries; the caller provides the indentation.
*/}}
{{- define "agent-platform.agentManager.podSelector" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
app.kubernetes.io/name: {{ dig "nameOverride" "" $chart | default "agent-manager" }}
{{- end -}}

{{/*
The egress rules to the agent chart's sources — the OCI registry
(agent-manager.agentChart.ociUrl's host; versions, values schema), the storage
front the registry redirects blob downloads to (gsoci.azurecr.io answers a
chart blob GET with a redirect to *.blob.core.windows.net, which a policy that
names the registry alone drops) and the GitHub API skill discovery and pinning
read from — on 443, the registry on its own port when the URL names one, in the
flavor's own dialect. One definition for every pod
that reads the chart: the agent-manager Deployment and the cut-over Job
(templates/kagent/migrate-*.yaml) admit exactly the same destinations
(giantswarm/agent-platform#433: the Job's policy named the registry and GitHub
only, and the migration rewrote nothing on a Cilium installation).
cilium: the registry host and agentManager.networkPolicy.egress.fqdns by name,
agentManager.networkPolicy.egress.cidrs by address. A registry on another port,
or named by its address, gets a rule of its own, so that its port opens to it
alone. kubernetes: vanilla NetworkPolicy selects addresses, never names — the
cidrs when set, else every public destination (0.0.0.0/0 minus
networkPolicy.kubernetes.worldExcludedCIDRs). A registry named by its address
gets a rule of its own; the port of one named by a host opens to those same
destinations, the narrowest this flavor can say.
Rendered as YAML list items; the caller provides the indentation.
*/}}
{{- define "agent-platform.agentManager.chartSourcesEgress.cilium" -}}
{{- $egress := .Values.agentManager.networkPolicy.egress -}}
{{- $registry := include "agent-platform.agentManager.registry" . | fromJson -}}
{{- $names := $egress.fqdns | default list -}}
{{- if or $registry.cidr (ne (int $registry.port) 443) -}}
# The agent chart's registry (agent-manager.agentChart.ociUrl), on its port.
- {{ if $registry.cidr }}toCIDR:
    - {{ $registry.cidr | quote }}
  {{- else }}toFQDNs:
    - matchName: {{ $registry.host }}
  {{- end }}
  toPorts:
    - ports:
        - port: {{ $registry.port | int | quote }}
          protocol: TCP
{{ else -}}
{{- $names = prepend $names (dict "matchName" $registry.host) -}}
{{- end -}}
{{- if $names -}}
- toFQDNs:
    {{- range $names }}
    - {{ toYaml . | nindent 6 | trim }}
    {{- end }}
  toPorts:
    - ports:
        - port: "443"
          protocol: TCP
{{- end }}
{{- with $egress.cidrs }}
- toCIDR:
    {{- toYaml . | nindent 4 }}
  toPorts:
    - ports:
        - port: "443"
          protocol: TCP
{{- end }}
{{- end -}}

{{- define "agent-platform.agentManager.chartSourcesEgress.kubernetes" -}}
{{- $egress := .Values.agentManager.networkPolicy.egress -}}
{{- $registry := include "agent-platform.agentManager.registry" . | fromJson -}}
{{- $ports := list 443 -}}
{{- if $registry.cidr -}}
# The agent chart's registry (agent-manager.agentChart.ociUrl), on its port.
- to:
    - ipBlock:
        cidr: {{ $registry.cidr | quote }}
  ports:
    - port: {{ $registry.port | int }}
      protocol: TCP
{{ else if ne (int $registry.port) 443 -}}
{{- $ports = append $ports (int $registry.port) -}}
{{- end -}}
{{- if $egress.cidrs -}}
# The chart registry and GitHub by address (agentManager.networkPolicy.egress.cidrs).
- to:
    {{- range $egress.cidrs }}
    - ipBlock:
        cidr: {{ . | quote }}
    {{- end }}
  ports:
    {{- range $ports }}
    - port: {{ . }}
      protocol: TCP
    {{- end }}
{{- else -}}
# The chart registry, its storage front and GitHub: every public destination.
- to:
    - ipBlock:
        cidr: 0.0.0.0/0
        except: {{ toYaml .Values.networkPolicy.kubernetes.worldExcludedCIDRs | nindent 10 }}
  ports:
    {{- range $ports }}
    - port: {{ . }}
      protocol: TCP
    {{- end }}
{{- end }}
{{- end -}}

{{/*
The Secrets agents clone private GitLab skills with, agent-manager.skills.gitHosts,
as a JSON list of {host, secret}: the host as a skillsGitAuthSecretRefs entry of
the agent chart spells it, in lower case, with its port, the default port 443
listed with and without.
Usage: include "agent-platform.agentManager.skillsCloneSecrets" . | fromJsonArray
*/}}
{{- define "agent-platform.agentManager.skillsCloneSecrets" -}}
{{- $out := list -}}
{{- range (dig "skills" "gitHosts" list (include "agent-platform.agentManager.chartValues" . | fromJson)) -}}
{{- $host := (urlParse .url).host | lower | trimSuffix ":443" -}}
{{- $out = append $out (dict "host" $host "secret" .cloneSecretName) -}}
{{- if not (regexMatch ":[0-9]+$" $host) -}}
{{- $out = append $out (dict "host" (printf "%s:443" $host) "secret" .cloneSecretName) -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/*
agent-manager's egress to the GitLab instances of agent-manager.skills.gitHosts,
which it asks whether the token agents clone with is still accepted: each on
its URL's port. cilium: the host by name, or by address when the URL names one.
kubernetes: vanilla NetworkPolicy selects no names, so the port opens to the
public destinations, agentManager.networkPolicy.egress.cidrs and
networkPolicy.additionalEgressCIDRs, where a private instance's address goes.
Rendered as YAML list items; the caller provides the indentation.
Usage: include "agent-platform.agentManager.skillsGitHostsEgress" (dict "ctx" $ "flavor" "cilium")
*/}}
{{- define "agent-platform.agentManager.skillsGitHostsEgress" -}}
{{- $values := .ctx.Values -}}
{{- $flavor := .flavor -}}
{{- range (dig "skills" "gitHosts" list (include "agent-platform.agentManager.chartValues" .ctx | fromJson)) }}
{{- $parsed := urlParse .url -}}
{{- $host := include "agent-platform.jwks.normalizeHost" ($parsed.hostname | default "") -}}
{{- $port := regexFind ":[0-9]+$" ($parsed.host | default "") | trimPrefix ":" | default "443" | int -}}
{{- $cidr := "" -}}
{{- if include "agent-platform.jwks.addrLiteral" $host -}}
{{- $cidr = printf "%s/%s" $host (ternary "128" "32" (contains ":" $host)) -}}
{{- end }}
# {{ $host }}: the state of the token agents clone its skills with.
{{- if eq $flavor "cilium" }}
- {{ if $cidr }}toCIDR:
    - {{ $cidr | quote }}
  {{- else }}toFQDNs:
    - matchName: {{ $host | quote }}
  {{- end }}
  toPorts:
    - ports:
        - port: {{ $port | quote }}
          protocol: TCP
{{- else }}
- to:
    {{- if $cidr }}
    - ipBlock:
        cidr: {{ $cidr | quote }}
    {{- else }}
    - ipBlock:
        cidr: 0.0.0.0/0
        except: {{ toYaml $values.networkPolicy.kubernetes.worldExcludedCIDRs | nindent 10 }}
    {{- range concat ($values.agentManager.networkPolicy.egress.cidrs | default list) ($values.networkPolicy.additionalEgressCIDRs | default list) }}
    - ipBlock:
        cidr: {{ . | quote }}
    {{- end }}
    {{- end }}
  ports:
    - port: {{ $port }}
      protocol: TCP
{{- end }}
{{- end }}
{{- end -}}

{{/*
The user agent-manager's ServiceAccount authenticates as:
system:serviceaccount:<namespace>:<name>, the namespace agentManager.namespace
(which the meta chart sets when the manager's release is not in this
release's namespace), else this release's, the name as the component chart
chooses it (agent-manager.serviceAccount.name, else
agent-manager.fullnameOverride, or `default` when serviceAccount.create is
false).
*/}}
{{- define "agent-platform.agentManager.serviceAccountUser" -}}
{{- $chart := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- $name := dig "serviceAccount" "name" "" $chart -}}
{{- if dig "serviceAccount" "create" true $chart -}}
{{- $name = $name | default (include "agent-platform.agentManager.fullname" .) -}}
{{- else -}}
{{- $name = $name | default "default" -}}
{{- end -}}
{{- printf "system:serviceaccount:%s:%s" (dig "namespace" "" (.Values.agentManager | default dict) | default .Release.Namespace) $name -}}
{{- end -}}

{{/*
The installation's skills credential as agent-manager's chart names it, a
JSON object {current, previous}: with agent-manager.skills.mintGitAuthSecret
the minted <fullname>-skills-token, the installation's own name, and its
earlier name tenant-credential-<fullname>-skills-token, otherwise
agent-manager.skills.gitAuthSecretName; agent-manager.skills.previousGitAuthSecretNames
are earlier names in either case. The migrate run moves every release naming
an earlier name to the current one; the credential-refs admission refuses
every one of them in an Organization's namespace.
*/}}
{{- define "agent-platform.agentManager.skillsGitAuth" -}}
{{- $am := include "agent-platform.agentManager.chartValues" . | fromJson -}}
{{- $current := dig "skills" "gitAuthSecretName" "" $am -}}
{{- $previous := list -}}
{{- if dig "skills" "mintGitAuthSecret" false $am -}}
{{- $fullname := include "agent-platform.agentManager.fullname" . -}}
{{- $current = printf "%s-skills-token" $fullname -}}
{{- $previous = append $previous (printf "tenant-credential-%s-skills-token" $fullname) -}}
{{- end -}}
{{- range (dig "skills" "previousGitAuthSecretNames" list $am) -}}
{{- if and (ne . $current) (not (has . $previous)) -}}
{{- $previous = append $previous . -}}
{{- end -}}
{{- end -}}
{{- dict "current" $current "previous" $previous | toJson -}}
{{- end -}}
