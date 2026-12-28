package httpserver

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json/jsontext"
	"errors"
	"io"
	"maps"
	"math"
	"mime"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"

	"github.com/getkin/kin-openapi/openapi3"
	"github.com/getkin/kin-openapi/openapi3filter"
	nethttpmiddleware "github.com/oapi-codegen/nethttp-middleware"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
)

// maxFieldErrors caps how many field errors one response lists.
const maxFieldErrors = 20

// EnvelopeMediaType is the media type of a Sentry envelope: lines of JSON, and possibly
// binary attachments. It is the one request body of the API that is not JSON.
const EnvelopeMediaType = "application/x-sentry-envelope"

const jsonMediaType = "application/json"

// ValidateRequests checks every request against the OpenAPI spec before it reaches a
// handler: content type, parameters, body schema, required fields, formats and sizes.
// Authentication is not its job; the auth middleware runs before it.
func ValidateRequests(spec *openapi3.T, problems *Problems) Middleware {
	checkFormats()
	decodeEnvelopes()

	// The validator would compare the Host header with spec.servers, which only lists
	// the local development address.
	withoutServers := *spec
	withoutServers.Servers = nil
	bodies := bodyMediaTypes(spec)

	schemaCache := &openapi3.JSONSchema2020Cache{}
	validate := nethttpmiddleware.OapiRequestValidatorWithOptions(&withoutServers, &nethttpmiddleware.Options{
		Options: openapi3filter.Options{
			MultiError:         true,
			AuthenticationFunc: openapi3filter.NoopAuthenticationFunc,
			// Compile each OpenAPI 3.1 / JSON Schema 2020-12 validator once instead of
			// recompiling the full schema graph on every request.
			SchemaValidationOptions: []openapi3.SchemaValidationOption{
				openapi3.WithJSONSchema2020Cache(schemaCache),
			},
		},
		ErrorHandlerWithOpts: func(_ context.Context, err error, w http.ResponseWriter, r *http.Request, opts nethttpmiddleware.ErrorHandlerOpts) {
			problems.Write(w, r, validationError(err, opts.StatusCode, bodies[operationKey(r)].textMaxLength))
		},
	})

	return func(next http.Handler) http.Handler {
		validated := validate(next)
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if hasBody(r) {
				// An operation takes the media types its spec entry lists; one without a
				// request body is held to JSON, like the rest of the API.
				accepted, declared := bodies[operationKey(r)]
				if !declared {
					accepted = onlyJSON
				}
				mediaType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
				if err != nil || !slices.Contains(accepted.mediaTypes, mediaType) {
					problems.Write(w, r, apierror.New(api.ErrorCodeUnsupportedMediaType, accepted.refusal))
					return
				}
				if mediaType == jsonMediaType {
					if err := checkJSONText(r); err != nil {
						problems.Write(w, r, err)
						return
					}
				}
			}
			validated.ServeHTTP(w, r)
		})
	}
}

// operationKey names the operation of a request the way bodyMediaTypes does: by its
// router pattern, or by method and path when no router has matched it.
func operationKey(r *http.Request) string {
	return cmp.Or(r.Pattern, r.Method+" "+r.URL.Path)
}

// acceptedBodies is what one operation takes as a request body.
type acceptedBodies struct {
	mediaTypes []string
	// refusal is the detail of the 415 answer. It names the spec's media types only.
	refusal string
	// textMaxLength is the maxLength of a body that the spec describes as one string
	// and not as JSON (an envelope), in characters. Zero when there is no such body.
	textMaxLength int64
}

var onlyJSON = acceptedBodies{mediaTypes: []string{jsonMediaType}, refusal: "the body must be " + jsonMediaType}

