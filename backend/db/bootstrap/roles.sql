-- Creates the two database roles and the database. Run once, as a superuser, on a new
-- Postgres. Used as it is by the local compose stack and by the integration tests.
-- Production uses the same split with real passwords.
--
--   garrison_migrate  owns the schema; used only by `api migrate up`
--   garrison_app      reads and writes rows; cannot change the schema
CREATE ROLE garrison_migrate LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION PASSWORD 'garrison_migrate';
CREATE ROLE garrison_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION PASSWORD 'garrison_app';
CREATE DATABASE garrison OWNER garrison_migrate;

\connect garrison

REVOKE ALL ON DATABASE garrison FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CONNECT ON DATABASE garrison TO garrison_app;
GRANT USAGE ON SCHEMA public TO garrison_app;

-- Migration history lives in its own schema, unreadable and unwritable by garrison_app.
CREATE SCHEMA migrations AUTHORIZATION garrison_migrate;
REVOKE ALL ON SCHEMA migrations FROM PUBLIC;

ALTER ROLE garrison_migrate IN DATABASE garrison SET search_path = public;
ALTER ROLE garrison_app IN DATABASE garrison SET search_path = public;

-- Every table and sequence that a migration creates in public is usable by the app role.
ALTER DEFAULT PRIVILEGES FOR ROLE garrison_migrate IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO garrison_app;
ALTER DEFAULT PRIVILEGES FOR ROLE garrison_migrate IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO garrison_app;
