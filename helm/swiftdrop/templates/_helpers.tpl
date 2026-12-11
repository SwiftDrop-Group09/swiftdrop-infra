{{/*
Chart name and release metadata helpers.
*/}}
{{- define "swiftdrop.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "swiftdrop.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Standard Helm metadata labels. Placed ONLY on metadata.labels and
spec.template.metadata.labels (never inside spec.selector.matchLabels).
*/}}
{{- define "swiftdrop.labels" -}}
helm.sh/chart: {{ include "swiftdrop.chart" . }}
app.kubernetes.io/name: {{ include "swiftdrop.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: swiftdrop
{{- end -}}

{{/*
Immutable pod selector labels. Kept strictly as `app: <service>` so existing
Kustomize workloads can be adopted without immutable selector conflicts.
Expects dict: (dict "app" "<service-name>")
*/}}
{{- define "swiftdrop.selectorLabels" -}}
app: {{ .app }}
{{- end -}}

{{/*
Pod template labels combine the immutable `app` selector label with Helm metadata.
Expects dict: (dict "root" $ "app" "<service-name>")
*/}}
{{- define "swiftdrop.podLabels" -}}
app: {{ .app }}
{{ include "swiftdrop.labels" .root }}
{{- end -}}

{{/*
Render image reference with per-service tag/repository override falling back to global.imagePrefix + global.imageTag.
Expects dict: (dict "root" $ "image" .Values.services.identity.image)
*/}}
{{- define "swiftdrop.image" -}}
{{- $tag := .image.tag | default .root.Values.global.imageTag -}}
{{- $repo := .image.repository | default (printf "%s%s" .root.Values.global.imagePrefix .image.name) -}}
{{- printf "%s:%s" $repo $tag -}}
{{- end -}}

{{/*
Render imagePullPolicy with per-service override falling back to global.imagePullPolicy.
Expects dict: (dict "root" $ "image" .Values.services.identity.image)
*/}}
{{- define "swiftdrop.imagePullPolicy" -}}
{{- .image.pullPolicy | default .root.Values.global.imagePullPolicy -}}
{{- end -}}

{{/*
Render sorted ConfigMap key-value pairs as quoted strings (omitting null overrides).
Expects map: .Values.services.<name>.config
*/}}
{{- define "swiftdrop.configMapData" -}}
{{- $cfg := . -}}
{{- range $key := keys $cfg | sortAlpha }}
  {{- $val := index $cfg $key }}
  {{- if not (kindIs "invalid" $val) }}
  {{ $key }}: {{ $val | toString | quote }}
  {{- end }}
{{- end }}
{{- end -}}

{{/*
Fail-closed guard: block insecure gRPC transport in Production (and block
AllowInsecureJwks in Production unless pointing to internal identity-service).
Expects dict: (dict "service" "<name>" "config" .Values.services.<name>.config)
*/}}
{{- define "swiftdrop.guardProductionSecurity" -}}
{{- $env := index .config "ASPNETCORE_ENVIRONMENT" | default "" -}}
{{- if eq $env "Production" -}}
  {{- range $flag := list "MerchantIntegration__AllowInsecureTransport" "Merchant__Orders__Delivery__AllowInsecureTransport" -}}
    {{- if eq (index $.config $flag | default "false" | toString | lower) "true" -}}
      {{- fail (printf "Security policy violation: %s cannot be 'true' when %s ASPNETCORE_ENVIRONMENT is 'Production'." $flag $.service) -}}
    {{- end -}}
  {{- end -}}
  {{- if eq (index .config "Identity__Tokens__AllowInsecureJwks" | default "false" | toString | lower) "true" -}}
    {{- $jwksUrl := index .config "Identity__Tokens__JwksUrl" | default "" | toString -}}
    {{- if not (hasPrefix "http://identity-service:" $jwksUrl) -}}
      {{- fail (printf "Security policy violation: Identity__Tokens__AllowInsecureJwks cannot be 'true' in Production for non-internal JwksUrl '%s'." $jwksUrl) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- end -}}