// bodyMediaTypes lists, per router pattern ("POST /v1/auth/login"), the media types the
// spec gives the operation's request body.
func bodyMediaTypes(spec *openapi3.T) map[string]acceptedBodies {
	result := map[string]acceptedBodies{}
	for path, item := range spec.Paths.Map() {
		for method, operation := range item.Operations() {
			if operation.RequestBody == nil || operation.RequestBody.Value == nil {
				continue
			}
			mediaTypes := slices.Sorted(maps.Keys(operation.RequestBody.Value.Content))
			if len(mediaTypes) == 0 {
				continue
			}
			accepted := acceptedBodies{
				mediaTypes: mediaTypes,
				refusal:    "the body must be " + strings.Join(mediaTypes, " or "),
			}
			for mediaType, media := range operation.RequestBody.Value.Content {
				if mediaType == jsonMediaType || media.Schema == nil || media.Schema.Value == nil {
					continue
				}
				schema := media.Schema.Value
				if schema.Type.Is(openapi3.TypeString) && schema.MaxLength != nil && *schema.MaxLength <= math.MaxInt64/utf8.UTFMax {
					accepted.textMaxLength = max(accepted.textMaxLength, int64(*schema.MaxLength))
				}
			}
			result[method+" "+path] = accepted
		}
	}
	return result
}

// decodeEnvelopes teaches the validator to read a Sentry envelope as the string its
// schema describes, so the envelope's size is checked like any other body. Without a
// decoder the validator refuses the media type. The registry is global to kin-openapi,
// so it is filled once.
var decodeEnvelopes = sync.OnceFunc(func() {
	openapi3filter.RegisterBodyDecoder(EnvelopeMediaType, openapi3filter.FileBodyDecoder)
})

// checkJSONText refuses a body that is not I-JSON (RFC 7493): invalid UTF-8, an escape
// that is not a valid code point, or a member named twice. The spec validator decodes
// with encoding/json, which would turn invalid text into U+FFFD, so two different
// passwords could reach the hasher as the same string. Setting r.ContentLength keeps
// ValidatedBodyLimit accurate for chunked and HTTP/2 requests regardless of what
// kin-openapi does to the request.
func checkJSONText(r *http.Request) error {
	raw, err := io.ReadAll(r.Body)
	if err != nil {
		return validationError(err, http.StatusBadRequest, 0)
	}
	if !jsontext.Value(raw).IsValid() {
		result := apierror.New(api.ErrorCodeInvalidRequest, "the request does not match the API contract")
		appendFieldError(&result.Fields, "body", "malformed")
		return result
	}
	r.Body = io.NopCloser(bytes.NewReader(raw))
	r.ContentLength = int64(len(raw))
	return nil
}

// checkFormats teaches the validator the string formats that the spec uses in requests
// and kin-openapi does not check by itself; without it, format: uri is only a comment.
// The registry is global to kin-openapi, so it is filled once.
var checkFormats = sync.OnceFunc(func() {
	openapi3.DefineStringFormatValidator("uri", openapi3.NewCallbackValidator(func(value string) error {
		if parsed, err := url.Parse(value); err != nil || !parsed.IsAbs() {
			return errNotURI
		}
		return nil
	}))
})

// errNotURI does not quote the value: the validator's messages never reach the client,
// and they must not reach the logs with user input in them either.
var errNotURI = errors.New("not an absolute URI")

func hasBody(r *http.Request) bool {
	return r.ContentLength != 0 || len(r.TransferEncoding) > 0
}

// validationError converts a validator error into an *apierror.Error.
//
// It reports where the request is wrong (field) and which rule it broke (code), and
// nothing else. The validator's own messages are dropped on purpose: they can quote the
// rejected value, and that value can be a password.
//
// textMaxLength is the maxLength of the operation's body when the spec describes it
// as one string (see acceptedBodies), zero otherwise.
func validationError(err error, suggestedStatus int, textMaxLength int64) error {
	if tooLarge, ok := errors.AsType[*http.MaxBytesError](err); ok {
		// A character takes at most four bytes. When more bytes were sent than the
		// longest string the contract allows could take, the body has too many
		// characters: that is the contract's own limit, and it is reported as such.
		if textMaxLength > 0 && tooLarge.Limit >= utf8.UTFMax*textMaxLength {
			result := apierror.New(api.ErrorCodeInvalidRequest, "the request does not match the API contract")
			appendFieldError(&result.Fields, "body", "max_length")
			return result
		}
		return apierror.New(api.ErrorCodePayloadTooLarge, "the request body is too large")
	}
	switch suggestedStatus {
	case http.StatusNotFound:
		return apierror.New(api.ErrorCodeNotFound, "no such route")
	case http.StatusMethodNotAllowed:
		return apierror.New(api.ErrorCodeMethodNotAllowed, "method not allowed")
	}

	result := apierror.New(api.ErrorCodeInvalidRequest, "the request does not match the API contract")
	collectFieldErrors(err, &result.Fields)
	return result
}

