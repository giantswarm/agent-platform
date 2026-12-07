{{/*
Trusted issuer discovery and JWKS destinations, with their URL ports.
Service destinations select only that Service's backends. Explicit identity
provider peers supply backend ports when Service port translation needs them.
*/}}
{{- define "agent-platform.oauth.trustedIssuerEgress" -}}
{{- $ctx := .ctx -}}
{{- $component := .component -}}
{{- $flavor := .flavor -}}
{{- $chart := index $ctx.Values $component | default dict -}}
{{- $main := include "agent-platform.openIDProviderHosts" (dict "provider" .provider "issuerUrl" .issuerUrl) | fromJsonArray -}}
{{- $mainPort := 443 -}}
{{- if and (eq .provider "dex") (not (include "agent-platform.openIDProvider.isGoogle" .issuerUrl)) -}}
{{- $mainURL := urlParse (toString (.issuerUrl | default "")) -}}
{{- $mainPort = regexFind ":[0-9]+$" ($mainURL.host | default "") | trimPrefix ":" | default "443" | int -}}
{{- end -}}
{{- $configured := dig "identityProvider" "inClusterPeers" nil $ctx.Values.networkPolicy -}}
{{- $rules := dict -}}
{{- $issuers := dig "oauth" "resourceServer" "trustedIssuers" list $chart -}}
{{- if and (eq $flavor "kubernetes") .issuerUrl }}{{ $issuers = append $issuers (dict "issuer" .issuerUrl) }}{{ end -}}
{{- range $index, $entry := $issuers -}}
{{- range $field := list "issuer" "jwksURI" -}}
{{- $url := urlParse (toString (dig $field "" $entry)) -}}
{{- $host := include "agent-platform.jwks.normalizeHost" ($url.hostname | default "") -}}
{{- if $host -}}
{{- if include "agent-platform.jwks.addrLiteral" $host -}}
{{- fail (printf "%s.oauth.resourceServer.trustedIssuers[%d].%s names an address (%s): the network policy reaches a trusted issuer by name; use its DNS name" $component $index $field $host) -}}
{{- end -}}
{{- $port := regexFind ":[0-9]+$" ($url.host | default "") | trimPrefix ":" | default (ternary "80" "443" (eq $url.scheme "http")) | int -}}
{{- if or (lt $port 1) (gt $port 65535) -}}
{{- fail (printf "%s.oauth.resourceServer.trustedIssuers[%d].%s has an invalid port" $component $index $field) -}}
{{- end -}}
{{- $rule := dict -}}
{{- $ports := list $port -}}
{{- if include "agent-platform.jwks.inCluster" $host -}}
{{- $labels := splitList "." $host -}}
{{- $namespace := index $labels 1 -}}
{{- if and (eq $flavor "kubernetes") (kindIs "invalid" $configured) -}}
{{- fail (printf "%s issuer Service %s requires networkPolicy.identityProvider.inClusterPeers with namespaces and backend ports: Kubernetes NetworkPolicy cannot select a Service" $component $host) -}}
{{- end -}}
{{- if not (kindIs "invalid" $configured) -}}
{{- $ports = list -}}
{{- end -}}
{{- $_ := set $rule "toServices" (list (dict "k8sService" (dict "serviceName" (first $labels) "namespace" $namespace))) -}}
{{- else if and (eq $flavor "kubernetes") (ne $port 443) -}}
{{- $_ := set $rule "to" (list (dict "ipBlock" (dict "cidr" "0.0.0.0/0" "except" $ctx.Values.networkPolicy.kubernetes.worldExcludedCIDRs))) -}}
{{- else if and (eq $flavor "cilium") (not (and (eq $port $mainPort) (has $host $main))) -}}
{{- $_ := set $rule "toFQDNs" (list (dict "matchName" $host)) -}}
{{- end -}}
{{- if and $rule $ports -}}
{{- $portRules := list -}}
{{- range ($ports | uniq | sortAlpha) -}}
{{- $portRules = append $portRules (dict "port" (ternary (toString .) (int .) (eq $flavor "cilium")) "protocol" "TCP") -}}
{{- end -}}
{{- if eq $flavor "cilium" -}}
{{- $_ := set $rule "toPorts" (list (dict "ports" $portRules)) -}}
{{- else -}}
{{- $_ := set $rule "ports" $portRules -}}
{{- end -}}
{{- $_ := set $rules (toJson $rule) $rule -}}
{{- end -}}

{{- end -}}
{{- end -}}
{{- end -}}
{{- range (keys $rules | sortAlpha) }}
- {{ get $rules . | toYaml | nindent 2 | trim }}
{{- end -}}
{{- end -}}
