-- +goose Up
-- The person's choice to let the app send its traces and error reports through the API.
-- Off until they say otherwise. A constant default: no table rewrite, and the previous
-- version of the app, which does not know the column, keeps inserting rows.
ALTER TABLE users
    ADD COLUMN diagnostics_opt_in boolean NOT NULL DEFAULT false;
