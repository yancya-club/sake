-- SQLQL 4-role separation (compatible with vanilla PostgreSQL and Neon / managed PG)
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sqlql_writer') THEN
    CREATE ROLE sqlql_writer NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sqlql_reader') THEN
    CREATE ROLE sqlql_reader LOGIN PASSWORD 'sqlql_reader_dev';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'sqlql_app') THEN
    CREATE ROLE sqlql_app LOGIN PASSWORD 'sqlql_app_dev' IN ROLE sqlql_reader;
  END IF;
END $$;

CREATE SCHEMA IF NOT EXISTS app;
GRANT USAGE ON SCHEMA public, app TO sqlql_reader, sqlql_app, sqlql_writer;
GRANT CREATE ON SCHEMA app TO sqlql_writer;
