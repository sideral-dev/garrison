package secret_test

import (
	"bytes"
	"encoding/json/v2"
	"fmt"
	"log/slog"
	"strings"
	"testing"

	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
)

func TestValueNeverLeaks(t *testing.T) {
	t.Parallel()

	const plain = "hunter2-very-secret"
	v := secret.New(plain)

	type holder struct {
		Token secret.Value `json:"token"`
	}
	type hidden struct {
		token secret.Value
	}
	encoded, err := json.Marshal(holder{Token: v})
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}

	var logged bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logged, nil))
	logger.Info("test", slog.Any("token", v), slog.Any("holder", holder{Token: v}))

	outputs := map[string]string{
		"json": string(encoded),
		"slog": logged.String(),
	}
	// Every fmt verb, on the value itself and on structs that hold it.
	for _, verb := range []string{"%s", "%v", "%+v", "%#v", "%q", "%x", "%d"} {
		outputs[verb] = fmt.Sprintf(verb, v)
		outputs[verb+" pointer to struct"] = fmt.Sprintf(verb, &holder{Token: v})
		outputs[verb+" unexported field"] = fmt.Sprintf(verb, hidden{token: v})
	}
	for name, out := range outputs {
		if strings.Contains(out, plain) {
			t.Errorf("%s leaked the secret: %s", name, out)
		}
	}

	if got := v.Reveal(); got != plain {
		t.Errorf("Reveal() = %q, want %q", got, plain)
	}
}

func TestValueUnmarshalText(t *testing.T) {
	t.Parallel()

	var v secret.Value
	if !v.IsZero() {
		t.Fatal("zero value must report IsZero")
	}
	if err := v.UnmarshalText([]byte("abc")); err != nil {
		t.Fatalf("UnmarshalText: %v", err)
	}
	if v.IsZero() || v.Reveal() != "abc" {
		t.Fatalf("got %q after UnmarshalText", v.Reveal())
	}
}
