-- Sabai V2 additive migration.
-- Apply after the existing database.sql migration. This script preserves all
-- current business and configuration data; it does not delete records.
begin;

alter table public.business_sessions
  add column if not exists session_name text not null default '營業場次';

update public.business_sessions
set session_name='營業場次'
where session_name is null or btrim(session_name)='';

alter table public.business_sessions
  drop constraint if exists business_sessions_store_id_business_date_key;

create index if not exists business_sessions_store_date_name_idx
  on public.business_sessions(store_id,business_date,session_name);

alter table public.sugar_batches
  drop constraint if exists batch_capacity;
alter table public.sugar_batches
  drop constraint if exists batch_capacity_v2;
alter table public.sugar_batches
  add constraint batch_capacity_v2 check (
    (status in ('cooking','not_started') and remaining_capacity=0)
    or (status not in ('cooking','not_started')
      and remaining_capacity=greatest(capacity-used_capacity,0))
  );

alter table public.sugar_usage_logs
  alter column sugar_batch_id drop not null;
alter table public.sugar_usage_logs
  drop constraint if exists sugar_usage_logs_operation_type_check;
alter table public.sugar_usage_logs
  add constraint sugar_usage_logs_operation_type_check
  check (operation_type in ('production','production_correction','ready_stock',
    'manual_adjust','depleted','waste'));

alter table public.order_items
  drop constraint if exists quantities_not_exceeded;
alter table public.order_items
  drop constraint if exists quantities_not_exceeded_v2;
alter table public.order_items
  add constraint quantities_not_exceeded_v2 check (
    produced_quantity+ready_stock_quantity+voided_quantity<=quantity+waste_quantity
    and collected_quantity+voided_quantity<=quantity
    and prepared_quantity<=quantity+waste_quantity
  );

alter table public.fulfillment_logs
  drop constraint if exists fulfillment_logs_source_check;
alter table public.fulfillment_logs
  add constraint fulfillment_logs_source_check
  check (source in ('kitchen','ready_stock','direct'));
alter table public.fulfillment_logs
  add column if not exists unit_ids uuid[] not null default '{}';
alter table public.fulfillment_logs
  add column if not exists actor_user_id uuid references auth.users(id);
alter table public.audit_logs
  add column if not exists actor_user_id uuid references auth.users(id);

create table if not exists public.order_item_units (
  id uuid primary key default gen_random_uuid(),
  order_item_id uuid not null references public.order_items(id) on delete cascade,
  unit_number integer not null check (unit_number>0),
  collected_at timestamptz,
  collected_by uuid references auth.users(id),
  collection_source text check (
    collection_source is null or collection_source in ('kitchen','ready_stock','direct','legacy')
  ),
  collection_operation_key text,
  created_at timestamptz not null default now(),
  unique(order_item_id,unit_number),
  check ((collected_at is null and collection_source is null and collection_operation_key is null)
    or (collected_at is not null and collection_source is not null))
);

insert into public.order_item_units(order_item_id,unit_number,collected_at,collection_source)
select i.id,units.unit_number,
  case when units.unit_number<=i.collected_quantity then coalesce(
    (select max(fl.created_at) from public.fulfillment_logs fl where fl.order_item_id=i.id),
    o.fulfilled_at,o.updated_at
  ) else null end,
  case when units.unit_number<=i.collected_quantity then 'legacy' else null end
from public.order_items i
join public.orders o on o.id=i.order_id
cross join lateral generate_series(1,i.quantity) as units(unit_number)
on conflict(order_item_id,unit_number) do nothing;

create or replace function public.sync_order_item_units()
returns trigger
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_count integer;
  v_collected integer;
  v_max integer;
begin
  select count(*),count(*) filter(where collected_at is not null),coalesce(max(unit_number),0)
  into v_count,v_collected,v_max from public.order_item_units where order_item_id=new.id;
  if new.quantity<v_collected then
    raise exception '訂購數量不可低於已領取的逐串數量';
  end if;
  if v_count>new.quantity then
    delete from public.order_item_units where id in (
      select id from public.order_item_units
      where order_item_id=new.id and collected_at is null
      order by unit_number desc limit v_count-new.quantity
    );
    v_count:=new.quantity;
  elsif v_count<new.quantity then
    insert into public.order_item_units(order_item_id,unit_number)
    select new.id,n from generate_series(v_max+1,v_max+(new.quantity-v_count)) n;
  end if;
  return new;
end $$;

drop trigger if exists sync_order_item_units on public.order_items;
create trigger sync_order_item_units
after insert or update of quantity on public.order_items
for each row execute function public.sync_order_item_units();

alter table public.order_item_units enable row level security;
drop policy if exists order_item_units_staff_read on public.order_item_units;
create policy order_item_units_staff_read on public.order_item_units
for select to authenticated using (
  exists(select 1 from public.order_items i where i.id=order_item_id
    and public.is_staff_for_order(i.order_id))
);
revoke all on public.order_item_units from public,anon,authenticated;
grant select on public.order_item_units to authenticated;

create or replace function public.create_business_session(
  p_session_name text,
  p_confirm_unresolved boolean,
  p_store_id uuid,
  p_expected_session_id uuid,
  p_idempotency_key text
)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_store_id uuid;
  v_current public.business_sessions;
  v_session_id uuid;
  v_today date:=(now() at time zone 'Asia/Taipei')::date;
  v_unresolved integer;
  v_existing jsonb;
