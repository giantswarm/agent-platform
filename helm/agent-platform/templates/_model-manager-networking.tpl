{{- define "agent-platform.modelManager.enabled" -}}
{{- include "agent-platform.componentEnabled" (dict "root" . "name" "model-manager") -}}
{{- end -}}

{{- define "agent-platform.modelManager.chartValues" -}}
{{- index .Values "model-manager" | default dict | toJson -}}
{{- end -}}

{{- define "agent-platform.modelManager.servicePort" -}}
{{- $chart := include "agent-platform.modelManager.chartValues" . | fromJson -}}
{{- dig "service" "port" 8080 $chart -}}
{{- end -}}

{{- define "agent-platform.componentMetricsPort" -}}
{{- if dig "observability" "metrics" "enabled" true . -}}
{{- dig "observability" "metrics" "port" 9464 . | int -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.modelManager.kserveOn" -}}
{{- if or (include "agent-platform.modelManager.hasBackend" (dict "root" . "name" "kserve")) (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "cluster-manager")) "true") }}true{{ end -}}
{{- end -}}

{{- define "agent-platform.modelManager.workloadClusters" -}}
{{- $wc := dig "networkPolicy" "workloadClusters" dict .Values.modelManager -}}
{{- $at := "modelManager.networkPolicy.workloadClusters" -}}
{{- if not $wc -}}
{{- $wc = dig "networkPolicy" "workloadClusters" dict .Values.clusterManager -}}
{{- $at = "clusterManager.networkPolicy.workloadClusters" -}}
{{- end -}}
{{- $fqdns := include "agent-platform.workloadClusterFQDNs" (dict "wc" $wc "at" $at) | fromJsonArray -}}
{{- dict "fqdns" $fqdns "cidrs" (dig "cidrs" list $wc) "ports" (dig "ports" (list 443 6443) $wc) | toJson -}}
{{- end -}}

{{- define "agent-platform.modelManager.oauthEnabled" -}}
{{- $chart := include "agent-platform.modelManager.chartValues" . | fromJson -}}
{{- if dig "oauth" "enabled" false $chart }}true{{ end -}}
{{- end -}}

{{- define "agent-platform.tokenExchangeEndpoint" -}}
{{- $broker := dict -}}
{{- $endpoint := dig "github" "oauth" "tokenExchange" "tokenEndpoint" "" .chart -}}
{{- $url := $endpoint | default (dig "github" "tokenExchange" "tokenEndpoint" "" .chart) -}}
{{- if and .oauthOn $url -}}
{{- $key := printf "%s.github.%stokenExchange.tokenEndpoint" .component (ternary "oauth." "" (not (empty $endpoint))) -}}
{{- if not (regexMatch "^https://[^/]+" $url) -}}
{{- fail (printf "%s requires an HTTPS broker endpoint" $key) -}}
{{- end -}}
{{- $parsed := urlParse $url -}}
{{- $host := include "agent-platform.endpoint.normalizeHost" ($parsed.hostname | default "") -}}
{{- if or (include "agent-platform.endpoint.inCluster" $host) (and (not (include "agent-platform.endpoint.addrLiteral" $host)) (lt (len (splitList "." $host)) 3)) -}}
{{- fail (printf "%s names an in-cluster or search-expanded Service: use the broker's external hostname or address" $key) -}}
{{- end -}}
{{- $port := regexFind ":[0-9]+$" ($parsed.host | default "") | trimPrefix ":" | default "443" | int -}}
{{- $broker = dict "host" $host "port" $port "cidr" "" -}}
{{- if include "agent-platform.endpoint.addrLiteral" $host -}}
{{- $_ := set $broker "cidr" (printf "%s/%s" $host (ternary "128" "32" (contains ":" $host))) -}}
{{- end -}}
{{- end -}}
{{- $broker | toJson -}}
{{- end -}}

{{- define "agent-platform.modelManager.hostTargets" -}}
{{- $root := .root -}}
{{- $key := .key -}}
{{- $chart := include "agent-platform.modelManager.chartValues" $root | fromJson -}}
{{- $out := list -}}
{{- range $name := include "agent-platform.modelManager.backends" $root | fromJsonArray -}}
{{- if has $name (list "ollama" "lemonade" "lmstudio") -}}
{{- $address := dig $name $key "" $chart | default (dig $name "endpoint" "" $chart) -}}

