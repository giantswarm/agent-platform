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
