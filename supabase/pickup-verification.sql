-- Read-only deployment verification. Run after pickup-service-limits.sql.
select
  to_regprocedure('public.create_pickup_order(uuid,text,text,text,timestamptz,text,jsonb,text,jsonb,jsonb,text,boolean)') is not null as checkout_installed,
  to_regprocedure('public.update_pickup_details(uuid,text,text,text)') is not null as details_installed,
  to_regprocedure('public.confirm_pickup_handover(uuid,text)') is not null as handover_installed,
  to_regprocedure('public.complete_pickup_order(uuid)') is not null as code_free_completion_installed,
  (select count(*) = 2 from pg_trigger where tgrelid = 'public.orders'::regclass and tgenabled <> 'D'
    and tgname in ('orders_pickup_service_limits_insert', 'orders_pickup_service_limits_update')) as pickup_limits_enabled,
  coalesce(has_function_privilege('authenticated', to_regprocedure('public.complete_pickup_order(uuid)'), 'execute'), false) as participant_completion_enabled,
  not coalesce(has_function_privilege('anon', to_regprocedure('public.complete_pickup_order(uuid)'), 'execute'), true) as anonymous_completion_blocked,
  not has_table_privilege('authenticated', 'public.pickup_codes', 'select') as pickup_codes_hidden_from_browser,
  not has_function_privilege('authenticated', 'public.create_order_with_items(uuid,text,text,text,timestamptz,text,jsonb,text,jsonb,jsonb)', 'execute') as old_checkout_blocked,
  not has_function_privilege('anon', 'public.create_pickup_order(uuid,text,text,text,timestamptz,text,jsonb,text,jsonb,jsonb,text,boolean)', 'execute') as anonymous_checkout_blocked,
  not has_column_privilege('authenticated', 'public.orders', 'handed_over_at', 'update') as handover_not_directly_writable,
  not has_column_privilege('authenticated', 'public.products', 'reserved_stock', 'update') as stock_reservation_protected,
  (select relrowsecurity from pg_class where oid = 'public.pickup_codes'::regclass) as pickup_codes_rls,
  not exists(select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'pickup_codes') as codes_not_published;

select wanted.table_name,
  exists(select 1 from pg_publication_tables p where p.pubname = 'supabase_realtime'
    and p.schemaname = 'public' and p.tablename = wanted.table_name) as realtime_enabled
from (values ('vendors'), ('orders'), ('messages'), ('notifications')) wanted(table_name);

select service_flow, status, count(*) as order_count from public.orders group by service_flow, status order by service_flow, status;
