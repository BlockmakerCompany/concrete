{{/*
charts/concrete/templates/_helpers.tpl — naming, labels and shared spec builders
*/}}

{{/* Chart name, possibly release-qualified */}}
{{- define "concrete.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "concrete.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "concrete.labels" -}}
app.kubernetes.io/name: {{ include "concrete.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/component: engine
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 }}
{{- end -}}

{{- define "concrete.selectorLabels" -}}
app.kubernetes.io/name: {{ include "concrete.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{/* Headless mesh service FQDN used by CONCRETE_MESH_HOST.
The engine sends absolute (dot-terminated) DNS queries, so bare short
names would be NXDOMAIN outside the cluster zone — the chart must inject
the full <svc>.<ns>.svc.cluster.local form (CoreDNS answers it with the
Ready Pod IPs of the Headless Service). */}}
{{- define "concrete.meshHost" -}}
{{- $svc := printf "%s-mesh" (include "concrete.fullname" .) -}}
{{- if .Values.mesh.host -}}
{{- .Values.mesh.host -}}
{{- else -}}
{{- printf "%s.%s.svc.cluster.local" $svc .Release.Namespace -}}
{{- end -}}
{{- end -}}

{{/* Container security context; adds NET_BIND_SERVICE when port < 1024 */}}
{{- define "concrete.securityContext" -}}
{{- $ctx := deepCopy .Values.securityContext -}}
{{- if lt (.Values.port | int) 1024 -}}
{{- $caps := default (dict) $ctx.capabilities -}}
{{- $add := list "NET_BIND_SERVICE" -}}
{{- if $caps.add -}}{{- $add = concat $caps.add $add -}}{{- end -}}
{{- $_ := set $caps "add" $add -}}
{{- $_ := set $ctx "capabilities" $caps -}}
{{- end -}}
{{- toYaml $ctx -}}
{{- end -}}

{{/* Engine environment variables per mode */}}
{{- define "concrete.env" -}}
- name: CONCRETE_PORT
  value: {{ .Values.port | quote }}
- name: CONCRETE_LOG
  value: {{ .Values.logLevel | quote }}
- name: CONCRETE_MAX_SEQ_JUMP
  value: {{ .Values.maxSeqJump | quote }}
{{- if eq .Values.mode "mesh" }}
- name: CONCRETE_MESH_HOST
  value: {{ include "concrete.meshHost" . | quote }}
- name: CONCRETE_DNS_INTERVAL
  value: {{ .Values.mesh.interval | quote }}
{{- end }}
{{- end -}}

{{/* Engine container ports */}}
{{- define "concrete.ports" -}}
- name: ingest
  containerPort: {{ .Values.port }}
  protocol: UDP
- name: trigger
  containerPort: {{ add (.Values.port | int) 1 }}
  protocol: UDP
{{- end -}}

{{/* Optional debug sidecar (shares the Pod IPC namespace by default) */}}
{{- define "concrete.debugSidecar" -}}
{{- if .Values.debugSidecar.enabled }}
- name: shm-debug
  image: {{ .Values.debugSidecar.image | quote }}
  command: ["sleep", "infinity"]
  resources:
    requests:
      cpu: 10m
      memory: 8Mi
  securityContext:
    allowPrivilegeEscalation: false
    readOnlyRootFilesystem: true
    capabilities:
      drop: ["ALL"]
  volumeMounts:
    - name: shm
      mountPath: /dev/shm
      readOnly: true
{{- end }}
{{- end -}}
