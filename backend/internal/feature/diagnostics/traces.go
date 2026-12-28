package diagnostics

import (
	"slices"
	"strconv"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
)

// serviceNameKey is the resource attribute that says which service produced a span.
const serviceNameKey = "service.name"

// appServices are the names the app gives itself, one per platform. A span under any
// other name, the API's own for one, is not the app's to write.
var appServices = []string{
	"garrison-web",
	"garrison-android",
	"garrison-ios",
	"garrison-macos",
	"garrison-linux",
	"garrison-windows",
}

// checkTraceExport validates the semantic rules of an OTLP trace export that the JSON
// schema regexes alone do not express: app service.name, non-zero trace/span IDs,
// uint64 nanosecond timestamps with end >= start, and int64 attribute values.
func checkTraceExport(export *api.TraceExport) (reason string, err error) {
	if export == nil {
		return "required", apierror.Invalid("body", "required", "the request has no body")
	}
	for i, resourceSpans := range export.ResourceSpans {
		resourcePath := "/resourceSpans/" + strconv.Itoa(i)
		named := 0
		for j, attribute := range resourceSpans.Resource.Attributes {
			if err := checkAttributeInt(attribute, resourcePath+"/resource/attributes/"+strconv.Itoa(j)+"/value/intValue"); err != nil {
				return "invalid_int", err
			}
			if attribute.Key != serviceNameKey {
				continue
			}
			named++
			if attribute.Value.StringValue == nil || !slices.Contains(appServices, *attribute.Value.StringValue) {
				named = -1
				break
			}
		}
		if named != 1 {
			return "service_name", apierror.Invalid(resourcePath+"/resource/attributes", "service_name",
				"every resource needs one service.name attribute that names the app: garrison-<platform>")
		}
		for j, scopeSpans := range resourceSpans.ScopeSpans {
			scopePath := resourcePath + "/scopeSpans/" + strconv.Itoa(j)
			for k, span := range scopeSpans.Spans {
				spanPath := scopePath + "/spans/" + strconv.Itoa(k)
				if reason, err := checkSpan(span, spanPath); err != nil {
					return reason, err
				}
			}
		}
	}
	return "", nil
}

func checkSpan(span api.TraceSpan, spanPath string) (string, error) {
	if allZeros(span.TraceId) {
		return "zero_id", apierror.Invalid(spanPath+"/traceId", "zero_id", "traceId must not be all zeros")
	}
	if allZeros(span.SpanId) {
		return "zero_id", apierror.Invalid(spanPath+"/spanId", "zero_id", "spanId must not be all zeros")
	}
	if span.ParentSpanId != nil && allZeros(*span.ParentSpanId) {
		return "zero_id", apierror.Invalid(spanPath+"/parentSpanId", "zero_id", "parentSpanId must not be all zeros")
	}
	start, err := strconv.ParseUint(span.StartTimeUnixNano, 10, 64)
	if err != nil {
		return "invalid_timestamp", apierror.Invalid(spanPath+"/startTimeUnixNano", "invalid", "startTimeUnixNano must fit in an unsigned 64-bit integer")
	}
	end, err := strconv.ParseUint(span.EndTimeUnixNano, 10, 64)
	if err != nil {
		return "invalid_timestamp", apierror.Invalid(spanPath+"/endTimeUnixNano", "invalid", "endTimeUnixNano must fit in an unsigned 64-bit integer")
	}
	if end < start {
		return "invalid_timestamp", apierror.Invalid(spanPath+"/endTimeUnixNano", "before_start", "endTimeUnixNano must not be earlier than startTimeUnixNano")
	}
	if span.Attributes != nil {
		for m, attribute := range *span.Attributes {
			if err := checkAttributeInt(attribute, spanPath+"/attributes/"+strconv.Itoa(m)+"/value/intValue"); err != nil {
				return "invalid_int", err
			}
		}
	}
	return "", nil
}

func checkAttributeInt(attribute api.TraceAttribute, field string) error {
	if attribute.Value.IntValue == nil {
		return nil
	}
	if _, err := strconv.ParseInt(*attribute.Value.IntValue, 10, 64); err != nil {
		return apierror.Invalid(field, "invalid", "intValue must fit in a signed 64-bit integer")
	}
	return nil
}

func allZeros(value string) bool {
	if value == "" {
		return true
	}
	for i := range len(value) {
		if value[i] != '0' {
			return false
		}
	}
	return true
}
