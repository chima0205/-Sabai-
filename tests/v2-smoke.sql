\set ON_ERROR_STOP on

do $$
begin
  if current_database()<>'sabai_v2_test' then
    raise exception 'Refusing to run destructive smoke fixtures outside sabai_v2_test';
  end if;
end $$;

begin;
do $$
declare
  v_store uuid;
  v_admin uuid:='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  v_staff uuid:='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
  v_session uuid;
  v_second_session uuid;
  v_order uuid;
  v_direct_order uuid;
  v_product uuid;
  v_product_two uuid;
  v_units uuid[];
  v_result jsonb;
  v_batch uuid;
  v_version integer;
  v_used integer;
  v_remaining integer;
begin
  select id into strict v_store from public.stores order by created_at limit 1;
  select id into strict v_product from public.products where store_id=v_store order by display_order limit 1;
  select id into strict v_product_two from public.products where store_id=v_store
    order by display_order offset 1 limit 1;

  insert into auth.users(id,email) values(v_admin,'admin@sabai-test.invalid')
  on conflict(id) do nothing;
  insert into auth.users(id,email) values(v_staff,'staff@sabai-test.invalid')
  on conflict(id) do nothing;
  insert into public.staff_members(store_id,user_id,role,active)
  values(v_store,v_admin,'admin',true)
  on conflict(store_id,user_id) do update set role='admin',active=true;
  insert into public.staff_members(store_id,user_id,role,active)
  values(v_store,v_staff,'staff',true)
  on conflict(store_id,user_id) do update set role='staff',active=true;
  perform set_config('request.jwt.claim.sub',v_admin::text,true);

  v_session:=public.create_business_session(
    '測試場次',false,v_store,null,'sabai-test-session-first-0001');
  if public.create_business_session('ignored retry',false,v_store,null,
      'sabai-test-session-first-0001')<>v_session then
    raise exception 'Idempotent session retry created a second session';
  end if;
  v_batch:=public.ensure_sugar_batch(v_session);

  v_order:=public.create_order(v_session,
    jsonb_build_array(jsonb_build_object('product_id',v_product,'quantity',28),
      jsonb_build_object('product_id',v_product_two,'quantity',1)),
    '',true,'sabai-test-order-28-create-0001');
  if public.create_order(v_session,
      jsonb_build_array(jsonb_build_object('product_id',v_product,'quantity',28),
        jsonb_build_object('product_id',v_product_two,'quantity',1)),
      '',true,'sabai-test-order-28-create-0001')<>v_order then
    raise exception 'Idempotent order retry created another order';
  end if;
  perform public.mark_prepared(v_order,'sabai-test-order-28-prepared-0001');
  v_result:=public.mark_produced(v_order,'sabai-test-order-28-produced-0001');
  if (v_result->>'produced')::integer<>29
    or (v_result->>'capacity_shortfall')::integer<>29 then
    raise exception 'A not-started batch blocked or misreported over-capacity production: %',v_result;
  end if;
  if (select count(*) from public.order_item_units u
      join public.order_items i on i.id=u.order_item_id where i.order_id=v_order)<>29 then
    raise exception 'Per-unit identities were not created';
  end if;

  select array_agg(id order by unit_number) into v_units
  from (
    select u.id,u.unit_number from public.order_item_units u
    join public.order_items i on i.id=u.order_item_id
    where i.order_id=v_order order by u.unit_number limit 2
  ) selected;
  perform public.collect_order_units(v_order,v_units,'direct','sabai-test-partial-collect-0001');
  if (select fulfillment_status from public.orders where id=v_order)<>'partially_collected' then
    raise exception 'Partial collection status was not updated';
  end if;
  perform public.collect_order_units(v_order,v_units,'direct','sabai-test-partial-collect-0001');
  if (select sum(collected_quantity) from public.order_items where order_id=v_order)<>2 then
    raise exception 'Idempotent collection retry duplicated or lost units';
  end if;
  select version into v_version from public.orders where id=v_order;
  select array_agg(id order by unit_number) into v_units
  from (
    select u.id,u.unit_number from public.order_item_units u
    join public.order_items i on i.id=u.order_item_id
    where i.order_id=v_order and u.collected_at is not null
    order by u.unit_number limit 1
  ) selected;
  perform public.set_order_collected_units(v_order,v_units,v_version,
    'sabai-test-correct-collection-0001');
  if (select sum(collected_quantity) from public.order_items where order_id=v_order)<>1 then
    raise exception 'Per-unit collection correction failed';
  end if;
  perform public.end_sugar_batch(v_batch,'測試提早結束');

  v_direct_order:=public.create_order(v_session,
    jsonb_build_array(jsonb_build_object('product_id',v_product,'quantity',2)),
    '',true,'sabai-test-direct-delivery-order-01');
  perform public.collect_order_fulfillment(v_direct_order,'sabai-test-direct-delivery-0001');
  if (select fulfillment_status from public.orders where id=v_direct_order)<>'fully_collected'
    or (select production_status from public.orders where id=v_direct_order)<>'completed' then
    raise exception 'Unprepared direct delivery did not complete atomically';
  end if;
  perform public.undo_fulfillment('sabai-test-direct-delivery-0001',
    'sabai-test-direct-delivery-undo-001');
  if (select production_status from public.orders where id=v_direct_order)<>'pending'
    or (select fulfillment_status from public.orders where id=v_direct_order)<>'not_collected' then
    raise exception 'Direct-delivery undo did not restore production and collection states';
  end if;

  v_direct_order:=public.create_order(v_session,
    jsonb_build_array(jsonb_build_object('product_id',v_product,'quantity',30)),
    '',true,'sabai-test-order-30-create-001');
  perform public.mark_prepared(v_direct_order,'sabai-test-order-30-prepared-001');
  v_batch:=public.start_sugar_cooking(v_session,'sabai-test-cook-batch-first-0001');
  select id into strict v_batch from public.sugar_batches
  where business_session_id=v_session order by batch_number desc limit 1;
  perform public.confirm_sugar_ready(v_batch);
  v_result:=public.mark_produced(v_direct_order,'sabai-test-order-30-produced-001');
  select used_capacity,remaining_capacity into v_used,v_remaining
  from public.sugar_batches where id=v_batch;
  if v_used<>30 or v_remaining<>0 or (v_result->>'capacity_shortfall')::integer<>5 then
    raise exception 'Over-capacity batch accounting was incorrect: used %, remaining %, result %',
      v_used,v_remaining,v_result;
  end if;
  select version into v_version from public.orders where id=v_direct_order;
  perform public.set_order_produced_quantities(v_direct_order,
    (select jsonb_agg(jsonb_build_object('order_item_id',id,'produced_quantity',28))
     from public.order_items where order_id=v_direct_order),
    v_version,'sabai-test-production-correction-0001');
  if (select used_capacity from public.sugar_batches where id=v_batch)<>30 then
    raise exception 'Reducing production count incorrectly refunded sugar';
  end if;
  if not exists(
    select 1 from public.get_business_session_summaries(v_store)
    where id=v_session and order_count=3 and product_quantity=61
      and discount=(select sum(discount_amount) from public.orders where business_session_id=v_session)
  ) then raise exception 'Session summaries are missing or incorrectly aggregated'; end if;

  begin
    perform public.create_business_session('stale device',false,v_store,null,
      'sabai-test-stale-session-request-01');
    raise exception 'A stale device unexpectedly replaced the current session';
  exception when sqlstate '40001' then null;
  end;
  perform set_config('request.jwt.claim.sub',v_staff::text,true);
  begin
    perform public.create_business_session('staff override',true,v_store,v_session,
      'sabai-test-staff-session-override-01');
    raise exception 'A non-admin confirmed an unresolved session switch';
  exception when raise_exception then
    if sqlerrm='A non-admin confirmed an unresolved session switch' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',v_admin::text,true);
  v_second_session:=public.create_business_session('測試場次',true,v_store,v_session,
    'sabai-test-session-second-0002');
  v_order:=public.create_order(v_second_session,
    jsonb_build_array(jsonb_build_object('product_id',v_product,'quantity',1)),
    '',true,'sabai-test-second-session-order-1');
  if (select order_number from public.orders where id=v_order)<>'A001' then
    raise exception 'New session did not restart order numbering at A001';
  end if;
  update public.business_sessions set next_order_number=1000 where id=v_second_session;
  v_order:=public.create_order(v_second_session,
    jsonb_build_array(jsonb_build_object('product_id',v_product,'quantity',1)),
    '',true,'sabai-test-order-number-1000');
  if (select order_number from public.orders where id=v_order)<>'A1000' then
    raise exception 'Order numbering above 999 was truncated';
  end if;
  if (select count(*) from public.business_sessions
      where store_id=v_store and business_date=(now() at time zone 'Asia/Taipei')::date
      and session_name='測試場次')<>2 then
    raise exception 'Same-day sessions with duplicate names were incorrectly blocked';
  end if;

  perform set_config('request.jwt.claim.sub',v_staff::text,true);
  begin
    perform public.delete_business_session(v_session,'刪除此場次 '||v_session::text);
    raise exception 'A non-admin unexpectedly deleted a business session';
  exception when raise_exception then
    if sqlerrm='A non-admin unexpectedly deleted a business session' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',v_admin::text,true);
  perform public.delete_business_session(v_session,'刪除此場次 '||v_session::text);
  if exists(select 1 from public.orders where business_session_id=v_session)
    or not exists(select 1 from public.orders
      where business_session_id=v_second_session and order_number='A001') then
    raise exception 'Deleting a session did not isolate its records';
  end if;
  perform public.close_business_session(v_second_session,true);
  perform public.reset_business_history(v_store,'確認清除所有營業紀錄');
  if exists(select 1 from public.business_sessions where store_id=v_store)
    or not exists(select 1 from public.products where store_id=v_store)
    or not exists(select 1 from public.staff_members where store_id=v_store and user_id=v_admin) then
    raise exception 'Reset did not preserve products and staff or clear sessions';
  end if;
  if has_function_privilege('anon',
       'public.create_business_session(text,boolean,uuid,uuid,text)','EXECUTE')
    or has_function_privilege('anon',
       'public.set_order_produced_quantities(uuid,jsonb,integer,text)','EXECUTE') then
    raise exception 'Anonymous execution is still granted on internal RPCs';
  end if;
  if has_table_privilege('anon','public.orders','SELECT') then
    raise exception 'Anonymous users can directly read private orders';
  end if;
  if not exists(select 1 from pg_publication_tables
      where pubname='supabase_realtime' and schemaname='public' and tablename='order_item_units') then
    raise exception 'Per-unit table is missing from Realtime publication';
  end if;
  raise notice 'V2 PostgreSQL smoke assertions passed';
end $$;
rollback;
