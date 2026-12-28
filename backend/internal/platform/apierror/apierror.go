// Package apierror is the one error type that handlers and services return to signal
// a failure the client should hear about. Anything else becomes a 500.
package apierror

import (
	"errors"
	"fmt"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
)

// Error is a failure with a stable, machine-readable code from the API contract.
type Error struct {
	// Code is what clients switch on and translate.
	Code api.ErrorCode
	// Detail is an English explanation for developers. Never personal data, never secrets.
	Detail string
	// Fields lists invalid request fields, for invalid_request.
	Fields []api.FieldError
	// RetryAfter is set for rate_limited.
	RetryAfter time.Duration

	cause error
}

// New returns an Error with the given code and detail.
func New(code api.ErrorCode, detail string) *Error {
	return &Error{Code: code, Detail: detail}
}

// Wrap returns an Error that keeps cause for logs. The cause is never sent to the client.
func Wrap(cause error, code api.ErrorCode, detail string) *Error {
	return &Error{Code: code, Detail: detail, cause: cause}
}

// Invalid returns an invalid_request Error for one field.
func Invalid(field, code, detail string) *Error {
	return &Error{
		Code:   api.ErrorCodeInvalidRequest,
		Detail: "the request is invalid",
		Fields: []api.FieldError{{Field: field, Code: code, Detail: new(detail)}},
	}
}

// RateLimited returns a rate_limited Error.
func RateLimited(retryAfter time.Duration) *Error {
	return &Error{
		Code:       api.ErrorCodeRateLimited,
		Detail:     "too many requests",
		RetryAfter: retryAfter,
	}
}

func (e *Error) Error() string {
	if e.cause != nil {
		return fmt.Sprintf("%s: %s: %v", e.Code, e.Detail, e.cause)
	}
	return fmt.Sprintf("%s: %s", e.Code, e.Detail)
}

func (e *Error) Unwrap() error {
	return e.cause
}

// As returns the *Error in err's chain, if any.
func As(err error) (*Error, bool) {
	return errors.AsType[*Error](err)
}

// IsCode reports whether err is an *Error with the given code.
func IsCode(err error, code api.ErrorCode) bool {
	if target, ok := As(err); ok && target != nil {
		return target.Code == code
	}
	return false
}