begin
  if auth.uid() is null or nullif(btrim(p_session_name),'') is null
    or p_idempotency_key is null then
    raise exception '請輸入有效的營業場次名稱';
  end if;
  select s.id into v_store_id from public.stores s
  where p_store_id is null or s.id=p_store_id
  order by s.created_at limit 1 for update;
  if v_store_id is null or not public.is_staff_for_store(v_store_id) then
    raise exception '工作人員權限不足';
  end if;
  select result into v_existing from public.operation_receipts
  where idempotency_key=p_idempotency_key;
  if v_existing is not null then return (v_existing->>'session_id')::uuid; end if;

  select * into v_current from public.business_sessions
  where store_id=v_store_id and status='open' for update;
  if v_current.id is distinct from p_expected_session_id then
    raise exception using message='目前營業場次已由其他裝置變更，請重新載入後再建立',
      errcode='40001';
  end if;
  if found then
    select count(*) into v_unresolved from public.orders o
    where o.business_session_id=v_current.id and o.lifecycle_status='active'
      and (o.payment_status in ('unpaid','balance_due')
        or o.fulfillment_status<>'fully_collected'
        or o.production_status<>'completed');
    if v_unresolved>0 and not p_confirm_unresolved then
      raise exception '目前場次仍有 % 筆未結清或未完成訂單，請確認後再建立新場次',v_unresolved;
    end if;
    if v_unresolved>0 and not public.is_admin_for_store(v_store_id) then
      raise exception '仍有未完成訂單時，僅管理員可確認建立新場次';
    end if;
    update public.business_sessions set status='closed',public_tracking_enabled=false,
      closed_at=now(),updated_at=now() where id=v_current.id;
  end if;

  insert into public.business_sessions(store_id,business_date,session_name,status,
    public_tracking_enabled,next_order_number)
  values(v_store_id,v_today,btrim(p_session_name),'open',true,1)
  returning id into v_session_id;
  insert into public.settlements(business_session_id) values(v_session_id)
  on conflict(business_session_id) do nothing;
  insert into public.public_status(store_id,is_open,updated_at)
  values(v_store_id,true,now())
  on conflict(store_id) do update set is_open=true,updated_at=excluded.updated_at;
  perform public.ensure_sugar_batch(v_session_id);
  insert into public.audit_logs(business_session_id,action,actor_user_id,new_value)
  values(v_session_id,'create_business_session',auth.uid(),
    jsonb_build_object('session_name',btrim(p_session_name),'closed_previous',v_current.id));
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'create_business_session',
    jsonb_build_object('session_id',v_session_id));
  return v_session_id;
end $$;

create or replace function public.open_business_session(p_store_id uuid default null)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_store_id uuid;
  v_session_id uuid;
  v_today date:=(now() at time zone 'Asia/Taipei')::date;
begin
  select s.id into v_store_id from public.stores s
  where p_store_id is null or s.id=p_store_id
  order by s.created_at limit 1 for update;
  if v_store_id is null or not public.is_staff_for_store(v_store_id) then
    raise exception '工作人員權限不足';
  end if;
  select id into v_session_id from public.business_sessions
  where store_id=v_store_id and status='open' for update;
  if v_session_id is null then
    select id into v_session_id from public.business_sessions
    where store_id=v_store_id and business_date=v_today
    order by opened_at desc limit 1 for update;
    if v_session_id is not null then
      update public.business_sessions set status='open',public_tracking_enabled=true,
        closed_at=null,updated_at=now() where id=v_session_id;
    else
      insert into public.business_sessions(store_id,business_date,session_name)
      values(v_store_id,v_today,'營業場次')
      returning id into v_session_id;
      insert into public.settlements(business_session_id) values(v_session_id)
      on conflict(business_session_id) do nothing;
    end if;
  end if;
  insert into public.public_status(store_id,is_open,updated_at)
  values(v_store_id,true,now())
  on conflict(store_id) do update set is_open=true,updated_at=excluded.updated_at;
  perform public.ensure_sugar_batch(v_session_id);
  insert into public.audit_logs(business_session_id,action,actor_user_id,new_value)
  values(v_session_id,'open_business_session',auth.uid(),
    jsonb_build_object('session_id',v_session_id));
  return v_session_id;
end $$;

create or replace function public.close_business_session(
  p_session_id uuid,
  p_confirm_unresolved boolean
)
returns void
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_store_id uuid;
  v_unresolved integer;
begin
  select store_id into v_store_id from public.business_sessions
  where id=p_session_id and status='open' for update;
  if not found or not public.is_staff_for_session(p_session_id) then
    raise exception '工作人員權限不足或營業場次不存在';
  end if;
  select count(*) into v_unresolved from public.orders o
  where o.business_session_id=p_session_id and o.lifecycle_status='active'
    and (o.payment_status in ('unpaid','balance_due')
      or o.fulfillment_status<>'fully_collected'
      or o.production_status<>'completed');
  if v_unresolved>0 and not p_confirm_unresolved then
    raise exception '目前場次仍有 % 筆未結清或未完成訂單，請確認後再結束',v_unresolved;
  end if;
  if v_unresolved>0 and not public.is_admin_for_store(v_store_id) then
    raise exception '仍有未完成訂單時，僅管理員可確認結束營業';
  end if;
  update public.business_sessions set status='closed',public_tracking_enabled=false,
    closed_at=now(),updated_at=now() where id=p_session_id;
  update public.public_status set is_open=false,updated_at=now() where store_id=v_store_id;
  insert into public.audit_logs(business_session_id,action,actor_user_id,new_value)
  values(p_session_id,'close_business',auth.uid(),jsonb_build_object('closed_at',now(),
    'unresolved_orders',v_unresolved));
end $$;

create or replace function public.close_business_session(p_session_id uuid)
returns void
language sql
security definer
set search_path=pg_catalog,public
as $$ select public.close_business_session(p_session_id,false) $$;

create or replace function public.delete_business_session(
  p_session_id uuid,
  p_confirmation text
)
returns void
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_session public.business_sessions;
begin
  select * into v_session from public.business_sessions
  where id=p_session_id for update;
  if not found or not public.is_admin_for_store(v_session.store_id) then
    raise exception '僅管理員可刪除營業場次';
  end if;
  if v_session.status='open' then raise exception '請先結束目前營業場次'; end if;
  if p_confirmation<>'刪除此場次 '||p_session_id::text then
    raise exception '場次確認文字不符';
  end if;
  delete from public.operation_receipts r
  where r.result->>'session_id'=p_session_id::text
    or r.result->>'order_id' in (
      select o.id::text from public.orders o where o.business_session_id=p_session_id
    )
    or r.result->>'batch_id' in (
      select b.id::text from public.sugar_batches b where b.business_session_id=p_session_id
    )
    or exists(
      select 1 from jsonb_array_elements(
        case when jsonb_typeof(r.result->'orders')='array'
          then r.result->'orders' else '[]'::jsonb end
      ) as entry
      join public.orders o on o.id=(entry->>'order_id')::uuid
      where o.business_session_id=p_session_id
    );
  delete from public.fulfillment_logs where order_id in
    (select id from public.orders where business_session_id=p_session_id);
  delete from public.sugar_usage_logs where order_id in
    (select id from public.orders where business_session_id=p_session_id)
    or sugar_batch_id in (select id from public.sugar_batches where business_session_id=p_session_id);
  delete from public.audit_logs where business_session_id=p_session_id
    or order_id in (select id from public.orders where business_session_id=p_session_id);
  delete from public.payment_transactions where business_session_id=p_session_id;
  delete from public.orders where business_session_id=p_session_id;
  delete from public.sugar_batches where business_session_id=p_session_id;
  delete from public.expense_items where business_session_id=p_session_id;
  delete from public.settlements where business_session_id=p_session_id;
  delete from public.business_sessions where id=p_session_id;
end $$;

