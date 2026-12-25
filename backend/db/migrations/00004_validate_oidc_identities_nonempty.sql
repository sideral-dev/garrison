-- +goose Up
ALTER TABLE oidc_identities
    VALIDATE CONSTRAINT oidc_identities_issuer_nonempty;
ALTER TABLE oidc_identities
    VALIDATE CONSTRAINT oidc_identities_subject_nonempty;
