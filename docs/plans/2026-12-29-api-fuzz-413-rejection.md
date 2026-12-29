# Accept 413 on Negative Fuzzing Refusals

Keep the API's bounded pre-validation body read caps intact while eliminating false-positive
`ST201` (`negative_data_rejection`) failures in `make api-fuzz` when Schemathesis generates
schema-violating JSON payloads larger than `BodyLimit`.

## Problem

- Every body-bearing operation enforces a finite pre-validation read cap (`BodyLimit`:
  32 KiB default, 1 MiB for `POST /v1/diagnostics/traces`, and `4 × 256 KiB` for
  `POST /v1/diagnostics/errors`) so untrusted requests cannot exhaust server memory before
  JSON parsing and schema validation.
- For `POST /v1/diagnostics/traces`, the `TraceExport` schema allows nested arrays of spans
  and attributes whose worst-case serialized JSON size (especially with `\uXXXX` /
  surrogate-pair escaping during negative fuzzing) easily exceeds 1 MiB.
- When a fuzzed schema-invalid request exceeds `BodyLimit`, `http.MaxBytesReader` stops the
  read before OpenAPI validation runs and the API returns `413 payload_too_large`.
- Schemathesis's default `negative_data_rejection` (`ST201`) expected status list
  (`400, 401, 403, 404, 405, 406, 409, 415, 422, 428, 429, 5xx`) omits `413`, causing
  seed-dependent CI failures even though `413` is the intended, contract-documented
  rejection for oversized payloads (as `TestOversizedBodyIsRefused` verifies).

## Design

### 1. Accept `413` in Schemathesis `negative_data_rejection` (`scripts/api-fuzz.toml`)
- Add `[checks.negative_data_rejection]` with
  `expected-statuses = ["400", "401", "403", "404", "405", "406", "409", "413", "415", "422", "428", "429", "5xx"]`.
- Keep all other Schemathesis checks enabled: `status_code_conformance` ensures `413` is
  only accepted on operations that declare `"413"` in `api/openapi.yaml`, and
  `response_schema_conformance` / `content_type_conformance` verify that the `413`
  response carries a valid `application/problem+json` `Problem` body and `Trace-Id` header.

### 2. Preserve server limits and unit/integration guarantees
- Keep `maxBodyBytes` (32 KiB), `bodyLimits`, and `validatedLimits` unchanged in
  `backend/internal/app/app.go`.
- Schema-invalid requests within `BodyLimit` (including over the 256 KiB
  `ValidatedBodyLimit` on `/v1/diagnostics/traces`) continue to return `400 invalid_request`,
  verified by `TestValidatedBodyLimit` and `TestDiagnostics`.
- Bodies over `BodyLimit` continue to fail fast with `413 payload_too_large`, verified by
  `TestOversizedBodyIsRefused` and `TestValidateRequestsReportsABodyOverTheLimit`.

### 3. Documentation alignment
- Update `backend/AGENTS.md` ("Limits"), `docs/engineering.md`, and
  `.agents/skills/debug-failure/SKILL.md` so the documented behavior matches the
  `BodyLimit` / `ValidatedBodyLimit` / `api-fuzz.toml` contract.
