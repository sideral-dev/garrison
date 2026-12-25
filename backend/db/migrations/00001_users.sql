-- +goose Up
CREATE TABLE users (
    id            uuid PRIMARY KEY DEFAULT uuidv7(),
    -- Lower case. NULL for accounts that only sign in through OIDC.
    username      text UNIQUE
                  CONSTRAINT users_username_format CHECK (username ~ '^[a-z0-9][a-z0-9._-]{2,31}$'),
    display_name  text NOT NULL
                  CONSTRAINT users_display_name_length CHECK (char_length(display_name) BETWEEN 1 AND 128),
    email         text
                  CONSTRAINT users_email_length CHECK (char_length(email) BETWEEN 3 AND 254),
    role          text NOT NULL DEFAULT 'user'
                  CONSTRAINT users_role_known CHECK (role IN ('admin', 'user')),
    -- argon2id in PHC string format. NULL when the account has no password.
    password_hash text,
    created_at    timestamptz NOT NULL,
    updated_at    timestamptz NOT NULL,
    -- A disabled account cannot sign in and its sessions are refused.
    disabled_at   timestamptz
);

CREATE TABLE oidc_identities (
    issuer        text NOT NULL,
    subject       text NOT NULL,
    user_id       uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at    timestamptz NOT NULL,
    last_login_at timestamptz NOT NULL,
    PRIMARY KEY (issuer, subject)
);

CREATE INDEX oidc_identities_user_id_idx ON oidc_identities (user_id);
