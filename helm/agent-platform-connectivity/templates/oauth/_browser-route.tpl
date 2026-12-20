{{- define "agent-platform.oauth.browserRoute" -}}
{{- $root := .ctx -}}
{{- $component := .component -}}
{{- $route := .route -}}
{{- with $route.hostname }}
{{- $backendNamespace := $route.namespace | default $root.Release.Namespace }}
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: {{ printf "%s-%s" $root.Release.Name $component }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include "labels.common" $root | nindent 4 }}
    app.kubernetes.io/component: {{ $component }}
spec:
  parentRefs:
    - name: {{ $root.Values.gateway.name }}
      namespace: {{ $root.Release.Namespace }}
      group: gateway.networking.k8s.io
      kind: Gateway
      {{- if include "agent-platform.edgeIsDataPlane" $root }}
      sectionName: https
      {{- end }}
  hostnames:
    - {{ . | quote }}
  rules:
    - matches:
        {{- range $route.pathPrefixes | default (list ($route.pathPrefix | default "/")) }}
        - path:
            type: PathPrefix
            value: {{ . | quote }}
        {{- end }}
      {{- with (include "agent-platform.routeTimeouts" $root) }}
      {{- . | nindent 6 }}
      {{- end }}
      backendRefs:
        - name: {{ $route.service }}
          port: {{ $route.port }}
          {{- if ne $backendNamespace $root.Release.Namespace }}
          namespace: {{ $backendNamespace }}
          {{- end }}
{{- if ne $backendNamespace $root.Release.Namespace }}
---
apiVersion: gateway.networking.k8s.io/v1beta1
kind: ReferenceGrant
metadata:
  name: {{ printf "%s-%s" $root.Release.Name $component }}
  namespace: {{ $backendNamespace }}
  labels:
    {{- include "labels.common" $root | nindent 4 }}
spec:
  from:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      namespace: {{ $root.Release.Namespace }}
  to:
    - group: ""
      kind: Service
      name: {{ $route.service }}
{{- end }}
{{- if not (include "agent-platform.edgeIsDataPlane" $root) }}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: {{ printf "%s-%s-public" $root.Release.Name $component }}
  namespace: {{ $root.Release.Namespace }}
  labels:
    {{- include "labels.common" $root | nindent 4 }}
    app.kubernetes.io/component: {{ $component }}
spec:
  parentRefs:
    {{- include "agent-platform.parentRefs" (dict "ctx" $root "override" ($root.Values.ingress.parentRefs | default list) "key" "ingress.parentRefs") | nindent 4 }}
  hostnames:
    - {{ . | quote }}
  rules:
    - matches:
        {{- range $route.pathPrefixes | default (list ($route.pathPrefix | default "/")) }}
        - path:
            type: PathPrefix
            value: {{ . | quote }}
        {{- end }}
      {{- with (include "agent-platform.routeTimeouts" $root) }}
      {{- . | nindent 6 }}
      {{- end }}
      backendRefs:
        - name: {{ $root.Values.gateway.name }}
          port: 8080
{{- end }}
{{- end }}
{{- end }}
