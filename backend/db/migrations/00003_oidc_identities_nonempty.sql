-- +goose Up
ALTER TABLE oidc_identities
    ADD CONSTRAINT oidc_identities_issuer_nonempty CHECK (issuer <> '') NOT VALID;
ALTER TABLE oidc_identities
    ADD CONSTRAINT oidc_identities_subject_nonempty CHECK (subject <> '') NOT VALID;
