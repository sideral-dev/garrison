package diagnostics

import (
	"bytes"
	"encoding/json/jsontext"
	"encoding/json/v2"
	"errors"
	"fmt"
	"slices"
	"unicode/utf8"
)

// maxEnvelopeItems caps how many items one Sentry envelope may carry so a single
// 256 KiB request cannot amplify into thousands of error tracker events.
const maxEnvelopeItems = 8

// allowedEnvelopeItemTypes are the only Sentry envelope item types the relay forwards.
var allowedEnvelopeItemTypes = []string{"event", "client_report"}

// errEnvelopeHeader says the first line of an envelope is not a JSON object. It quotes
// nothing of the envelope.
var errEnvelopeHeader = errors.New("the envelope's first line is not a JSON object")

// errEnvelopeItems says one of the envelope's items is malformed, unsupported or exceeds
// the item limit. It quotes nothing of the envelope.
var errEnvelopeItems = errors.New("the envelope items are invalid")

type envelopeItemHeader struct {
	Type   string `json:"type"`
	Length *int   `json:"length"`
}

// prepareEnvelope validates a Sentry envelope, replaces the dsn member of its header
// with the server's DSN, and returns the rewritten header, validated item bytes, and
// whether a newline separated header from items so the caller can stream them without
// copying the payload.
func prepareEnvelope(envelope []byte, dsn string) (rewrittenHeader, items []byte, hasItems bool, err error) {
	header, rest, hasNewline := bytes.Cut(envelope, []byte{'\n'})

	if jsontext.Value(header).Kind() != jsontext.KindBeginObject {
		return nil, nil, false, errEnvelopeHeader
	}
	members := map[string]jsontext.Value{}
	if err := json.Unmarshal(header, &members); err != nil {
		return nil, nil, false, errEnvelopeHeader
	}
	encodedDSN, err := json.Marshal(dsn)
	if err != nil {
		return nil, nil, false, errors.New("diagnostics: encode the server's DSN: invalid UTF-8")
	}
	members["dsn"] = encodedDSN
	// Deterministic: the same envelope always goes out as the same bytes.
	rewritten, err := json.Marshal(members, json.Deterministic(true))
	if err != nil {
		return nil, nil, false, fmt.Errorf("diagnostics: encode the envelope header: %w", err)
	}

	if !hasNewline {
		return rewritten, nil, false, nil
	}
	if err := validateEnvelopeItems(rest); err != nil {
		return nil, nil, false, err
	}
	return rewritten, rest, true, nil
}

// validateEnvelopeItems checks Sentry envelope item framing, item count and item types.
func validateEnvelopeItems(rest []byte) error {
	count := 0
	for len(rest) > 0 {
		// Skip empty trailing/separator newlines.
		if rest[0] == '\n' {
			rest = rest[1:]
			continue
		}
		count++
		if count > maxEnvelopeItems {
			return errEnvelopeItems
		}
		headerLine, afterHeader, hasNewline := bytes.Cut(rest, []byte{'\n'})
		if !hasNewline || jsontext.Value(headerLine).Kind() != jsontext.KindBeginObject {
			return errEnvelopeItems
		}
		var itemHeader envelopeItemHeader
		if err := json.Unmarshal(headerLine, &itemHeader); err != nil {
			return errEnvelopeItems
		}
		if !slices.Contains(allowedEnvelopeItemTypes, itemHeader.Type) {
			return errEnvelopeItems
		}
		if itemHeader.Length != nil {
			length := *itemHeader.Length
			if length < 0 || length > len(afterHeader) {
				return errEnvelopeItems
			}
			payload := afterHeader[:length]
			if !utf8.Valid(payload) {
				return errEnvelopeItems
			}
			rest = afterHeader[length:]
			if len(rest) > 0 {
				if rest[0] != '\n' {
					return errEnvelopeItems
				}
				rest = rest[1:]
			}
			continue
		}
		payload, next, _ := bytes.Cut(afterHeader, []byte{'\n'})
		if len(payload) == 0 || !utf8.Valid(payload) {
			return errEnvelopeItems
		}
		rest = next
	}
	return nil
}
