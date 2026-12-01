{{/* The principal backends muster's allowlists gain for organization principals.
The keys arrived with muster 5.67.0-rc.48, and older charts have a closed schema. */}}
{{- define "agent-platform.muster.principalBackendValues" -}}
{{- $out := dict -}}
{{- $needs := include "agent-platform.muster.principalBackendsFloor" . -}}
{{- $floor := include "agent-platform.semverRangeFloor" .Values.components.muster.versionRange -}}
{{- if and $floor (ge ((semver $floor).Compare (semver $needs)) 0) (dig "muster" "oauth" "server" "organizationPrincipals" list .Values.muster) -}}
{{- $out = include "agent-platform.muster.principalBackends" . | fromJson -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/* Add the Service URLs and matching pod destinations to the installation's allowlists. */}}
{{- define "agent-platform.muster.principalBackends" -}}
{{- $out := dict -}}
{{- $backends := list -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "agent-manager") -}}
{{- $am := index .Values "agent-manager" -}}
{{- $ns := dig "agent-manager" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- if (index .Values.components "agent-manager").inKagentNamespace -}}{{- $ns = include "agent-platform.kagent.namespace" . -}}{{- end -}}
{{- /* agent-manager's MCPServer uses its fullname, Service port and mcp.path.
Its Service targets the container's named http port (8080). */ -}}
{{- $url := printf "http://%s.%s.svc.cluster.local:%v%s" ($am.fullnameOverride | default "agent-manager" | trunc 63 | trimSuffix "-") $ns (dig "service" "port" 8080 $am) (dig "mcp" "path" "/mcp" $am) -}}
{{- $labels := dict "app.kubernetes.io/name" ($am.nameOverride | default "agent-manager" | trunc 63 | trimSuffix "-") "app.kubernetes.io/instance" "agent-manager" -}}
{{- $backends = append $backends (dict "audience" "agent-manager" "url" $url "peer" (dict "namespace" $ns "podLabels" $labels "port" 8080)) -}}
{{- end -}}
{{- if include "agent-platform.componentEnabled" (dict "root" . "name" "beekeeper") -}}
{{- $ns := dig "beekeeper" "targetNamespace" "" .Values.components | default (include "agent-platform.targetNamespace" .) -}}
{{- if .Values.components.beekeeper.inKagentNamespace -}}{{- $ns = include "agent-platform.kagent.namespace" . -}}{{- end -}}
{{- $port := dig "service" "port" 8080 (.Values.beekeeper | default dict) -}}
{{- $url := printf "http://beekeeper.%s.svc.cluster.local:%v/mcp" $ns $port -}}
{{- $labels := dict "app.kubernetes.io/name" "beekeeper" "app.kubernetes.io/instance" "beekeeper" -}}
{{- $backends = append $backends (dict "audience" "beekeeper" "url" $url "peer" (dict "namespace" $ns "podLabels" $labels "port" $port)) -}}
{{- end -}}
{{- if $backends -}}
{{- $audiences := list -}}
{{- $byName := dict -}}
{{- range dig "muster" "oauth" "server" "principalAudiences" list .Values.muster -}}
{{- if not (hasKey $byName .audience) -}}
{{- $entry := deepCopy . -}}
{{- $_ := set $byName .audience $entry -}}
{{- $audiences = append $audiences $entry -}}
{{- else -}}
{{- $entry := get $byName .audience -}}
{{- $_ := set $entry "urls" (uniq (concat $entry.urls .urls)) -}}
{{- end -}}
{{- end -}}
{{- $peers := dig "networkPolicy" "principalAudienceServers" list .Values.muster -}}
{{- range $backends -}}
{{- $entry := get $byName .audience -}}
{{- if not $entry -}}
{{- $entry = dict "audience" .audience "urls" list -}}
{{- $audiences = append $audiences $entry -}}
{{- end -}}
{{- $_ := set $entry "urls" (uniq (append $entry.urls .url)) -}}
{{- $peers = append $peers .peer -}}
{{- end -}}
{{- $_ := set $out "muster" (dict "oauth" (dict "server" (dict "principalAudiences" $audiences))) -}}
{{- /* Normalize Helm's numeric types before comparing peer target ports. */ -}}
{{- $_ := set $out "networkPolicy" (dict "principalAudienceServers" (uniq ($peers | toJson | fromJsonArray))) -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}
