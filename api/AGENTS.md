# api

`openapi.yaml` is the contract. The Go server interface and the app's Dart models are
generated from it. Change it first, then regenerate, then write code. The Dart generator
(`frontend/tool/generate_api.dart`) supports objects, string enums, arrays and
references, and stops on anything else (`oneOf`, nullable type lists, path parameters):
extend it, with a test, in the same change that needs more.

## Commands

| Command | Does |
|---|---|
| `make -C api check` | Lints the spec and proves the custom lint rules still fire |
| `make -C api breaking` | Fails on breaking changes against `origin/main` |

## Conventions

Enforced by `ruleset.yaml` (the linter names the rule that failed):

- Paths start with `/v1/`, lower-case kebab-case. Only `/healthz` and `/readyz` are unversioned.
- `operationId` and JSON properties (in both `components.schemas` and inline path schemas) are camelCase.
- `id` is a UUID. A property ending in `At` is an RFC 3339 `date-time`.
- Errors (4xx, 5xx, `default`) are `application/problem+json` with the `Problem` schema (only `/readyz` `503` is exempt).
- Every operation has a `default` response. Every `/v1/` response declares `Trace-Id`. A `429` carries `Retry-After`.
- Objects (including inline path schemas) set `additionalProperties: false`. Strings and arrays have a maximum size.
- Every operation needs a session unless it is listed in `lint-ignore.yaml`.

Not enforceable by the linter, so follow them by hand:

- Required non-empty strings (IDs, tokens, names, codes) declare `minLength: 1`.
- Document `403`, `413`, `415`, and `503` responses wherever an operation can return them.

- Timestamps are UTC.
- Lists use cursor pagination: query `cursor` and `limit`; response `items` and `nextCursor`
  (absent on the last page). No offsets, no total counts.
- A new failure mode gets a new value in `ErrorCode`. Clients translate the code; the
  server never localizes. Never rename or remove a code.
- Prefer an absent optional field over `null`.
- Query parameters are camelCase, except names fixed by another standard (OAuth).
- Compatible changes only inside `/v1`: add optional fields, parameters, endpoints, enum
  values in responses. Anything else is a breaking change and needs a plan.

## Rules for changing the rules

- A new convention goes into `ruleset.yaml` as a `garrison-*` rule, with a matching violation
  in `testdata/violations.yaml`. `make -C api check` fails if the rule does not fire.
- `lint-ignore.yaml` lists reviewed exceptions. Adding one needs operator approval.