create or replace function public.reset_business_history(
  p_store_id uuid,
  p_confirmation text
)
returns void
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_session public.business_sessions;
begin
  if auth.uid() is null or not public.is_admin_for_store(p_store_id) then
    raise exception '僅管理員可清除營業紀錄';
  end if;
  if p_confirmation<>'確認清除所有營業紀錄' then
    raise exception '確認文字不符';
  end if;
  if exists(select 1 from public.business_sessions where store_id=p_store_id and status='open') then
    raise exception '請先結束所有營業場次';
  end if;
  for v_session in select * from public.business_sessions where store_id=p_store_id for update
  loop
    perform public.delete_business_session(v_session.id,'刪除此場次 '||v_session.id::text);
  end loop;
  delete from public.public_status where store_id=p_store_id;
  insert into public.public_status(store_id,is_open,updated_at)
  values(p_store_id,false,now())
  on conflict(store_id) do update set is_open=false,updated_at=excluded.updated_at;
end $$;

create or replace function public.confirm_sugar_ready(p_batch_id uuid)
returns void
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare v_batch public.sugar_batches;
begin
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found or not public.is_staff_for_session(v_batch.business_session_id) then
    raise exception '工作人員權限不足或糖鍋不存在';
  end if;
  if v_batch.status<>'cooking' then raise exception '目前糖鍋不是煮糖中狀態'; end if;
  update public.sugar_batches
  set used_capacity=0,remaining_capacity=capacity,confirmed_ready_at=now(),
      status=case when capacity<=5 then 'low' else 'available' end,updated_at=now()
  where id=p_batch_id;
  insert into public.audit_logs(business_session_id,action,actor_user_id,old_value,new_value)
  values(v_batch.business_session_id,'confirm_sugar_ready',auth.uid(),
    jsonb_build_object('estimated_ready_at',v_batch.estimated_ready_at),
    jsonb_build_object('batch_id',p_batch_id,'confirmed_at',now(),'early',
      v_batch.estimated_ready_at>now()));
end $$;

create or replace function public.end_sugar_batch(p_batch_id uuid,p_reason text default '提前結束本鍋')
returns void
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare v_batch public.sugar_batches;
begin
  select * into v_batch from public.sugar_batches where id=p_batch_id for update;
  if not found or not public.is_staff_for_session(v_batch.business_session_id) then
    raise exception '工作人員權限不足或糖鍋不存在';
  end if;
  if v_batch.status='depleted' then raise exception '本鍋已經結束'; end if;
  update public.sugar_batches
  set used_capacity=greatest(used_capacity,capacity),remaining_capacity=0,
      status='depleted',cooking_started_at=null,estimated_ready_at=null,updated_at=now()
  where id=p_batch_id;
  insert into public.sugar_usage_logs(sugar_batch_id,operation_type,quantity,
    remaining_before,remaining_after,reason,idempotency_key)
  values(p_batch_id,'depleted',greatest(v_batch.remaining_capacity,0),v_batch.remaining_capacity,0,
    coalesce(nullif(btrim(p_reason),''),'提前結束本鍋'),
    'end-batch:'||p_batch_id::text||':'||extract(epoch from now())::bigint::text);
  insert into public.audit_logs(business_session_id,action,actor_user_id,old_value,new_value)
  values(v_batch.business_session_id,'end_sugar_batch',auth.uid(),
    jsonb_build_object('status',v_batch.status,'remaining_capacity',v_batch.remaining_capacity),
    jsonb_build_object('status','depleted','reason',p_reason));
end $$;

