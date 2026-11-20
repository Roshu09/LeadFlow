{{/* Labels every object carries. */}}
{{- define "leadflow.labels" -}}
app.kubernetes.io/part-of: leadflow
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{/* The version string the running API reports: explicit value, else the API image tag. */}}
{{- define "leadflow.version" -}}
{{ .Values.version | default .Values.api.image.tag }}
{{- end }}