func collectFieldErrors(err error, fields *[]api.FieldError) {
	// The concrete type decides how to walk the tree: a RequestError also wraps a
	// MultiError, so errors.As would skip a level here.
	if multi, ok := err.(openapi3.MultiError); ok { //nolint:errorlint // see above
		for _, inner := range multi {
			collectFieldErrors(inner, fields)
		}
		return
	}

	requestErr, ok := errors.AsType[*openapi3filter.RequestError](err)
	if !ok {
		return
	}

	if requestErr.Parameter != nil {
		appendFieldError(fields, requestErr.Parameter.Name, parameterCode(requestErr.Err))
		return
	}

	if _, malformed := errors.AsType[*openapi3filter.ParseError](requestErr.Err); malformed {
		appendFieldError(fields, "body", "malformed")
		return
	}

	schemaErrs := flattenSchemaErrors(requestErr.Err, maxFieldErrors-len(*fields))
	if len(schemaErrs) == 0 {
		appendFieldError(fields, "body", "invalid")
		return
	}
	for _, schemaErr := range schemaErrs {
		field, code := bodyField(schemaErr)
		appendFieldError(fields, field, code)
	}
}

func appendFieldError(fields *[]api.FieldError, field, code string) {
	if len(*fields) < maxFieldErrors {
		*fields = append(*fields, api.FieldError{Field: field, Code: code})
	}
}

func parameterCode(err error) string {
	switch {
	case errors.Is(err, openapi3filter.ErrInvalidRequired):
		return "required"
	case errors.Is(err, openapi3filter.ErrInvalidEmptyValue):
		return "empty"
	}
	if schemaErr, ok := errors.AsType[*openapi3.SchemaError](err); ok && schemaErr.SchemaField != "" {
		return snakeCase(schemaErr.SchemaField)
	}
	return "invalid"
}

func flattenSchemaErrors(err error, limit int) []*openapi3.SchemaError {
	if limit <= 0 {
		return nil
	}
	result := make([]*openapi3.SchemaError, 0, min(limit, maxFieldErrors))
	appendSchemaErrors(err, &result, limit)
	return result
}

func appendSchemaErrors(err error, dst *[]*openapi3.SchemaError, limit int) {
	if len(*dst) >= limit {
		return
	}
	if multi, ok := err.(openapi3.MultiError); ok { //nolint:errorlint // walking the tree by concrete type
		for _, inner := range multi {
			if len(*dst) >= limit {
				return
			}
			appendSchemaErrors(inner, dst, limit)
		}
		return
	}
	if schemaErr, ok := errors.AsType[*openapi3.SchemaError](err); ok {
		*dst = append(*dst, schemaErr)
	}
}

// quotedProperty matches the property name in the validator's messages for the
// `required` and `additionalProperties` keywords, the only two messages that are read.
// They quote a property name, never a value.
var quotedProperty = regexp.MustCompile(`^property "([^"]{1,64})" is (missing|unsupported)$`)

// bodyField returns the JSON pointer of the invalid value and the broken rule.
func bodyField(schemaErr *openapi3.SchemaError) (field, code string) {
	pointer := schemaErr.JSONPointer()
	code = cmp.Or(snakeCase(schemaErr.SchemaField), "invalid")

	if match := quotedProperty.FindStringSubmatch(schemaErr.Reason); match != nil {
		if len(pointer) == 0 || pointer[len(pointer)-1] != match[1] {
			pointer = append(pointer, match[1])
		}
		if match[2] == "unsupported" {
			code = "unknown_property"
		}
	}

	if len(pointer) == 0 {
		return "body", code
	}
	return "/" + strings.Join(pointer, "/"), code
}

// snakeCase turns a JSON Schema keyword such as minLength into min_length.
func snakeCase(keyword string) string {
	var b strings.Builder
	for i, r := range keyword {
		if unicode.IsUpper(r) {
			if i > 0 {
				b.WriteByte('_')
			}
			r = unicode.ToLower(r)
		}
		b.WriteRune(r)
	}
	return b.String()
}