{{- if regexMatch "^https?://[^/]+" $address -}}
{{- $out = append $out (merge (dict "backend" $name) (include "agent-platform.modelManager.endpointTarget" $address | fromJson)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{- define "agent-platform.modelManager.serves" -}}
{{- if and (include "agent-platform.modelManager.enabled" .) (or (include "agent-platform.modelServing.enabled" .) (include "agent-platform.modelManager.kserveOn" .)) }}true{{ end -}}
{{- end -}}

{{- define "agent-platform.modelManager.servingNamespace" -}}
{{- if include "agent-platform.modelServing.enabled" . }}{{ include "agent-platform.modelServing.namespace" . }}{{ else }}{{ dig "kserve" "namespace" "" (include "agent-platform.modelManager.chartValues" . | fromJson) | default "model-serving" }}{{ end -}}
{{- end -}}

{{- define "agent-platform.modelServing.podShape" -}}
{{- $np := .Values.modelServing.networkPolicy -}}
{{- $llmisvc := dict "name" "llmisvc-workload" "kind" "LLMInferenceService" "nameLabel" "app.kubernetes.io/name" "runtimeContainer" "main" "port" (int $np.llmisvcWorkload.port) -}}
{{- $components := list "llminferenceservice-workload" "llminferenceservice-workload-prefill" "llminferenceservice-workload-leader" "llminferenceservice-workload-worker" "llminferenceservice-workload-leader-prefill" "llminferenceservice-workload-worker-prefill" -}}
{{- $_ := set $llmisvc "matchExpressions" (list (dict "key" "app.kubernetes.io/component" "operator" "In" "values" $components) (dict "key" "app.kubernetes.io/part-of" "operator" "In" "values" (list "llminferenceservice"))) -}}
{{- $_ := set $llmisvc "multiNodeExpressions" (list (dict "key" "app.kubernetes.io/component" "operator" "In" "values" (list "llminferenceservice-workload-leader" "llminferenceservice-workload-worker" "llminferenceservice-workload-leader-prefill" "llminferenceservice-workload-worker-prefill")) (dict "key" "app.kubernetes.io/part-of" "operator" "In" "values" (list "llminferenceservice"))) -}}
{{- $llmisvc | toJson -}}
{{- end -}}

{{- define "agent-platform.networkPolicyFlavor" -}}
{{- include "agent-platform.shape.networkPolicyFlavor" . -}}
{{- end -}}

{{- define "agent-platform.tokenExchangeEndpoint.egress" -}}
{{- $root := .root -}}
{{- $cidrs := .cidrs | default list -}}
{{- with .broker -}}
{{- if eq (include "agent-platform.networkPolicyFlavor" $root) "cilium" -}}
- {{ if .cidr }}toCIDR:
    - {{ .cidr | quote }}
  {{- else }}toFQDNs:
    - matchName: {{ .host | quote }}
  {{- end }}
  toPorts:
    - ports:
        - port: {{ .port | quote }}
          protocol: TCP
{{- else -}}
- to:
    - ipBlock:
        {{- if .cidr }}
        cidr: {{ .cidr | quote }}
        {{- else }}
        cidr: 0.0.0.0/0
        except: {{ toYaml $root.Values.networkPolicy.kubernetes.worldExcludedCIDRs | nindent 10 }}
    {{- range concat $cidrs $root.Values.networkPolicy.additionalEgressCIDRs }}
    - ipBlock:
        cidr: {{ . | quote }}
    {{- end }}
        {{- end }}
  ports:
    - port: {{ .port | int }}
      protocol: TCP
{{- end -}}
{{- end -}}
{{- end -}}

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

{{- define "agent-platform.modelManager.openIDProviderType" -}}
{{- $chart := include "agent-platform.modelManager.chartValues" . | fromJson -}}
{{- dig "oauth" "authorizationServer" "openIDProvider" "type" "" $chart | default .Values.global.identity.type | default "dex" -}}
{{- end -}}

{{- define "agent-platform.modelManager.openIDProviderIssuer" -}}
{{- $chart := include "agent-platform.modelManager.chartValues" . | fromJson -}}
{{- if eq (include "agent-platform.modelManager.openIDProviderType" .) "dex" -}}
{{- dig "oauth" "authorizationServer" "openIDProvider" "issuer" "" $chart | default .Values.global.identity.issuerUrl -}}
{{- end -}}
{{- end -}}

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
{{- $host := include "agent-platform.endpoint.normalizeHost" ($url.hostname | default "") -}}
{{- if $host -}}
{{- if include "agent-platform.endpoint.addrLiteral" $host -}}
{{- fail (printf "%s.oauth.resourceServer.trustedIssuers[%d].%s names an address (%s): the network policy reaches a trusted issuer by name; use its DNS name" $component $index $field $host) -}}
{{- end -}}
{{- $port := regexFind ":[0-9]+$" ($url.host | default "") | trimPrefix ":" | default (ternary "80" "443" (eq $url.scheme "http")) | int -}}
{{- if or (lt $port 1) (gt $port 65535) -}}
{{- fail (printf "%s.oauth.resourceServer.trustedIssuers[%d].%s has an invalid port" $component $index $field) -}}
{{- end -}}
{{- $rule := dict -}}
{{- $ports := list $port -}}
{{- if include "agent-platform.endpoint.inCluster" $host -}}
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

{{- define "agent-platform.openIDProviderEgress.kubernetes" -}}
{{- range dig "identityProvider" "inClusterPeers" list .Values.networkPolicy }}
- to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ .namespace }}
      {{- with .matchLabels }}
      podSelector:
        matchLabels:
          {{- toYaml . | nindent 10 }}
      {{- end }}
  ports:
    {{- range .ports }}
    - port: {{ . | int }}
      protocol: TCP
    {{- end }}
{{- end -}}
{{- end -}}

