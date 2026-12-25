-- name: CreateUser :one
INSERT INTO users (username, display_name, email, role, password_hash, created_at, updated_at)
VALUES (sqlc.narg('username'), @display_name, sqlc.narg('email'), @role, sqlc.narg('password_hash'), @now, @now)
RETURNING *;

-- name: GetUser :one
SELECT * FROM users WHERE id = @id;

-- name: GetUserByUsername :one
SELECT * FROM users WHERE username = @username;

-- name: HasAnyUsers :one
SELECT EXISTS (SELECT 1 FROM users);

-- name: LockBootstrapAdmin :exec
SELECT pg_advisory_xact_lock(hashtext('garrison:bootstrap_admin'));

-- name: GetUserByOIDCIdentity :one
SELECT users.*
FROM users
JOIN oidc_identities ON oidc_identities.user_id = users.id
WHERE oidc_identities.issuer = @issuer AND oidc_identities.subject = @subject;

-- name: CreateOIDCIdentity :exec
INSERT INTO oidc_identities (issuer, subject, user_id, created_at, last_login_at)
VALUES (@issuer, @subject, @user_id, @now, @now);

-- name: TouchOIDCIdentity :exec
UPDATE oidc_identities
SET last_login_at = @now
WHERE issuer = @issuer AND subject = @subject;

-- name: UpdateUserProfile :exec
UPDATE users
SET display_name = @display_name, email = sqlc.narg('email'), updated_at = @now
WHERE id = @id
  AND (display_name IS DISTINCT FROM @display_name OR email IS DISTINCT FROM sqlc.narg('email'));

-- name: SetUserPasswordHash :exec
UPDATE users
SET password_hash = @password_hash, updated_at = @now
WHERE id = @id;

-- name: UpdateUserSettings :one
-- A setting that is not given keeps its value. Disabled accounts are excluded.
UPDATE users
SET diagnostics_opt_in = coalesce(sqlc.narg('diagnostics_opt_in'), diagnostics_opt_in), updated_at = @now
WHERE id = @id AND disabled_at IS NULL
RETURNING *;

-- name: GetUserDiagnosticsOptIn :one
SELECT diagnostics_opt_in FROM users WHERE id = @id AND disabled_at IS NULL;
