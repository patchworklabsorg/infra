-- modules/weave/db-roles.sql
-- Database roles for one Weave instance. weave-web runs this file and then
-- db-roles-database.sql (in each app database) before and after
-- `bin/rails db:prepare`, as the bootstrap superuser `weave` over the local
-- socket in the db container (`docker exec ... psql -U weave`). Both files are
-- idempotent.
--
--   weave        bootstrap superuser. With lock_superuser, no password, so it
--                can sign in only over the local socket inside the db
--                container, never over the network. Only operators with a
--                shell on the host can use it.
--   weave_app    the role the app signs in with. Not a superuser. It owns the
--                app's tables, so migrations work. It does not own the
--                databases or the public schema: an owner of those could drop
--                the audit tables.
--   weave_audit  owns the console audit tables (Console1984, Audits1984 and
--                console_access_requests). NOLOGIN. weave_app may read and add
--                rows there, and change only the columns the app must change,
--                so a console cannot delete or rewrite its own records. See
--                docs/CONSOLE_ACCESS.md in the Weave repo.
--   weave_read   the role Blazer signs in with. It may read the primary
--                database and change no table. Like any role, it can change
--                its own password and settings; the next weave-web start sets
--                them again. It signs in with
--                BLAZER_DB_PASSWORD from the env file. Without that key it
--                cannot sign in, and Weave's Blazer uses weave_app.
--
-- weave_app signs in with POSTGRES_PASSWORD from the instance env file. The
-- module passes the current file to psql (`docker exec --env-file`), so a new
-- password in the file takes effect at the next weave-web start.

\set ON_ERROR_STOP on

SELECT NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'weave_app') AS create_app \gset
\if :create_app
  CREATE ROLE weave_app LOGIN;
\endif
ALTER ROLE weave_app WITH LOGIN NOSUPERUSER CREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
-- weave_app can set its own defaults, for example a search_path that puts
-- another schema first. Clear them.
ALTER ROLE weave_app RESET ALL;
\set app_password `printf '%s' "$POSTGRES_PASSWORD"`
ALTER ROLE weave_app PASSWORD :'app_password';
\unset app_password

SELECT NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'weave_audit') AS create_audit \gset
\if :create_audit
  CREATE ROLE weave_audit NOLOGIN;
\endif

SELECT NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'weave_read') AS create_read \gset
\if :create_read
  CREATE ROLE weave_read NOLOGIN;
\endif
ALTER ROLE weave_read WITH NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
ALTER ROLE weave_read RESET ALL;
-- The grants are the limit. This setting is a second layer: a session can turn
-- it off and could then still make large objects.
ALTER ROLE weave_read SET default_transaction_read_only = on;
\set read_password `printf '%s' "$BLAZER_DB_PASSWORD"`
SELECT :'read_password' <> '' AS has_read_password \gset
\if :has_read_password
  ALTER ROLE weave_read LOGIN PASSWORD :'read_password';
\else
  ALTER ROLE weave_read NOLOGIN PASSWORD NULL;
\endif
\unset read_password

-- The app knows POSTGRES_PASSWORD, so the superuser must not accept it. The
-- module sets lock_superuser only when dbRoles.lockSuperuser is on: a deploy
-- that rolls back to units that sign in as `weave` then fails, so this comes
-- in a second deploy, after the weave_app units work (see the module header).
\if :{?lock_superuser}
\else
  \set lock_superuser false
\endif
\if :lock_superuser
  ALTER ROLE weave PASSWORD NULL;
\endif

-- The superuser owns the app's databases (db:prepare may create the queue
-- database as weave_app on a new host). db-roles-database.sql then runs in
-- each database and sets what weave_app may do there.
DO $$
DECLARE db text;
BEGIN
  FOR db IN SELECT datname FROM pg_database WHERE datname IN ('weave_production', 'weave_production_queue') LOOP
    EXECUTE format('ALTER DATABASE %I OWNER TO weave', db);
    EXECUTE format('ALTER ROLE weave_app IN DATABASE %I RESET ALL', db);
    EXECUTE format('ALTER ROLE weave_read IN DATABASE %I RESET ALL', db);
  END LOOP;
END $$;
