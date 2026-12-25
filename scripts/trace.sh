#!/bin/sh
# Prints the spans and log lines of one trace from the local telemetry stack.
# Usage: scripts/trace.sh <trace id>   (the Trace-Id response header, or traceId in a problem body)
set -eu

id="${1:-}"
grafana="${GRAFANA_URL:-http://localhost:3000}"

if ! printf '%s' "$id" | grep -Eq '^[0-9a-f]{32}$'; then
  echo "usage: make trace ID=<32 hex characters>" >&2
  exit 2
fi
command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 1; }

trace=$(curl -sS --fail-with-body --max-time 15 "$grafana/api/datasources/proxy/uid/tempo/api/traces/$id" 2>/dev/null) || {
  echo "trace $id not found. Spans are exported in batches: wait a few seconds and retry. Is 'make up' running?" >&2
  exit 1
}

echo "spans (start order):"
printf '%s' "$trace" | jq -r '
  def attr(k): (.attributes // [] | map(select(.key == k)) | first | .value | (.stringValue // .intValue // null));
  [ .batches[]
    | (.resource.attributes | map(select(.key == "service.name")) | first | .value.stringValue) as $service
    | .scopeSpans[].spans[]
    | . + {service: $service} ]
  | sort_by(.startTimeUnixNano | tonumber)
  | .[]
  | "  \(((.endTimeUnixNano | tonumber) - (.startTimeUnixNano | tonumber)) / 1000000 | . * 100 | round / 100) ms  \(.service)  \(.name)"
    + (if (.status.code // "") == "STATUS_CODE_ERROR" then "  ERROR \(.status.message // "")" else "" end)
    + (attr("http.response.status_code") as $s | if $s then "  status=\($s)" else "" end)
    + (attr("db.query.text") as $q | if $q then "\n      \($q | gsub("\\s+"; " ") | .[0:200])" else "" end)
'

echo
echo "logs:"
logs=$(curl -sS --fail-with-body --max-time 15 -G "$grafana/api/datasources/proxy/uid/loki/loki/api/v1/query_range" \
  --data-urlencode "query={service_name=~\".+\"} | trace_id=\"$id\"" \
  --data-urlencode "since=24h" \
  --data-urlencode "limit=200" \
  --data-urlencode "direction=forward")
printf '%s' "$logs" | jq -r '
  [ .data.result[]
    | .stream as $s
    | .values[]
    | {ts: .[0], line: .[1], stream: $s} ]
  | sort_by(.ts | tonumber)
  | if length == 0 then "  (none)" else .[]
    | "  \(.stream.detected_level // .stream.severity_text // "?")  \(.stream.service_name)  \(.line)"
      + ( .stream
          | del(.detected_level, .severity_text, .severity_number, .service_name, .service_version,
                .trace_id, .span_id, .flags, .observed_timestamp, .scope_name,
                .deployment_environment_name, .telemetry_sdk_language, .telemetry_sdk_name,
                .telemetry_sdk_version)
          | to_entries | map("\(.key)=\(.value)") | if length > 0 then "  " + join(" ") else "" end )
    end
'
