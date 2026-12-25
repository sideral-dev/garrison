---
name: add-endpoint
description: Add or change an API operation in garrison, from the OpenAPI spec through the Go handler, SQL, tests and the Flutter repository. Use whenever the HTTP API gains or changes an endpoint, parameter, field or error code.
---

# Add an API endpoint

Reference code to copy: `GET /v1/me` (smallest) and the auth operations (bigger).

1. **Spec** (`api/openapi.yaml`). Add the path under `/v1/`, with an `operationId`
   (camelCase), a `default` error response and the shared `Problem` responses; follow
   `api/AGENTS.md`. A new failure gets a new `ErrorCode` value. Public operations set
   `security: []` and need an entry in `api/lint-ignore.yaml` (operator approval).
   Run `make -C api check` and, for a change to an existing operation,
   `make -C api breaking`.
2. **Generate**: `make generate` (root). This updates `backend/internal/gen/api` and
   `frontend/lib/data/services/api/api_models.g.dart`. The backend now fails to build
   until the server implements the new method of `api.StrictServerInterface`. The Dart
   generator stops on a schema construct it does not support (`oneOf`, nullable type
   lists, path parameters): extend `frontend/tool/generate_api.dart`, with a test.
3. **SQL** (if the endpoint reads or writes data): queries in
   `backend/db/queries/<feature>.sql`, then `make generate`. A schema change: use the
   `add-migration` skill first.
4. **Feature package** `backend/internal/feature/<feature>/`, as in `feature/user`:
   - `Store` wraps `internal/gen/db` and turns client-caused constraint violations into
     `*apierror.Error` (`isUniqueViolation`).
   - `Handler` method named after the `operationId`. First line:
     `principal, err := authz.Require(ctx, api.RoleUser)` (or `RoleAdmin`), unless the
     operation is public. Return errors as `apierror.New(api.ErrorCode..., "text")`;
     anything else becomes a 500 with a trace ID.
   - Time from the injected `clock.Clock`, never `time.Now()`.
5. **Wire** it in `backend/internal/app/app.go`: construct the store and handler in
   `New`, and embed the handler in `server` (type alias next to `userAPI`).
6. **Backend tests**:
   - Unit and store tests in the feature package (`TestMain` calls `testenv.Run`;
     `testenv.Postgres(t)` gives a migrated database).
   - A black-box test in `backend/internal/app/app_test.go`: `h := start(t, nil)`, sign
     in with `h.login(...)`, call with `h.api.<Operation>WithResponse` or `h.call(...)`,
     check refusals with `h.expect(reply, status, api.ErrorCode...)`. Responses are
     validated against the spec automatically. Cover: success, no session, wrong
     role, invalid input.
7. **Frontend**: a repository method in `frontend/lib/data/repositories/` that calls
   `ApiClient.send(ApiOperation.<operationId>, parse: <Model>.fromJson)` and returns a
   `Result` (example: `session_repository.dart`), with a unit test on `FakeApi`. A new
   error code does not compile until `errorCodeMessage` in
   `lib/ui/core/localization.dart` has a case for it, with an English and a Portuguese
   text in `lib/l10n/`.
8. **Check**: `make check`. If users can see the change, add the screen and its tests
   (`add-screen` skill) and run `make e2e`. Keep this change's new plan in `docs/plans/`
   accurate (never edit an earlier plan).
