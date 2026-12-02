{{/*
Expand the name of the chart.
*/}}
{{- define "istio-config.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "istio-config.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- printf "%s" $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "istio-config.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
app.kubernetes.io/name: {{ include "istio-config.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/* Keep retired namespace configuration available without emitting resources there. */}}
{{- define "istio-config.activeAppNamespaces" -}}
{{- $active := dict -}}
{{- range $key, $namespace := .Values.appNamespaces -}}
{{- if not (has $namespace $.Values.retiredNamespaces) -}}
{{- $_ := set $active $key $namespace -}}
{{- end -}}
{{- end -}}
{{- toJson $active -}}
{{- end -}}
