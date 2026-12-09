{{/* Common labels */}}
{{- define "ksys.labels" -}}
app.kubernetes.io/part-of: ksys-life-insurance
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end -}}

{{/* Selector labels of one service: (dict "name" <service> "root" $) */}}
{{- define "ksys.selectorLabels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
{{- end -}}

{{/* Database settings of one service, in the form its driver expects:
     (dict "db" <service.database> "root" $). DB_PASSWORD must be defined before these. */}}
{{- define "ksys.dbEnv" -}}
{{- $db := .db -}}
{{- $d := .root.Values.database -}}
{{- $host := required "database.host is required (Terraform output rds_address)" $d.host -}}
{{- $port := int $d.port -}}
{{- $ssl := default $d.sslmode $db.sslmode -}}
{{- if eq $db.style "spring" }}
- name: SPRING_DATASOURCE_URL
  value: {{ printf "jdbc:postgresql://%s:%d/%s?sslmode=%s" $host $port $db.name $ssl | quote }}
- name: SPRING_DATASOURCE_USERNAME
  value: {{ $db.user | quote }}
- name: SPRING_DATASOURCE_PASSWORD
  value: "$(DB_PASSWORD)"
{{- else if eq $db.style "npgsql" }}
- name: {{ required "database.connectionStringEnv is required for npgsql" $db.connectionStringEnv }}
  value: {{ printf "Host=%s;Port=%d;Database=%s;Username=%s;Password=$(DB_PASSWORD);SSL Mode=Require" $host $port $db.name $db.user | quote }}
{{- else if eq $db.style "url" }}
- name: DATABASE_URL
  value: {{ printf "%s://%s:$(DB_PASSWORD)@%s:%d/%s?sslmode=%s" $db.scheme $db.user $host $port $db.name $ssl | quote }}
{{- else }}
{{- fail (printf "unknown database.style %q" $db.style) }}
{{- end }}
{{- end -}}
