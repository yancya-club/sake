-- pg_notify CDC triggers for SQLQL Live Queries (EMIT CHANGES)
CREATE OR REPLACE FUNCTION "public"."sqlql_notify_sake_bottles"()
RETURNS trigger
LANGUAGE plpgsql
AS $sqlql$
DECLARE
  v_id text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_id := OLD."id"::text;
  ELSE
    v_id := NEW."id"::text;
  END IF;
  PERFORM pg_notify(
    'sqlql_changes',
    json_build_object(
      'schema', TG_TABLE_SCHEMA,
      'table', TG_TABLE_NAME,
      'op', TG_OP,
      'id', v_id
    )::text
  );
  RETURN NULL;
END;
$sqlql$;

DROP TRIGGER IF EXISTS "sqlql_trg_sake_bottles_changes" ON "public"."sake_bottles";
CREATE TRIGGER "sqlql_trg_sake_bottles_changes"
  AFTER INSERT OR UPDATE OR DELETE ON "public"."sake_bottles"
  FOR EACH ROW EXECUTE FUNCTION "public"."sqlql_notify_sake_bottles"();

CREATE OR REPLACE FUNCTION "public"."sqlql_notify_tasting_logs"()
RETURNS trigger
LANGUAGE plpgsql
AS $sqlql$
DECLARE
  v_id text;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_id := OLD."id"::text;
  ELSE
    v_id := NEW."id"::text;
  END IF;
  PERFORM pg_notify(
    'sqlql_changes',
    json_build_object(
      'schema', TG_TABLE_SCHEMA,
      'table', TG_TABLE_NAME,
      'op', TG_OP,
      'id', v_id
    )::text
  );
  RETURN NULL;
END;
$sqlql$;

DROP TRIGGER IF EXISTS "sqlql_trg_tasting_logs_changes" ON "public"."tasting_logs";
CREATE TRIGGER "sqlql_trg_tasting_logs_changes"
  AFTER INSERT OR UPDATE OR DELETE ON "public"."tasting_logs"
  FOR EACH ROW EXECUTE FUNCTION "public"."sqlql_notify_tasting_logs"();
