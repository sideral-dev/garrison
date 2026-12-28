package httpserver_test

import (
	"bytes"
	"strings"
	"testing"

	"github.com/oapi-codegen/runtime"

	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

func TestGeneratedCodeUsesJSONv2(t *testing.T) {
	t.Parallel()
	httpserver.UseJSONv2()

	type pet struct {
		Nicknames []string `json:"nicknames"`
	}
	const empty = `{"nicknames":[]}`
	const twice = `{"nicknames":[],"nicknames":["remi"]}`

	if encoded, err := runtime.JSONMarshal(pet{}); err != nil || string(encoded) != empty {
		t.Errorf("JSONMarshal = %s, %v; want %s", encoded, err, empty)
	}
	var written bytes.Buffer
	if err := runtime.JSONMarshalWrite(&written, pet{}); err != nil || written.String() != empty {
		t.Errorf("JSONMarshalWrite = %s, %v; want %s", written.String(), err, empty)
	}

	var decoded pet
	if err := runtime.JSONUnmarshal([]byte(twice), &decoded); err == nil {
		t.Errorf("JSONUnmarshal accepted a member named twice: %+v", decoded)
	}
	if err := runtime.JSONUnmarshalRead(strings.NewReader(twice), &decoded); err == nil {
		t.Errorf("JSONUnmarshalRead accepted a member named twice: %+v", decoded)
	}
}
