{{- define "releases.app" }}
{{- $version := required (printf "no version for %s in %s: add it to releases.baseline.%s" .app .ns .env) .version }}
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ printf "%s.%s.%s" .app .ns .cluster }}
  namespace: {{ .v.gitopsNamespace }}
  labels:
    release/app: {{ .app }}
    release/env: {{ .env }}
    release/version: {{ $version | quote }}
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: {{ .v.project }}
  sources:
    - repoURL: {{ .v.chartRegistry }}
      chart: {{ .app }}
      targetRevision: {{ $version | quote }}
      helm:
        releaseName: {{ .app }}
        ignoreMissingValueFiles: true    # these two override files are optional
        valueFiles:
          - $config/values/{{ .env }}/{{ .app }}.yml
          - $config/values/{{ .ns }}/{{ .app }}.yml
    - repoURL: {{ .v.configRepoURL }}
      targetRevision: {{ .v.revision }}
      ref: config
  destination:
    server: {{ .v.server }}
    namespace: {{ .ns }}
  syncPolicy:
    {{- if not (has .env .v.manualSyncEnvs) }}
    automated:
      prune: true
      selfHeal: true
    {{- end }}
    syncOptions:
      - CreateNamespace=true
{{- end }}
