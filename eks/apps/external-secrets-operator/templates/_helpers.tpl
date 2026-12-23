{{/*
Build the complete Vault Enterprise namespace.
*/}}
{{- define "external-secrets-operator.vaultNamespace" -}}
{{- $prefix := .root.Values.vault.namespacePrefix | default "" | trimSuffix "/" -}}
{{- $namespace := required "vaultNamespace is required" .vaultNamespace | trimPrefix "/" -}}
{{- if $prefix -}}
{{- printf "%s/%s" $prefix $namespace -}}
{{- else -}}
{{- $namespace -}}
{{- end -}}
{{- end -}}

{{/*
Return consumer-specific audiences when configured.
Otherwise use defaults.audiences.
*/}}
{{- define "external-secrets-operator.audiences" -}}
{{- $audiences := .consumerAuth.audiences | default .root.Values.defaults.audiences | default (list "https://kubernetes.default.svc") -}}
{{- toYaml $audiences -}}
{{- end -}}
