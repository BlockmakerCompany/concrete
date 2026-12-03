{{/*
Pod template builder shared by Deployment / StatefulSet / DaemonSet.
The /dev/shm volume source differs per topology:
  mesh + sidecar : emptyDir(medium: Memory, sizeLimit)
  daemonset      : hostPath (/dev/shm is tmpfs on the worker)
*/}}
{{- define "concrete.podTemplate" -}}
metadata:
  labels:
    {{- include "concrete.selectorLabels" . | nindent 4 }}
spec:
  {{- with .Values.podSecurityContext }}
  securityContext:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.affinity }}
  affinity:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.nodeSelector }}
  nodeSelector:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  {{- with .Values.tolerations }}
  tolerations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  containers:
    - name: concrete
      image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
      imagePullPolicy: {{ .Values.image.pullPolicy }}
      {{- with (include "concrete.securityContext" .) }}
      securityContext:
        {{- . | nindent 8 }}
      {{- end }}
      env:
        {{- include "concrete.env" . | nindent 8 }}
      ports:
        {{- include "concrete.ports" . | nindent 8 }}
      resources:
        {{- toYaml .Values.resources | nindent 8 }}
      volumeMounts:
        - name: shm
          mountPath: /dev/shm
    {{- include "concrete.debugSidecar" . | nindent 4 }}
  volumes:
    - name: shm
      {{- if eq .Values.mode "daemonset" }}
      hostPath:
        path: {{ .Values.daemonset.hostShmPath }}
        type: DirectoryOrCreate
      {{- else }}
      emptyDir:
        medium: Memory
        sizeLimit: {{ .Values.shm.sizeLimit }}
      {{- end }}
{{- end -}}
