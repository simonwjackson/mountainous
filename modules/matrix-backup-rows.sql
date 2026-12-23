-- The exact row count of every table in the current database:
--   <database> <schema.table> <rows>
-- The backup writes this next to each dump, in the dump's own snapshot. The
-- restore drill runs it again on the restored database; the two must match.
-- e2e_one_time_keys_json is left out because the dump leaves its rows out.
select
  current_database(),
  format('%I.%I', schemaname, tablename),
  (xpath(
    '//rows/text()',
    query_to_xml(format('select count(*) as rows from %I.%I', schemaname, tablename), false, true, '')
  ))[1]::text
from pg_tables
where schemaname not in ('pg_catalog', 'information_schema')
  and tablename <> 'e2e_one_time_keys_json'
order by 2;
