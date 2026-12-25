---
name: add-migration
description: Change the garrison Postgres schema safely with a goose migration, sqlc queries and tests. Use for any new table, column, index, constraint or data change in the database.
---

# Add a database migration

Reference: `backend/db/migrations/00001_users.sql` and `backend/db/queries/users.sql`.

1. **Plan for a rolling deploy.** The previous app version keeps running while the
   migration applies. Add first; switch the code in a later release; drop or rename after
   that. Never rename or drop something the running code uses.
2. **New file** `backend/db/migrations/<next 5-digit number>_<snake_name>.sql`, with only a
   `-- +goose Up` section (forward only). Never edit a migration that has been merged.
   - Primary keys: `uuid PRIMARY KEY DEFAULT uuidv7()`. Timestamps: `timestamptz`, set
     from the app's clock (no `now()` defaults).
   - Name every constraint (`<table>_<column>_<rule>`) and bound every `text` with a
     `CHECK` that matches the API schema's limits.
   - Indexes on existing tables: `CREATE INDEX CONCURRENTLY` in its own migration with
     `-- +goose NO TRANSACTION`.
   - A new column on a big table: nullable or with a constant default; backfill in
     batches in a later migration.
   - The app role gets access automatically (default privileges for `garrison_migrate`).
     Do not `GRANT` to `garrison_app` beyond rows: no DDL rights.
3. **Lint**: `make -C backend migrations-lint` (squawk). It flags locking or unsafe DDL. The
   runner sets `lock_timeout` (5 s) and `statement_timeout` (1 min): a statement that
   needs longer on production data (a big backfill or index) is planned with the operator.
4. **Queries** in `backend/db/queries/<feature>.sql` (sqlc syntax), then `make generate`.
   Only the feature's `Store` calls them.
5. **Apply locally**: `make -C backend migrate` (needs `make up`).
6. **Tests**: store tests on `testenv.Postgres(t)` (each test gets a freshly migrated
   database), including the constraint failures the API can cause. A client-caused
   violation becomes an `*apierror.Error` in the store.
7. **Check**: `make check`. If `compose.yaml` roles or `backend/db/bootstrap/` change,
   mirror it in `deploy/k8s/postgres/` (and `make reset && make up` locally).
