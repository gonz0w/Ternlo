SELECT 1::smallint
WHERE (SELECT array_agg(attname::text || ':' || atttypid::regtype::text ORDER BY attnum)
       FROM pg_catalog.pg_attribute
       WHERE attrelid = 'public.readings'::regclass AND attnum > 0 AND NOT attisdropped AND attnotnull)
      = ARRAY['tenant_id:bigint','sensor_id:bigint','sequence:bigint','tenths:smallint']
  AND EXISTS (SELECT FROM pg_catalog.pg_constraint WHERE conrelid = 'public.readings'::regclass
              AND contype = 'p' AND conkey = ARRAY[1,2,3]::smallint[])
  AND has_table_privilege('public.readings','INSERT')
  AND has_table_privilege('public.readings','SELECT')
  AND NOT has_table_privilege('public.readings','UPDATE,DELETE,TRUNCATE')
  AND (SELECT count(*) FROM pg_catalog.pg_attribute
       WHERE attrelid = 'public.readings'::regclass AND attnum > 0 AND NOT attisdropped) = 4
  AND EXISTS (SELECT FROM pg_catalog.pg_constraint WHERE conrelid = 'public.readings'::regclass
              AND contype = 'c' AND convalidated
              AND pg_get_expr(conbin, conrelid) = $$((sequence >= 0) AND (sequence <= '4294967295'::bigint))$$)
  AND current_user = 'ternlo_app'