{{- define "agent-platform.modelManager.hasBackend" -}}
{{- if has .name (include "agent-platform.modelManager.backends" .root | fromJsonArray) }}true{{ end -}}
{{- end -}}

{{- define "agent-platform.workloadClusterFQDNs" -}}
{{- $presets := dict "aws" (list (dict "matchPattern" "*.*.elb.amazonaws.com")) -}}
{{- $provider := dig "provider" "" .wc -}}
{{- if and $provider (not (hasKey $presets $provider)) -}}
{{- fail (printf "%s.provider %q: want one of %s, or empty for none" .at $provider (keys $presets | sortAlpha | join ", ")) -}}
{{- end -}}
{{- concat (dig "fqdns" list .wc) (get $presets $provider | default list) | toJson -}}
{{- end -}}

{{- define "agent-platform.endpoint.normalizeHost" -}}
{{- . | toString | lower | trimSuffix "." -}}
{{- end -}}

{{- define "agent-platform.endpoint.inCluster" -}}
{{- $labels := splitList "." (include "agent-platform.endpoint.normalizeHost" .) -}}
{{- if ge (len $labels) 3 -}}
{{- if eq (index $labels 2) "svc" -}}
{{- $tail := join "." (slice $labels 3 (len $labels)) -}}
{{- if or (eq $tail "") (eq $tail "cluster") (eq $tail "cluster.local") -}}true{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.endpoint.addrLiteral" -}}
{{- $host := include "agent-platform.endpoint.normalizeHost" . | trimPrefix "[" | trimSuffix "]" -}}
{{- if or (contains ":" $host) (regexMatch "^[0-9]+([.][0-9]+){3}$" $host) -}}true{{- end -}}
{{- end -}}

{{- define "agent-platform.modelManager.backends" -}}
{{- $chart := include "agent-platform.modelManager.chartValues" . | fromJson -}}
{{- $list := dig "backends" (list) $chart -}}
{{- $one := dig "backend" "" $chart -}}
{{- if $list }}{{ $list | toJson }}{{ else if $one }}{{ list $one | toJson }}{{ else }}[]{{ end -}}
{{- end -}}

{{- define "agent-platform.modelManager.endpointTarget" -}}
{{- $url := urlParse . -}}
{{- $hostport := $url.host | default "" -}}
{{- $host := $url.hostname | default "" | trimPrefix "[" | trimSuffix "]" -}}
{{- $port := 80 -}}
{{- if eq $url.scheme "https" }}{{- $port = 443 -}}{{- end -}}
{{- if regexMatch `^(\[[^]]+\]|[^:]+):[0-9]+$` $hostport -}}
{{- $port = regexFind "[0-9]+$" $hostport | int -}}
{{- end -}}
{{- if or (lt $port 1) (gt $port 65535) -}}
{{- fail "model-manager backend endpoint port must be between 1 and 65535" -}}
{{- end -}}
{{- $isIP := not (empty (include "agent-platform.endpoint.addrLiteral" $host)) -}}
{{- $cidr := "" -}}
{{- if $isIP }}{{ $cidr = printf "%s/%d" $host (ternary 128 32 (contains ":" $host)) }}{{ end -}}
{{- dict "host" $host "port" $port "isIP" $isIP "cidr" $cidr | toJson -}}
{{- end -}}

{{- define "agent-platform.modelServing.enabled" -}}
{{- include "agent-platform.optionalComponentEnabled" (dict "root" . "name" "modelServing") -}}
{{- end -}}

{{- define "agent-platform.modelServing.namespace" -}}
{{- .Values.modelServing.namespace.name | default .Release.Namespace -}}
{{- end -}}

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

{{- define "agent-platform.openIDProvider.isGoogle" -}}
{{- if eq (include "agent-platform.urlHost" . | lower) "accounts.google.com" -}}true{{- end -}}
{{- end -}}

{{- define "agent-platform.openIDProviderHosts" -}}
{{- if or (eq (.provider | default "dex") "google") (include "agent-platform.openIDProvider.isGoogle" .issuerUrl) -}}
{{- list "accounts.google.com" "www.googleapis.com" "openidconnect.googleapis.com" "oauth2.googleapis.com" | toJson -}}
{{- else -}}
{{- $hosts := list -}}
{{- with (include "agent-platform.urlHost" .issuerUrl) }}{{- $hosts = list . -}}{{- end -}}
{{- $hosts | toJson -}}
{{- end -}}
{{- end -}}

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
{{- $host := include "agent-platform.endpoint.normalizeHost" ($url.hostname | default "") -}}
{{- if include "agent-platform.endpoint.inCluster" $host -}}
{{- $port := regexFind ":[0-9]+$" ($url.host | default "") | trimPrefix ":" | default (ternary "80" "443" (eq $url.scheme "http")) | int -}}
{{- $peers = append $peers (dict "namespace" (index (splitList "." $host) 1) "serviceName" (first (splitList "." $host)) "ports" (list $port)) -}}
{{- end -}}
{{- end -}}
{{- $peers | toJson -}}
{{- end -}}

{{- define "agent-platform.optionalComponentEnabled" -}}
{{- if hasKey (.root.Values.components | default dict) .name -}}
{{- include "agent-platform.componentEnabled" . -}}
{{- end -}}
{{- end -}}

{{- define "agent-platform.urlHost" -}}
{{- if . -}}
{{- $u := urlParse . -}}
{{- regexReplaceAll ":[0-9]+$" ($u.host | default "") "" -}}
{{- end -}}
{{- end -}}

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

{{- define "agent-platform.route.toDataPlane" -}}
{{- if not .parentRefs -}}
{{- include "agent-platform.edgeIsDataPlane" .ctx -}}
{{- end -}}
{{- end -}}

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

{{- define "agent-platform.route.envoyPeer" -}}
{{- dict "app.kubernetes.io/name" "envoy" "gateway.envoyproxy.io/owning-gateway-name" .name "gateway.envoyproxy.io/owning-gateway-namespace" .namespace | toJson -}}
{{- end -}}

{{- define "agent-platform.edgeIsDataPlane" -}}
{{- if .Values.gatewayApi.gateway.create -}}true{{- end -}}
{{- end -}}

{{- define "agent-platform.route.envoyProxyNamespace" -}}
{{- dig "envoyGateway" "proxyNamespace" "envoy-gateway-system" (.ctx.Values.networkPolicy | default dict) | default .namespace -}}
{{- end -}}

{{- define "agent-platform.modelManager.networkPolicyRules" -}}
{{- if and (include "agent-platform.modelManager.enabled" .) .Values.networkPolicy.enabled }}
{{- $mm := .Values.modelManager }}
{{- $chart := include "agent-platform.modelManager.chartValues" . | fromJson }}

{{- $kserveOn := include "agent-platform.modelManager.kserveOn" . }}
{{- $wc := include "agent-platform.modelManager.workloadClusters" . | fromJson }}
{{- $oauthOn := include "agent-platform.modelManager.oauthEnabled" . }}
{{- $broker := include "agent-platform.tokenExchangeEndpoint" (dict "chart" $chart "oauthOn" $oauthOn "component" "model-manager") | fromJson }}

{{- $directGitHub := or (dig "github" "oauth" "client" "id" "" $chart) (dig "githubOAuth" "provider" "" $chart) (dig "github" "oauthClient" "existingSecret" "" $chart) }}
{{- $commitOn := or (dig "github" "enabled" false $chart) $directGitHub (dig "github" "oauth" "tokenExchange" "tokenEndpoint" "" $chart) }}

{{- $peers := $mm.networkPolicy.ingress.additionalPeers }}
{{- range $peers }}
{{- if or (not (kindIs "map" .)) (not .) }}
{{- fail (printf "modelManager.networkPolicy.ingress.additionalPeers: every item is a non-empty pod label map (matchLabels), e.g. {app.kubernetes.io/name: backstage}; got %v" .) }}
{{- end }}
{{- end }}
{{- $hf := $mm.networkPolicy.huggingFace }}
{{- $reg := deepCopy $mm.networkPolicy.registry }}
{{- $mirror := include "agent-platform.mirror.registry" . }}
{{- if $mirror }}
{{- $onSource := false }}
{{- range ($reg.fqdns | default list) }}
{{- if eq (toString (get . "matchName")) (include "agent-platform.mirror.source" $) }}{{ $onSource = true }}{{ end }}
{{- end }}
{{- if $onSource }}
{{- $hostPort := splitList ":" $mirror }}
{{- $port := 443 }}
{{- if gt (len $hostPort) 1 }}{{ $port = last $hostPort | int }}{{ end }}
{{- $_ := set $reg "fqdns" (list (dict "matchName" (first $hostPort))) }}
{{- $_ := set $reg "ports" (list $port) }}
{{- end }}
{{- end }}

{{- $regPorts := $reg.ports | default (list 443) }}
{{- $egress := $mm.networkPolicy.egress }}

{{- $registered := $mm.networkPolicy.registeredBackends | default list }}

{{- $servers := include "agent-platform.modelManager.hostTargets" (dict "root" . "key" "endpoint") | fromJsonArray }}

{{- $readsServing := include "agent-platform.modelManager.serves" . }}
{{- $servingNs := include "agent-platform.modelManager.servingNamespace" . }}
{{- $shape := include "agent-platform.modelServing.podShape" . | fromJson }}
{{- $credentialNamespace := dig "credential-api" "targetNamespace" "agent-platform-credential-api" .Values.components }}
{{- /* Egress follows the port of the in-cluster URL model-manager calls
(agent-platform.credentialApi.managerURL): this context's components carry no
versionRange. */ -}}
{{- $credentialURL := dig "credentials" "apiURL" "" $chart }}
{{- $credentialPort := regexFind "[0-9]+$" $credentialURL }}
{{- $credentialAPI := and (has $credentialPort (list "8080" "8081")) (eq $credentialURL (printf "http://credential-api.%s.svc:%s" $credentialNamespace $credentialPort)) }}

{{- if eq (include "agent-platform.networkPolicyFlavor" .) "cilium" }}
ciliumNetworkPolicy:
  enabled: true
  egress:
    {{- with $broker }}
    {{- include "agent-platform.tokenExchangeEndpoint.egress" (dict "root" $ "broker" . "cidrs" $egress.cidrs) | nindent 4 }}
    {{- end }}
    {{- with include "agent-platform.componentOtlpEgress" (dict "chart" $chart "who" "model-manager's traces go to" "flavor" "cilium") }}
    {{- . | nindent 4 }}
    {{- end }}
    - toEntities:
        - kube-apiserver
    {{- if $credentialAPI }}
    - toEndpoints:
        - matchLabels:
            app.kubernetes.io/name: credential-api
            io.kubernetes.pod.namespace: {{ $credentialNamespace | quote }}
      toPorts:
        - ports:
            - port: {{ $credentialPort | quote }}
              protocol: TCP
    {{- end }}
    {{- if $oauthOn }}
    {{- include "agent-platform.openIDProviderEgress.cilium" (dict "ctx" $ "provider" (include "agent-platform.modelManager.openIDProviderType" .) "issuerUrl" (include "agent-platform.modelManager.openIDProviderIssuer" .)) | trim | nindent 4 }}
    {{- include "agent-platform.oauth.trustedIssuerEgress" (dict "ctx" . "flavor" "cilium" "component" "model-manager" "provider" (include "agent-platform.modelManager.openIDProviderType" .) "issuerUrl" (include "agent-platform.modelManager.openIDProviderIssuer" .)) | nindent 4 }}
    {{- $musterUrl := dig "muster" "oauth" "server" "baseUrl" "" (.Values.muster | default dict) }}
    {{- if and $musterUrl (eq (include "agent-platform.componentEnabled" (dict "root" . "name" "muster")) "true") }}
    {{- with include "agent-platform.modelManager.endpointTarget" $musterUrl | fromJson }}
    # muster's Client ID Metadata Document, fetched on sign-in: muster's
    # client_id is its URL (muster.muster.oauth.server.baseUrl).
    {{- if .isIP }}
    - toCIDR:
        - {{ .cidr }}
    {{- else }}
    - toFQDNs:
        - matchName: {{ .host }}
    {{- end }}
      toPorts:
        - ports:
            - port: {{ .port | quote }}
              protocol: TCP
    {{- end }}
    {{- end }}
    {{- end }}
    {{- if $kserveOn }}
    {{- with $hf.fqdns }}
    - toFQDNs:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    {{- end }}
    {{- with $hf.cidrs }}
    - toCIDR:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    {{- end }}
    {{- with $reg.fqdns }}
    - toFQDNs:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            {{- range $regPorts }}
            - port: {{ . | toString | quote }}
              protocol: TCP
            {{- end }}
    {{- end }}
    {{- with $reg.cidrs }}
    - toCIDR:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            {{- range $regPorts }}
            - port: {{ . | toString | quote }}
              protocol: TCP
            {{- end }}
    {{- end }}
    {{- with $wc.fqdns }}
    - toFQDNs:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            {{- range $wc.ports }}
            - port: {{ . | toString | quote }}
              protocol: TCP
            {{- end }}
    {{- end }}
    {{- with $wc.cidrs }}
    - toCIDR:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            {{- range $wc.ports }}
            - port: {{ . | toString | quote }}
              protocol: TCP
            {{- end }}
    {{- end }}
    {{- end }}
    {{- if $readsServing }}
    - toEndpoints:
        - matchLabels:
            io.kubernetes.pod.namespace: {{ $servingNs }}
          matchExpressions:
            {{- toYaml $shape.matchExpressions | nindent 12 }}
      toPorts:
        - ports:
            - port: {{ $shape.port | quote }}
              protocol: TCP
    {{- end }}
    {{- if $commitOn }}
    - toFQDNs:
        - matchName: api.github.com
        {{- if $directGitHub }}
        - matchName: github.com
        {{- end }}
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    {{- end }}
    {{- with $egress.fqdns }}
    - toFQDNs:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    {{- end }}
    {{- with $egress.cidrs }}
    - toCIDR:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    {{- end }}
    {{- with .Values.networkPolicy.additionalEgressCIDRs }}
    - toCIDR:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    {{- end }}
    {{- with .Values.networkPolicy.additionalEgressFQDNs }}
    - toFQDNs:
        {{- toYaml . | nindent 8 }}
      toPorts:
        - ports:
            - port: "443"
              protocol: TCP
    {{- end }}
    {{- range $server := $servers }}
    {{- if $server.isIP }}
    - toCIDR:
        - {{ $server.cidr }}
      toPorts:
        - ports:
            - port: {{ $server.port | quote }}
              protocol: TCP
    {{- else }}
    - toFQDNs:
        - matchName: {{ $server.host }}
      toPorts:
        - ports:
            - port: {{ $server.port | quote }}
              protocol: TCP
    - toEntities:
        - cluster
      toPorts:
        - ports:
            - port: {{ $server.port | quote }}
              protocol: TCP
    {{- end }}
    {{- end }}
    {{- range $registered }}
    {{- if .cidr }}
    - toCIDR:
        - {{ .cidr }}
      toPorts:
        - ports:
            - port: {{ .port | int | quote }}
              protocol: TCP
    {{- else }}
    - toFQDNs:
        - matchName: {{ .fqdn }}
      toPorts:
        - ports:
            - port: {{ .port | int | quote }}
              protocol: TCP
    - toEntities:
        - cluster
      toPorts:
        - ports:
            - port: {{ .port | int | quote }}
              protocol: TCP
    {{- end }}
    {{- end }}
{{- else }}
networkPolicy:
  enabled: true
  egress:
    {{- with $broker }}
    {{- include "agent-platform.tokenExchangeEndpoint.egress" (dict "root" $ "broker" . "cidrs" $egress.cidrs) | nindent 4 }}
    {{- end }}
    {{- with include "agent-platform.componentOtlpEgress" (dict "chart" $chart "who" "model-manager's traces go to" "flavor" "kubernetes") }}
    {{- . | nindent 4 }}
    {{- end }}
    - to:
        - ipBlock:
            cidr: {{ .Values.networkPolicy.kubernetes.apiServerCIDR | quote }}
      ports:
        - port: 443
          protocol: TCP
        - port: 6443
          protocol: TCP
    {{- if $credentialAPI }}
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: {{ $credentialNamespace | quote }}
          podSelector:
            matchLabels:
              app.kubernetes.io/name: credential-api
      ports:
        - port: {{ $credentialPort | int }}
          protocol: TCP
    {{- end }}
    {{- if $readsServing }}
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: {{ $servingNs }}
          podSelector:
            matchExpressions:
              {{- toYaml $shape.matchExpressions | nindent 14 }}
      ports:
        - port: {{ $shape.port }}
          protocol: TCP
    {{- end }}
    {{- if and $kserveOn $hf.cidrs }}
    - to:
        {{- range $hf.cidrs }}
        - ipBlock:
            cidr: {{ . | quote }}
        {{- end }}
      ports:
        - port: 443
          protocol: TCP
    {{- end }}
    {{- if $kserveOn }}
    - to:
        {{- range ($wc.cidrs | default (list "0.0.0.0/0")) }}
        - ipBlock:
            cidr: {{ . | quote }}
            {{- if eq . "0.0.0.0/0" }}
            except: {{ toYaml $.Values.networkPolicy.kubernetes.worldExcludedCIDRs | nindent 14 }}
            {{- end }}
        {{- end }}
      ports:
        {{- range $wc.ports }}
        - port: {{ . | int }}
          protocol: TCP
        {{- end }}
    {{- end }}
    {{- if and $kserveOn $reg.cidrs }}
    - to:
        {{- range $reg.cidrs }}
        - ipBlock:
            cidr: {{ . | quote }}
        {{- end }}
      ports:
        {{- range $regPorts }}
        - port: {{ . | int }}
          protocol: TCP
        {{- end }}
    {{- end }}
    {{- if or $oauthOn (and $kserveOn (not (and $hf.cidrs $reg.cidrs))) }}
    - to:
        - ipBlock:
            cidr: 0.0.0.0/0
            except: {{ toYaml .Values.networkPolicy.kubernetes.worldExcludedCIDRs | nindent 14 }}
      ports:
        - port: 443
          protocol: TCP
    {{- end }}
    {{- if $oauthOn }}
    {{- include "agent-platform.openIDProviderEgress.kubernetes" . | nindent 4 }}
    {{- include "agent-platform.oauth.trustedIssuerEgress" (dict "ctx" . "flavor" "kubernetes" "component" "model-manager" "provider" (include "agent-platform.modelManager.openIDProviderType" .) "issuerUrl" (include "agent-platform.modelManager.openIDProviderIssuer" .)) | nindent 4 }}
    {{- end }}
    {{- with $egress.cidrs }}
    - to:
        {{- range . }}
        - ipBlock:
            cidr: {{ . | quote }}
        {{- end }}
      ports:
        - port: 443
          protocol: TCP
    {{- end }}
    {{- with .Values.networkPolicy.additionalEgressCIDRs }}
    - to:
        {{- range . }}
        - ipBlock:
            cidr: {{ . | quote }}
        {{- end }}
      ports:
        - port: 443
          protocol: TCP
    {{- end }}
    {{- range $server := $servers }}
    {{- if $server.isIP }}
    - to:
        - ipBlock:
            cidr: {{ $server.cidr }}
      ports:
        - port: {{ $server.port | int }}
          protocol: TCP
    {{- else }}
    - to:
        - ipBlock:
            cidr: 0.0.0.0/0
      ports:
        - port: {{ $server.port | int }}
          protocol: TCP
    {{- end }}
    {{- end }}
    {{- range $registered }}
    - to:
        - ipBlock:
            cidr: {{ .cidr | quote }}
      ports:
        - port: {{ .port | int }}
          protocol: TCP
    {{- end }}
{{- end }}
{{- end }}
{{- end -}}

{{- define "agent-platform.modelManager.networkPolicyValues" -}}
{{- $rules := include "agent-platform.modelManager.networkPolicyRules" . | fromYaml | default dict -}}
{{- $chart := index .Values "model-manager" | default dict -}}
{{- $values := dict -}}
{{- range $key := list "networkPolicy" "ciliumNetworkPolicy" -}}
{{- $policy := get $rules $key | default (dict "enabled" false) -}}
{{- $own := get $chart $key | default dict -}}
{{- if $policy.enabled -}}
{{- $_ := set $policy "egress" (concat ($policy.egress | default list) ($own.egress | default list)) -}}
{{- $peers := $.Values.modelManager.networkPolicy.ingress.additionalPeers | default list -}}
{{- if or $peers (hasKey $own "ingress") -}}
{{- $ingress := list -}}
{{- if hasKey $own "ingress" -}}
{{- $ingress = $own.ingress -}}
{{- else if eq $key "ciliumNetworkPolicy" -}}
{{- $ingress = list
  (dict "fromEndpoints" (list
    (dict "matchLabels" (dict "app.kubernetes.io/name" "muster" "io.kubernetes.pod.namespace" $.Release.Namespace))
    (dict "matchLabels" (dict "app.kubernetes.io/name" "agentgateway" "io.kubernetes.pod.namespace" $.Release.Namespace)))
    "toPorts" (list (dict "ports" (list (dict "port" "http" "protocol" "TCP")))))
  (dict "fromEndpoints" (list (dict "matchLabels" (dict "io.kubernetes.pod.namespace" "kube-system" "app.kubernetes.io/name" "alloy" "app.kubernetes.io/instance" "alloy-metrics")))
    "toPorts" (list (dict "ports" (list (dict "port" "metrics" "protocol" "TCP"))))) -}}
{{- else -}}
{{- $ingress = list
  (dict "from" (list
    (dict "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "muster")))
    (dict "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "agentgateway"))))
    "ports" (list (dict "port" "http" "protocol" "TCP")))
  (dict "from" (list (dict "namespaceSelector" (dict "matchLabels" (dict "kubernetes.io/metadata.name" "kube-system")) "podSelector" (dict "matchLabels" (dict "app.kubernetes.io/name" "alloy" "app.kubernetes.io/instance" "alloy-metrics"))))
    "ports" (list (dict "port" "metrics" "protocol" "TCP"))) -}}
{{- end -}}
{{- range $peer := $peers -}}
{{- if eq $key "ciliumNetworkPolicy" -}}
{{- $ingress = append $ingress (dict "fromEndpoints" (list (dict "matchLabels" (mergeOverwrite (deepCopy $peer) (dict "io.kubernetes.pod.namespace" $.Release.Namespace)))) "toPorts" (list (dict "ports" (list (dict "port" "http" "protocol" "TCP"))))) -}}
{{- else -}}
{{- $ingress = append $ingress (dict "from" (list (dict "podSelector" (dict "matchLabels" $peer))) "ports" (list (dict "port" "http" "protocol" "TCP"))) -}}
{{- end -}}
{{- end -}}
{{- $_ := set $policy "ingress" $ingress -}}
{{- end -}}
{{- end -}}
{{- $_ := set $values $key $policy -}}
{{- end -}}
{{- toJson $values -}}
{{- end -}}