create or replace function public.collect_order_units(
  p_order_id uuid,
  p_unit_ids uuid[],
  p_source text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_order public.orders;
  v_total integer;
  v_result jsonb;
  v_existing jsonb;
  v_changed integer;
begin
  if auth.uid() is null or p_idempotency_key is null or p_unit_ids is null
    or coalesce(array_length(p_unit_ids,1),0)=0 then
    raise exception '領取項目及冪等識別碼為必要欄位';
  end if;
  if p_source not in ('kitchen','ready_stock','direct') then raise exception '領取來源無效'; end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_order(p_order_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.lifecycle_status<>'active' or v_order.payment_status not in ('paid','partially_refunded') then
    raise exception '未付款或已取消的訂單不可交付';
  end if;
  if cardinality(p_unit_ids)<>cardinality(array(select distinct unnest(p_unit_ids))) then
    raise exception '不可重複選取同一串商品';
  end if;
  perform 1 from public.order_item_units u
  join public.order_items i on i.id=u.order_item_id
  where u.id=any(p_unit_ids) and i.order_id=p_order_id
  order by u.id for update of u;
  if (select count(*) from public.order_item_units u join public.order_items i on i.id=u.order_item_id
      where u.id=any(p_unit_ids) and i.order_id=p_order_id and u.collected_at is null)
      <>cardinality(p_unit_ids) then
    raise exception '所選商品已被其他裝置領取，請重新載入最新狀態';
  end if;
  if exists(
    select 1 from public.order_items i where i.order_id=p_order_id
    and i.collected_quantity+(select count(*) from public.order_item_units u
      where u.id=any(p_unit_ids) and u.order_item_id=i.id)>i.quantity-i.voided_quantity
  ) then raise exception '領取數量超出訂單尚未作廢的數量'; end if;

  update public.order_item_units u
  set collected_at=now(),collected_by=auth.uid(),collection_source=p_source,
      collection_operation_key=p_idempotency_key
  from public.order_items i
  where u.id=any(p_unit_ids) and i.id=u.order_item_id and i.order_id=p_order_id
    and u.collected_at is null;
  get diagnostics v_changed=row_count;
  if v_changed<>cardinality(p_unit_ids) then raise exception '商品領取狀態已變更，請重新操作'; end if;

  update public.order_items i set collected_quantity=(
    select count(*) from public.order_item_units u where u.order_item_id=i.id and u.collected_at is not null
  ),updated_at=now()
  where i.order_id=p_order_id;
  for v_result in
    select jsonb_build_object('item_id',i.id,'quantity',count(*),
      'unit_ids',jsonb_agg(u.id::text))
    from public.order_item_units u join public.order_items i on i.id=u.order_item_id
    where u.id=any(p_unit_ids) and i.order_id=p_order_id group by i.id
  loop
    insert into public.fulfillment_logs(order_id,order_item_id,quantity,source,operation_type,
      idempotency_key,unit_ids,actor_user_id)
    values(p_order_id,(v_result->>'item_id')::uuid,(v_result->>'quantity')::integer,p_source,'collect',
      p_idempotency_key||':'||(v_result->>'item_id'),array(
        select jsonb_array_elements_text(v_result->'unit_ids')::uuid
      ),auth.uid());
  end loop;

  select coalesce(sum(collected_quantity),0) into v_total from public.order_items where order_id=p_order_id;
  update public.orders set
    fulfillment_status=case when v_total>=(
      select coalesce(sum(quantity-voided_quantity),0) from public.order_items where order_id=p_order_id
    ) then 'fully_collected' when v_total>0 then 'partially_collected' else 'not_collected' end,
    fulfilled_at=case when v_total>=(
      select coalesce(sum(quantity-voided_quantity),0) from public.order_items where order_id=p_order_id
    ) then coalesce(fulfilled_at,now()) else null end,
    production_status=case when not exists(
      select 1 from public.order_items where order_id=p_order_id
        and quantity-produced_quantity-ready_stock_quantity-voided_quantity-collected_quantity>0
    ) then 'completed' else production_status end,
    completed_at=case when not exists(
      select 1 from public.order_items where order_id=p_order_id
        and quantity-produced_quantity-ready_stock_quantity-voided_quantity-collected_quantity>0
    ) then coalesce(completed_at,now()) else completed_at end,
    version=version+1,updated_at=now()
  where id=p_order_id;
  v_result:=jsonb_build_object('order_id',p_order_id,'collected',cardinality(p_unit_ids),
    'source',p_source,'unit_ids',to_jsonb(p_unit_ids),'collected_at',now());
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'collect_order_units',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,actor_user_id,new_value)
  values(v_order.business_session_id,p_order_id,'collect_order_units',auth.uid(),v_result);
  return v_result;
end $$;

create or replace function public.set_order_collected_units(
  p_order_id uuid,
  p_unit_ids uuid[],
  p_expected_version integer,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_order public.orders;
  v_old_ids uuid[];
  v_result jsonb;
  v_existing jsonb;
  v_total integer;
begin
  if auth.uid() is null or p_idempotency_key is null or p_unit_ids is null then
    raise exception '領取狀態及冪等識別碼為必要欄位';
  end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_order(p_order_id) then raise exception '工作人員權限不足或訂單不存在'; end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.version<>p_expected_version then
    raise exception using message='訂單已由其他裝置修改，請重新載入後確認',errcode='40001';
  end if;
  if v_order.lifecycle_status<>'active' or v_order.payment_status not in ('paid','partially_refunded') then
    raise exception '未付款或已取消的訂單不可修改領取狀態';
  end if;
  if cardinality(p_unit_ids)<>cardinality(array(select distinct unnest(p_unit_ids))) then
    raise exception '不可重複選取同一串商品';
  end if;
  if (select count(*) from public.order_item_units u join public.order_items i on i.id=u.order_item_id
      where u.id=any(p_unit_ids) and i.order_id=p_order_id)<>cardinality(p_unit_ids) then
    raise exception '選取項目與訂單不符，請重新載入';
  end if;
  if (select cardinality(p_unit_ids))>(
    select coalesce(sum(quantity-voided_quantity),0) from public.order_items where order_id=p_order_id
  ) then raise exception '領取數量超出訂單尚未作廢的數量'; end if;
  perform 1 from public.order_item_units u join public.order_items i on i.id=u.order_item_id
  where i.order_id=p_order_id order by u.id for update of u;
  select coalesce(array_agg(u.id order by u.id),'{}') into v_old_ids
  from public.order_item_units u join public.order_items i on i.id=u.order_item_id
  where i.order_id=p_order_id and u.collected_at is not null;
  update public.order_item_units u set
    collected_at=case when u.id=any(p_unit_ids) then coalesce(u.collected_at,now()) else null end,
    collected_by=case when u.id=any(p_unit_ids) then auth.uid() else null end,
    collection_source=case when u.id=any(p_unit_ids) then coalesce(u.collection_source,'direct') else null end,
    collection_operation_key=case when u.id=any(p_unit_ids) then p_idempotency_key else null end
  from public.order_items i
  where i.id=u.order_item_id and i.order_id=p_order_id
    and (u.collected_at is not null or u.id=any(p_unit_ids));
  update public.order_items i set collected_quantity=(
    select count(*) from public.order_item_units u where u.order_item_id=i.id and u.collected_at is not null
  ),updated_at=now()
  where i.order_id=p_order_id;

  insert into public.fulfillment_logs(order_id,order_item_id,quantity,source,operation_type,
    idempotency_key,unit_ids,actor_user_id)
  select p_order_id,changed.item_id,count(*)::integer,'direct',
    case when changed.was_collected then 'correction' else 'collect' end,
    p_idempotency_key||':'||changed.item_id||':'||case when changed.was_collected then 'remove' else 'add' end,
    array_agg(changed.unit_id),auth.uid()
  from (
    select i.id as item_id,u.id as unit_id,u.id=any(v_old_ids) as was_collected
    from public.order_item_units u join public.order_items i on i.id=u.order_item_id
    where i.order_id=p_order_id and
      ((u.id=any(p_unit_ids) and not u.id=any(v_old_ids))
        or (u.id=any(v_old_ids) and not u.id=any(p_unit_ids)))
  ) changed
  group by changed.item_id,changed.was_collected
  on conflict(idempotency_key) do nothing;

  select coalesce(sum(collected_quantity),0) into v_total from public.order_items where order_id=p_order_id;
  update public.orders set
    fulfillment_status=case when v_total>=(
      select coalesce(sum(quantity-voided_quantity),0) from public.order_items where order_id=p_order_id
    ) then 'fully_collected' when v_total>0 then 'partially_collected' else 'not_collected' end,
    fulfilled_at=case when v_total>=(
      select coalesce(sum(quantity-voided_quantity),0) from public.order_items where order_id=p_order_id
    ) then case when v_old_ids is distinct from p_unit_ids then now() else coalesce(fulfilled_at,now()) end
      else null end,
    production_status=case when not exists(
      select 1 from public.order_items where order_id=p_order_id
        and quantity-produced_quantity-ready_stock_quantity-voided_quantity-collected_quantity>0
    ) then 'completed' when production_status='completed' then 'pending' else production_status end,
    completed_at=case when not exists(
      select 1 from public.order_items where order_id=p_order_id
        and quantity-produced_quantity-ready_stock_quantity-voided_quantity-collected_quantity>0
    ) then coalesce(completed_at,now()) when production_status='completed' then null else completed_at end,
    version=version+1,updated_at=now()
  where id=p_order_id;
  v_result:=jsonb_build_object('order_id',p_order_id,'collected',v_total,
    'unit_ids',to_jsonb(p_unit_ids),'updated_at',now());
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'set_order_collected_units',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,actor_user_id,old_value,new_value)
  values(v_order.business_session_id,p_order_id,'set_order_collected_units',auth.uid(),
    jsonb_build_object('collected_unit_ids',to_jsonb(v_old_ids)),
    jsonb_build_object('collected_unit_ids',to_jsonb(p_unit_ids)));
  return v_result;
end $$;

create or replace function public.collect_order_item(
  p_order_item_id uuid,p_quantity integer,p_source text,p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_order_id uuid;
  v_units uuid[];
begin
  if p_quantity<=0 then raise exception '領取數量必須大於零'; end if;
  select order_id into v_order_id from public.order_items where id=p_order_item_id;
  if v_order_id is null or not public.is_staff_for_order(v_order_id) then
    raise exception '工作人員權限不足或訂單商品不存在';
  end if;
  select array_agg(id order by unit_number) into v_units
  from (
    select u.id,u.unit_number from public.order_item_units u
    where u.order_item_id=p_order_item_id and u.collected_at is null
    order by u.unit_number limit p_quantity
  ) available;
  if coalesce(cardinality(v_units),0)<>p_quantity then raise exception '尚未領取數量不足'; end if;
  return public.collect_order_units(v_order_id,v_units,
    case when p_source in ('kitchen','ready_stock') then p_source else 'direct' end,p_idempotency_key);
end $$;

create or replace function public.collect_order_fulfillment(p_order_id uuid,p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare v_units uuid[];
begin
  select array_agg(u.id order by i.created_at,u.unit_number) into v_units
  from public.order_item_units u join public.order_items i on i.id=u.order_item_id
  where i.order_id=p_order_id and u.collected_at is null;
  if coalesce(cardinality(v_units),0)=0 then
    return coalesce((select result from public.operation_receipts where idempotency_key=p_idempotency_key),
      jsonb_build_object('order_id',p_order_id,'collected',0));
  end if;
  return public.collect_order_units(p_order_id,v_units,'direct',p_idempotency_key);
end $$;

create or replace function public.undo_fulfillment(p_operation_key text,p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_order_id uuid;
  v_order public.orders;
  v_unit_ids uuid[];
  v_result jsonb;
  v_existing jsonb;
  v_count integer;
begin
  if auth.uid() is null or p_operation_key is null or p_idempotency_key is null then
    raise exception '登入及操作識別碼為必要欄位';
  end if;
  select fl.order_id into v_order_id from public.fulfillment_logs fl
  where left(fl.idempotency_key,length(p_operation_key||':'))=p_operation_key||':'
    and fl.operation_type='collect' limit 1;
  if v_order_id is null or not public.is_staff_for_order(v_order_id) then
    raise exception '領取紀錄不存在或無權限';
  end if;
  select * into v_order from public.orders where id=v_order_id;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=v_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  select coalesce(array_agg(u.id),'{}') into v_unit_ids
  from public.fulfillment_logs fl cross join lateral unnest(fl.unit_ids) as units(unit_id)
  join public.order_item_units u on u.id=units.unit_id
  where left(fl.idempotency_key,length(p_operation_key||':'))=p_operation_key||':'
    and fl.operation_type='collect' and u.collection_operation_key=p_operation_key;
  if coalesce(cardinality(v_unit_ids),0)=0 then
    raise exception '商品已被其他操作修改，無法安全撤銷';
  end if;
  update public.order_item_units set collected_at=null,collected_by=null,
    collection_source=null,collection_operation_key=null
  where id=any(v_unit_ids) and collection_operation_key=p_operation_key;
  get diagnostics v_count=row_count;
  if v_count<>cardinality(v_unit_ids) then raise exception '領取狀態已被其他裝置修改'; end if;
  update public.order_items i set collected_quantity=(
    select count(*) from public.order_item_units u where u.order_item_id=i.id and u.collected_at is not null
  ),updated_at=now() where i.order_id=v_order_id;
  update public.orders set
    fulfillment_status=case when coalesce((select sum(collected_quantity) from public.order_items
      where order_id=v_order_id),0)>=coalesce((select sum(quantity-voided_quantity)
      from public.order_items where order_id=v_order_id),0) then 'fully_collected'
      when exists(select 1 from public.order_items where order_id=v_order_id and collected_quantity>0)
        then 'partially_collected' else 'not_collected' end,
    fulfilled_at=case when coalesce((select sum(collected_quantity) from public.order_items
      where order_id=v_order_id),0)>=coalesce((select sum(quantity-voided_quantity)
      from public.order_items where order_id=v_order_id),0)
      then coalesce(fulfilled_at,now()) else null end,
    production_status=case when not exists(select 1 from public.order_items i
      where i.order_id=v_order_id and i.quantity-i.produced_quantity-i.ready_stock_quantity
        -i.voided_quantity-i.collected_quantity>0) then 'completed' else 'pending' end,
    completed_at=case when not exists(select 1 from public.order_items i
      where i.order_id=v_order_id and i.quantity-i.produced_quantity-i.ready_stock_quantity
        -i.voided_quantity-i.collected_quantity>0) then coalesce(completed_at,now())
      else null end,
    version=version+1,updated_at=now() where id=v_order_id;
  insert into public.fulfillment_logs(order_id,order_item_id,quantity,source,operation_type,
    idempotency_key,unit_ids,actor_user_id)
  select v_order_id,i.id,count(*)::integer,'direct','correction',
    p_idempotency_key||':'||i.id,array_agg(u.id),auth.uid()
  from public.order_item_units u join public.order_items i on i.id=u.order_item_id
  where u.id=any(v_unit_ids) group by i.id;
  v_result:=jsonb_build_object('order_id',v_order_id,'reversed_units',to_jsonb(v_unit_ids));
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'undo_fulfillment',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,actor_user_id,new_value)
  values(v_order.business_session_id,v_order_id,'undo_fulfillment',auth.uid(),v_result);
  return v_result;
end $$;

create or replace function public.mark_orders_produced(p_order_ids uuid[],p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_first public.orders;
  v_order public.orders;
  v_item public.order_items;
  v_batch public.sugar_batches;
  v_session_id uuid;
  v_remaining integer;
  v_total_requested integer:=0;
  v_total_produced integer:=0;
  v_capacity_shortfall integer:=0;
  v_batch_before integer;
  v_batch_id uuid;
  v_result jsonb;
  v_existing jsonb;
  v_results jsonb:='[]'::jsonb;
  v_order_produced integer;
begin
  if auth.uid() is null or p_idempotency_key is null or coalesce(array_length(p_order_ids,1),0)=0 then
    raise exception '登入、訂單及冪等識別碼為必要欄位';
  end if;
  select * into v_first from public.orders where id=p_order_ids[1];
  if not found or not public.is_staff_for_session(v_first.business_session_id) then
    raise exception '工作人員權限不足或訂單不存在';
  end if;
  v_session_id:=v_first.business_session_id;
  perform 1 from public.business_sessions where id=v_session_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if exists(select 1 from public.orders where id=any(p_order_ids)
    and business_session_id<>v_session_id) then raise exception '批次訂單必須屬於同一營業場次'; end if;

  select * into v_batch from public.sugar_batches where business_session_id=v_session_id
  order by batch_number desc limit 1 for update;
  if found and v_batch.status in ('available','low') then
    v_batch_id:=v_batch.id;
    v_batch_before:=v_batch.remaining_capacity;
  else
    v_batch_id:=null;
    v_batch_before:=0;
  end if;

  for v_order in select * from public.orders where id=any(p_order_ids)
    order by substring(order_number from 2)::bigint for update
  loop
    if v_order.payment_status not in ('paid','partially_refunded')
      or v_order.lifecycle_status<>'active' then raise exception '未付款或已取消訂單不可製作'; end if;
    if v_order.preparation_status<>'completed' then raise exception '必須先完成備料才能製作'; end if;
    v_order_produced:=0;
    for v_item in select * from public.order_items where order_id=v_order.id order by created_at for update
    loop
      v_remaining:=greatest(0,v_item.quantity-v_item.produced_quantity-v_item.ready_stock_quantity
        -v_item.voided_quantity-v_item.collected_quantity);
      if v_remaining=0 then continue; end if;
      if v_item.prepared_quantity<v_item.produced_quantity+v_remaining then
        raise exception '備料數量不足，請完成仍未交付的商品備料';
      end if;
      update public.order_items set produced_quantity=produced_quantity+v_remaining,updated_at=now()
      where id=v_item.id;
      insert into public.sugar_usage_logs(sugar_batch_id,order_id,order_item_id,operation_type,
        quantity,remaining_before,remaining_after,reason,idempotency_key)
      values(v_batch_id,v_order.id,v_item.id,'production',v_remaining,
        case when v_batch_id is null then 0 else greatest(v_batch_before,0) end,
        case when v_batch_id is null then 0 else greatest(v_batch_before-v_remaining,0) end,
        case when v_batch_id is null then '製作完成（糖鍋批次未確認，僅記錄產量）'
          else '製作完成（糖鍋容量為預估值）' end,
        p_idempotency_key||':'||v_order.id||':'||v_item.id);
      if v_batch_id is not null then
        v_capacity_shortfall:=v_capacity_shortfall+greatest(0,v_remaining-v_batch_before);
        update public.sugar_batches set
          used_capacity=used_capacity+v_remaining,
          remaining_capacity=greatest(capacity-(used_capacity+v_remaining),0),
          status=case when capacity-(used_capacity+v_remaining)<=0 then 'depleted'
            when capacity-(used_capacity+v_remaining)<=5 then 'low' else 'available' end,
          updated_at=now() where id=v_batch_id;
        v_batch_before:=greatest(v_batch_before-v_remaining,0);
      else
        v_capacity_shortfall:=v_capacity_shortfall+v_remaining;
      end if;
      v_order_produced:=v_order_produced+v_remaining;
      v_total_requested:=v_total_requested+v_remaining;
      v_total_produced:=v_total_produced+v_remaining;
    end loop;
    update public.orders set production_status='completed',completed_at=now(),
      version=version+1,updated_at=now()
    where id=v_order.id and not exists(select 1 from public.order_items i
      where i.order_id=v_order.id and i.quantity-i.produced_quantity-i.ready_stock_quantity
        -i.voided_quantity-i.collected_quantity>0);
    v_results:=v_results||jsonb_build_array(jsonb_build_object('order_id',v_order.id,
      'order_number',v_order.order_number,'produced',v_order_produced,
      'remaining',(select coalesce(sum(greatest(0,quantity-produced_quantity-ready_stock_quantity
        -voided_quantity-collected_quantity)),0) from public.order_items where order_id=v_order.id),
      'production_status',(select production_status from public.orders where id=v_order.id)));
  end loop;
  v_result:=jsonb_build_object('orders',v_results,'produced',v_total_produced,
    'requested',v_total_requested,'capacity_shortfall',v_capacity_shortfall);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'mark_orders_produced',v_result);
  insert into public.audit_logs(business_session_id,action,actor_user_id,new_value)
  values(v_session_id,'mark_orders_produced',auth.uid(),v_result);
  return v_result;
end $$;

create or replace function public.mark_produced(p_order_id uuid,p_idempotency_key text default null)
returns jsonb
language sql
security definer
set search_path=pg_catalog,public
as $$ select public.mark_orders_produced(array[p_order_id],p_idempotency_key) $$;

create or replace function public.undo_production(
  p_order_id uuid,p_operation_key text,p_expected_version integer,p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_order public.orders;
  v_log public.sugar_usage_logs;
  v_batch public.sugar_batches;
  v_result jsonb;
  v_existing jsonb;
  v_reversed integer:=0;
begin
  if auth.uid() is null or p_operation_key is null or p_idempotency_key is null then
    raise exception '登入及操作識別碼為必要欄位';
  end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_session(v_order.business_session_id) then
    raise exception '工作人員權限不足或訂單不存在';
  end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.version<>p_expected_version then
    raise exception using message='訂單已由其他裝置更新，無法撤銷',errcode='40001';
  end if;
  if v_order.lifecycle_status<>'active'
    or v_order.payment_status not in ('paid','partially_refunded') then
    raise exception '已取消、作廢或未付款訂單不可撤銷交付';
  end if;
  for v_log in select * from public.sugar_usage_logs
    where order_id=p_order_id and operation_type='production'
      and idempotency_key like p_operation_key||':'||p_order_id||':%'
    order by created_at desc for update
  loop
    if exists(select 1 from public.fulfillment_logs where order_id=p_order_id
      and created_at>v_log.created_at and operation_type='collect') then
      raise exception '訂單已有後續領取，請先修改領取狀態';
    end if;
    if v_log.sugar_batch_id is not null then
      select * into v_batch from public.sugar_batches where id=v_log.sugar_batch_id for update;
      if exists(select 1 from public.sugar_usage_logs later where later.sugar_batch_id=v_log.sugar_batch_id
        and later.created_at>v_log.created_at and later.idempotency_key not like p_operation_key||':%') then
        raise exception '糖鍋已被其他操作更新，無法安全撤銷';
      end if;
      update public.sugar_batches set
        used_capacity=greatest(used_capacity-v_log.quantity,0),
        remaining_capacity=greatest(capacity-greatest(used_capacity-v_log.quantity,0),0),
        status=case when capacity-greatest(used_capacity-v_log.quantity,0)<=0 then 'depleted'
          when capacity-greatest(used_capacity-v_log.quantity,0)<=5 then 'low' else 'available' end,
        updated_at=now() where id=v_batch.id;
    end if;
    update public.order_items set produced_quantity=produced_quantity-v_log.quantity,updated_at=now()
    where id=v_log.order_item_id and produced_quantity>=v_log.quantity
      and collected_quantity<=greatest(0,produced_quantity-v_log.quantity+ready_stock_quantity-waste_quantity);
    if not found then raise exception '商品已領取或製作數量已變更，無法安全撤銷'; end if;
    v_reversed:=v_reversed+v_log.quantity;
  end loop;
  if v_reversed=0 then raise exception '找不到可撤銷的製作紀錄'; end if;
  update public.orders set production_status=case when exists(
      select 1 from public.order_items where order_id=p_order_id
        and quantity-produced_quantity-ready_stock_quantity-voided_quantity-collected_quantity>0
    ) then 'pending' else 'completed' end,
    completed_at=case when exists(select 1 from public.order_items where order_id=p_order_id
      and quantity-produced_quantity-ready_stock_quantity-voided_quantity-collected_quantity>0)
      then null else completed_at end,
    version=version+1,updated_at=now() where id=p_order_id;
  v_result:=jsonb_build_object('order_id',p_order_id,'reversed_quantity',v_reversed);
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'undo_production',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,actor_user_id,new_value)
  values(v_order.business_session_id,p_order_id,'undo_production',auth.uid(),v_result);
  return v_result;
end $$;

create or replace function public.set_order_produced_quantities(
  p_order_id uuid,
  p_quantities jsonb,
  p_expected_version integer,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
declare
  v_order public.orders;
  v_item public.order_items;
  v_change record;
  v_batch public.sugar_batches;
  v_batch_id uuid;
  v_remaining integer:=0;
  v_before integer:=0;
  v_delta integer;
  v_total_increase integer:=0;
  v_result jsonb;
  v_existing jsonb;
  v_changed integer:=0;
begin
  if auth.uid() is null or p_idempotency_key is null
    or jsonb_typeof(p_quantities)<>'array' then
    raise exception '登入、製作數量及冪等識別碼為必要欄位';
  end if;
  select * into v_order from public.orders where id=p_order_id;
  if not found or not public.is_staff_for_order(p_order_id) then
    raise exception '工作人員權限不足或訂單不存在';
  end if;
  perform 1 from public.business_sessions where id=v_order.business_session_id for update;
  select * into v_order from public.orders where id=p_order_id for update;
  select result into v_existing from public.operation_receipts
  where idempotency_key=p_idempotency_key;
  if v_existing is not null then return v_existing; end if;
  if v_order.version<>p_expected_version then
    raise exception using message='訂單已由其他裝置更新，請重新載入',
      errcode='40001';
  end if;
  if v_order.lifecycle_status<>'active'
    or v_order.payment_status not in ('paid','partially_refunded') then
    raise exception '未付款或已取消訂單不可修改製作數量';
  end if;
  if (select count(*) from jsonb_to_recordset(p_quantities)
      as q(order_item_id uuid,produced_quantity integer))
    <>(select count(*) from public.order_items where order_id=p_order_id)
    or (select count(distinct order_item_id) from jsonb_to_recordset(p_quantities)
      as q(order_item_id uuid,produced_quantity integer))
    <>(select count(*) from jsonb_to_recordset(p_quantities)
      as q(order_item_id uuid,produced_quantity integer)) then
    raise exception '請提供每個訂單商品各一筆製作數量';
  end if;
  if exists(
    select 1 from jsonb_to_recordset(p_quantities)
      as q(order_item_id uuid,produced_quantity integer)
    left join public.order_items i on i.id=q.order_item_id and i.order_id=p_order_id
    where i.id is null or q.produced_quantity is null or q.produced_quantity<0
      or q.produced_quantity>greatest(i.prepared_quantity,i.produced_quantity)
      or q.produced_quantity+i.ready_stock_quantity+i.voided_quantity<i.collected_quantity
  ) then raise exception '製作數量超出備料或低於已領取數量'; end if;

  select * into v_batch from public.sugar_batches
  where business_session_id=v_order.business_session_id
    and status in ('available','low')
  order by batch_number desc limit 1 for update;
  if found then
    v_batch_id:=v_batch.id;
    v_remaining:=v_batch.remaining_capacity;
    v_before:=v_batch.remaining_capacity;
  end if;

  for v_change in
    select q.order_item_id,q.produced_quantity
    from jsonb_to_recordset(p_quantities)
      as q(order_item_id uuid,produced_quantity integer)
    order by q.order_item_id
  loop
    select * into v_item from public.order_items
    where id=v_change.order_item_id and order_id=p_order_id for update;
    v_delta:=v_change.produced_quantity-v_item.produced_quantity;
    if v_delta=0 then continue; end if;
    update public.order_items set produced_quantity=v_change.produced_quantity,updated_at=now()
    where id=v_item.id;
    if v_delta>0 then
      v_total_increase:=v_total_increase+v_delta;
      if v_batch_id is not null then
        insert into public.sugar_usage_logs(sugar_batch_id,order_id,order_item_id,
          operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key)
        values(v_batch_id,p_order_id,v_item.id,'production_correction',v_delta,
          v_remaining,greatest(v_remaining-v_delta,0),'修正製作數量（增加）',
          p_idempotency_key||':'||v_item.id);
        update public.sugar_batches set used_capacity=used_capacity+v_delta,
          remaining_capacity=greatest(capacity-(used_capacity+v_delta),0),
          status=case when capacity-(used_capacity+v_delta)<=0 then 'depleted'
            when capacity-(used_capacity+v_delta)<=5 then 'low' else 'available' end,
          updated_at=now() where id=v_batch_id;
        v_remaining:=greatest(v_remaining-v_delta,0);
      else
        insert into public.sugar_usage_logs(sugar_batch_id,order_id,order_item_id,
          operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key)
        values(null,p_order_id,v_item.id,'production_correction',v_delta,0,0,
          '修正製作數量（批次未確認，僅記錄產量）',p_idempotency_key||':'||v_item.id);
      end if;
    else
      insert into public.sugar_usage_logs(sugar_batch_id,order_id,order_item_id,
        operation_type,quantity,remaining_before,remaining_after,reason,idempotency_key)
      values(null,p_order_id,v_item.id,'production_correction',abs(v_delta),
        v_remaining,v_remaining,'修正製作數量（糖鍋消耗不回補）',
        p_idempotency_key||':'||v_item.id);
    end if;
    v_changed:=v_changed+1;
  end loop;
  update public.orders set
    production_status=case when not exists(
      select 1 from public.order_items i where i.order_id=p_order_id
        and i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity
          -i.collected_quantity>0
    ) then 'completed' else 'pending' end,
    completed_at=case when not exists(
      select 1 from public.order_items i where i.order_id=p_order_id
        and i.quantity-i.produced_quantity-i.ready_stock_quantity-i.voided_quantity
          -i.collected_quantity>0
    ) then case when v_changed>0 then now() else coalesce(completed_at,now()) end
      else null end,
    version=version+1,updated_at=now()
  where id=p_order_id;
  v_result:=jsonb_build_object('order_id',p_order_id,'changed_items',v_changed,
    'sugar_remaining',v_remaining,
    'sugar_shortfall',greatest(0,v_total_increase-v_before));
  insert into public.operation_receipts(idempotency_key,operation,result)
  values(p_idempotency_key,'set_order_produced_quantities',v_result);
  insert into public.audit_logs(business_session_id,order_id,action,actor_user_id,new_value)
  values(v_order.business_session_id,p_order_id,'set_order_produced_quantities',auth.uid(),
    v_result||jsonb_build_object('quantities',p_quantities));
  return v_result;
end $$;

create or replace function public.get_business_session_summaries(p_store_id uuid)
returns table(
  id uuid,
  session_name text,
  business_date date,
  status text,
  opened_at timestamptz,
  closed_at timestamptz,
  order_count bigint,
  product_quantity bigint,
  revenue bigint,
  discount bigint,
  refunds bigint,
  costs bigint,
  profit bigint
)
language plpgsql
stable
security definer
set search_path=pg_catalog,public
as $$
begin
  if auth.uid() is null or not public.is_staff_for_store(p_store_id) then
    raise exception '工作人員權限不足';
  end if;
  return query
  select s.id,s.session_name,s.business_date,s.status,s.opened_at,s.closed_at,
    coalesce(o.order_count,0),coalesce(o.product_quantity,0),
    coalesce(t.revenue,0),coalesce(o.discount,0),coalesce(t.refunds,0),
    coalesce(e.costs,0),coalesce(t.revenue,0)-coalesce(e.costs,0)
  from public.business_sessions s
  left join lateral(
    select count(*)::bigint as order_count,
      coalesce(sum(case when x.lifecycle_status='active' then
        (select coalesce(sum(greatest(0,i.quantity-i.voided_quantity)),0)
         from public.order_items i where i.order_id=x.id) else 0 end),0)::bigint as product_quantity,
      coalesce(sum(case when x.lifecycle_status='active' then x.discount_amount else 0 end),0)::bigint as discount
    from public.orders x where x.business_session_id=s.id
  ) o on true
  left join lateral(
    select coalesce(sum(case when transaction_type='refund' then -amount else amount end),0)::bigint as revenue,
      coalesce(sum(case when transaction_type='refund' then amount else 0 end),0)::bigint as refunds
    from public.payment_transactions where business_session_id=s.id
  ) t on true
  left join lateral(
    select coalesce(sum(amount),0)::bigint as costs from public.expense_items
    where business_session_id=s.id
  ) e on true
  where s.store_id=p_store_id
  order by s.business_date desc,s.opened_at desc;
end $$;

do $$
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime')
    and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime'
      and schemaname='public' and tablename='order_item_units') then
    alter publication supabase_realtime add table public.order_item_units;
  end if;
end $$;

revoke execute on function public.sync_order_item_units() from public,anon,authenticated;
revoke execute on function public.create_business_session(text,boolean,uuid,uuid,text) from public,anon,authenticated;
revoke execute on function public.close_business_session(uuid,boolean) from public,anon,authenticated;
revoke execute on function public.delete_business_session(uuid,text) from public,anon,authenticated;
revoke execute on function public.reset_business_history(uuid,text) from public,anon,authenticated;
revoke execute on function public.end_sugar_batch(uuid,text) from public,anon,authenticated;
revoke execute on function public.collect_order_units(uuid,uuid[],text,text) from public,anon,authenticated;
revoke execute on function public.set_order_collected_units(uuid,uuid[],integer,text) from public,anon,authenticated;
revoke execute on function public.open_business_session(uuid) from public,anon,authenticated;
revoke execute on function public.close_business_session(uuid) from public,anon,authenticated;
revoke execute on function public.reopen_business_session(uuid) from public,anon,authenticated;
revoke execute on function public.confirm_sugar_ready(uuid) from public,anon,authenticated;
revoke execute on function public.collect_order_item(uuid,integer,text,text) from public,anon,authenticated;
revoke execute on function public.collect_order_fulfillment(uuid,text) from public,anon,authenticated;
revoke execute on function public.undo_fulfillment(text,text) from public,anon,authenticated;
revoke execute on function public.mark_orders_produced(uuid[],text) from public,anon,authenticated;
revoke execute on function public.mark_produced(uuid,text) from public,anon,authenticated;
revoke execute on function public.undo_production(uuid,text,integer,text) from public,anon,authenticated;
revoke execute on function public.set_order_produced_quantities(uuid,jsonb,integer,text) from public,anon,authenticated;
revoke execute on function public.get_business_session_summaries(uuid) from public,anon,authenticated;
grant execute on function public.create_business_session(text,boolean,uuid,uuid,text) to authenticated;
grant execute on function public.open_business_session(uuid) to authenticated;
grant execute on function public.close_business_session(uuid) to authenticated;
grant execute on function public.close_business_session(uuid,boolean) to authenticated;
grant execute on function public.reopen_business_session(uuid) to authenticated;
grant execute on function public.delete_business_session(uuid,text) to authenticated;
grant execute on function public.reset_business_history(uuid,text) to authenticated;
grant execute on function public.end_sugar_batch(uuid,text) to authenticated;
grant execute on function public.confirm_sugar_ready(uuid) to authenticated;
grant execute on function public.collect_order_item(uuid,integer,text,text) to authenticated;
grant execute on function public.collect_order_fulfillment(uuid,text) to authenticated;
grant execute on function public.undo_fulfillment(text,text) to authenticated;
grant execute on function public.collect_order_units(uuid,uuid[],text,text) to authenticated;
grant execute on function public.set_order_collected_units(uuid,uuid[],integer,text) to authenticated;
grant execute on function public.mark_orders_produced(uuid[],text) to authenticated;
grant execute on function public.mark_produced(uuid,text) to authenticated;
grant execute on function public.undo_production(uuid,text,integer,text) to authenticated;
grant execute on function public.set_order_produced_quantities(uuid,jsonb,integer,text) to authenticated;
grant execute on function public.get_business_session_summaries(uuid) to authenticated;

commit;
