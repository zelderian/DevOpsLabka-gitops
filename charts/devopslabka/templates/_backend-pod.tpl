{{- define "devopslabka.backend.podTemplate" -}}
template:
  metadata:
    labels:
      {{- include "devopslabka.selectorLabels" . | nindent 6 }}
      app.kubernetes.io/component: backend
    annotations:
      checksum/config: {{ include (print $.Template.BasePath "/backend-configmap.yaml") . | sha256sum }}
  spec:
    containers:
      - name: backend
        image: "{{ .Values.backend.image.repository }}:{{ include "devopslabka.imageTag" . }}"
        imagePullPolicy: {{ .Values.image.pullPolicy }}
        ports:
          - name: http
            containerPort: 8080
        env:
          - name: FAIL_RATE
            value: {{ .Values.backend.failRate | quote }}
        envFrom:
          - configMapRef:
              name: {{ include "devopslabka.fullname" . }}-backend-config
          - secretRef:
              name: {{ include "devopslabka.secretName" . }}
        resources:
          {{- toYaml .Values.backend.resources | nindent 10 }}
        startupProbe:
          httpGet: {path: /health, port: http}
          periodSeconds: 5
          failureThreshold: 30
        readinessProbe:
          httpGet: {path: /health, port: http}
          periodSeconds: 5
          failureThreshold: 3
        livenessProbe:
          httpGet: {path: /health, port: http}
          periodSeconds: 10
          failureThreshold: 3
{{- end }}
