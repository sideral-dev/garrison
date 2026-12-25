// Package secret holds a string type that cannot leak through logs, JSON or fmt.
package secret

import (
	"log/slog"
)

const redacted = "[redacted]"

// Value is a secret string. Every formatting path prints "[redacted]";
// only Reveal returns the real value.
//
// The secret sits behind a pointer on purpose: fmt prints an unexported struct field
// without calling its String method, and a pointer then shows as an address, not the text.
type Value struct {
	value *string
}

// New wraps a secret string.
func New(value string) Value {
	return Value{value: new(value)}
}

// Reveal returns the secret. Call it only where the secret is used.
func (v Value) Reveal() string {
	if v.value == nil {
		return ""
	}
	return *v.value
}

// IsZero reports whether the secret is empty.
func (v Value) IsZero() bool {
	return v.value == nil || *v.value == ""
}

// UnmarshalText lets configuration parsers fill the secret.
func (v *Value) UnmarshalText(text []byte) error {
	v.value = new(string(text))
	return nil
}

// String implements fmt.Stringer.
func (Value) String() string {
	return redacted
}

// GoString implements fmt.GoStringer, so %#v is redacted too.
func (Value) GoString() string {
	return redacted
}

// MarshalText covers encoding/json and every other text encoder.
func (Value) MarshalText() ([]byte, error) {
	return []byte(redacted), nil
}

// LogValue implements slog.LogValuer.
func (Value) LogValue() slog.Value {
	return slog.StringValue(redacted)
}
