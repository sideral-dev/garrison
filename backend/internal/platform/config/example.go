package config

import (
	"fmt"
	"reflect"
	"strings"
)

// telemetryExample documents the standard OpenTelemetry variables. The SDK reads them
// itself, so they have no Config field to generate this text from.
const telemetryExample = `# --- Telemetry (standard OpenTelemetry variables, read by the SDK) ---

# OTLP/HTTP endpoint of the collector, for example http://otel-collector:4318.
# Empty turns telemetry export off; logs still go to stdout.
OTEL_EXPORTER_OTLP_ENDPOINT=

# Only http/protobuf is supported.
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf

# Service name on every span, metric and log record.
OTEL_SERVICE_NAME=garrison-api

# Extra resource attributes, for example deployment.environment.name=production.
OTEL_RESOURCE_ATTRIBUTES=

# Trace sampling. parentbased_traceidratio with an argument of 0.1 keeps one trace in ten.
OTEL_TRACES_SAMPLER=parentbased_always_on
OTEL_TRACES_SAMPLER_ARG=

# --- Go runtime ---

# Soft memory limit. In Kubernetes set it from the container memory limit.
GOMEMLIMIT=
`

// EnvExample renders the reference .env.example from the Config struct tags.
// Running "make generate" writes it to backend/.env.example and "make check" fails when it is stale,
// so the list of settings cannot drift from the code.
func EnvExample() string {
	var b strings.Builder
	b.WriteString("# Every setting of the garrison API. Generated from internal/platform/config by\n")
	b.WriteString("# `make generate`; do not edit. Working local values are in dev.env.\n\n")

	b.WriteString("# --- api serve ---\n\n")
	writeFields(&b, reflect.TypeFor[Config](), nil)

	b.WriteString("# --- api migrate (the migration job; it reads nothing else but LOG_LEVEL) ---\n\n")
	writeFields(&b, reflect.TypeFor[Migrate](), map[string]bool{"LOG_LEVEL": true})

	b.WriteString(telemetryExample)
	return b.String()
}

func writeFields(b *strings.Builder, structType reflect.Type, skip map[string]bool) {
	for field := range structType.Fields() {
		tag := field.Tag.Get("env")
		if tag == "" {
			continue
		}
		name, options, _ := strings.Cut(tag, ",")
		if skip[name] {
			continue
		}
		defaultValue, hasDefault := field.Tag.Lookup("envDefault")

		fmt.Fprintf(b, "# %s\n", field.Tag.Get("doc"))
		switch {
		case strings.Contains(options, "required"):
			b.WriteString("# Required.\n")
		case hasDefault:
			fmt.Fprintf(b, "# Default: %s\n", defaultValue)
		default:
			b.WriteString("# Optional.\n")
		}
		fmt.Fprintf(b, "%s=%s\n\n", name, defaultValue)
	}
}
