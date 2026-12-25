package httpserver

import (
	"encoding/json/v2"
	"io"
	"sync"

	"github.com/oapi-codegen/runtime"
)

// UseJSONv2 makes the generated server encode responses and decode request bodies with
// encoding/json/v2 like the rest of the code; a nil slice is sent as [].
// (ValidateRequests also holds incoming JSON text to v2's I-JSON rules before the
// generated server decodes the body into Go structs.) oapi-codegen's runtime uses
// encoding/json unless told otherwise. The setting is process-wide and not
// synchronised, so it is made once, before any handler is built.
func UseJSONv2() { useJSONv2() }

var useJSONv2 = sync.OnceFunc(func() { runtime.SetJSONCodec(jsonV2{}) })

type jsonV2 struct{}

var _ runtime.StreamingJSONCodec = jsonV2{}

func (jsonV2) Marshal(v any) ([]byte, error)          { return json.Marshal(v) }
func (jsonV2) Unmarshal(data []byte, v any) error     { return json.Unmarshal(data, v) }
func (jsonV2) MarshalWrite(w io.Writer, v any) error  { return json.MarshalWrite(w, v) }
func (jsonV2) UnmarshalRead(r io.Reader, v any) error { return json.UnmarshalRead(r, v) }
