{{- define "dvtee-signer.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "dvtee-signer.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else if contains (include "dvtee-signer.name" .) .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name (include "dvtee-signer.name" .) | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{- define "dvtee-signer.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{ include "dvtee-signer.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "dvtee-signer.selectorLabels" -}}
app.kubernetes.io/name: {{ include "dvtee-signer.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* DNS names the generated TLS certificate must carry, so in-cluster clients can verify it. */}}
{{- define "dvtee-signer.tlsSans" -}}
{{- $fn := include "dvtee-signer.fullname" . -}}
{{- $ns := .Release.Namespace -}}
{{- $sans := list "localhost" "127.0.0.1" $fn (printf "%s.%s" $fn $ns) (printf "%s.%s.svc" $fn $ns) (printf "%s.%s.svc.cluster.local" $fn $ns) -}}
{{- concat $sans .Values.tls.extraSans | uniq | join "," -}}
{{- end }}
